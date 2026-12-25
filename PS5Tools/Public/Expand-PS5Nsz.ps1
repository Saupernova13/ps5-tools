function Expand-PS5Nsz {
<#
.SYNOPSIS
Unpacks a compressed Switch game (.nsz) into an .nsp, on the console itself.

.DESCRIPTION
Sends the bundled nsz-unpack payload to elfldr and follows the status it keeps in
/data/nsz-unpack.txt. Nothing is copied to the PC and back. The .nsp appears
under its own name only after the checksum of every content file is right; until
then it is called <name>.nsp.part. The .nsz stays, so there must be room for
both. Refuses while a title is running, because a payload that crashes takes the
title down with its unsaved progress. This changes the console: confirm with the
user first. Stopping the command does not stop the console: it goes on unpacking.

.PARAMETER Remote
Full path of the .nsz on the console.

.PARAMETER To
Full path of the .nsp to make. Default: next to the .nsz, with the same name.

.PARAMETER Force
Unpack even while a title is running, or when the process list cannot be read.

.PARAMETER StallSec
Give up when the console reports no progress for this long.

.EXAMPLE
Expand-PS5Nsz -Remote '/data/games/My Game.nsz' -WhatIf

.EXAMPLE
Expand-PS5Nsz -Remote '/data/games/My Game.nsz' -To '/data/roms/My Game.nsp'
#>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][string]$Remote,
        [string]$To = '',
        [switch]$Force,
        [int]$StallSec = 180,
        [string]$ComputerName = ''
    )

    if ($Remote -notmatch '^/.+\.nsz\z') { throw "Not the full path of an .nsz file: $Remote" }
    if (-not $To) { $To = $Remote -replace '\.nsz\z', '.nsp' }
    if ($To -notmatch '^/.+\.nsp\z') { throw "Not the full path of an .nsp file: $To" }

    $target = Resolve-PS5Host -ComputerName $ComputerName -ProbePort 2121
    Invoke-PS5FtpOperation -ComputerName $target -Operation {
        param($session)
        if ($session.GetSize($Remote) -lt 0) { throw "Not found on the console: $Remote" }
        if ($session.GetSize($To) -ge 0) { throw "Already on the console: $To" }
    }
    if (-not $Force) { Assert-PS5NoTitleRunning -ComputerName $target }

    if (-not $PSCmdlet.ShouldProcess("$Remote on $target", "Unpack to $To")) { return }

    $clock = [System.Diagnostics.Stopwatch]::StartNew()
    $jobId = Start-PS5NszUnpack -ComputerName $target -Source $Remote -Destination $To
    $status = Wait-PS5NszUnpack -ComputerName $target -JobId $jobId -StallSec $StallSec
    if ($status.State -eq 'failed') { throw "Could not unpack ${Remote}: $($status.Error)" }

    $size = Invoke-PS5FtpOperation -ComputerName $target -Operation { param($session) $session.GetSize($To) }
    if ($size -ne $status.Size) { throw "$To has $size bytes on the console, expected $($status.Size)" }
    return [pscustomobject]@{
        Source      = $Remote
        Destination = $To
        Files       = $status.Files
        Verified    = $status.Verified
        Size        = $size
        Seconds     = [int]$clock.Elapsed.TotalSeconds
    }
}
