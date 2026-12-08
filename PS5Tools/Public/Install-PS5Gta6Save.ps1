function Install-PS5Gta6Save {
<#
.SYNOPSIS
Installs GTA VI saves exported from a PS5 into a PC runner's save folder.

.DESCRIPTION
Takes an export made by Receive-PS5Save (sdimg_SAVEDATASARC0000 ... and
sdimg_sce_sdmemory\memory.dat, which becomes the autosave slot SARC0015) and
installs it into the save tree of the PC runners (CNF-Larp Community, Victory,
darner), e.g.
%LOCALAPPDATA%\CNF-Larp-Community\data\7952987A\saves\0009000000000001\00000000-0000-0000-0000-00007952987a

Each console save file is checked first (ASAV magic, header checksum, integrity
tag), converted from ASAV v1 to v2 without touching the payload, and given a
Save Game Header built the way the game writes it, so the load menu lists it.
Everything is validated and built in memory before anything is written: a bad
input throws and nothing is installed.

Unless -WhatIf, the whole Destination is zipped into
<Path>\PC saves before import <date>.zip first. Then each slot's container
folder is replaced. Player and SettingsProfileSettings (and any other
container) are never touched.

CLOSE THE GAME FIRST. Use -WhatIf to see what would change.

Emits one object per slot: Name, Title, Container, Status (New, Replaced or
Unchanged).

.EXAMPLE
Install-PS5Gta6Save -Path D:\PS5-Saves\GTA6 -Destination $saves -WhatIf

.EXAMPLE
Install-PS5Gta6Save -Path D:\PS5-Saves\GTA6 -Destination $saves
#>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Destination
    )

    $export = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    $dest = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
    if (-not (Test-Path -LiteralPath $export -PathType Container)) {
        throw "Export folder '$export' does not exist. Run Receive-PS5Save first."
    }

    $sources = @()
    foreach ($dir in @(Get-ChildItem -LiteralPath $export -Directory -Filter 'sdimg_SAVEDATASARC*' | Sort-Object Name)) {
        $name = $dir.Name.Substring('sdimg_SAVEDATA'.Length)
        $file = Join-Path $dir.FullName $name
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) {
            throw "$($dir.Name) has no file '$name'. The export is incomplete; export again."
        }
        $sources += [pscustomobject]@{ Name = $name; File = $file }
    }
    $memory = Join-Path $export 'sdimg_sce_sdmemory\memory.dat'
    if (Test-Path -LiteralPath $memory -PathType Leaf) {
        $sources += [pscustomobject]@{ Name = 'SARC0015'; File = $memory }  # the console autosave is the PC's autosave slot
    }
    if ($sources.Count -eq 0) {
        throw "No sdimg_SAVEDATASARC* or sdimg_sce_sdmemory folder in '$export'. Run Receive-PS5Save first."
    }

    # Colours are cosmetic: keep the runner's colour for the same mission, else none.
    $colours = @{}
    $existing = @{}
    if (Test-Path -LiteralPath $dest -PathType Container) {
        foreach ($container in @(Get-ChildItem -LiteralPath $dest -Directory)) {
            $version = Get-PS5Gta6CurrentVersionPath -Container $container.FullName
            if (-not $version) { continue }
            $headerPath = Join-Path $version '1'
            if (-not (Test-Path -LiteralPath $headerPath -PathType Leaf)) { continue }
            $existing[$container.Name] = $version
            $header = [System.IO.File]::ReadAllBytes($headerPath)
            if ($header.Length -ge 0x1C) {
                $key = (Get-PS5Gta6SlotHeaderTitle -Header $header).Replace('(Autosave) ', '')
                if (-not $colours.ContainsKey($key)) { $colours[$key] = $header[0x18..0x1B] }
            }
        }
    }

    $staged = @()
    foreach ($source in $sources) {
        $raw = [System.IO.File]::ReadAllBytes($source.File)
        if (-not (Test-PS5Gta6AsavFile -Bytes $raw)) {
            throw "$($source.Name): the console file fails its own checks (ASAV header, checksum or tag). Nothing was installed; export again."
        }
        $save = ConvertTo-PS5Gta6V2Save -Bytes $raw
        if (-not (Test-PS5Gta6AsavFile -Bytes $save)) {
            throw "$($source.Name): the converted save fails its checks. Nothing was installed."
        }
        $title = (Get-PS5Gta6AsavHeader -Bytes $save).Title
        $colour = [byte[]]@(0, 0, 0, 0)
        $key = $title.Replace('(Autosave) ', '')
        if ($colours.ContainsKey($key)) { $colour = [byte[]]$colours[$key] }
        $header = New-PS5Gta6SlotHeader -Save $save -Colour $colour
        if (-not (Test-PS5Gta6SlotHeader -Header $header -Save $save)) {
            throw "$($source.Name): the built slot header fails its checks. Nothing was installed."
        }
        $container = Get-PS5Gta6ContainerName -Name $source.Name
        $status = 'New'
        if ($existing.ContainsKey($container)) {
            $status = 'Replaced'
            $old = $existing[$container]
            if ((Test-Path -LiteralPath (Join-Path $old '0') -PathType Leaf) -and
                [System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes((Join-Path $old '0'))) -eq [System.Convert]::ToBase64String($save) -and
                [System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes((Join-Path $old '1'))) -eq [System.Convert]::ToBase64String($header)) {
                $status = 'Unchanged'
            }
        }
        $staged += [pscustomobject]@{
            Name = $source.Name; Title = $title; Container = $container; Status = $status
            Save = $save; Header = $header
        }
    }

    if ($PSCmdlet.ShouldProcess($dest, "Install $($staged.Count) GTA VI save slots")) {
        if (-not (Test-Path -LiteralPath $dest)) {
            $null = New-Item -ItemType Directory -Path $dest -Force
        }
        if ($existing.Count -gt 0) {
            $backup = Join-Path $export ('PC saves before import {0}.zip' -f (Get-Date -Format 'yyyy-MM-dd HH-mm-ss'))
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            [System.IO.Compression.ZipFile]::CreateFromDirectory($dest, $backup)
            Write-Verbose "Backed up the PC saves to $backup"
        }
        foreach ($slot in $staged) {
            $folder = Join-Path $dest $slot.Container
            if (Test-Path -LiteralPath $folder) {
                Remove-Item -LiteralPath $folder -Recurse -Force
            }
            $v1 = Join-Path $folder 'v1'
            $null = New-Item -ItemType Directory -Path $v1 -Force
            [System.IO.File]::WriteAllBytes((Join-Path $v1 '0'), $slot.Save)
            [System.IO.File]::WriteAllBytes((Join-Path $v1 '1'), $slot.Header)
            [System.IO.File]::WriteAllBytes((Join-Path $v1 'manifest'), (Get-PS5Gta6Manifest -Name $slot.Name))
        }
    }

    foreach ($slot in $staged) {
        [pscustomobject][ordered]@{
            Name      = $slot.Name
            Title     = $slot.Title
            Container = $slot.Container
            Status    = $slot.Status
        }
    }
}
