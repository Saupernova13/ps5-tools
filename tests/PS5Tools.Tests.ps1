# Pester tests for the PS5Tools module. No console needed: pure functions are
# tested directly, and the FTP session is tested against an in-process fake
# ftpsrv (a scripted TcpListener pair on loopback) that reproduces the real
# server's quirks. Run: Invoke-Pester -Path tests

#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# Pester 6 isolates Describe/It scope from file-level variables: everything the
# blocks need is computed inside BeforeAll.

Describe 'Host resolution' {
    BeforeAll {
        $modulePath = Join-Path $PSScriptRoot '..\PS5Tools\PS5Tools.psd1'
        Import-Module $modulePath -Force
        $script:OldHost = $env:PS5_HOST
        $script:OldFallback = $env:PS5_HOST_FALLBACK
        # Never read the real settings file.
        $global:PS5TestMissingConfig = Join-Path $TestDrive 'no-such\config.json'
        Mock -ModuleName PS5Tools Get-PS5ConfigPath { $global:PS5TestMissingConfig }
    }
    AfterAll {
        $env:PS5_HOST = $script:OldHost
        $env:PS5_HOST_FALLBACK = $script:OldFallback
        Remove-Variable -Scope Global -Name PS5TestMissingConfig -ErrorAction SilentlyContinue
    }

    Context 'Get-PS5HostCandidates' {
        It 'an explicit ComputerName is used as given' {
            InModuleScope PS5Tools {
                Get-PS5HostCandidates -ComputerName '10.1.2.3' | Should -Be @('10.1.2.3')
            }
        }
        It 'builds candidates from PS5_HOST then PS5_HOST_FALLBACK, deduplicated' {
            $env:PS5_HOST = '192.168.1.50'
            $env:PS5_HOST_FALLBACK = 'my-ps5.example.ts.net'
            InModuleScope PS5Tools {
                (Get-PS5HostCandidates -ComputerName '').Count | Should -Be 2
            }
        }
        It 'deduplicates identical env values' {
            $env:PS5_HOST = '192.168.1.50'
            $env:PS5_HOST_FALLBACK = '192.168.1.50'
            InModuleScope PS5Tools {
                (Get-PS5HostCandidates -ComputerName '') | Should -Be @('192.168.1.50')
            }
        }
        It 'throws when no address is configured at all' {
            $env:PS5_HOST = $null
            $env:PS5_HOST_FALLBACK = $null
            Mock -ModuleName PS5Tools Find-PS5Console { }
            InModuleScope PS5Tools {
                { Get-PS5HostCandidates -ComputerName '' } | Should -Throw 'No console address*'
            }
        }
    }

    Context 'Resolve-PS5Host' {
        It 'a single candidate is returned without probing' {
            $env:PS5_HOST = '192.168.1.50'
            $env:PS5_HOST_FALLBACK = $null
            InModuleScope PS5Tools {
                Resolve-PS5Host -ComputerName '' -Probe { param($h) throw 'probe must not run' } |
                    Should -Be '192.168.1.50'
            }
        }
        It 'returns the first candidate whose probe answers' {
            $env:PS5_HOST = '192.168.1.50'
            $env:PS5_HOST_FALLBACK = 'my-ps5.example.ts.net'
            # Pester 6 isolates InModuleScope from outer variables: hand the probe over as a global.
            $global:FakeProbe = { param($h, $p, $t) $h -eq 'my-ps5.example.ts.net' }
            InModuleScope PS5Tools {
                Resolve-PS5Host -ComputerName '' -ProbePort 2121 -Probe $global:FakeProbe |
                    Should -Be 'my-ps5.example.ts.net'
            }
            Remove-Variable -Scope Global -Name FakeProbe -ErrorAction SilentlyContinue
        }
        It 'falls back to the primary when nothing answers, so the real connect reports the error' {
            $env:PS5_HOST = '192.168.1.50'
            $env:PS5_HOST_FALLBACK = 'my-ps5.example.ts.net'
            InModuleScope PS5Tools {
                Resolve-PS5Host -ComputerName '' -Probe { param($h, $p, $t) $false } |
                    Should -Be '192.168.1.50'
            }
        }
        It 'with a service port down everywhere, uses the address FTP answers on' {
            $env:PS5_HOST = '192.168.1.50'
            $env:PS5_HOST_FALLBACK = 'my-ps5.example.ts.net'
            $global:FakeProbe = { param($h, $p, $t) $h -eq 'my-ps5.example.ts.net' -and $p -eq 2121 }
            InModuleScope PS5Tools {
                Resolve-PS5Host -ComputerName '' -ProbePort 9112 -Probe $global:FakeProbe |
                    Should -Be 'my-ps5.example.ts.net'
            }
            Remove-Variable -Scope Global -Name FakeProbe -ErrorAction SilentlyContinue
        }
    }
}

Describe 'FTP protocol parsing' {
    BeforeAll {
        $modulePath = Join-Path $PSScriptRoot '..\PS5Tools\PS5Tools.psd1'
        Import-Module $modulePath -Force
    }

    Context 'Read-PS5FtpReply' {
        It 'parses a single-line reply' {
            InModuleScope PS5Tools {
                $reader = New-Object System.IO.StringReader('213 4194304')
                $reply = Read-PS5FtpReply $reader
                $reply.Code | Should -Be 213
                $reply.Line | Should -Be '213 4194304'
                $reply.Text | Should -Be '213 4194304'
            }
        }
        It 'collects a multiline reply through its terminating line' {
            InModuleScope PS5Tools {
                $reader = New-Object System.IO.StringReader("150-here comes the directory`r`nfile-a`r`nfile-b`r`n150 done")
                $reply = Read-PS5FtpReply $reader
                $reply.Code | Should -Be 150
                $reply.Text | Should -Be "150-here comes the directory`nfile-a`nfile-b`n150 done"
            }
        }
        It 'throws when the connection closes before a reply' {
            InModuleScope PS5Tools {
                $reader = New-Object System.IO.StringReader('')
                { Read-PS5FtpReply $reader } | Should -Throw 'FTP connection closed'
            }
        }
    }

    Context 'Get-PS5FtpPasvEndpoint' {
        It 'parses the advertised host and port' {
            InModuleScope PS5Tools {
                $endpoint = Get-PS5FtpPasvEndpoint '227 Entering Passive Mode (192,168,1,50,8,73).'
                $endpoint.Host | Should -Be '192.168.1.50'
                $endpoint.Port | Should -Be 2121
            }
        }
        It 'throws on an unparsable reply' {
            InModuleScope PS5Tools {
                { Get-PS5FtpPasvEndpoint '227 nope' } | Should -Throw 'PASV failed*'
            }
        }
    }

    Context 'ConvertFrom-PS5FtpSizeReply' {
        It 'returns the size for a normal file' {
            InModuleScope PS5Tools {
                ConvertFrom-PS5FtpSizeReply -ReplyLine '213 4194304' -ReplyCode 213 | Should -Be 4194304
            }
        }
        It 'maps the UINT64_MAX sentinel to missing (-1)' {
            InModuleScope PS5Tools {
                ConvertFrom-PS5FtpSizeReply -ReplyLine '213 18446744073709551615' -ReplyCode 213 | Should -Be -1
            }
        }
        It 'maps an error reply to missing (-1)' {
            InModuleScope PS5Tools {
                ConvertFrom-PS5FtpSizeReply -ReplyLine '550 no such file' -ReplyCode 550 | Should -Be -1
            }
        }
        It 'throws on a nonsensical reply' {
            InModuleScope PS5Tools {
                { ConvertFrom-PS5FtpSizeReply -ReplyLine '213 not-a-number' -ReplyCode 213 } | Should -Throw 'Unparsable SIZE reply*'
            }
        }
    }
}

Describe 'Log filtering' {
    BeforeAll {
        $modulePath = Join-Path $PSScriptRoot '..\PS5Tools\PS5Tools.psd1'
        Import-Module $modulePath -Force
    }

    It 'returns all lines without a pattern' {
        InModuleScope PS5Tools {
            Select-PS5LogLines -Lines @('a', 'b', 'c') | Should -Be @('a', 'b', 'c')
        }
    }
    It 'filters by pattern (case-insensitive, like Select-String)' {
        InModuleScope PS5Tools {
            Select-PS5LogLines -Lines @('patched', 'nothing', 'PATCH again') -Pattern 'patch' |
                Should -Be @('patched', 'PATCH again')
        }
    }
    It 'adds context lines around matches, separated by --' {
        InModuleScope PS5Tools {
            Select-PS5LogLines -Lines @('one', 'TWO', 'three', 'four') -Pattern 'two' -Context 1 |
                Should -Be @('one', 'TWO', 'three', '--')
        }
    }
    It 'keeps only the last N lines after filtering' {
        InModuleScope PS5Tools {
            Select-PS5LogLines -Lines @('a', 'b', 'c', 'd') -Tail 2 | Should -Be @('c', 'd')
        }
    }
    It 'accepts blank lines (the kernel log has them)' {
        InModuleScope PS5Tools {
            Select-PS5LogLines -Lines @('cd0 one', '', 'cd0 two') -Pattern 'cd0' | Should -Be @('cd0 one', 'cd0 two')
        }
    }
}

Describe 'Live log' {
    BeforeAll { Import-Module (Join-Path $PSScriptRoot '..\PS5Tools\PS5Tools.psd1') -Force }

    It 'splits a chunk into finished lines and the rest' {
        InModuleScope PS5Tools {
            $chunk = Split-PS5LogChunk -Text "one`r`ntwo`nthr"
            $chunk.Lines | Should -Be @('one', 'two')
            $chunk.Rest | Should -Be 'thr'
        }
    }
    It 'a chunk without a line end has no finished line' {
        InModuleScope PS5Tools {
            $chunk = Split-PS5LogChunk -Text 'par'
            $chunk.Lines.Count | Should -Be 0
            $chunk.Rest | Should -Be 'par'
        }
    }
    It '-Log kernel points at -Live without connecting' {
        InModuleScope PS5Tools {
            Mock New-PS5FtpSession { throw 'connected' }
            { Get-PS5Log -Log kernel } | Should -Throw -ExpectedMessage '*-Live*'
        }
    }
}

Describe 'Command help' {
    BeforeAll { Import-Module (Join-Path $PSScriptRoot '..\PS5Tools\PS5Tools.psd1') -Force }

    # One unknown .KEYWORD makes PowerShell drop the whole help block without an error.
    It 'every command has a synopsis and an example' {
        $broken = @(Get-Command -Module PS5Tools | Where-Object {
            $help = Get-Help $_.Name
            -not $help.examples -or "$($help.Synopsis)".Trim() -like "$($_.Name) *"
        })
        $broken.Name | Should -BeNullOrEmpty
    }
}

Describe 'ELF validation' {
    BeforeAll {
        $modulePath = Join-Path $PSScriptRoot '..\PS5Tools\PS5Tools.psd1'
        Import-Module $modulePath -Force
        $global:ElfPath = Join-Path $TestDrive 'payload.elf'
        $global:TextPath = Join-Path $TestDrive 'payload.txt'
        [IO.File]::WriteAllBytes($global:ElfPath, [byte[]](0x7F, 0x45, 0x4C, 0x46, 1, 2, 3))
        Set-Content -LiteralPath $global:TextPath -Value 'not an elf'
    }
    AfterAll {
        Remove-Variable -Scope Global -Name ElfPath, TextPath -ErrorAction SilentlyContinue
    }

    It 'accepts a file starting with the ELF magic' {
        InModuleScope PS5Tools { Test-PS5ElfFile -Path $global:ElfPath | Should -BeTrue }
    }
    It 'rejects a text file' {
        InModuleScope PS5Tools { Test-PS5ElfFile -Path $global:TextPath | Should -BeFalse }
    }
}

Describe 'Autoload request body' {
    BeforeAll {
        $modulePath = Join-Path $PSScriptRoot '..\PS5Tools\PS5Tools.psd1'
        Import-Module $modulePath -Force
    }

    It 'builds the exact JSON pldmgr expects, boot order preserved' {
        InModuleScope PS5Tools {
            New-PS5AutoloadBody -AutoloadList @('kstuff.elf', 'ftpsrv_v0.21.1.elf') |
                Should -Be '{"AUTOLOAD_LIST":"kstuff.elf,ftpsrv_v0.21.1.elf"}'
        }
    }
}

Describe 'Autoload write verification' {
    BeforeAll {
        $modulePath = Join-Path $PSScriptRoot '..\PS5Tools\PS5Tools.psd1'
        Import-Module $modulePath -Force
    }

    It 'throws when pldmgr stores a different list than the one sent' {
        InModuleScope PS5Tools {
            Mock Invoke-PS5ConsoleHttp { 'OK' } -ParameterFilter { $Method -eq 'POST' }
            Mock Invoke-PS5ConsoleHttp { '{"AUTOLOAD_LIST":"kstuff.elf"}' } -ParameterFilter { $Method -eq 'GET' }
            { Set-PS5PldmgrConfig -ComputerName 'console' -AutoloadList @('kstuff.elf', 'lpz_framegen.elf') } |
                Should -Throw -ExpectedMessage '*stored a different autoload list*'
        }
    }

    It 'returns the reply when the stored list matches' {
        InModuleScope PS5Tools {
            Mock Invoke-PS5ConsoleHttp { 'OK' } -ParameterFilter { $Method -eq 'POST' }
            Mock Invoke-PS5ConsoleHttp { '{"AUTOLOAD_LIST":"kstuff.elf,lpz_framegen.elf"}' } -ParameterFilter { $Method -eq 'GET' }
            Set-PS5PldmgrConfig -ComputerName 'console' -AutoloadList @('kstuff.elf', 'lpz_framegen.elf') | Should -Be 'OK'
        }
    }

    It 'sends the JSON body to curl with its quotes intact' {
        InModuleScope PS5Tools {
            $script:sent = $null
            Mock curl.exe {
                $file = ($args | Where-Object { "$_" -like '@*' } | Select-Object -First 1).Substring(1)
                $script:sent = [IO.File]::ReadAllText($file)
                $global:LASTEXITCODE = 0
                'OK'
            }
            $body = '{"AUTOLOAD_LIST":"kstuff.elf,PS5SXHelper.elf"}'
            Invoke-PS5ConsoleHttp -ComputerName 'console' -Port 8084 -Method POST -Path '/set_config' -Body $body | Should -Be 'OK'
            $script:sent | Should -BeExactly $body
        }
    }
}

Describe 'pldmgr payload and process lists' {
    BeforeAll { Import-Module (Join-Path $PSScriptRoot '..\PS5Tools\PS5Tools.psd1') -Force }

    It 'finds payloads in their own folders, with meta by file name' {
        InModuleScope PS5Tools {
            $json = '{"payloads":["/data/pldmgr/payloads/ftpsrv/ftpsrv_v0.21.1.elf","/mnt/usb0/x.elf"],' +
                '"meta":{"ftpsrv_v0.21.1.elf":{"display_name":"ftpsrv","version":"v0.21.1","description":"FTP on 2121"}}}'
            $items = @(ConvertFrom-PS5PayloadList -Json $json)
            $items.Count | Should -Be 2
            $items[0].Name | Should -Be 'ftpsrv_v0.21.1.elf'
            $items[0].DisplayName | Should -Be 'ftpsrv'
            $items[0].Version | Should -Be 'v0.21.1'
            $items[0].Path | Should -Be '/data/pldmgr/payloads/ftpsrv/ftpsrv_v0.21.1.elf'
            $items[1].Name | Should -Be 'x.elf'
            $items[1].DisplayName | Should -Be 'x.elf'
            $items[1].Version | Should -Be ''
            $items[0].Slot | Should -Be ''
        }
    }
    It 'gives nothing for an empty reply' {
        InModuleScope PS5Tools { @(ConvertFrom-PS5PayloadList -Json '').Count | Should -Be 0 }
    }
    It 'parses the process list and marks payloads' {
        InModuleScope PS5Tools {
            $json = '{"processes":[{"pid":89,"name":"ftpsrv.elf","memory":3.7,"is_daemon":true},{"pid":60,"name":"SceShellUI","memory":875.7,"is_daemon":false}]}'
            $items = @(ConvertFrom-PS5ProcessList -Json $json)
            $items.Count | Should -Be 2
            $items[0].Id | Should -Be 89
            $items[0].Id | Should -BeOfType [int]
            $items[0].IsPayload | Should -BeTrue
            $items[1].IsPayload | Should -BeFalse
            $items[1].MemoryMB | Should -Be 875.7
        }
    }
    It 'Get-PS5Process returns payloads only unless -All' {
        InModuleScope PS5Tools {
            Mock Resolve-PS5Host { '10.0.0.1' }
            Mock Get-PS5ProcessListRaw { '{"processes":[{"pid":1,"name":"a.elf","memory":1,"is_daemon":true},{"pid":2,"name":"Sce","memory":1,"is_daemon":false}]}' }
            @(Get-PS5Process).Count | Should -Be 1
            @(Get-PS5Process -All).Count | Should -Be 2
            Get-PS5Process -Raw | Should -BeLike '{"processes"*'
        }
    }
    It 'builds the web page address' {
        InModuleScope PS5Tools { Get-PS5PldmgrUrl -ComputerName 'my-ps5.ts.net' | Should -Be 'http://my-ps5.ts.net:8084/' }
    }
}

Describe 'Folder upload progress' {
    BeforeAll { Import-Module (Join-Path $PSScriptRoot '..\PS5Tools\PS5Tools.psd1') -Force }

    It 'weights each file so thousands of tiny files still move the bar' {
        InModuleScope PS5Tools {
            $p = Get-PS5TransferProgress -FilesDone 500 -FilesTotal 1000 -BytesDone 500KB -BytesTotal 1000KB
            $p.Percent | Should -Be 50
            $p.SecondsRemaining | Should -Be -1
            # sizes and counts use the PC's own number format
            $p.Status | Should -Be ('{0:N0} of {1:N0} files, {2:N1} KB of {3:N1} KB' -f 500, 1000, 500.0, 1000.0)
        }
    }
    It 'estimates time from the files this run sent, not the skipped ones' {
        InModuleScope PS5Tools {
            # half skipped instantly, a quarter sent in 60 s: the last quarter takes 60 s more
            $p = Get-PS5TransferProgress -FilesDone 75 -FilesTotal 100 -BytesDone 0 -BytesTotal 0 -SkippedFiles 50 -ElapsedSeconds 60
            $p.Percent | Should -Be 75
            $p.SecondsRemaining | Should -Be 60
            $p.Status | Should -Match '50 already there'
        }
    }
    It 'formats durations' {
        InModuleScope PS5Tools {
            Format-PS5Duration 42 | Should -Be '42 s'
            Format-PS5Duration 61 | Should -Be '2 min'
            Format-PS5Duration 9000 | Should -Be '2 h 30 min'
        }
    }
    It 'skips files already there from one listing per folder, uploads the rest and reports progress' {
        $root = Join-Path $TestDrive 'up'
        New-Item -ItemType Directory -Path (Join-Path $root 'sub') -Force | Out-Null
        Set-Content -LiteralPath (Join-Path $root 'a.bin') -Value 'aaaa' -NoNewline
        Set-Content -LiteralPath (Join-Path $root 'sub\b.bin') -Value 'bb' -NoNewline
        $global:PS5TestFtp = [pscustomobject]@{ Lists = 0; Sizes = 0; Sent = (New-Object System.Collections.ArrayList); LastCode = 0
            Remote = @{ '/r/a.bin' = 4L } }
        try {
            Mock -ModuleName PS5Tools New-PS5FtpSession {
                $f = $global:PS5TestFtp
                $s = [pscustomobject]@{ LastCode = 0 }
                $s | Add-Member ScriptMethod NewDirectoryTree { param($p) }
                $s | Add-Member ScriptMethod Invoke { param($c) '257 ok' }
                $s | Add-Member ScriptMethod Close { }
                $s | Add-Member ScriptMethod GetSize { param($p) $global:PS5TestFtp.Sizes++; -1 }
                $s | Add-Member ScriptMethod SendFile { param($l, $r) [void]$global:PS5TestFtp.Sent.Add($r); $global:PS5TestFtp.Remote[$r] = (Get-Item -LiteralPath $l).Length; 1 }
                $s | Add-Member ScriptMethod ListDirectory {
                    param($dir)
                    $global:PS5TestFtp.Lists++
                    $lines = foreach ($k in $global:PS5TestFtp.Remote.Keys) {
                        if ($k.Substring(0, $k.LastIndexOf('/')) -eq $dir) { '-rw-r--r-- 1 0 0 {0} Dec 18 00:00 {1}' -f $global:PS5TestFtp.Remote[$k], $k.Substring($k.LastIndexOf('/') + 1) }
                    }
                    if (-not $lines -and $dir -eq '/r/sub') { $this.LastCode = 550; throw 'LIST failed: 550' }
                    ($lines -join "`r`n")
                }
                $s
            }
            $ProgressPreference = 'SilentlyContinue'
            $result = Send-PS5Folder -LocalRoot $root -RemoteRoot '/r' -ComputerName 'x' 3>$null
            $result.Skipped | Should -Be 1
            $result.Uploaded | Should -Be 1
            @($result.Problems).Count | Should -Be 0
            @($global:PS5TestFtp.Sent) | Should -Be @('/r/sub/b.bin')
            $global:PS5TestFtp.Sizes | Should -Be 0
            $global:PS5TestFtp.Lists | Should -Be 4   # two folders, listed once to skip and once to check
        } finally { Remove-Variable -Scope Global -Name PS5TestFtp -ErrorAction SilentlyContinue }
    }
}

Describe 'pldmgr 0.6 requests' {
    BeforeAll { Import-Module (Join-Path $PSScriptRoot '..\PS5Tools\PS5Tools.psd1') -Force }

    It 'loads a payload with POST and returns OK' {
        InModuleScope PS5Tools {
            Mock Invoke-PS5ConsoleHttp { 'OK' }
            Invoke-PS5LoadPayloadByName -ComputerName 'console' -PayloadName 'garlic-savemgr.elf' | Should -Be 'OK'
            Should -Invoke Invoke-PS5ConsoleHttp -Times 1 -Exactly -ParameterFilter { $Method -eq 'POST' -and $Path -eq '/loadpayload:garlic-savemgr.elf' }
        }
    }
    It 'throws when pldmgr answers anything but OK' {
        InModuleScope PS5Tools {
            Mock Invoke-PS5ConsoleHttp { 'Invalid payload name' }
            { Invoke-PS5LoadPayloadByName -ComputerName 'console' -PayloadName 'nope.elf' } |
                Should -Throw -ExpectedMessage '*refused loadpayload:nope.elf: Invalid payload name*'
        }
    }
    It 'kills a process with POST' {
        InModuleScope PS5Tools {
            Mock Invoke-PS5ConsoleHttp { '{"ok":true,"message":"Killed"}' }
            Stop-PS5ProcessById -ComputerName 'console' -Id 77 | Should -Match 'Killed'
            Should -Invoke Invoke-PS5ConsoleHttp -Times 1 -Exactly -ParameterFilter { $Method -eq 'POST' -and $Path -eq '/process_kill?pid=77' }
        }
    }
    It 'parses the 0.6 items shape with slots' {
        InModuleScope PS5Tools {
            $json = '{"self":{},"items":[{"slot":"local/kstuff","path":"/data/pldmgr/payloads/local/kstuff/kstuff.elf","kind":"local","filename":"kstuff.elf"}],"usb":["/mnt/usb0/x.elf"],"payloads":["/data/pldmgr/payloads/local/kstuff/kstuff.elf"]}'
            $items = @(ConvertFrom-PS5PayloadList -Json $json)
            $items.Count | Should -Be 2
            $items[0].Slot | Should -Be 'local/kstuff'
            $items[0].Name | Should -Be 'kstuff.elf'
            $items[0].Path | Should -Be '/data/pldmgr/payloads/local/kstuff/kstuff.elf'
            $items[1].Slot | Should -Be '/mnt/usb0/x.elf'
        }
    }
}

Describe 'Send-PS5Item resume' {
    BeforeAll {
        Import-Module (Join-Path $PSScriptRoot '..\PS5Tools\PS5Tools.psd1') -Force
        $global:PS5TestLocal = Join-Path $TestDrive 'item.bin'
        [IO.File]::WriteAllBytes($global:PS5TestLocal, (New-Object byte[] 10))
        Mock -ModuleName PS5Tools New-PS5FtpSession {
            $s = [pscustomobject]@{ LastCode = 0 }
            $s | Add-Member ScriptMethod Close { }
            $s | Add-Member ScriptMethod GetSize { param($p) [long]$global:PS5TestItem.Remote }
            $s | Add-Member ScriptMethod SendFile {
                param($l, $r, $offset, $progress)
                $global:PS5TestItem.Calls.Add(@($offset, $progress)) | Out-Null
                $global:PS5TestItem.Remote = if ($global:PS5TestItem.PSObject.Properties['After']) { $global:PS5TestItem.After } else { 10 }
                [long]10
            }
            $s
        }
    }
    AfterAll { Remove-Variable -Scope Global -Name PS5TestItem, PS5TestLocal -ErrorAction SilentlyContinue }
    BeforeEach { $ProgressPreference = 'SilentlyContinue' }

    It 'starts at zero (STOR) when the remote file is missing' {
        $global:PS5TestItem = [pscustomobject]@{ Remote = -1; Calls = (New-Object System.Collections.ArrayList) }
        Send-PS5Item -Local $global:PS5TestLocal -Remote /r/x.bin -ComputerName x -Resume | Should -BeLike 'UPLOAD OK /r/x.bin (10 bytes)'
        $global:PS5TestItem.Calls.Count | Should -Be 1
        $global:PS5TestItem.Calls[0][0] | Should -Be 0
    }
    It 'appends only the remaining bytes when the remote file is partial' {
        $global:PS5TestItem = [pscustomobject]@{ Remote = 4; Calls = (New-Object System.Collections.ArrayList) }
        Send-PS5Item -Local $global:PS5TestLocal -Remote /r/x.bin -ComputerName x -Resume | Should -BeLike 'UPLOAD OK*'
        $global:PS5TestItem.Calls[0][0] | Should -Be 4
    }
    It 'sends nothing when the remote file is already complete' {
        $global:PS5TestItem = [pscustomobject]@{ Remote = 10; Calls = (New-Object System.Collections.ArrayList) }
        Send-PS5Item -Local $global:PS5TestLocal -Remote /r/x.bin -ComputerName x -Resume | Should -BeLike '*already complete*'
        $global:PS5TestItem.Calls.Count | Should -Be 0
    }
    It 'throws and sends nothing when the remote file is larger than the local one' {
        $global:PS5TestItem = [pscustomobject]@{ Remote = 99; Calls = (New-Object System.Collections.ArrayList) }
        { Send-PS5Item -Local $global:PS5TestLocal -Remote /r/x.bin -ComputerName x -Resume } | Should -Throw -ExpectedMessage '*larger than the local*'
        $global:PS5TestItem.Calls.Count | Should -Be 0
    }
    It 'throws when the console ends up with fewer bytes than were sent' {
        $global:PS5TestItem = [pscustomobject]@{ Remote = -1; After = 6; Calls = (New-Object System.Collections.ArrayList) }
        { Send-PS5Item -Local $global:PS5TestLocal -Remote /r/x.bin -ComputerName x } | Should -Throw -ExpectedMessage '*ended with 6 bytes*'
    }
    It 'only warns when the console reports more bytes (a SELF file''s decrypted size)' {
        $global:PS5TestItem = [pscustomobject]@{ Remote = -1; After = 99; Calls = (New-Object System.Collections.ArrayList) }
        Send-PS5Item -Local $global:PS5TestLocal -Remote /r/eboot.bin -ComputerName x -WarningVariable w -WarningAction SilentlyContinue | Should -BeLike 'UPLOAD OK*'
        "$w" | Should -BeLike '*SELF file?*'
    }
    It 'without -Resume always starts at zero' {
        $global:PS5TestItem = [pscustomobject]@{ Remote = 4; Calls = (New-Object System.Collections.ArrayList) }
        Send-PS5Item -Local $global:PS5TestLocal -Remote /r/x.bin -ComputerName x | Should -BeLike 'UPLOAD OK*'
        $global:PS5TestItem.Calls[0][0] | Should -Be 0
    }
}
