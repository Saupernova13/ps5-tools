# Pester tests for Expand-PS5Nsz. No console needed: the elfldr send, the process
# list and the FTP session are mocked with -ModuleName, and the status parser is
# tested as a pure function. The payload has its own tests: make check in its folder.
# Run: Invoke-Pester -Path tests\PS5Nsz.Tests.ps1

#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

Describe 'Unpack status parsing' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\PS5Tools\PS5Tools.psd1') -Force
    }

    It 'parses a final line with sizes above 4 GB' {
        InModuleScope PS5Tools {
            $s = ConvertFrom-PS5NszStatus -Text "job=ab12 state=done read=11607412942 total=11607412942 files=6 verified=4 size=14228931920 error=`n"
            $s.JobId | Should -Be 'ab12'
            $s.State | Should -Be 'done'
            $s.Read | Should -Be 11607412942
            $s.Files | Should -Be 6
            $s.Verified | Should -Be 4
            $s.Size | Should -Be 14228931920
            $s.Error | Should -Be ''
        }
    }

    It 'keeps the whole error sentence' {
        InModuleScope PS5Tools {
            $s = ConvertFrom-PS5NszStatus -Text "job=ab12 state=failed read=5 total=9 files=0 verified=0 size=0 error=the compressed data is damaged`n"
            $s.State | Should -Be 'failed'
            $s.Error | Should -Be 'the compressed data is damaged'
        }
    }

    It 'throws on empty text, on another file and on a line that is still being written' {
        InModuleScope PS5Tools {
            { ConvertFrom-PS5NszStatus -Text '' } | Should -Throw
            { ConvertFrom-PS5NszStatus -Text "hello`n" } | Should -Throw
            { ConvertFrom-PS5NszStatus -Text 'job=ab12 state=failed read=5 total=9 files=0 verified=0 size=0 error=the comp' } | Should -Throw
        }
    }
}

Describe 'Expand-PS5Nsz' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\PS5Tools\PS5Tools.psd1') -Force

        # {0} becomes the id of the job that the command wrote
        $script:Running = "job={0} state=running read=50 total=100 files=0 verified=0 size=0 error=`n"
        $script:Done = "job={0} state=done read=100 total=100 files=6 verified=4 size=200 error=`n"
    }

    BeforeEach {
        # Mock bodies run in the module scope, so shared state lives in a global.
        # Each poll takes the next status; the last one stays.
        $global:NszTest = @{
            Processes = '{"processes":[{"pid":1,"name":"kstuff.elf","memory":1,"is_daemon":true}]}'
            Sizes     = @{ '/data/games/A Game.nsz' = 100 }
            Statuses  = @($script:Running, $script:Done)
            Polls     = 0
            Job       = $null
            Sent      = 0
            JobAtSend = $null
            Unpacked  = 200
        }
        Mock Resolve-PS5Host -ModuleName PS5Tools { '192.0.2.10' }
        Mock Get-PS5ProcessListRaw -ModuleName PS5Tools { $global:NszTest.Processes }
        Mock Start-Sleep -ModuleName PS5Tools { }
        Mock Write-Progress -ModuleName PS5Tools { }
        Mock Invoke-PS5ElfSend -ModuleName PS5Tools {
            $global:NszTest.Sent++
            $global:NszTest.JobAtSend = $global:NszTest.Job
            $global:NszTest.Sizes[($global:NszTest.Job -split "`n")[2]] = $global:NszTest.Unpacked
            100
        }
        Mock Invoke-PS5FtpOperation -ModuleName PS5Tools {
            $session = [pscustomobject]@{}
            $session | Add-Member -MemberType ScriptMethod -Name GetSize -Value {
                param($path)
                if ($path -eq '/data/nsz-unpack.txt') { return 1 }
                if ($global:NszTest.Sizes.ContainsKey($path)) { return $global:NszTest.Sizes[$path] }
                return -1
            }
            $session | Add-Member -MemberType ScriptMethod -Name SendFile -Value {
                param($local, $remote)
                if ($remote -ne '/data/nsz-unpack.job') { throw "unexpected upload: $remote" }
                $global:NszTest.Job = [System.IO.File]::ReadAllText($local)
                [long]1
            }
            $session | Add-Member -MemberType ScriptMethod -Name ReceiveFile -Value {
                param($remote, $local)
                $status = $global:NszTest.Statuses[[math]::Min($global:NszTest.Polls++, $global:NszTest.Statuses.Count - 1)]
                if ($status -eq 'dropped') { throw 'FTP connection closed' }
                [System.IO.File]::WriteAllText($local, $status.Replace('{0}', ($global:NszTest.Job -split "`n")[0]))
                [long]1
            }
            & $Operation $session
        }
    }

    AfterAll { Remove-Variable -Name NszTest -Scope Global -ErrorAction SilentlyContinue }

    It 'writes the job, sends the payload and returns what was unpacked' {
        $r = Expand-PS5Nsz -Remote '/data/games/A Game.nsz'
        $global:NszTest.JobAtSend | Should -Match "\A[0-9a-f]{32}\n/data/games/A Game\.nsz\n/data/games/A Game\.nsp\n\z"
        $r.Destination | Should -Be '/data/games/A Game.nsp'
        $r.Files | Should -Be 6
        $r.Verified | Should -Be 4
        $r.Size | Should -Be 200
    }

    It 'unpacks to the path given with -To' {
        (Expand-PS5Nsz -Remote '/data/games/A Game.nsz' -To '/data/roms/B.nsp').Destination | Should -Be '/data/roms/B.nsp'
        $global:NszTest.Job | Should -Match "/data/roms/B\.nsp\n\z"
    }

    It 'refuses paths that are not an .nsz and an .nsp' {
        { Expand-PS5Nsz -Remote '/data/games/A Game.nsp' } | Should -Throw '*path of an .nsz file*'
        { Expand-PS5Nsz -Remote 'A Game.nsz' } | Should -Throw '*path of an .nsz file*'
        { Expand-PS5Nsz -Remote '/data/games/A Game.nsz' -To '/data/roms/' } | Should -Throw '*path of an .nsp file*'
        $global:NszTest.Sent | Should -Be 0
    }

    It 'refuses a source that is not there' {
        { Expand-PS5Nsz -Remote '/data/games/Other.nsz' } | Should -Throw '*Not found on the console*'
        $global:NszTest.Sent | Should -Be 0
    }

    It 'never replaces an .nsp that is already there' {
        $global:NszTest.Sizes['/data/games/A Game.nsp'] = 7
        { Expand-PS5Nsz -Remote '/data/games/A Game.nsz' -Force } | Should -Throw '*Already on the console*'
        $global:NszTest.Sent | Should -Be 0
    }

    It 'refuses while a title is running, unless forced' {
        $global:NszTest.Processes = '{"processes":[{"pid":9,"name":"eboot.bin","memory":1,"is_daemon":false}]}'
        { Expand-PS5Nsz -Remote '/data/games/A Game.nsz' } | Should -Throw '*title is running*'
        $global:NszTest.Sent | Should -Be 0
        { Expand-PS5Nsz -Remote '/data/games/A Game.nsz' -Force } | Should -Not -Throw
        $global:NszTest.Sent | Should -Be 1
    }

    It '-WhatIf writes no job and sends nothing' {
        Expand-PS5Nsz -Remote '/data/games/A Game.nsz' -WhatIf
        $global:NszTest.Job | Should -BeNullOrEmpty
        $global:NszTest.Sent | Should -Be 0
    }

    It 'ignores the result of an older run, dropped polls and half a line' {
        $old = "job=old state=done read=9 total=9 files=1 verified=1 size=1 error=`n"
        $global:NszTest.Statuses = @($old, 'dropped', '', $script:Running.TrimEnd("`n"), $script:Running, $script:Done)
        (Expand-PS5Nsz -Remote '/data/games/A Game.nsz').Files | Should -Be 6
        $global:NszTest.Polls | Should -Be 6
    }

    It 'throws what the console reports as wrong' {
        $global:NszTest.Statuses = @("job={0} state=failed read=50 total=100 files=0 verified=0 size=0 error=the compressed data is damaged`n")
        { Expand-PS5Nsz -Remote '/data/games/A Game.nsz' } | Should -Throw '*A Game.nsz: the compressed data is damaged'
    }

    It 'throws when the .nsp on the console has another size than reported' {
        $global:NszTest.Unpacked = 199
        { Expand-PS5Nsz -Remote '/data/games/A Game.nsz' } | Should -Throw '*199 bytes on the console, expected 200*'
    }

    It 'says so when the console is busy with another file' {
        $global:NszTest.Statuses = @(
            "job=other state=running read=10 total=100 files=0 verified=0 size=0 error=`n"
            "job=other state=running read=20 total=100 files=0 verified=0 size=0 error=`n"
        )
        { Expand-PS5Nsz -Remote '/data/games/A Game.nsz' } | Should -Throw '*still unpacking another file*'
    }

    It 'gives up with a pointer to the log when there is no progress' {
        $global:NszTest.Statuses = @($script:Running)
        { Expand-PS5Nsz -Remote '/data/games/A Game.nsz' -StallSec 1 } | Should -Throw "*no progress for 1s*nsz-unpack*"
    }

    It 'bundles an ELF that passes the magic check' {
        $elf = Join-Path $PSScriptRoot '..\PS5Tools\Payloads\nsz-unpack\nsz-unpack.elf'
        InModuleScope PS5Tools -Parameters @{ Elf = (Resolve-Path $elf).ProviderPath } {
            param($Elf)
            Test-PS5ElfFile -Path $Elf | Should -BeTrue
        }
    }
}
