function Dismount-PS5Save {
<#
.SYNOPSIS
Unmounts whatever save garlic-savemgr is holding.

.DESCRIPTION
Receive-PS5Save always unmounts in a finally block, so this is the manual
cleanup for the case it cannot handle: the export process was killed, the PC
went to sleep mid-transfer, or the session died. The payload answers ok whether
or not an image is mounted, so running it twice is harmless.

The console's mounted image lives at /data/mount_sd while it is held.

.EXAMPLE
Dismount-PS5Save

.EXAMPLE
Dismount-PS5Save -ComputerName 192.168.0.244
#>
    [CmdletBinding()]
    param(
        [string]$ComputerName = ''
    )

    $target = Resolve-PS5Host -ComputerName $ComputerName -ProbePort 8082
    Dismount-PS5SaveRecord -ComputerName $target
    Write-Verbose "save data unmounted on $target"
}
