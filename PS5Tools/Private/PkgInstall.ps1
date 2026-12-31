# Installing a .pkg that is already on the console: read its header, order the install
# from the pkg-receiver payload (:12800), and watch the files to know when it is done.

# $Bytes is the header that starts with 7F 'CNT'. All its integers are big-endian.
function ConvertFrom-PS5PkgHeader {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][byte[]]$Bytes,
        [Parameter(Mandatory = $true)][string]$Path
    )

    if ($Bytes.Length -lt 0x7C -or [BitConverter]::ToString($Bytes, 0, 4) -ne '7F-43-4E-54') { throw "Not a .pkg file: $Path" }
    $contentId = [System.Text.Encoding]::ASCII.GetString($Bytes, 0x40, 36)
    # the id becomes part of console paths, so nothing but the expected shape passes
    if ($contentId -notmatch '\A\w{6}-(\w{9})_\w\w-(\w{16})\z') { throw "No content ID in the header of $Path" }
    $titleId = $Matches[1]
    $label = $Matches[2]
    $type = [BitConverter]::ToUInt32([byte[]]$Bytes[0x77..0x74], 0)
    $flags = [BitConverter]::ToUInt32([byte[]]$Bytes[0x7B..0x78], 0)

    $kind = switch ($type) {
        { $_ -in 0x1A, 0x20 } { if ($flags -band 0x40100000) { 'Update' } else { 'Game' } }
        # 0x1C is licence-only DLC: it installs like any other
        { $_ -in 0x1B, 0x1C } { 'Dlc' }
        default { throw ('Unknown package type 0x{0:X2} in {1}; install it from the console itself.' -f $type, $Path) }
    }
    return [pscustomobject]@{
        ContentId   = $contentId
        TitleId     = $titleId
        Label       = $label
        Kind        = $kind
        Fingerprint = [Convert]::ToBase64String($Bytes)
    }
}

# 0x1000 bytes hold the digests of the whole package, and an installed copy keeps them.
# A PS5 package (7F 'FIH') embeds the header further in, at the offset it names at 0x58.
function Read-PS5PkgHeader {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object]$Session,
        [Parameter(Mandatory = $true)][string]$Path
    )

    [byte[]]$head = $Session.ReadRange($Path, 0, 0x1000)
    if ($head.Length -ge 0x60 -and [BitConverter]::ToString($head, 0, 4) -eq '7F-46-49-48') {
        $head = $Session.ReadRange($Path, [long][BitConverter]::ToUInt64($head, 0x58), 0x1000)
    }
    return (ConvertFrom-PS5PkgHeader -Bytes $head -Path $Path)
}

# Where the console keeps the installed package and the .json beside it.
function Get-PS5PkgTarget {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][pscustomobject]$Header)

    $folder, $name = switch ($Header.Kind) {
        'Game' { "/user/app/$($Header.TitleId)", 'app' }
        'Update' { "/user/patch/$($Header.TitleId)", 'patch' }
        'Dlc' { "/user/addcont/$($Header.TitleId)/$($Header.Label)", 'ac' }
    }
    return [pscustomobject]@{ Folder = $folder; Package = "$folder/$name.pkg"; Sidecar = "$name.json" }
}

function Get-PS5PkgState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ComputerName,
        [Parameter(Mandatory = $true)][pscustomobject]$Header,
        [Parameter(Mandatory = $true)][long]$Size
    )

    $place = Get-PS5PkgTarget -Header $Header
    Invoke-PS5FtpOperation -ComputerName $ComputerName -Operation {
        param($session)
        $line = ''
        if ($session.TestDirectory($place.Folder)) {
            $line = "$($session.ListDirectory($place.Folder) -split "`r?`n" | Where-Object { $_.EndsWith(" $($place.Sidecar)") })"
        }
        $installed = $session.GetSize($place.Package)
        # pre_promote.dat is there for as long as an install of the title is under way
        $pending = $session.GetSize("/system_data/priv/appmeta/$($Header.TitleId)/pre_promote.dat") -ge 0
        $playGo = $session.TestDirectory("/user/playgo/app/$($Header.ContentId)")
        # a PS5 package ends up about 0.3% smaller than its source
        $complete = [bool]$line -and -not $pending -and $installed -ge 0.99 * $Size -and $installed -le $Size
        if ($complete) {
            # another version can have nearly the same size. Read last: a failed read leaves the session unusable
            try { $complete = (Read-PS5PkgHeader -Session $session -Path $place.Package).Fingerprint -ceq $Header.Fingerprint }
            catch { Write-Verbose "Cannot read $($place.Package): $($_.Exception.Message)"; $complete = $false }
        }
        [pscustomobject]@{ Sidecar = $line; Pending = $pending; PlayGo = $playGo; Complete = $complete }
    }
}

function Test-PS5PkgReceiver {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$ComputerName)

    return $null -ne (Invoke-PS5ConsoleHttp -ComputerName $ComputerName -Port 12800 -Path '/api/version' -TimeoutSec 5)
}

# The receiver stops at every console restart, so it is normally loaded here.
function Start-PS5PkgReceiver {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ComputerName,
        [switch]$Force
    )

    if (Test-PS5PkgReceiver -ComputerName $ComputerName) { return }
    if (-not $Force) { Assert-PS5NoTitleRunning -ComputerName $ComputerName }
    $null = Invoke-PS5LoadPayloadByName -ComputerName $ComputerName -PayloadName 'pkg-receiver.elf'
    $deadline = (Get-Date).AddSeconds(30)
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 1
        if (Test-PS5PkgReceiver -ComputerName $ComputerName) { return }
    }
    throw "pkg-receiver.elf was loaded but does not answer on ${ComputerName}:12800"
}

# 'success' only means queued: what goes wrong afterwards is shown on the TV alone.
function Send-PS5PkgOrder {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ComputerName,
        [Parameter(Mandatory = $true)][string]$Remote,
        [Parameter(Mandatory = $true)][string]$Name
    )

    $body = ConvertTo-Json -Compress @{ type = 'direct'; packages = @($Remote); name = $Name }
    $raw = Invoke-PS5ConsoleHttp -ComputerName $ComputerName -Port 12800 -Method POST -Path '/api/install' -Body $body -TimeoutSec 30
    if ($null -eq $raw) { throw "pkg-receiver did not answer the install order for $Remote" }
    $status = try { ($raw | ConvertFrom-Json).status } catch { }
    if ($status -ne 'success') { throw "pkg-receiver refused ${Remote}: $raw" }
}

function Get-PS5PkgTimeoutText {
    [CmdletBinding()]
    param([string]$Remote, [int]$TimeoutSec)

    return "$Remote was not installed after ${TimeoutSec}s. The console may still be installing it; -Reinstall orders it again."
}

# Waits out an install of the title that this call did not order, and returns the state then.
function Wait-PS5PkgIdle {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ComputerName,
        [Parameter(Mandatory = $true)][string]$Remote,
        [Parameter(Mandatory = $true)][pscustomobject]$Header,
        [Parameter(Mandatory = $true)][long]$Size,
        [Parameter(Mandatory = $true)][int]$TimeoutSec
    )

    $start = Get-Date
    while (((Get-Date) - $start).TotalSeconds -lt $TimeoutSec) {
        Start-Sleep -Seconds 5
        try { $state = Get-PS5PkgState -ComputerName $ComputerName -Header $Header -Size $Size }
        catch { Write-Verbose "No answer from the console: $($_.Exception.Message)"; continue }
        if (-not $state.Pending) { return $state }
    }
    throw (Get-PS5PkgTimeoutText -Remote $Remote -TimeoutSec $TimeoutSec)
}

# $Before is the state from before the order.
function Wait-PS5PkgInstall {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ComputerName,
        [Parameter(Mandatory = $true)][string]$Remote,
        [Parameter(Mandatory = $true)][pscustomobject]$Header,
        [Parameter(Mandatory = $true)][long]$Size,
        [Parameter(Mandatory = $true)][int]$TimeoutSec,
        [Parameter(Mandatory = $true)][pscustomobject]$Before
    )

    $start = Get-Date
    $started = $Header.Kind -ne 'Game'
    while (((Get-Date) - $start).TotalSeconds -lt $TimeoutSec) {
        Start-Sleep -Seconds 5
        try { $state = Get-PS5PkgState -ComputerName $ComputerName -Header $Header -Size $Size }
        catch { Write-Verbose "No answer from the console: $($_.Exception.Message)"; continue }
        # -Reinstall: the copy that was there already must not pass for the new one
        if ($state.Complete -and -not ($Before.Complete -and $state.Sidecar -eq $Before.Sidecar)) { return }
        if ($state.Pending -or ($state.PlayGo -and -not $Before.PlayGo)) { $started = $true }
        if (-not $started -and ((Get-Date) - $start).TotalSeconds -ge 180) {
            throw "The console did not start installing $Remote; the reason is only shown on the TV"
        }
    }
    throw (Get-PS5PkgTimeoutText -Remote $Remote -TimeoutSec $TimeoutSec)
}

# Installs one package whose header has been read. An install of its title that is
# under way is waited for first: it may be this package, or another of the title.
function Install-PS5PkgOne {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][System.Management.Automation.PSCmdlet]$Cmdlet,
        [Parameter(Mandatory = $true)][string]$ComputerName,
        [Parameter(Mandatory = $true)][pscustomobject]$Package,
        [string]$Name = '',
        [switch]$Force,
        [switch]$Reinstall,
        [int]$TimeoutSec = 0
    )

    $remote = $Package.Remote
    $header = $Package.Header
    $size = $Package.Size
    if (-not $Name) { $Name = [System.IO.Path]::GetFileNameWithoutExtension($remote) }
    if (-not $TimeoutSec) { $TimeoutSec = 600 + [int]($size / 20MB) }
    $result = [pscustomobject]@{
        Remote           = $remote
        ContentId        = $header.ContentId
        TitleId          = $header.TitleId
        Kind             = $header.Kind
        Size             = $size
        InstalledPath    = (Get-PS5PkgTarget -Header $header).Package
        AlreadyInstalled = $false
        Seconds          = 0
    }

    $before = Get-PS5PkgState -ComputerName $ComputerName -Header $header -Size $size
    if (-not $Reinstall -and $before.Complete) {
        $result.AlreadyInstalled = $true
        return $result
    }
    $underWay = -not $Reinstall -and $before.Pending
    $action = if ($underWay) { "Wait for the install under way, then install $($header.Kind) $($header.ContentId) if it was another" } else { "Install $($header.Kind) $($header.ContentId)" }
    if (-not $Cmdlet.ShouldProcess("$remote on $ComputerName", $action)) { return }

    $start = Get-Date
    if ($underWay) {
        $before = Wait-PS5PkgIdle -ComputerName $ComputerName -Remote $remote -Header $header -Size $size -TimeoutSec $TimeoutSec
    }
    if (-not ($underWay -and $before.Complete)) {
        Start-PS5PkgReceiver -ComputerName $ComputerName -Force:$Force
        # read again: loading the receiver takes a while
        $before = Get-PS5PkgState -ComputerName $ComputerName -Header $header -Size $size
        Send-PS5PkgOrder -ComputerName $ComputerName -Remote $remote -Name $Name
        Wait-PS5PkgInstall -ComputerName $ComputerName -Remote $remote -Header $header -Size $size -TimeoutSec $TimeoutSec -Before $before
    }
    $result.Seconds = [int]((Get-Date) - $start).TotalSeconds
    return $result
}
