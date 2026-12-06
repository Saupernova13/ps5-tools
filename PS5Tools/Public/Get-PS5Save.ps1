function Get-PS5Save {
<#
.SYNOPSIS
Lists the save data on the console: every user, PS4 and PS5 titles alike.

.DESCRIPTION
Reads garlic-savemgr's save list (HTTP :8082) and returns one record per save
image, with the Index that Receive-PS5Save uses to mount it. The payload must be
running: it is not part of the boot chain and has to be loaded with
Invoke-PS5Payload -Name garlic-savemgr_v1.13.1.elf.

A "save" here is one console image (sdimg_*), not one game slot: a PS5 title
that keeps several slots shows up as several records. Backups (the console's
sce_bu_* copies) are hidden unless -IncludeBackup is passed.

-User takes either the uid the payload reports (1ea2f4da) or the profile name
on the console (Raavivi); -TitleId accepts wildcards.

.EXAMPLE
Get-PS5Save -TitleId PPSA38500

.EXAMPLE
Get-PS5Save -User Raavivi -Kind ps5 | Format-Table TitleId, SaveName, IsBackup

.EXAMPLE
Get-PS5Save -TitleId 'PPSA*' | Where-Object Kind -eq ps4
#>
    [CmdletBinding()]
    param(
        [string]$TitleId = '*',
        [string]$User = '',
        [ValidateSet('ps4', 'ps5')][string]$Kind = '',
        [switch]$IncludeBackup,
        [string]$ComputerName = ''
    )

    $target = Resolve-PS5Host -ComputerName $ComputerName -ProbePort 8082
    $raw = Invoke-PS5SaveManagerApi -ComputerName $target -Path '/api/saves'
    $saves = @(ConvertFrom-PS5SaveListResponse -Json $raw)

    $userId = ''
    if ($User) { $userId = Resolve-PS5SaveUserId -ComputerName $target -User $User }

    $selected = @(Select-PS5SaveRecord -Save $saves -TitleId $TitleId -UserId $userId -Kind $Kind -IncludeBackup:$IncludeBackup)
    Write-Verbose "$($selected.Count) of $($saves.Count) save images selected on $target"
    $selected
}
