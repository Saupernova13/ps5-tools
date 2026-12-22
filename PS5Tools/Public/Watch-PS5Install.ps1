function Watch-PS5Install {
<#
.SYNOPSIS
Monitors a PKG Manager (:8844) install on the console to its verdict.

.DESCRIPTION
Resolves the first console address that answers the install port (the console
does not change networks mid-install) and polls GET /api/status every
-SampleSeconds: 'completed' -> COMPLETED, 'failed' -> FAILED, no byte movement
for -StallSamples consecutive samples -> STALLED. A 'success' status only means
the request was queued - this verdict comes from the install itself. Returns a
verdict object: Verdict, Target, LastStatus, Progress.

.EXAMPLE
$verdict = Watch-PS5Install -SampleSeconds 60 -MaxSamples 240
#>
    [CmdletBinding()]
    param(
        [int]$Port = 8844,
        [int]$SampleSeconds = 60,
        [int]$StallSamples = 5,
        [int]$MaxSamples = 240,   # 240 x 60s = 4 h cap
        [string]$ComputerName = ''
    )

    $targets = @(Get-PS5HostCandidates $ComputerName)

    $target = ''
    $last = -1
    $same = 0
    for ($sample = 0; $sample -lt $MaxSamples; $sample++) {
        Start-Sleep -Seconds $SampleSeconds

        if (-not $target) {
            $target = Find-PS5AnsweringHost -Targets $targets -Port $Port -TimeoutMs 2500
            if (-not $target) {
                Write-Warning "console not reachable on $($targets -join ', ')"
                continue
            }
            Write-Host "$(Get-Date -Format 'HH:mm:ss') monitoring ${target}:${Port}"
        }

        $raw = Invoke-PS5ConsoleHttp -ComputerName $target -Port $Port -Method GET -Path '/api/status' -TimeoutSec 15
        try { $status = $raw | ConvertFrom-Json } catch { Write-Warning "bad status json: $raw"; continue }
        $timestamp = Get-Date -Format 'HH:mm:ss'

        if ($status.failed) {
            Write-Host "$timestamp FAILED error_code=$($status.error_code) status=$($status.status)"
            return [pscustomobject]@{ Verdict = 'FAILED'; Target = $target; LastStatus = $status.status; Progress = $status.progress }
        }
        if ($status.completed) {
            Write-Host "$timestamp COMPLETED status=$($status.status)"
            return [pscustomobject]@{ Verdict = 'COMPLETED'; Target = $target; LastStatus = $status.status; Progress = $status.progress }
        }
        if (-not $status.is_installing) {
            Write-Host "$timestamp idle - no active install"
            return [pscustomobject]@{ Verdict = 'IDLE'; Target = $target; LastStatus = $status.status; Progress = $status.progress }
        }

        $gb = [math]::Round($status.downloaded_bytes / 1GB, 1)
        Write-Host "$timestamp $($status.status) $([math]::Round($status.progress, 1))% ($gb GiB / $([math]::Round($status.total_bytes / 1GB, 1)) GiB)"

        if ($status.downloaded_bytes -eq $last) {
            $same++
            if ($same -ge $StallSamples) {
                Write-Host "$timestamp STALLED"
                return [pscustomobject]@{ Verdict = 'STALLED'; Target = $target; LastStatus = $status.status; Progress = $status.progress }
            }
        } else {
            $same = 0
            $last = $status.downloaded_bytes
        }
    }
    return [pscustomobject]@{ Verdict = 'TIMEOUT'; Target = $target; LastStatus = ''; Progress = $null; Detail = 'sample cap reached' }
}
