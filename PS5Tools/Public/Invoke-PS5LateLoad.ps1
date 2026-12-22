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
Invoke-PS5LateLoad -Payload local/kstuff -SettleSeconds 60 -MeasureSeconds 150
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
    $deadline = (Get-Date).AddMinutes($TimeoutMinutes)

    Write-Host 'waiting for the chain (ftpsrv :2121)...'
    $target = Wait-PS5Port -Targets $targets -Port 2121 -Deadline $deadline
    if (-not $target) {
        return [pscustomobject]@{ Verdict = 'TIMEOUT'; Target = ''; Payload = $Payload; Detail = 'chain never came up' }
    }
    Write-Host "$(Get-Date -Format 'HH:mm:ss') ftpsrv up on $target - holding $SettleSeconds s for the chain to settle..."

    Start-Sleep -Seconds $SettleSeconds
    if (-not (Test-PS5Port $target 2121) -or -not (Test-PS5Port $target 8084)) {
        return [pscustomobject]@{ Verdict = 'CHAIN-DOWN'; Target = $target; Payload = $Payload; Detail = 'chain went down during settle' }
    }
    Write-Host "$(Get-Date -Format 'HH:mm:ss') chain settled - INJECTING $Payload via pldmgr on $target"

    try {
        $reply = Invoke-PS5LoadPayloadByName -ComputerName $target -PayloadName $Payload
    } catch {
        return [pscustomobject]@{ Verdict = 'CHAIN-DOWN'; Target = $target; Payload = $Payload; Detail = "$($_.Exception.Message)" }
    }
    Write-Host "loadpayload reply: $reply"

    $injectAt = Get-Date
    $downStreak = 0
    while (((Get-Date) - $injectAt).TotalSeconds -lt $MeasureSeconds) {
        Start-Sleep -Seconds 5
        if (Find-PS5AnsweringHost -Targets $targets -Port 8084) {
            $downStreak = 0
        } else {
            $downStreak += 5
            if ($downStreak -ge 45) {
                Write-Host "$(Get-Date -Format 'HH:mm:ss') CRASHED after injection (pldmgr down for 45 s)"
                return [pscustomobject]@{ Verdict = 'CRASHED'; Target = $target; Payload = $Payload }
            }
        }
    }
    if (Find-PS5AnsweringHost -Targets $targets -Port 8084) {
        Write-Host "$(Get-Date -Format 'HH:mm:ss') STABLE - payload injected into settled chain, survived $MeasureSeconds s."
        return [pscustomobject]@{ Verdict = 'STABLE'; Target = $target; Payload = $Payload }
    }
    return [pscustomobject]@{ Verdict = 'CRASHED'; Target = $target; Payload = $Payload; Detail = 'measurement ended with console down' }
}
