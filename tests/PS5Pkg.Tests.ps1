# Pester tests for Install-PS5Pkg. No console needed: the FTP session, the HTTP
# calls, the payload load and the clock are mocked, and the header parser is tested
# on made-up headers.
# Run: Invoke-Pester -Path tests\PS5Pkg.Tests.ps1

#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\PS5Tools\PS5Tools.psd1') -Force

        function New-TestHeader([int]$Type, [long]$Flags) {
            $bytes = New-Object byte[] 0x1000
            [byte[]](0x7F, 0x43, 0x4E, 0x54) | ForEach-Object -Begin { $i = 0 } -Process { $bytes[$i++] = $_ }
            [System.Text.Encoding]::ASCII.GetBytes('UP0000-CUSA00000_00-TESTLABEL0000001').CopyTo($bytes, 0x40)
            foreach ($field in @(@(0x74, $Type), @(0x78, $Flags))) {
                $word = [BitConverter]::GetBytes([uint32]$field[1])
                [array]::Reverse($word)
                $word.CopyTo($bytes, $field[0])
            }
            return , $bytes
        }
}

Describe 'Install-PS5Pkg' {
    BeforeEach {
        # Mock bodies run in the module scope, so shared state lives in a global.
        # Each poll after an order takes the next state; the last one stays.
        $global:PkgTest = @{
            Sizes    = @{ '/data/torrents/A.pkg' = 1000 }
            Header   = New-TestHeader 0x1A 0x0A000000
            Headers  = @{}
            Offsets  = @{}
            PlayGo   = $false
            Before   = @{}
            States   = @(
                @{ Pending = $true; PlayGo = $true },
                @{ Line = 'new app.json'; Installed = 1000 }
            )
            Polls    = 0
            Waiting  = $false
            Orders   = New-Object System.Collections.ArrayList
            Reply    = '{"status":"success"}'
            Receiver = $true
            Loaded   = 0
            Running  = '{"processes":[]}'
            Now      = [datetime]'2026-01-01'
            Drop     = 0
        }
        Mock Resolve-PS5Host -ModuleName PS5Tools { '192.0.2.10' }
        Mock Get-Date -ModuleName PS5Tools { $global:PkgTest.Now }
        Mock Start-Sleep -ModuleName PS5Tools { $global:PkgTest.Now = $global:PkgTest.Now.AddSeconds($Seconds) }
        Mock Get-PS5ProcessListRaw -ModuleName PS5Tools { $global:PkgTest.Running }
        Mock Invoke-PS5LoadPayloadByName -ModuleName PS5Tools { $global:PkgTest.Loaded++; $global:PkgTest.Receiver = $true; 'OK' }
        Mock Invoke-PS5ConsoleHttp -ModuleName PS5Tools {
            if ($Path -eq '/api/version') { if ($global:PkgTest.Receiver) { return '{}' } else { return $null } }
            [void]$global:PkgTest.Orders.Add($Body)
            $global:PkgTest.Polls = 0
            $global:PkgTest.Waiting = $true
            return $global:PkgTest.Reply
        }
        # The state of each package is its own: nothing before its order, then the States.
        Mock Get-PS5PkgState -ModuleName PS5Tools {
            $t = $global:PkgTest
            $state = $t.Before
            if ($t.Waiting) {
                if ($t.Drop -gt 0) { $t.Drop--; throw 'FTP connection closed' }
                $state = $t.States[[math]::Min($t.Polls++, $t.States.Count - 1)]
            }
            [pscustomobject]@{
                Sidecar  = "$($state.Line)"
                Pending  = [bool]$state.Pending
                PlayGo   = [bool]$state.PlayGo
                Complete = [bool]$state.Line -and -not $state.Pending -and $state.Installed -ge 0.99 * $Size -and $state.Installed -le $Size
            }
        }
        Mock Invoke-PS5FtpOperation -ModuleName PS5Tools {
            $session = [pscustomobject]@{}
            $session | Add-Member -MemberType ScriptMethod -Name GetSize -Value {
                param($path)
                if ($global:PkgTest.Sizes.ContainsKey($path)) { return $global:PkgTest.Sizes[$path] }
                return -1
            }
            $session | Add-Member -MemberType ScriptMethod -Name ReadRange -Value {
                param($path, $offset, $count)
                $global:PkgTest.Offsets[[long]$offset] = $true
                if ($global:PkgTest.Outer -and $offset -eq 0) { return , $global:PkgTest.Outer }
                if ($global:PkgTest.Headers[$path]) { return , $global:PkgTest.Headers[$path] }
                return , $global:PkgTest.Header
            }
            & $Operation $session
        }
    }

    AfterAll { Remove-Variable -Name PkgTest -Scope Global -ErrorAction SilentlyContinue }

    It 'tells a <Kind> from type <Type> and flags <Flags>' -ForEach @(
        @{ Type = 0x1A; Flags = 0x0A000000; Kind = 'Game' }
        @{ Type = 0x1A; Flags = 0x62300000; Kind = 'Update' }
        @{ Type = 0x20; Flags = 0x02020000; Kind = 'Game' }
        @{ Type = 0x1B; Flags = 0; Kind = 'Dlc' }
        @{ Type = 0x1C; Flags = 0; Kind = 'Dlc' }
    ) {
        $bytes = New-TestHeader $Type $Flags
        InModuleScope PS5Tools -Parameters @{ Bytes = $bytes; Kind = $Kind } {
            param($Bytes, $Kind)
            $h = ConvertFrom-PS5PkgHeader -Bytes $Bytes -Path '/data/x.pkg'
            $h.Kind | Should -Be $Kind
            $h.ContentId | Should -Be 'UP0000-CUSA00000_00-TESTLABEL0000001'
            $h.TitleId | Should -Be 'CUSA00000'
            $h.Label | Should -Be 'TESTLABEL0000001'
        }
    }

    It 'refuses a package type it does not know' {
        $global:PkgTest.Header = New-TestHeader 0x1E 0
        { Install-PS5Pkg -Remote '/data/torrents/A.pkg' } | Should -Throw '*Unknown package type 0x1E in /data/torrents/A.pkg*'
        $global:PkgTest.Orders.Count | Should -Be 0
    }

    It 'orders nothing when one package of a list is unusable' {
        $global:PkgTest.Sizes['/data/torrents/B.pkg'] = 1000
        $global:PkgTest.Headers['/data/torrents/B.pkg'] = New-TestHeader 0x1E 0
        { Install-PS5Pkg '/data/torrents/A.pkg', '/data/torrents/B.pkg' } | Should -Throw '*Unknown package type*B.pkg*'
        $global:PkgTest.Orders.Count | Should -Be 0
    }

    It 'installs the game first, then the update, then the DLC' {
        $paths = '/data/dlc.pkg', '/data/update.pkg', '/data/game.pkg'
        foreach ($path in $paths) { $global:PkgTest.Sizes[$path] = 1000 }
        $global:PkgTest.Headers['/data/dlc.pkg'] = New-TestHeader 0x1B 0
        $global:PkgTest.Headers['/data/update.pkg'] = New-TestHeader 0x1A 0x62300000
        # each package finds nothing installed: the order of the one before is over
        Mock Get-PS5PkgState -ModuleName PS5Tools {
            $done = $global:PkgTest.Waiting
            $global:PkgTest.Waiting = $false
            [pscustomobject]@{ Sidecar = "$done"; Pending = $false; PlayGo = $false; Complete = $done }
        }
        $results = @(Install-PS5Pkg -Remote $paths)
        @($global:PkgTest.Orders | ForEach-Object { ($_ | ConvertFrom-Json).packages[0] }) |
            Should -Be '/data/game.pkg', '/data/update.pkg', '/data/dlc.pkg'
        $results.Kind | Should -Be 'Game', 'Update', 'Dlc'
    }

    It 'refuses a file without the magic' {
        $global:PkgTest.Header = New-Object byte[] 128
        { Install-PS5Pkg -Remote '/data/torrents/A.pkg' } | Should -Throw '*Not a .pkg file*'
    }

    It 'follows a PS5 package to the header inside' {
        $outer = New-Object byte[] 128
        [byte[]](0x7F, 0x46, 0x49, 0x48) | ForEach-Object -Begin { $i = 0 } -Process { $outer[$i++] = $_ }
        [BitConverter]::GetBytes([uint64]5000000000).CopyTo($outer, 0x58)
        $global:PkgTest.Outer = $outer
        $global:PkgTest.Header = New-TestHeader 0x20 0x02020000
        $global:PkgTest.Before = @{ Line = 'x app.json'; Installed = 997 }
        (Install-PS5Pkg -Remote '/data/torrents/A.pkg').Kind | Should -Be 'Game'
        $global:PkgTest.Offsets.ContainsKey([long]5000000000) | Should -BeTrue
    }

    It 'refuses paths the receiver cannot take' {
        foreach ($path in '/data/A Game.pkg', '/data/A[1].pkg', '/data/100%.pkg', 'A.pkg', '/data/A.zip') {
            { Install-PS5Pkg -Remote '/data/torrents/A.pkg', $path } | Should -Throw '*Rename it first*'
        }
        $global:PkgTest.Orders.Count | Should -Be 0
    }

    It 'refuses a source that is not there' {
        { Install-PS5Pkg -Remote '/data/torrents/B.pkg' } | Should -Throw '*Not found on the console*'
    }

    It 'orders nothing when it is already installed, also with -Force' {
        $global:PkgTest.Before = @{ Line = 'x app.json'; Installed = 1000 }
        $global:PkgTest.Receiver = $false
        foreach ($force in $false, $true) {
            $r = Install-PS5Pkg -Remote '/data/torrents/A.pkg' -Force:$force
            $r.AlreadyInstalled | Should -BeTrue
            $r.InstalledPath | Should -Be '/user/app/CUSA00000/app.pkg'
        }
        $global:PkgTest.Orders.Count | Should -Be 0
        $global:PkgTest.Loaded | Should -Be 0
    }

    It 'only waits when the install under way is this package' {
        $global:PkgTest.Waiting = $true
        $global:PkgTest.States = @(@{ Pending = $true }, @{ Pending = $true }, $global:PkgTest.States[1])
        $r = Install-PS5Pkg -Remote '/data/torrents/A.pkg'
        $r.AlreadyInstalled | Should -BeFalse
        $global:PkgTest.Orders.Count | Should -Be 0
        $global:PkgTest.Loaded | Should -Be 0
    }

    It 'waits, then orders, when the install under way is of something else' {
        $global:PkgTest.Before = @{ Pending = $true }
        Mock Get-PS5PkgState -ModuleName PS5Tools {
            $t = $global:PkgTest
            $t.Polls++
            # busy twice, then idle without this package until it has been ordered
            [pscustomobject]@{ Sidecar = ''; Pending = $t.Polls -le 2; PlayGo = $false; Complete = $t.Orders.Count -gt 0 }
        }
        $r = Install-PS5Pkg -Remote '/data/torrents/A.pkg'
        $global:PkgTest.Orders.Count | Should -Be 1
        $r.Seconds | Should -Be 15
    }

    It 'orders the install and returns when it is complete' {
        $r = Install-PS5Pkg -Remote '/data/torrents/A.pkg' -Name 'My Game'
        $global:PkgTest.Orders.Count | Should -Be 1
        $body = $global:PkgTest.Orders[0] | ConvertFrom-Json
        $body.type | Should -Be 'direct'
        $global:PkgTest.Orders[0] | Should -Match '"packages":\["/data/torrents/A\.pkg"\]'
        $body.name | Should -Be 'My Game'
        $r.Kind | Should -Be 'Game'
        $r.TitleId | Should -Be 'CUSA00000'
        $r.Size | Should -Be 1000
        $r.Seconds | Should -Be 10
        $global:PkgTest.Loaded | Should -Be 0
    }

    It 'names the order after the file and survives a dropped poll' {
        Mock Send-PS5PkgOrder -ModuleName PS5Tools {
            [void]$global:PkgTest.Orders.Add($Name)
            $global:PkgTest.Waiting = $true
            $global:PkgTest.Drop = 2
        }
        $null = Install-PS5Pkg -Remote '/data/torrents/A.pkg'
        $global:PkgTest.Orders[0] | Should -Be 'A'
    }

    It 'loads the receiver only when it is silent, and under a running title only with -Force' {
        $global:PkgTest.Receiver = $false
        $global:PkgTest.Running = '{"processes":[{"pid":9,"name":"eboot.bin","memory":1,"is_daemon":false}]}'
        { Install-PS5Pkg -Remote '/data/torrents/A.pkg' } | Should -Throw '*title is running*'
        $global:PkgTest.Loaded | Should -Be 0
        $null = Install-PS5Pkg -Remote '/data/torrents/A.pkg' -Force
        $global:PkgTest.Loaded | Should -Be 1
    }

    It 'throws what the receiver refuses' {
        $global:PkgTest.Reply = '{"status":"fail","error_code":1}'
        { Install-PS5Pkg -Remote '/data/torrents/A.pkg' } | Should -Throw '*refused*error_code*'
    }

    It 'with -Reinstall orders again and waits for the new copy, not the installed one' {
        $old = @{ Line = 'old app.json'; Installed = 1000; PlayGo = $true }
        $global:PkgTest.Before = $old
        $global:PkgTest.States = @($old, $old, @{ Line = 'new app.json'; Installed = 1000; PlayGo = $true })
        $r = Install-PS5Pkg -Remote '/data/torrents/A.pkg' -Reinstall
        $r.Seconds | Should -Be 15
        $global:PkgTest.Orders.Count | Should -Be 1
    }

    It 'throws when a game never starts installing' {
        $global:PkgTest.States = @(@{})
        { Install-PS5Pkg -Remote '/data/torrents/A.pkg' } | Should -Throw '*did not start installing*only shown on the TV*'
        $global:PkgTest.Now | Should -Be ([datetime]'2026-01-01').AddSeconds(180)
    }

    It 'gives up after the timeout' {
        $global:PkgTest.States = @(@{ Pending = $true })
        { Install-PS5Pkg -Remote '/data/torrents/A.pkg' -TimeoutSec 300 } | Should -Throw '*after 300s*may still be installing*-Reinstall*'
    }

    It '-WhatIf loads and orders nothing' {
        $global:PkgTest.Receiver = $false
        Install-PS5Pkg -Remote '/data/torrents/A.pkg' -WhatIf
        $global:PkgTest.Orders.Count | Should -Be 0
        $global:PkgTest.Loaded | Should -Be 0
    }
}

# The real state function, against made-up console files.
Describe 'Install-PS5Pkg and the installed copy' {
    BeforeEach {
        $source = New-TestHeader 0x1A 0x0A000000
        $other = [byte[]]$source.Clone()
        $other[0x800] = 1   # far beyond the fields: only the digests differ
        $global:PkgTest = @{
            Source    = $source
            Other     = $other
            Installed = $source
            Size      = 1000
            Promote   = -1
            Orders    = 0
            Now       = [datetime]'2026-01-01'
        }
        Mock Resolve-PS5Host -ModuleName PS5Tools { '192.0.2.10' }
        Mock Get-Date -ModuleName PS5Tools { $global:PkgTest.Now }
        Mock Start-Sleep -ModuleName PS5Tools { $global:PkgTest.Now = $global:PkgTest.Now.AddSeconds($Seconds) }
        Mock Invoke-PS5ConsoleHttp -ModuleName PS5Tools {
            if ($Path -eq '/api/version') { return '{}' }
            $global:PkgTest.Orders++
            $global:PkgTest.Installed = $global:PkgTest.Source
            '{"status":"success"}'
        }
        Mock Invoke-PS5FtpOperation -ModuleName PS5Tools {
            $session = [pscustomobject]@{}
            $session | Add-Member -MemberType ScriptMethod -Name TestDirectory -Value { param($path) $path -eq '/user/app/CUSA00000' }
            $session | Add-Member -MemberType ScriptMethod -Name ListDirectory -Value {
                param($path)
                "total 2`r`n-rw-r--r-- 1 0 0 90 Jan 02 10:00 app.json`r`n"
            }
            $session | Add-Member -MemberType ScriptMethod -Name GetSize -Value {
                param($path)
                if ($path -eq '/data/A.pkg') { return 1000 }
                if ($path -eq '/user/app/CUSA00000/app.pkg') { return $global:PkgTest.Size }
                if ($path -eq '/system_data/priv/appmeta/CUSA00000/pre_promote.dat') { return $global:PkgTest.Promote }
                return -1
            }
            $session | Add-Member -MemberType ScriptMethod -Name ReadRange -Value {
                param($path, $offset, $count)
                $bytes = if ($path -eq '/data/A.pkg') { $global:PkgTest.Source } else { $global:PkgTest.Installed }
                if (-not $bytes) { throw 'RETR failed' }
                return , ([byte[]]$bytes[0..($count - 1)])
            }
            & $Operation $session
        }
    }

    AfterAll { Remove-Variable -Name PkgTest -Scope Global -ErrorAction SilentlyContinue }

    It 'counts the same package as installed' {
        foreach ($size in 997, 1000) {
            $global:PkgTest.Size = $size
            (Install-PS5Pkg -Remote '/data/A.pkg').AlreadyInstalled | Should -BeTrue
        }
        $global:PkgTest.Orders | Should -Be 0
    }

    It 'orders a package of the same size with another fingerprint' {
        $global:PkgTest.Installed = $global:PkgTest.Other
        (Install-PS5Pkg -Remote '/data/A.pkg').AlreadyInstalled | Should -BeFalse
        $global:PkgTest.Orders | Should -Be 1
    }

    It 'orders when the installed copy cannot be read or is no package' {
        foreach ($installed in $null, (New-Object byte[] 0x1000)) {
            $global:PkgTest.Installed = $installed
            (Install-PS5Pkg -Remote '/data/A.pkg').AlreadyInstalled | Should -BeFalse
        }
        $global:PkgTest.Orders | Should -Be 2
    }

    It 'is not complete with another size or an install under way' {
        InModuleScope PS5Tools {
            $header = ConvertFrom-PS5PkgHeader -Bytes $global:PkgTest.Source -Path 'x'
            foreach ($case in @(@(1001, -1), @(980, -1), @(1000, 5))) {
                $global:PkgTest.Size, $global:PkgTest.Promote = $case
                (Get-PS5PkgState -ComputerName 'x' -Header $header -Size 1000).Complete | Should -BeFalse
            }
        }
    }
}
