function Set-PS5Autoload {
<#
.SYNOPSIS
Replaces pldmgr's autoload list - the payload chain that arms at every jailbreak.

.DESCRIPTION
Never hand-edit /data/pldmgr/autoload.txt: pldmgr rewrites it atomically, and a
stray carriage return or comma in a hand edit breaks the chain. This command
goes through pldmgr's set_config endpoint.

The change takes effect at the NEXT pldmgr start: a success reply only means
the list was accepted. The list currently loading still finishes (or crashes)
first, so after a chain swap the console needs a full power-cycle + jailbreak.
Never put two kstuff builds in one list; kstuff replaces, it does not stack.

With -WaitMinutes, polls every known address until pldmgr answers and flashes
the list in that window first - the crash-loop recovery pattern: pldmgr answers
within seconds of a jailbreak, BEFORE the crash lands. The flashing cycle still
crashes once (the old list is already loading); the power-cycle after it boots
the new list.

.PARAMETER AutoloadList
Payload slots in boot order (Get-PS5Payload shows them; bare file names still
resolve), kstuff first - nothing launches until the kernel is patched. !3000
between two entries is a pause in milliseconds.

.PARAMETER WaitMinutes
Poll for the pldmgr window this long before giving up (default: flash
immediately, console must already be up).

.EXAMPLE
Set-PS5Autoload -AutoloadList @('local/kstuff','!3000','local/shadowmountplus','local/ftpsrv')

.EXAMPLE
Set-PS5Autoload -AutoloadList @('local/kstuff','local/ftpsrv') -WaitMinutes 30

.OUTPUTS
A verdict object: Flashed (bool), Target, Reply.
#>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string[]]$AutoloadList,
        [int]$WaitMinutes = 0,
        [string]$ComputerName = ''
    )

    if ($WaitMinutes -le 0) {
        $target = Resolve-PS5Host -ComputerName $ComputerName -ProbePort 8084
        $reply = Set-PS5PldmgrConfig -ComputerName $target -AutoloadList $AutoloadList
        return [pscustomobject]@{ Flashed = $true; Target = $target; Reply = $reply }
    }

    # Crash-window mode: poll every known address, flash the first pldmgr that answers.
    $targets = @(Get-PS5HostCandidates $ComputerName)
    $deadline = (Get-Date).AddMinutes($WaitMinutes)
    Write-Host "polling pldmgr :8084 on $($targets -join ', ') (up to $WaitMinutes min)..."

    $target = Wait-PS5Port -Targets $targets -Port 8084 -Deadline $deadline -PollMs 100 -ProbeMs 200
    if (-not $target) { return [pscustomobject]@{ Flashed = $false; Target = ''; Reply = 'window never opened within timeout' } }

    $timestamp = Get-Date -Format 'HH:mm:ss.fff'
    Write-Host "$timestamp pldmgr is up on $target - flashing set_config..."
    try {
        $reply = Set-PS5PldmgrConfig -ComputerName $target -AutoloadList $AutoloadList
    } catch {
        return [pscustomobject]@{ Flashed = $false; Target = $target; Reply = "set_config failed: $($_.Exception.Message)" }
    }
    return [pscustomobject]@{ Flashed = $true; Target = $target; Reply = $reply }
}
