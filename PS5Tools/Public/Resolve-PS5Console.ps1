function Resolve-PS5Console {
<#
.SYNOPSIS
Finds the address of the console that is on right now.

.DESCRIPTION
Returns the first known address (PS5_HOST, PS5_HOST_FALLBACK, the saved ones)
that answers on -Port. If none answers, scans the local network once with
Find-PS5Console -Save and returns the first console found. If there is still
nothing, writes a warning listing the addresses tried and returns nothing. The
desktop UI uses this to connect; scripts can use it as $ps5 = Resolve-PS5Console.

.PARAMETER Port
Port that must answer. Default 2121 (ftpsrv).

.PARAMETER TimeoutMs
How long to wait for each address.

.EXAMPLE
$ps5 = Resolve-PS5Console
#>
    [CmdletBinding()]
    param(
        [int]$Port = 2121,
        [int]$TimeoutMs = 2000
    )

    $tried = @(Get-PS5HostCandidates)
    $answering = Find-PS5AnsweringHost -Targets $tried -Port $Port -TimeoutMs $TimeoutMs
    if ($answering) { return $answering }

    Write-Host 'No saved address answered; scanning the local network...'
    $found = @(Find-PS5Console -Ports $Port -Save | Select-Object -First 1)
    if ($found.Count -gt 0 -and $found[0]) { return ($found[0] -replace ':\d+$', '') }

    Write-Warning "No console answered on port $Port. Tried: $($tried -join ', ')."
}
