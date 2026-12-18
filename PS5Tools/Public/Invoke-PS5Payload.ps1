function Invoke-PS5Payload {
<#
.SYNOPSIS
Loads a payload that is already installed on the console, by pldmgr name.

.DESCRIPTION
Calls pldmgr's loadpayload endpoint (TCP 8084) - no bytes cross the network, so
this is the fast way to (re)load a payload that lives in
/data/pldmgr/payloads/. Autoload only runs when pldmgr starts, so re-arming a
payload after a config change means calling this. This changes the console:
confirm with the user first.

.PARAMETER Name
Payload file name ('garlic-savemgr.elf'), a pldmgr 0.6 slot ('local/vi-patch')
or a full path. pldmgr 0.6 answers anything but OK as an error, which is thrown.

.EXAMPLE
Invoke-PS5Payload -Name garlic-savemgr.elf
#>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Name,
        [string]$ComputerName = ''
    )

    $target = Resolve-PS5Host -ComputerName $ComputerName -ProbePort 8084
    return (Invoke-PS5LoadPayloadByName -ComputerName $target -PayloadName $Name)
}
