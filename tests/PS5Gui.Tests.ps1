# Pester tests for the desktop UI's pure helpers and its XAML. No console and no
# window is shown. Run: Invoke-Pester -Path tests\PS5Gui.Tests.ps1

#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

Describe 'ConvertFrom-PS5FtpListing' {
    BeforeAll { Import-Module (Join-Path $PSScriptRoot '..\PS5Tools\PS5Tools.psd1') -Force }

    It 'parses directories, files with spaces, and skips noise' {
        InModuleScope PS5Tools {
            $listing = @(
                'total 3',
                'drwxr-xr-x 2 0 0 4096 Oct 18 14:02 .',
                'drwxr-xr-x 2 0 0 4096 Oct 18 14:02 ..',
                'drwxrwxrwx 2 0 0 65536 Oct 18 14:02 pldmgr',
                '-rw-r--r-- 1 0 0 1234 Oct 18 14:02 my game.iso',
                'lrwxrwxrwx 1 0 0 5 Oct 18 14:02 link',
                'short line'
            ) -join "`r`n"
            $items = @(ConvertFrom-PS5FtpListing -Listing $listing)
            $items.Count | Should -Be 2
            $items[0].Name | Should -Be 'pldmgr'
            $items[0].IsDirectory | Should -BeTrue
            $items[1].Name | Should -Be 'my game.iso'
            $items[1].IsDirectory | Should -BeFalse
            $items[1].Size | Should -Be 1234
            $items[1].Size | Should -BeOfType [long]
        }
    }
    It 'an empty listing gives nothing' {
        InModuleScope PS5Tools { @(ConvertFrom-PS5FtpListing -Listing '').Count | Should -Be 0 }
    }
}

Describe 'GUI helpers' {
    BeforeAll { Import-Module (Join-Path $PSScriptRoot '..\PS5Tools\PS5Tools.psd1') -Force }

    It 'Format-PS5CommandLine quotes strings, joins arrays, leaves ints bare' {
        InModuleScope PS5Tools {
            Format-PS5CommandLine -Command 'Send-PS5Item' -Parameters @{ Remote = '/data/x.iso'; Local = 'C:\a b\x.iso' } |
                Should -Be "Send-PS5Item -Local 'C:\a b\x.iso' -Remote '/data/x.iso'"
            Format-PS5CommandLine -Command 'Get-PS5Log' -Parameters @{ Tail = 200; Pattern = "it's" } |
                Should -Be "Get-PS5Log -Pattern 'it''s' -Tail 200"
            Format-PS5CommandLine -Command 'Set-PS5Autoload' -Parameters @{ AutoloadList = @('a', 'b') } |
                Should -Be "Set-PS5Autoload -AutoloadList 'a','b'"
        }
    }
    It 'Format-PS5CommandLine writes switches' {
        InModuleScope PS5Tools {
            Format-PS5CommandLine -Command 'X' -Parameters @{ Live = $true; Confirm = $false } |
                Should -Be 'X -Confirm:$false -Live'
        }
    }
    It 'joins and splits remote paths' {
        InModuleScope PS5Tools {
            Join-PS5RemotePath '/' 'a' | Should -Be '/a'
            Join-PS5RemotePath '/data/' 'a' | Should -Be '/data/a'
            Get-PS5RemoteParent '/data/pldmgr' | Should -Be '/data'
            Get-PS5RemoteParent '/data' | Should -Be '/'
            Get-PS5RemoteParent '/' | Should -Be '/'
        }
    }
}

Describe 'MainWindow.xaml' {
    BeforeAll {
        $root = Join-Path $PSScriptRoot '..\PS5Tools'
        $script:XamlText = Get-Content -Raw -LiteralPath (Join-Path $root 'Gui\MainWindow.xaml')
        $script:CodeText = (Get-Content -Raw -LiteralPath (Join-Path $root 'Private\Gui.ps1')) +
            (Get-Content -Raw -LiteralPath (Join-Path $root 'Public\Show-PS5Gui.ps1'))
        $script:Names = @([regex]::Matches($script:XamlText, 'x:Name="([^"]+)"') | ForEach-Object { $_.Groups[1].Value })
    }

    It 'is well-formed XML' {
        { [xml]$script:XamlText } | Should -Not -Throw
    }
    It 'has unique x:Name values' {
        @($script:Names | Group-Object | Where-Object Count -gt 1).Count | Should -Be 0
    }
    It 'defines every control the code looks up' {
        # Controls are used as $g.<Name> or $script:PS5Gui.<Name>; these keys are state, not controls.
        $state = 'Window', 'Host', 'Runspace', 'Job', 'Timer', 'Started', 'ListedPath', 'Actions', 'AutoloadItems', 'PayloadsLoadedFor'
        $used = @([regex]::Matches($script:CodeText, '\$(?:g|script:PS5Gui)\.(\w+)') | ForEach-Object { $_.Groups[1].Value } |
            Where-Object { $state -notcontains $_ } | Select-Object -Unique)
        $used.Count | Should -BeGreaterThan 20
        @($used | Where-Object { $script:Names -notcontains $_ }) | Should -Be @()
    }
    It 'builds the window' -Skip:([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne 'STA') {
        Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase
        $window = [System.Windows.Markup.XamlReader]::Load((New-Object System.Xml.XmlNodeReader ([xml]$script:XamlText)))
        $window | Should -BeOfType [System.Windows.Window]
    }
}

Describe 'Job progress text' {
    BeforeAll { Import-Module (Join-Path $PSScriptRoot '..\PS5Tools\PS5Tools.psd1') -Force }

    It 'shows percent, status and time left' {
        InModuleScope PS5Tools {
            $r = New-Object System.Management.Automation.ProgressRecord 0, 'Uploading to /r', '10 of 20 files'
            $r.PercentComplete = 50
            $r.SecondsRemaining = 125
            Format-PS5GuiProgressText -Record $r | Should -Be '50%  Uploading to /r: 10 of 20 files, about 3 min left'
        }
    }
    It 'leaves out the default status and unknown values' {
        InModuleScope PS5Tools {
            $r = New-Object System.Management.Automation.ProgressRecord 0, 'Creating folders', 'Processing'
            Format-PS5GuiProgressText -Record $r | Should -Be 'Creating folders'
        }
    }
}

Describe 'Payloads tab helpers' {
    BeforeAll { Import-Module (Join-Path $PSScriptRoot '..\PS5Tools\PS5Tools.psd1') -Force }

    It 'refuses to stop pldmgr and elfldr only' {
        InModuleScope PS5Tools {
            Test-PS5ProtectedProcess 'pldmgr.elf' | Should -BeTrue
            Test-PS5ProtectedProcess 'elfldr.elf' | Should -BeTrue
            Test-PS5ProtectedProcess 'ftpsrv.elf' | Should -BeFalse
        }
    }
    It 'blocks an empty list, duplicates and two kstuff builds' {
        InModuleScope PS5Tools {
            @(Test-PS5AutoloadList -AutoloadList @()).Blocking | Should -Be @($true)
            @(Test-PS5AutoloadList -AutoloadList @('kstuff.elf', 'a.elf', 'a.elf') | Where-Object Blocking).Count | Should -Be 1
            @(Test-PS5AutoloadList -AutoloadList @('kstuff.elf', 'kstuff-1.15.elf') | Where-Object Blocking).Count | Should -Be 1
        }
    }
    It 'warns when kstuff is not first or a payload is not installed' {
        InModuleScope PS5Tools {
            $problems = @(Test-PS5AutoloadList -AutoloadList @('a.elf', 'kstuff.elf') -Installed @('kstuff.elf', 'b.elf'))
            @($problems | Where-Object Blocking).Count | Should -Be 0
            $problems.Count | Should -Be 2
            ($problems.Message -join ' ') | Should -Match 'not first'
            ($problems.Message -join ' ') | Should -Match 'Not installed in Payload Manager: a.elf'
        }
    }
    It 'passes a good list' {
        InModuleScope PS5Tools {
            @(Test-PS5AutoloadList -AutoloadList @('kstuff.elf', 'ftpsrv.elf') -Installed @('kstuff.elf', 'ftpsrv.elf')).Count | Should -Be 0
        }
    }
    It 'accepts pldmgr 0.6 slots and repeated pauses' {
        InModuleScope PS5Tools {
            $list = @('local/kstuff', '!3000', 'local/ftpsrv', '!3000', 'local/x')
            @(Test-PS5AutoloadList -AutoloadList $list -Installed @('local/kstuff', 'kstuff.elf', 'local/ftpsrv', 'local/x')).Count | Should -Be 0
            @(Test-PS5AutoloadList -AutoloadList @('!3000')).Blocking | Should -Be @($true)
        }
    }
    It 'names a payload by its slot, or by its file name when pldmgr gives no slot' {
        InModuleScope PS5Tools {
            Get-PS5AutoloadEntry ([pscustomobject]@{ Name = 'kstuff.elf'; Slot = 'local/kstuff' }) | Should -Be 'local/kstuff'
            Get-PS5AutoloadEntry ([pscustomobject]@{ Name = 'old.elf'; Slot = '' }) | Should -Be 'old.elf'
        }
    }
    It 'splits one refresh job''s output into payloads, processes and autoload' {
        InModuleScope PS5Tools {
            $results = @(
                [pscustomobject]@{ Name = 'a.elf'; Path = '/data/pldmgr/payloads/a/a.elf' }
                [pscustomobject]@{ Id = 5; Name = 'a.elf'; MemoryMB = 1.0; IsPayload = $true }
                [psobject]'kstuff.elf'
                'a.elf'
            )
            $split = Split-PS5GuiPayloadResults $results
            $split.Payloads.Count | Should -Be 1
            $split.Processes.Count | Should -Be 1
            $split.Autoload | Should -Be @('kstuff.elf', 'a.elf')
        }
    }
}
