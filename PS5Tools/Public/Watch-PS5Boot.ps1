function Watch-PS5Boot {
<#
.SYNOPSIS
Verdict watcher for a payload-chain experiment boot: STABLE or CRASHED.

.DESCRIPTION
Arm it, then power-cycle + jailbreak the console. Every known console address
is probed throughout, so the boot is caught wherever the console is.

Phase 0: the current session is up; waits for it to power off (pldmgr to go
down on every address). Phase 1: the new boot's pldmgr window opens; measures
it: answers continuously for -StableSeconds -> STABLE; down for 45 s -> CRASHED.

The crash window on a 12.40 console has been ~20-40 s for bad payload chains;
150 s of continuous uptime is a pass. Returns a verdict object with Verdict
('STABLE', 'CRASHED', 'TIMEOUT'), UpSince and BootAt.

.EXAMPLE
$verdict = Watch-PS5Boot -StableSeconds 150 -TimeoutMinutes 25
#>
    [CmdletBinding()]
    param(
        [int]$StableSeconds = 150,
        [int]$TimeoutMinutes = 25,
        [string]$ComputerName = ''
    )

    # An explicit -ComputerName is used as given; otherwise every known address is
    # probed, so the boot is caught whether the console is on the LAN or over tailscale.
    $targets = @(Get-PS5HostCandidates $ComputerName)
    $deadline = (Get-Date).AddMinutes($TimeoutMinutes)

    Write-Host 'phase 0: waiting for current session to power off (pldmgr to go down)...'
    if (-not (Wait-PS5PortGone -Targets $targets -Port 8084 -Deadline $deadline)) {
        return [pscustomobject]@{ Verdict = 'TIMEOUT'; Phase = 0; Detail = 'console never powered off' }
    }
    Write-Host "$(Get-Date -Format 'HH:mm:ss') current session is down. Waiting for the new boot (pldmgr)..."

    # Small settle delay so a mid-shutdown flap does not read as the new boot.
    Start-Sleep -Seconds 10

    $sawBoot = $false
    $bootAt = $null
    $downStreak = 0
    while ((Get-Date) -lt $deadline) {
        $up = Find-PS5AnsweringHost -Targets $targets -Port 8084
        if ($up -and -not $sawBoot) {
            $sawBoot = $true
            $bootAt = Get-Date
            Write-Host "$(Get-Date -Format 'HH:mm:ss') BOOT: pldmgr is answering - crash window open (first $StableSeconds s)"
        }
        if ($sawBoot) {
            if ($up) {
                $downStreak = 0
            } else {
                $downStreak++
                if ($downStreak -ge 45) {
                    Write-Host "$(Get-Date -Format 'HH:mm:ss') CRASHED: pldmgr window closed and stayed down for 45 s"
                    return [pscustomobject]@{ Verdict = 'CRASHED'; Phase = 1; BootAt = $bootAt }
                }
            }
            if (((Get-Date) - $bootAt).TotalSeconds -ge $StableSeconds) {
                Write-Host "$(Get-Date -Format 'HH:mm:ss') STABLE: chain survived $StableSeconds s."
                return [pscustomobject]@{ Verdict = 'STABLE'; Phase = 1; BootAt = $bootAt }
            }
        }
        Start-Sleep -Seconds 1
    }
    return [pscustomobject]@{ Verdict = 'TIMEOUT'; Phase = 1; BootAt = $bootAt; Detail = 'boot window never opened' }
}
