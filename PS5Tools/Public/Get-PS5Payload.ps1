function Get-PS5Payload {
<#
.SYNOPSIS
Lists the payloads installed in pldmgr (its list_payloads), with name and version.

.DESCRIPTION
pldmgr keeps each payload in its own folder under /data/pldmgr/payloads/ (and
also finds them on a USB stick), so an FTP listing of that folder shows only
folders. This asks pldmgr instead. Name is the file name that
Invoke-PS5Payload takes; Slot (pldmgr 0.6, e.g. local/kstuff) is what the autoload list holds.

.EXAMPLE
Get-PS5Payload | Format-Table Name, Version

.OUTPUTS
Objects with Name, DisplayName, Version, Description, Path, Slot.
#>
    [CmdletBinding()]
    param([string]$ComputerName = '')

    $target = Resolve-PS5Host -ComputerName $ComputerName -ProbePort 8084
    $raw = Get-PS5PayloadListRaw -ComputerName $target
    if (-not $raw) { throw "pldmgr did not answer list_payloads on ${target}:8084" }
    return @(ConvertFrom-PS5PayloadList -Json $raw)
}
