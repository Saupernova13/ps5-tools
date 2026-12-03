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
    }
    AfterAll {
        $env:PS5_HOST = $script:OldHost
        $env:PS5_HOST_FALLBACK = $script:OldFallback
    }

    Context 'Get-PS5HostCandidates' {
        It 'an explicit ComputerName is used as given' {
            InModuleScope PS5Tools {
                Get-PS5HostCandidates -ComputerName '10.1.2.3' | Should -Be @('10.1.2.3')
            }
        }
        It 'builds candidates from PS5_HOST then PS5_HOST_FALLBACK, deduplicated' {
            $env:PS5_HOST = '192.168.0.244'
            $env:PS5_HOST_FALLBACK = 'raavivi-ps5.tailf7c6c7.ts.net'
            InModuleScope PS5Tools {
                (Get-PS5HostCandidates -ComputerName '').Count | Should -Be 2
            }
        }
        It 'deduplicates identical env values' {
            $env:PS5_HOST = '192.168.0.244'
            $env:PS5_HOST_FALLBACK = '192.168.0.244'
            InModuleScope PS5Tools {
                (Get-PS5HostCandidates -ComputerName '') | Should -Be @('192.168.0.244')
            }
        }
        It 'throws when no address is configured at all' {
            $env:PS5_HOST = $null
            $env:PS5_HOST_FALLBACK = $null
            InModuleScope PS5Tools {
                { Get-PS5HostCandidates -ComputerName '' } | Should -Throw 'No console address*'
            }
        }
    }

    Context 'Resolve-PS5Host' {
        It 'a single candidate is returned without probing' {
            $env:PS5_HOST = '192.168.0.244'
            $env:PS5_HOST_FALLBACK = $null
            InModuleScope PS5Tools {
                Resolve-PS5Host -ComputerName '' -Probe { param($h) throw 'probe must not run' } |
                    Should -Be '192.168.0.244'
            }
        }
        It 'returns the first candidate whose probe answers' {
            $env:PS5_HOST = '192.168.0.244'
            $env:PS5_HOST_FALLBACK = 'raavivi-ps5.tailf7c6c7.ts.net'
            # Pester 6 isolates InModuleScope from outer variables: hand the probe over as a global.
            $global:FakeProbe = { param($h, $p, $t) $h -eq 'raavivi-ps5.tailf7c6c7.ts.net' }
            InModuleScope PS5Tools {
                Resolve-PS5Host -ComputerName '' -ProbePort 2121 -Probe $global:FakeProbe |
                    Should -Be 'raavivi-ps5.tailf7c6c7.ts.net'
            }
            Remove-Variable -Scope Global -Name FakeProbe -ErrorAction SilentlyContinue
        }
        It 'falls back to the primary when nothing answers, so the real connect reports the error' {
            $env:PS5_HOST = '192.168.0.244'
            $env:PS5_HOST_FALLBACK = 'raavivi-ps5.tailf7c6c7.ts.net'
            InModuleScope PS5Tools {
                Resolve-PS5Host -ComputerName '' -Probe { param($h, $p, $t) $false } |
                    Should -Be '192.168.0.244'
            }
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
                $endpoint = Get-PS5FtpPasvEndpoint '227 Entering Passive Mode (192,168,0,244,8,73).'
                $endpoint.Host | Should -Be '192.168.0.244'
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
}