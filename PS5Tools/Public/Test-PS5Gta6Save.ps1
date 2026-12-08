function Test-PS5Gta6Save {
<#
.SYNOPSIS
Checks which GTA VI save slots the PC game's load menu will list.

.DESCRIPTION
For every container in the saves folder whose current version (the highest vN)
has a Save Game Header blob (1), checks the header the way the game does: 296
bytes, version 6 at +0, a correct checksum at +12 - plus the data hash at +8
against the save file (0).

Listed = $false means the game's load menu will hide that slot, silently.
Player and SettingsProfileSettings carry the same header and are checked too.

.EXAMPLE
Test-PS5Gta6Save -Path "$env:LOCALAPPDATA\CNF-Larp-Community\data\7952987A\saves\0009000000000001\00000000-0000-0000-0000-00007952987a"
#>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Path
    )

    $root = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    if (-not (Test-Path -LiteralPath $root -PathType Container)) {
        throw "Saves folder '$root' does not exist."
    }

    foreach ($container in @(Get-ChildItem -LiteralPath $root -Directory | Sort-Object Name)) {
        $version = Get-PS5Gta6CurrentVersionPath -Container $container.FullName
        if (-not $version) { continue }
        $headerPath = Join-Path $version '1'
        if (-not (Test-Path -LiteralPath $headerPath -PathType Leaf)) { continue }
        $savePath = Join-Path $version '0'
        $listed = $false
        if (Test-Path -LiteralPath $savePath -PathType Leaf) {
            $listed = [bool](Test-PS5Gta6SlotHeader -Header ([System.IO.File]::ReadAllBytes($headerPath)) `
                                                   -Save ([System.IO.File]::ReadAllBytes($savePath)))
        }
        [pscustomobject][ordered]@{
            Container = $container.Name
            Version   = Split-Path -Leaf $version
            Listed    = $listed
        }
    }
}
