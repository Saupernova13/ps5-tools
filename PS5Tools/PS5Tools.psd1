@{
    RootModule        = 'PS5Tools.psm1'
    ModuleVersion     = '1.9.0'
    GUID              = 'a4d2f7c1-9e83-4b6a-bf5d-2c7e91d40843'
    Author            = 'RaaViVi'
    CompanyName       = 'Unknown'
    Copyright         = '(c) 2026 RaaViVi. All rights reserved.'
    Description       = 'Tools for a jailbroken PS5: FTP file access, folder sync, log reading, payload loading (elfldr and pldmgr), autoload management, disc eject, unpacking compressed Switch games on the console, installing .pkg files that are on it, power control over SystemStateManager, save-data export through garlic-savemgr, GTA VI PC save install and write-back, console discovery, and boot/install/stream watchers. Works over the LAN or a tailscale fallback address.'
    PowerShellVersion = '5.1'
    FunctionsToExport = @(
        'Find-PS5Console'
        'Resolve-PS5Console'
        'Get-PS5Config'
        'Set-PS5Config'
        'Show-PS5Gui'
        'Get-PS5Autoload'
        'Set-PS5Autoload'
        'Get-PS5ChildItem'
        'Get-PS5Item'
        'New-PS5Directory'
        'Remove-PS5Item'
        'Remove-PS5Folder'
        'Move-PS5Item'
        'Send-PS5Item'
        'Receive-PS5Item'
        'Send-PS5Folder'
        'Get-PS5Log'
        'Send-PS5Elf'
        'Invoke-PS5Payload'
        'Get-PS5Payload'
        'Get-PS5Process'
        'Stop-PS5Process'
        'Get-PS5Save'
        'Receive-PS5Save'
        'Install-PS5Gta6Save'
        'Test-PS5Gta6Save'
        'Send-PS5Gta6Save'
        'Dismount-PS5Save'
        'Dismount-PS5Disc'
        'Expand-PS5Nsz'
        'Install-PS5Pkg'
        'Invoke-PS5SsmCommand'
        'Watch-PS5Boot'
        'Invoke-PS5LateLoad'
        'Watch-PS5Install'
        'Watch-PS5GlintStream'
    )
    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()
    PrivateData       = @{
        PSData = @{
            Tags         = @('ps5', 'jailbreak', 'ftp', 'payloads')
            ProjectUri  = 'https://github.com/Saupernova13/ps5-tools'
        }
    }
}
