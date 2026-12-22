# Pester tests for Dismount-PS5Disc. No console needed: the process list, the
# elfldr send and the FTP session are mocked with -ModuleName, and the result
# parser is tested as a pure function.
# Run: Invoke-Pester -Path tests\PS5Disc.Tests.ps1

#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

Describe 'Disc eject result parsing' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\PS5Tools\PS5Tools.psd1') -Force
    }

    It 'parses a success line' {
        InModuleScope PS5Tools {
            $r = ConvertFrom-PS5DiscEjectResult -Text "time=1797935140 dev=/dev/cd0 open=0 allow=0 eject=0 result=ejected`n"
            $r.Ejected | Should -BeTrue
            $r.Device | Should -Be '/dev/cd0'
            $r.EjectError | Should -Be 0
        }
    }

    It 'parses a failure line with -1 values' {
        InModuleScope PS5Tools {
            $r = ConvertFrom-PS5DiscEjectResult -Text 'time=1 dev=/dev/cd1 open=5 allow=-1 eject=-1 result=failed'
            $r.Ejected | Should -BeFalse
            $r.Device | Should -Be '/dev/cd1'
            $r.OpenError | Should -Be 5
            $r.AllowError | Should -Be -1
            $r.EjectError | Should -Be -1
        }
    }

    It 'throws on empty, truncated and garbage text' {
        InModuleScope PS5Tools {
            { ConvertFrom-PS5DiscEjectResult -Text '' } | Should -Throw
            { ConvertFrom-PS5DiscEjectResult -Text 'time=1 dev=/dev/cd0 open=0 allow=0 eje' } | Should -Throw
            { ConvertFrom-PS5DiscEjectResult -Text 'time=1 dev=/dev/cd0 open=0 allow=0 eject=0 ' } | Should -Throw
            { ConvertFrom-PS5DiscEjectResult -Text 'hello' } | Should -Throw
        }
    }
}

Describe 'Dismount-PS5Disc' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\PS5Tools\PS5Tools.psd1') -Force
    }

    BeforeEach {
        # Mock bodies run in the module scope, so shared state lives in a global
        $global:DiscTest = @{
            Processes = '{"processes":[{"pid":1,"name":"kstuff.elf","memory":1,"is_daemon":true}]}'
            Sent      = 0
            Deleted   = 0
            Events    = New-Object System.Collections.Generic.List[string]
            Stale     = $false
            Polls     = @('time=1 dev=/dev/cd0 open=0 allow=0 eject=0 result=ejected')
            PollIndex = 0
        }
        Mock Resolve-PS5Host -ModuleName PS5Tools { '192.0.2.10' }
        Mock Get-PS5ProcessListRaw -ModuleName PS5Tools { $global:DiscTest.Processes }
        Mock Start-Sleep -ModuleName PS5Tools { }
        Mock Invoke-PS5ElfSend -ModuleName PS5Tools { $global:DiscTest.Sent++; $global:DiscTest.Events.Add('send'); 100 }
        Mock Invoke-PS5FtpOperation -ModuleName PS5Tools {
            $session = [pscustomobject]@{ LastCode = 0; LastLine = '' }
            $session | Add-Member -MemberType ScriptMethod -Name Invoke -Value {
                param($command)
                if ($command -like 'DELE *') {
                    if ($global:DiscTest.Stale) { $global:DiscTest.Deleted++; $global:DiscTest.Events.Add('delete'); $this.LastCode = 250 }
                    else { $this.LastCode = 550 }
                }
                ''
            }
            $session | Add-Member -MemberType ScriptMethod -Name GetSize -Value {
                param($path)
                if ($global:DiscTest.Events.Contains('send')) {
                    $i = $global:DiscTest.PollIndex
                    if ($i -ge $global:DiscTest.Polls.Count) { return -1 }
                    return 1
                }
                return -1
            }
            $session | Add-Member -MemberType ScriptMethod -Name ReceiveFile -Value {
                param($remote, $local)
                $i = $global:DiscTest.PollIndex++
                [System.IO.File]::WriteAllText($local, $global:DiscTest.Polls[$i])
                [long]1
            }
            & $Operation $session
        }
    }

    AfterAll { Remove-Variable -Name DiscTest -Scope Global -ErrorAction SilentlyContinue }

    It 'refuses while a title is running and sends nothing' {
        $global:DiscTest.Processes = '{"processes":[{"pid":9,"name":"eboot.bin","memory":1,"is_daemon":false}]}'
        { Dismount-PS5Disc -WaitSec 1 } | Should -Throw '*title is running*'
        $global:DiscTest.Sent | Should -Be 0
    }

    It '-Force skips the running-title check' {
        $global:DiscTest.Processes = '{"processes":[{"pid":9,"name":"eboot.bin","memory":1,"is_daemon":false}]}'
        { Dismount-PS5Disc -Force -WaitSec 1 } | Should -Not -Throw
        $global:DiscTest.Sent | Should -Be 1
        Should -Invoke Get-PS5ProcessListRaw -ModuleName PS5Tools -Times 0
    }

    It 'fails closed when pldmgr is silent' {
        $global:DiscTest.Processes = $null
        { Dismount-PS5Disc -WaitSec 1 } | Should -Throw '*-Force*'
        $global:DiscTest.Sent | Should -Be 0
    }

    It '-WhatIf sends nothing and deletes nothing' {
        $global:DiscTest.Stale = $true
        Dismount-PS5Disc -WhatIf -WaitSec 1
        $global:DiscTest.Sent | Should -Be 0
        $global:DiscTest.Deleted | Should -Be 0
        Should -Invoke Invoke-PS5FtpOperation -ModuleName PS5Tools -Times 0
    }

    It 'deletes a stale result file before the send' {
        $global:DiscTest.Stale = $true
        Dismount-PS5Disc -WaitSec 1 | Out-Null
        ($global:DiscTest.Events -join ',') | Should -Be 'delete,send'
    }

    It 'returns Ejected = true on success' {
        $r = Dismount-PS5Disc -WaitSec 1
        $r.Ejected | Should -BeTrue
        $r.Device | Should -Be '/dev/cd0'
    }

    It 'keeps polling past an empty file until the full line arrives' {
        $global:DiscTest.Polls = @('', 'time=1 dev=/dev/cd0 open=0 allow=0 eject=0 result=ejected')
        (Dismount-PS5Disc -WaitSec 5).Ejected | Should -BeTrue
        $global:DiscTest.PollIndex | Should -Be 2
    }

    It 'throws the errno when the eject failed' {
        $global:DiscTest.Polls = @('time=1 dev=/dev/cd0 open=0 allow=0 eject=5 result=failed')
        { Dismount-PS5Disc -WaitSec 1 } | Should -Throw '*eject=5*I/O error*'
    }

    It 'times out with a pointer to the log when no result appears' {
        $global:DiscTest.Polls = @()
        { Dismount-PS5Disc -WaitSec 1 } | Should -Throw "*reported nothing within 1s*disc-eject*"
    }

    It 'bundles an ELF that passes the magic check' {
        $elf = Join-Path $PSScriptRoot '..\PS5Tools\Payloads\disc-eject\disc-eject.elf'
        Test-Path -LiteralPath $elf | Should -BeTrue
        InModuleScope PS5Tools -Parameters @{ Elf = (Resolve-Path $elf).ProviderPath } {
            param($Elf)
            Test-PS5ElfFile -Path $Elf | Should -BeTrue
        }
    }
}
