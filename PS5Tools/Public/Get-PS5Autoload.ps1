function Get-PS5Autoload {
<#
.SYNOPSIS
Reads pldmgr's autoload list - the payload chain that arms at every jailbreak.

.DESCRIPTION
Returns the entries in boot order: payload slots such as local/kstuff, and pauses
such as !3000 (milliseconds).

.EXAMPLE
Get-PS5Autoload
#>
    [CmdletBinding()]
    param([string]$ComputerName = '')

    $target = Resolve-PS5Host -ComputerName $ComputerName -ProbePort 8084
    $config = Get-PS5PldmgrConfig -ComputerName $target
    if (-not $config.AUTOLOAD_LIST) { return @() }
    return @($config.AUTOLOAD_LIST -split ',')
}
