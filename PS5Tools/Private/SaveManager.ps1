# garlic-savemgr (:8082) client.
#
# PS5 save data on disk is a PFS-encrypted image, so only the console can read
# it. garlic-savemgr mounts one image at a time and serves the files inside it,
# which makes every export the same four steps:
#
#     GET /api/mount?idx=N  ->  GET /api/files  ->  GET /api/download_file  ->  GET /api/unmount
#
# /api/mount takes the save's POSITION in /api/saves, so the index is attached
# to each record here, at parse time. Callers never compute or guess it.

function Invoke-PS5SaveManagerApi {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ComputerName,
        [Parameter(Mandatory = $true)][string]$Path,
        [int]$TimeoutSec = 30
    )

    $raw = Invoke-PS5ConsoleHttp -ComputerName $ComputerName -Port 8082 -Method GET -Path $Path -TimeoutSec $TimeoutSec
    if ($null -eq $raw) {
        throw ("garlic-savemgr did not answer on ${ComputerName}:8082$Path. Load it first: " +
               "Invoke-PS5Payload -Name garlic-savemgr.elf")
    }
    return $raw
}

function ConvertFrom-PS5SaveListResponse {
    # Parses /api/saves. The response is an array of every user's saves in the
    # order the payload will mount them, so the array position IS the mount index.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Json)

    $parsed = $Json | ConvertFrom-Json
    if (-not $parsed.PSObject.Properties['saves']) {
        throw 'garlic-savemgr answered without a saves array; that is not a save list.'
    }

    $index = 0
    foreach ($save in @($parsed.saves)) {
        [pscustomobject][ordered]@{
            Index     = $index
            TitleId   = $save.title_id
            TitleName = $save.title_name
            SaveName  = $save.save_name
            Directory = $save.dir
            Kind      = $save.type
            UserId    = $save.uid
            IsBackup  = [bool]$save.backup
            OnUsb     = [bool]$save.usb
        }
        $index++
    }
}

function ConvertFrom-PS5SaveUserResponse {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Json)

    $parsed = $Json | ConvertFrom-Json
    if (-not $parsed.PSObject.Properties['users']) {
        throw 'garlic-savemgr answered without a users array; that is not a user list.'
    }
    foreach ($user in @($parsed.users)) {
        [pscustomobject][ordered]@{ UserId = $user.id; Name = $user.name }
    }
}

function Resolve-PS5SaveUserId {
    # Accepts either the uid the payload reports (1ea2f4da) or the profile name
    # shown on the console (Player1), because both are what a person has at hand.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ComputerName,
        [Parameter(Mandatory = $true)][string]$User
    )

    $raw = Invoke-PS5SaveManagerApi -ComputerName $ComputerName -Path '/api/users'
    $users = @(ConvertFrom-PS5SaveUserResponse -Json $raw)
    $match = @($users | Where-Object { $_.UserId -eq $User -or $_.Name -eq $User })
    if ($match.Count -eq 0) {
        $known = ($users | ForEach-Object { '{0} ({1})' -f $_.Name, $_.UserId }) -join ', '
        throw "No console user '$User'. Known users: $known"
    }
    return $match[0].UserId
}

function Select-PS5SaveRecord {
    # Pure filter over parsed records: the listing command and the export command
    # share one rule for what "this title's saves" means.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]]$Save,
        [string]$TitleId = '*',
        [string]$UserId = '',
        [string]$Kind = '',
        [switch]$IncludeBackup
    )

    foreach ($record in $Save) {
        if ($TitleId -and $record.TitleId -notlike $TitleId) { continue }
        if ($UserId -and $record.UserId -ne $UserId) { continue }
        if ($Kind -and $record.Kind -ne $Kind) { continue }
        if (-not $IncludeBackup -and $record.IsBackup) { continue }
        $record
    }
}

function Mount-PS5SaveRecord {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ComputerName,
        [Parameter(Mandatory = $true)][int]$Index
    )

    $json = Invoke-PS5SaveManagerApi -ComputerName $ComputerName -Path "/api/mount?idx=$Index" -TimeoutSec 60
    $mounted = $json | ConvertFrom-Json
    if (-not $mounted.PSObject.Properties['files']) {
        throw "garlic-savemgr did not mount save index $Index (no file list in the reply)."
    }

    [pscustomobject][ordered]@{
        TitleId   = $mounted.title_id
        SaveName  = $mounted.save_name
        MountPath = $mounted.mount
        Files     = @($mounted.files | ForEach-Object {
            [pscustomobject][ordered]@{ Name = $_.name; IsDirectory = [bool]$_.dir; Size = [int64]$_.size }
        })
    }
}

function Dismount-PS5SaveRecord {
    # Idempotent: the payload answers ok whether or not anything is mounted, so
    # callers can always run this from a finally block.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$ComputerName)

    $null = Invoke-PS5SaveManagerApi -ComputerName $ComputerName -Path '/api/unmount'
}

function Receive-PS5SaveFile {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ComputerName,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$Destination
    )

    $path = '/api/download_file?name=' + [uri]::EscapeDataString($Name)
    return (Receive-PS5HttpFile -ComputerName $ComputerName -Port 8082 -Path $path -Destination $Destination)
}

function Resolve-PS5SaveDestinationPath {
    # garlic-savemgr reports save-relative names ('sce_sys/param.sfo', 'SARC0000').
    # Join them under <root>\<SaveName> and refuse anything that could escape it:
    # a remote service must never be able to choose where a local file lands.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Root,
        [Parameter(Mandatory = $true)][string]$SaveName,
        [Parameter(Mandatory = $true)][string]$FileName
    )

    $invalid = [IO.Path]::GetInvalidFileNameChars() -join ''
    if ($SaveName -match "([\\/]|[$([regex]::Escape($invalid))])") {
        throw "Refusing save folder name '$SaveName'."
    }

    $relative = $FileName -replace '/', [IO.Path]::DirectorySeparatorChar
    if ([IO.Path]::IsPathRooted($relative)) {
        throw "Refusing rooted save file name '$FileName'."
    }
    $segments = $relative -split "[\\/]"
    if ($segments -contains '..' -or $segments -contains '.') {
        throw "Refusing save file name '$FileName' (path traversal)."
    }

    $path = Join-Path (Join-Path $Root $SaveName) $relative
    return $path
}

function Send-PS5SaveFile {
    # Uploads a local file over a file inside the mounted image. The payload answers
    # {"ok":true,"name":..,"size":N}; anything else, or a wrong size, is a failed write.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ComputerName,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$Path
    )

    $expected = (Get-Item -LiteralPath $Path).Length
    $raw = Send-PS5HttpFile -ComputerName $ComputerName -Port 8082 -File $Path `
        -Path ('/api/upload_file?name=' + [uri]::EscapeDataString($Name))
    if ($null -eq $raw) { throw "Upload of '$Name' to ${ComputerName}:8082 failed (no answer)." }
    $reply = $raw | ConvertFrom-Json
    if (-not $reply.ok -or [int64]$reply.size -ne $expected) {
        throw "Upload of '$Name' was not accepted (expected $expected bytes): $raw"
    }
}
