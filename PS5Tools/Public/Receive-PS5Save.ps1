function Receive-PS5Save {
<#
.SYNOPSIS
Copies a title's save data off the console to a folder on this PC.

.DESCRIPTION
PS5 save images are PFS-encrypted, so no PC tool can read them and FTP can only
hand over the ciphertext. This command does what the console has to do instead:
for each matching save image it mounts the image through garlic-savemgr, copies
every file inside it to <Destination>\<SaveName>\, checks each file against the
size the payload advertised, and unmounts again - including when a download
fails, so the payload is never left holding an image.

The console-side payload must already be running:
Invoke-PS5Payload -Name garlic-savemgr_v1.13.1.elf

Destination is created when missing. Saves are placed in their own subfolder
named after the console image (sdimg_SAVEDATASARC0000, ...), so slots and the
player/settings images stay distinct.

-WhatIf lists what would be exported without mounting anything.

.EXAMPLE
Receive-PS5Save -TitleId PPSA38500 -Destination D:\PS5-Saves\GTA6

.EXAMPLE
Receive-PS5Save -TitleId PPSA38500 -User Raavivi -IncludeBackup -Destination D:\PS5-Saves\GTA6

.EXAMPLE
Receive-PS5Save -TitleId PPSA38500 -Destination D:\PS5-Saves\GTA6 -WhatIf
#>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][string]$TitleId,
        [Parameter(Mandatory = $true)][string]$Destination,
        [string]$User = '',
        [switch]$IncludeBackup,
        [string]$ComputerName = ''
    )

    $target = Resolve-PS5Host -ComputerName $ComputerName -ProbePort 8082
    $root = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Destination)
    if (-not (Test-Path -LiteralPath $root)) {
        $null = New-Item -ItemType Directory -Path $root -Force
    }

    $saves = @(Get-PS5Save -TitleId $TitleId -User $User -IncludeBackup:$IncludeBackup -ComputerName $target)
    if ($saves.Count -eq 0) {
        throw "No save matches title '$TitleId' on $target. Run Get-PS5Save to see what is there."
    }

    foreach ($save in $saves) {
        $saveRoot = Join-Path $root $save.SaveName
        if (-not $PSCmdlet.ShouldProcess("${target}:${($save.SaveName)} -> $saveRoot", 'Export save data')) { continue }

        $mounted = $null
        try {
            $mounted = Mount-PS5SaveRecord -ComputerName $target -Index $save.Index
            $files = @()
            foreach ($file in @($mounted.Files | Where-Object { -not $_.IsDirectory })) {
                $path = Resolve-PS5SaveDestinationPath -Root $root -SaveName $save.SaveName -FileName $file.Name
                $parent = Split-Path -Parent $path
                if (-not (Test-Path -LiteralPath $parent)) {
                    $null = New-Item -ItemType Directory -Path $parent -Force
                }

                $written = Receive-PS5SaveFile -ComputerName $target -Name $file.Name -Destination $path
                if ($written -ne $file.Size) {
                    throw ("$($save.SaveName)/$($file.Name): wrote $written bytes but the console reported $($file.Size). " +
                           'The export is incomplete; do not use it.')
                }
                $files += [pscustomobject][ordered]@{
                    Name     = $file.Name
                    Path     = $path
                    Size     = $file.Size
                    Verified = $true
                }
            }

            Write-Verbose "$($save.SaveName): $($files.Count) files, $(($files | Measure-Object Size -Sum).Sum) bytes"
            [pscustomobject][ordered]@{
                TitleId     = $save.TitleId
                TitleName   = $save.TitleName
                SaveName    = $save.SaveName
                UserId      = $save.UserId
                Destination = $saveRoot
                Files       = $files
                Bytes       = [int64](($files | Measure-Object Size -Sum).Sum)
                Verified    = $true
            }
        } finally {
            if ($mounted) { Dismount-PS5SaveRecord -ComputerName $target }
        }
    }
}
