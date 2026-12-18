function Invoke-PS5LateLoad {
<#
.SYNOPSIS
Late-load experiment: wait for the payload chain to settle, inject a payload
via pldmgr, then measure the crash window.

.DESCRIPTION
The 2026-11-28 finding: A53-family kstuff builds can be load-order sensitive -
loading them into an already-settled chain (ShadowMountPlus popups finished)
sometimes works where autoload-first crashes. This automates that procedure.

Every known console address is probed until ftpsrv answers, so the experiment
works wherever the console is; the loadpayload call goes to whichever address
answered. Returns a verdict object: Verdict ('STABLE', 'TIMEOUT', 'CHAIN-DOWN',
'CRASHED'), Target, Payload.

.EXAMPLE
Invoke-PS5LateLoad -Payload kstuff-1.15-12.60-dr-stable-mod-by-mrk.elf -SettleSeconds 60 -MeasureSeconds 150
#>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Payload,
        [int]$SettleSeconds = 60,
        [int]$MeasureSeconds = 150,
        [int]$TimeoutMinutes = 30,
        [string]$ComputerName = ''
    )

    $targets = @(Get-PS5HostCandidates $ComputerName)
    if ($targets.Count -eq 0) { throw 'No -ComputerName, no PS5_HOST and no PS5_HOST_FALLBACK set' }
    $deadline = (Get-Date).AddMinutes($TimeoutMinutes)
    $hit = $null

    function Test-ChainPort([int]$port) {
        foreach ($target in $targets) {
            $client = New-Object System.Net.Sockets.TcpClient
            try {
                $async = $client.BeginConnect($target, $port, $null, $null)
                if ($async.AsyncWaitHandle.WaitOne(300) -and $client.Connected) { $script:Hit = $target; return $true }
            } catch { } finally { $client.Close() }
        }
        return $false
    }

    Write-Host 'waiting for the chain (ftpsrv :2121)...'
    $chainUpAt = $null
    while ((Get-Date) -lt $deadline) {
        if (Test-ChainPort 2121) { $chainUpAt = Get-Date; break }
        Start-Sleep -Milliseconds 250
    }
    if (-not $chainUpAt) {
        return [pscustomobject]@{ Verdict = 'TIMEOUT'; Target = ''; Payload = $Payload; Detail = 'chain never came up' }
    }
    $target = $script:Hit
    Write-Host "$(Get-Date -Format 'HH:mm:ss') ftpsrv up on $target - holding $SettleSeconds s for the chain to settle..."

    while ((Get-Date) -lt $chainUpAt.AddSeconds($SettleSeconds)) { Start-Sleep -Seconds 5 }
    if (-not (Test-ChainPort 2121) -or -not (Test-ChainPort 8084)) {
        return [pscustomobject]@{ Verdict = 'CHAIN-DOWN'; Target = $target; Payload = $Payload; Detail = 'chain went down during settle' }
    }
    Write-Host "$(Get-Date -Format 'HH:mm:ss') chain settled - INJECTING $Payload via pldmgr on $target"

    $reply = Invoke-PS5PldmgrAction -ComputerName $target -Path "/loadpayload:$Payload"
    if ($null -eq $reply) {
        return [pscustomobject]@{ Verdict = 'CHAIN-DOWN'; Target = $target; Payload = $Payload; Detail = 'pldmgr did not answer the injection' }
    }
    Write-Host "loadpayload reply: $reply"

    $injectAt = Get-Date
    $downStreak = 0
    while (((Get-Date) - $injectAt).TotalSeconds -lt $MeasureSeconds) {
        Start-Sleep -Seconds 5
        if (Test-ChainPort 8084) {
            $downStreak = 0
        } else {
            $downStreak += 5
            if ($downStreak -ge 45) {
                Write-Host "$(Get-Date -Format 'HH:mm:ss') CRASHED after injection (pldmgr down for 45 s)"
                return [pscustomobject]@{ Verdict = 'CRASHED'; Target = $target; Payload = $Payload }
            }
        }
    }
    if (Test-ChainPort 8084) {
        Write-Host "$(Get-Date -Format 'HH:mm:ss') STABLE - payload injected into settled chain, survived $MeasureSeconds s."
        return [pscustomobject]@{ Verdict = 'STABLE'; Target = $target; Payload = $Payload }
    }
    return [pscustomobject]@{ Verdict = 'CRASHED'; Target = $target; Payload = $Payload; Detail = 'measurement ended with console down' }
}
