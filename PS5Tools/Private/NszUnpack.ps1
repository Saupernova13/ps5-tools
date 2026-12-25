# Client for the nsz-unpack payload: give it a job, then follow the status line it
# keeps in /data/nsz-unpack.txt.

# Only a line that ends counts: a poll can arrive while the payload writes it.
function ConvertFrom-PS5NszStatus {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Text)

    $pattern = '^job=(\S+) state=(running|done|failed) read=(\d+) total=(\d+) files=(\d+) verified=(\d+) size=(\d+) error=(.*)\n'
    $match = [regex]::Match($Text, $pattern)
    if (-not $match.Success) { throw "Not an nsz-unpack status line: '$($Text.Trim())'" }
    [pscustomobject]@{
        JobId    = $match.Groups[1].Value
        State    = $match.Groups[2].Value
        Read     = [long]$match.Groups[3].Value
        Total    = [long]$match.Groups[4].Value
        Files    = [int]$match.Groups[5].Value
        Verified = [int]$match.Groups[6].Value
        Size     = [long]$match.Groups[7].Value
        Error    = $match.Groups[8].Value
    }
}

# Returns nothing when a poll fails: the caller asks again.
function Get-PS5NszStatus {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$ComputerName)

    try { ConvertFrom-PS5NszStatus -Text (Read-PS5RemoteText -ComputerName $ComputerName -Remote '/data/nsz-unpack.txt') }
    catch { Write-Verbose "No unpack status: $($_.Exception.Message)" }
}

# Returns the id by which the status of this run is told from an older one.
function Start-PS5NszUnpack {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ComputerName,
        [Parameter(Mandatory = $true)][string]$Source,
        [Parameter(Mandatory = $true)][string]$Destination
    )

    $jobId = [guid]::NewGuid().ToString('N')
    Write-PS5RemoteText -ComputerName $ComputerName -Remote '/data/nsz-unpack.job' -Text "$jobId`n$Source`n$Destination`n"
    $elf = Join-Path (Split-Path -Parent $PSScriptRoot) 'Payloads\nsz-unpack\nsz-unpack.elf'
    $null = Invoke-PS5ElfSend -ComputerName $ComputerName -Path $elf
    return $jobId
}

# Returns the final status, done or failed. Throws after $StallSec without progress.
function Wait-PS5NszUnpack {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ComputerName,
        [Parameter(Mandatory = $true)][string]$JobId,
        [Parameter(Mandatory = $true)][int]$StallSec
    )

    $previous = $null
    $clock = [System.Diagnostics.Stopwatch]::StartNew()
    $sinceProgress = [System.Diagnostics.Stopwatch]::StartNew()
    while ($sinceProgress.Elapsed.TotalSeconds -lt $StallSec) {
        Start-Sleep -Seconds 2
        $status = Get-PS5NszStatus -ComputerName $ComputerName
        if (-not $status) { continue }
        $sameJob = $previous -and $previous.JobId -eq $status.JobId
        $progressed = -not $sameJob -or $previous.Read -ne $status.Read
        $previous = $status

        if ($status.JobId -ne $JobId) {
            if ($sameJob -and $progressed) { throw 'The console is still unpacking another file. Try again when that is done.' }
            continue
        }
        if ($status.State -ne 'running') {
            Write-Progress -Activity 'Unpacking on the console' -Completed
            return $status
        }
        if ($progressed) {
            $sinceProgress.Restart()
            Show-PS5NszProgress -Status $status -ElapsedSeconds $clock.Elapsed.TotalSeconds
        }
    }
    throw "The unpacker reported no progress for ${StallSec}s. Try: Get-PS5Log -Live -Pattern 'nsz-unpack'"
}

function Show-PS5NszProgress {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][pscustomobject]$Status,
        [Parameter(Mandatory = $true)][double]$ElapsedSeconds
    )

    $progress = @{
        Activity        = 'Unpacking on the console'
        Status          = 'read {0} of {1}' -f (Format-PS5Size $Status.Read), (Format-PS5Size $Status.Total)
        PercentComplete = [int][math]::Floor(100 * $Status.Read / [math]::Max($Status.Total, 1))
    }
    if ($Status.Read -gt 0) {
        $progress.SecondsRemaining = [int]($ElapsedSeconds * ($Status.Total - $Status.Read) / $Status.Read)
    }
    Write-Progress @progress
}
