function Install-PS5Pkg {
<#
.SYNOPSIS
Installs .pkg files that are already on the console, and returns when they are installed.

.DESCRIPTION
Reads every package header first, so one unusable package means nothing is
installed. Then, one after the other (games, then updates, then DLC), orders the
install from the pkg-receiver payload (loading it when it is not running) and
watches the console's files until the package is really there. One result per
package. A package counts as installed only when the installed copy has the same
header, so another version of it is installed again. When an install of the title
is already under way, that is waited for first. Throws when an install does not happen; why the console rejected a package
is only shown on the TV. Installing can disturb a running game and changes the
console: confirm with the user first. The .pkg is not deleted. Stopping the command
does not stop the console: it goes on installing.

.PARAMETER Remote
Full path of each .pkg on the console. Only letters, digits, . _ - and /.

.PARAMETER Name
Name the console shows for the download. Default: the file name without .pkg.

.PARAMETER Force
Load pkg-receiver.elf even while a title is running, or when the process list
cannot be read.

.PARAMETER Reinstall
Order the install even when the package is already installed, and do not wait for
an install of its title that seems to be under way.

.PARAMETER TimeoutSec
How long to wait for each package. Default: 600 s plus the time its size takes at
20 MB/s.

.EXAMPLE
Install-PS5Pkg -Remote /data/torrents/MyGame.pkg -WhatIf

.EXAMPLE
Install-PS5Pkg /data/torrents/MyGame.pkg, /data/torrents/MyUpdate.pkg
#>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true, Position = 0)][string[]]$Remote,
        [string]$Name = '',
        [switch]$Force,
        [switch]$Reinstall,
        [int]$TimeoutSec = 0,
        [string]$ComputerName = ''
    )

    # the receiver fails silently on spaces, % and brackets
    foreach ($path in $Remote) {
        if ($path -notmatch '^/[A-Za-z0-9._/-]+\.pkg\z') {
            throw "Not a .pkg path the installer takes: $path. Rename it first (Move-PS5Item): only letters, digits, . _ - and /."
        }
    }

    $target = Resolve-PS5Host -ComputerName $ComputerName -ProbePort 2121
    $packages = @(Invoke-PS5FtpOperation -ComputerName $target -Operation {
        param($session)
        foreach ($path in $Remote) {
            $size = $session.GetSize($path)
            if ($size -lt 0) { throw "Not found on the console: $path" }
            [pscustomobject]@{ Remote = $path; Size = $size; Header = Read-PS5PkgHeader -Session $session -Path $path }
        }
    })

    # an update or DLC needs its game first
    foreach ($kind in 'Game', 'Update', 'Dlc') {
        foreach ($package in $packages | Where-Object { $_.Header.Kind -eq $kind }) {
            Install-PS5PkgOne -Cmdlet $PSCmdlet -ComputerName $target -Package $package -Name $Name `
                -Force:$Force -Reinstall:$Reinstall -TimeoutSec $TimeoutSec
        }
    }
}
