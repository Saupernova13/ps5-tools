# Pester tests for the save-data commands. No console needed: the garlic-savemgr
# client and the file sink are mocked with -ModuleName, and the parsing /
# selection / path rules are tested as pure functions.
# Run: Invoke-Pester -Path tests\PS5Saves.Tests.ps1

#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

Describe 'Save list parsing' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\PS5Tools\PS5Tools.psd1') -Force
    }

    It 'attaches the array position as the mount index' {
        InModuleScope PS5Tools {
            $json = '{"saves":[{"title_id":"PPSA1","save_name":"sdimg_A","dir":"a","title_name":"A","type":"ps5","backup":false,"usb":false,"uid":"u1"},' +
                    '{"title_id":"PPSA1","save_name":"sdimg_B","dir":"b","title_name":"A","type":"ps5","backup":true,"usb":false,"uid":"u1"}]}'
            $records = @(ConvertFrom-PS5SaveListResponse -Json $json)
            $records.Count | Should -Be 2
            $records[0].Index | Should -Be 0
            $records[1].Index | Should -Be 1
        }
    }

    It 'maps the payload fields onto named properties' {
        InModuleScope PS5Tools {
            $json = '{"saves":[{"title_id":"PPSA38500","save_name":"sdimg_SAVEDATASARC0000","dir":"PPSA38500_sdimg_SAVEDATASARC0000",' +
                    '"title_name":"Grand Theft Auto VI","type":"ps5","backup":true,"usb":false,"uid":"1ea2f4da"}]}'
            $record = @(ConvertFrom-PS5SaveListResponse -Json $json)[0]
            $record.TitleId | Should -Be 'PPSA38500'
            $record.SaveName | Should -Be 'sdimg_SAVEDATASARC0000'
            $record.TitleName | Should -Be 'Grand Theft Auto VI'
            $record.Kind | Should -Be 'ps5'
            $record.UserId | Should -Be '1ea2f4da'
            $record.IsBackup | Should -BeTrue
        }
    }

    It 'throws when the reply is not a save list' {
        InModuleScope PS5Tools {
            { ConvertFrom-PS5SaveListResponse -Json '{"ok":true}' } |
                Should -Throw 'garlic-savemgr answered without a saves array*'
        }
    }
}

Describe 'Save record selection' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\PS5Tools\PS5Tools.psd1') -Force
        $script:records = @(
            [pscustomobject]@{ Index = 0; TitleId = 'PPSA38500'; SaveName = 'slot0'; Kind = 'ps5'; UserId = 'u1'; IsBackup = $false }
            [pscustomobject]@{ Index = 1; TitleId = 'PPSA38500'; SaveName = 'bu0'; Kind = 'ps5'; UserId = 'u1'; IsBackup = $true }
            [pscustomobject]@{ Index = 2; TitleId = 'PPSA38500'; SaveName = 'slot0'; Kind = 'ps5'; UserId = 'u2'; IsBackup = $false }
            [pscustomobject]@{ Index = 3; TitleId = 'CUSA06808'; SaveName = 'SYSTEM'; Kind = 'ps4'; UserId = 'u1'; IsBackup = $false }
        )
    }

    It 'selects by title id' {
        InModuleScope PS5Tools -Parameters @{ Records = $script:records } {
            param($Records)
            @(Select-PS5SaveRecord -Save $Records -TitleId 'PPSA38500').Count | Should -Be 2
        }
    }

    It 'accepts a wildcard title id' {
        InModuleScope PS5Tools -Parameters @{ Records = $script:records } {
            param($Records)
            @(Select-PS5SaveRecord -Save $Records -TitleId 'PPSA*').Count | Should -Be 2
        }
    }

    It 'filters by user' {
        InModuleScope PS5Tools -Parameters @{ Records = $script:records } {
            param($Records)
            $selected = @(Select-PS5SaveRecord -Save $Records -TitleId 'PPSA38500' -UserId 'u2')
            $selected.Count | Should -Be 1
            $selected[0].SaveName | Should -Be 'slot0'
        }
    }

    It 'hides console backup copies unless asked' {
        InModuleScope PS5Tools -Parameters @{ Records = $script:records } {
            param($Records)
            @(Select-PS5SaveRecord -Save $Records -TitleId 'PPSA38500').SaveName | Should -Not -Contain 'bu0'
            @(Select-PS5SaveRecord -Save $Records -TitleId 'PPSA38500' -IncludeBackup).Count | Should -Be 3
        }
    }

    It 'filters by console generation' {
        InModuleScope PS5Tools -Parameters @{ Records = $script:records } {
            param($Records)
            @(Select-PS5SaveRecord -Save $Records -TitleId '*' -Kind 'ps4').SaveName | Should -Be @('SYSTEM')
        }
    }
}

Describe 'Save destination paths' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\PS5Tools\PS5Tools.psd1') -Force
    }

    It 'keeps the save-relative folders the payload reports' {
        InModuleScope PS5Tools {
            $path = Resolve-PS5SaveDestinationPath -Root 'C:\out' -SaveName 'sdimg_X' -FileName 'sce_sys/param.sfo'
            $expected = Join-Path (Join-Path 'C:\out' 'sdimg_X') (Join-Path 'sce_sys' 'param.sfo')
            $path | Should -Be $expected
        }
    }

    It 'refuses a traversing file name' {
        InModuleScope PS5Tools {
            { Resolve-PS5SaveDestinationPath -Root 'C:\out' -SaveName 'sdimg_X' -FileName '../../evil.txt' } |
                Should -Throw '*path traversal*'
        }
    }

    It 'refuses a rooted file name' {
        InModuleScope PS5Tools {
            { Resolve-PS5SaveDestinationPath -Root 'C:\out' -SaveName 'sdimg_X' -FileName 'C:\evil.txt' } |
                Should -Throw '*rooted*'
        }
    }

    It 'refuses a save folder name containing a separator' {
        InModuleScope PS5Tools {
            { Resolve-PS5SaveDestinationPath -Root 'C:\out' -SaveName 'a\b' -FileName 'x' } |
                Should -Throw '*Refusing save folder name*'
        }
    }
}

Describe 'Save export orchestration' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\PS5Tools\PS5Tools.psd1') -Force
    }

    BeforeEach {
        Mock -ModuleName PS5Tools Resolve-PS5Host { 'ps5.test' }
        Mock -ModuleName PS5Tools Get-PS5Save {
            [pscustomobject]@{
                Index = 0; TitleId = 'PPSA38500'; TitleName = 'GTA VI'
                SaveName = 'sdimg_SAVEDATASARC0000'; UserId = '1ea2f4da'; IsBackup = $false
            }
        }
        Mock -ModuleName PS5Tools Mount-PS5SaveRecord {
            [pscustomobject]@{
                SaveName = 'sdimg_SAVEDATASARC0000'
                Files    = @(
                    [pscustomobject]@{ Name = 'SARC0000'; IsDirectory = $false; Size = 4 }
                    [pscustomobject]@{ Name = 'sce_sys'; IsDirectory = $true; Size = 0 }
                )
            }
        }
        Mock -ModuleName PS5Tools Receive-PS5SaveFile {
            param($ComputerName, $Name, $Destination)
            [IO.File]::WriteAllBytes($Destination, [byte[]](1, 2, 3, 4))
            4
        }
        Mock -ModuleName PS5Tools Dismount-PS5SaveRecord {}
    }

    It 'writes the file, reports it verified and unmounts' {
        $destination = Join-Path $TestDrive 'out'
        $result = Receive-PS5Save -TitleId 'PPSA38500' -Destination $destination

        $result.Verified | Should -BeTrue
        $result.Bytes | Should -Be 4
        $result.Files.Count | Should -Be 1
        (Get-Item (Join-Path $destination 'sdimg_SAVEDATASARC0000\SARC0000')).Length | Should -Be 4
        Should -Invoke -ModuleName PS5Tools -CommandName Dismount-PS5SaveRecord -Times 1 -Exactly
    }

    It 'throws and still unmounts when the size does not match' {
        Mock -ModuleName PS5Tools Receive-PS5SaveFile {
            param($ComputerName, $Name, $Destination)
            [IO.File]::WriteAllBytes($Destination, [byte[]](1, 2, 3))
            3
        }

        $destination = Join-Path $TestDrive 'short'
        { Receive-PS5Save -TitleId 'PPSA38500' -Destination $destination } |
            Should -Throw '*wrote 3 bytes*'

        Should -Invoke -ModuleName PS5Tools -CommandName Dismount-PS5SaveRecord -Times 1 -Exactly
    }

    It 'throws when the title has no saves' {
        Mock -ModuleName PS5Tools Get-PS5Save { }
        $destination = Join-Path $TestDrive 'none'
        { Receive-PS5Save -TitleId 'NOPE' -Destination $destination } |
            Should -Throw "No save matches title 'NOPE'*"
    }
}

Describe 'Save user resolution' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\PS5Tools\PS5Tools.psd1') -Force
    }

    It 'maps a profile name to its uid' {
        Mock -ModuleName PS5Tools Invoke-PS5SaveManagerApi {
            '{"users":[{"id":"1ea2f4da","name":"Raavivi"},{"id":"1ea2f4db","name":"Test"}]}'
        }
        InModuleScope PS5Tools {
            Resolve-PS5SaveUserId -ComputerName 'ps5.test' -User 'Raavivi' | Should -Be '1ea2f4da'
        }
    }

    It 'accepts a uid as given' {
        Mock -ModuleName PS5Tools Invoke-PS5SaveManagerApi { '{"users":[{"id":"1ea2f4da","name":"Raavivi"}]}' }
        InModuleScope PS5Tools {
            Resolve-PS5SaveUserId -ComputerName 'ps5.test' -User '1ea2f4da' | Should -Be '1ea2f4da'
        }
    }

    It 'lists the known users when the name does not match' {
        Mock -ModuleName PS5Tools Invoke-PS5SaveManagerApi { '{"users":[{"id":"1ea2f4da","name":"Raavivi"}]}' }
        InModuleScope PS5Tools {
            { Resolve-PS5SaveUserId -ComputerName 'ps5.test' -User 'NoSuchUser' } |
                Should -Throw '*Raavivi (1ea2f4da)*'
        }
    }
}
