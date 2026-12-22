function Send-PS5Gta6Save {
<#
.SYNOPSIS
Writes GTA VI saves from a PC runner's save tree back into the PS5's save images.

.DESCRIPTION
The reverse of Install-PS5Gta6Save. Reads the current version (highest vN) of each
SARC container in -Path, checks it, converts it from ASAV v2 to the console's v1
(new version, header checksum and tag; the ciphertext is untouched), then writes it
into the matching console save image through garlic-savemgr (:8082):

  SARCnnnn (0000-0014) -> sdimg_SAVEDATASARCnnnn, file SARCnnnn
  SARC0015 (autosave)  -> sdimg_sce_sdmemory, file memory.dat (fixed size: the save
                          is zero-padded to the console file's size; refused if larger)

Player and SettingsProfileSettings are never sent. A slot with no console save image
is reported as NoConsoleSlot (creating one is out of scope). A slot whose console
bytes already match is Unchanged.

Before the first mount of each image its raw PFS image is copied byte-exact over FTP
into -BackupPath. After the upload the file is read back and compared; the image is
always unmounted afterwards (that is what copies the change back to the console).

CLOSE THE GAME ON THE PS5 FIRST. Use -WhatIf to see what would be written: it only
reads the save list and makes no change on the console. The payload must be running:
Invoke-PS5Payload -Name garlic-savemgr.elf

Emits one object per slot: Name, Title, ConsoleSave, ConsoleFile, Status (Written,
Unchanged, WouldWrite, NoConsoleSlot, Invalid), BackupFile.

.PARAMETER Path
The PC saves folder holding the SARCnnnn~<hash> containers.

.PARAMETER Slot
Slot names to send (SARC0003, SARC0015, ...). Default: every SARC container.

.PARAMETER BackupPath
Where the raw console images are backed up. Default:
Documents\PS5-Saves\<TitleId>\console-backup-<date>.

.EXAMPLE
Send-PS5Gta6Save -Path $saves -WhatIf

.EXAMPLE
Send-PS5Gta6Save -Path $saves -Slot SARC0015,SARC0003
#>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'High')]
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [string[]]$Slot = @(),
        [string]$TitleId = 'PPSA38500',
        [string]$User = '',
        [string]$BackupPath = '',
        [string]$ComputerName = ''
    )

    $root = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    if (-not (Test-Path -LiteralPath $root -PathType Container)) {
        throw "Saves folder '$root' does not exist."
    }

    # Local work first: validate and convert everything before the console is involved.
    $plan = @()
    foreach ($container in @(Get-ChildItem -LiteralPath $root -Directory | Sort-Object Name)) {
        if ($container.Name -notmatch '^(SARC\d{4})~') { continue }   # Player, settings, ... never go over
        $name = $Matches[1]
        if ($Slot.Count -gt 0 -and $Slot -notcontains $name) { continue }
        $target = Get-PS5Gta6ConsoleTarget -Name $name
        if (-not $target) { continue }
        $row = [pscustomobject][ordered]@{
            Name = $name; Title = ''; ConsoleSave = $target.Save; ConsoleFile = $target.File
            Status = 'Invalid'; BackupFile = ''; Target = $target; Bytes = $null; Record = $null
        }
        $plan += $row
        $version = Get-PS5Gta6CurrentVersionPath -Container $container.FullName
        $file = if ($version) { Join-Path $version '0' }
        if (-not $file -or -not (Test-Path -LiteralPath $file -PathType Leaf)) { continue }
        $raw = [System.IO.File]::ReadAllBytes($file)
        if (-not (Test-PS5Gta6AsavFile -Bytes $raw)) { continue }
        $v1 = ConvertTo-PS5Gta6V1Save -Bytes $raw
        if (-not (Test-PS5Gta6AsavFile -Bytes $v1)) { continue }
        $row.Title = (Get-PS5Gta6AsavHeader -Bytes $v1).Title
        $row.Bytes = $v1
        $row.Status = 'Pending'
    }

    $work = @($plan | Where-Object Status -eq 'Pending')
    if ($work.Count -gt 0) {
        $target = Resolve-PS5Host -ComputerName $ComputerName -ProbePort 8082
        $records = @(Get-PS5Save -TitleId $TitleId -User $User -ComputerName $target)
        if ($records.Count -gt 0 -and -not $User -and @($records | Select-Object -ExpandProperty UserId -Unique).Count -gt 1) {
            throw "Title '$TitleId' has saves for more than one console user; pass -User."
        }
        foreach ($row in $work) {
            $row.Record = $records | Where-Object { $_.SaveName -eq $row.ConsoleSave } | Select-Object -First 1
            if (-not $row.Record) { $row.Status = 'NoConsoleSlot' }
        }
        $work = @($work | Where-Object Status -eq 'Pending')
    }

    if ($work.Count -gt 0) {
        $names = ($work | ForEach-Object { $_.Name }) -join ', '   # ForEach-Object <prop> would itself honour -WhatIf
        if ($PSCmdlet.ShouldProcess("$target ($names)",'Write GTA VI saves into the console save images')) {
            if (-not $BackupPath) {
                $BackupPath = Join-Path ([Environment]::GetFolderPath('MyDocuments')) ('PS5-Saves\{0}\console-backup-{1}' -f $TitleId, (Get-Date -Format 'yyyy-MM-dd_HHmm'))
            }
            $backupRoot = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($BackupPath)
            $null = New-Item -ItemType Directory -Path $backupRoot -Force
            $temp = Join-Path ([System.IO.Path]::GetTempPath()) ('ps5gta6-' + [guid]::NewGuid().ToString('N'))
            $null = New-Item -ItemType Directory -Path $temp -Force
            try {
                foreach ($row in $work) {
                    $record = $row.Record
                    # Backup first: mounting copies the image on the console.
                    $backupFile = Join-Path $backupRoot $record.SaveName
                    $remote = '/user/home/{0}/savedata_prospero/{1}/{2}' -f $record.UserId, $TitleId, $record.SaveName
                    $null = Receive-PS5Item -Remote $remote -Local $backupFile -ComputerName $target
                    if (-not (Test-Path -LiteralPath $backupFile -PathType Leaf) -or (Get-Item -LiteralPath $backupFile).Length -le 0) {
                        throw "$($row.Name): the backup of $remote is missing or empty; nothing was written."
                    }
                    $row.BackupFile = $backupFile

                    $mounted = $null
                    try {
                        $mounted = Mount-PS5SaveRecord -ComputerName $target -Index $record.Index
                        $entry = $mounted.Files | Where-Object { -not $_.IsDirectory -and $_.Name -eq $row.ConsoleFile } | Select-Object -First 1
                        if (-not $entry) { throw "$($row.Name): $($record.SaveName) has no file '$($row.ConsoleFile)'." }
                        $fixed = if ($row.Target.FixedSize) { $entry.Size } else { 0 }
                        $buffer = Get-PS5Gta6ConsoleBuffer -Save $row.Bytes -FixedSize $fixed

                        $local = Join-Path $temp $row.ConsoleFile
                        $null = Receive-PS5SaveFile -ComputerName $target -Name $row.ConsoleFile -Destination $local
                        $current = [System.IO.File]::ReadAllBytes($local)
                        if ([System.Convert]::ToBase64String($current) -eq [System.Convert]::ToBase64String($buffer)) {
                            $row.Status = 'Unchanged'
                            continue
                        }

                        [System.IO.File]::WriteAllBytes($local, $buffer)
                        Send-PS5SaveFile -ComputerName $target -Name $row.ConsoleFile -Path $local
                        $check = Join-Path $temp ($row.ConsoleFile + '.check')
                        $null = Receive-PS5SaveFile -ComputerName $target -Name $row.ConsoleFile -Destination $check
                        if ([System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes($check)) -ne [System.Convert]::ToBase64String($buffer)) {
                            throw "$($row.Name): the console file differs from what was uploaded. Restore from $backupFile if the slot misbehaves."
                        }
                        $row.Status = 'Written'
                    } finally {
                        if ($mounted) { Dismount-PS5SaveRecord -ComputerName $target }
                    }

                    # The unmount is what copies the image back over the original: read it again from there.
                    $again = $null
                    try {
                        $again = Mount-PS5SaveRecord -ComputerName $target -Index $record.Index
                        $final = Join-Path $temp ($row.ConsoleFile + '.final')
                        $null = Receive-PS5SaveFile -ComputerName $target -Name $row.ConsoleFile -Destination $final
                        if ([System.Convert]::ToBase64String([System.IO.File]::ReadAllBytes($final)) -ne [System.Convert]::ToBase64String($buffer)) {
                            $row.Status = 'Invalid'
                            throw "$($row.Name): the change did not persist after the unmount. Restore from $backupFile if the slot misbehaves."
                        }
                    } finally {
                        if ($again) { Dismount-PS5SaveRecord -ComputerName $target }
                    }
                }
            } finally {
                Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue
            }
        } else {
            foreach ($row in $work) { $row.Status = 'WouldWrite' }
        }
    }

    foreach ($row in $plan) {
        [pscustomobject][ordered]@{
            Name = $row.Name; Title = $row.Title; ConsoleSave = $row.ConsoleSave
            ConsoleFile = $row.ConsoleFile; Status = $row.Status; BackupFile = $row.BackupFile
        }
    }
}
