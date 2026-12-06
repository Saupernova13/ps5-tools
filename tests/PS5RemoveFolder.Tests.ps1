# Pester tests for Remove-PS5Folder, against a scripted fake ftpsrv.
#
# The double serves a two-level tree and records every DELE/RMD it receives, so
# the tests can assert the order (children before parents) and that a refused
# RMD is reported instead of aborting the run. No console needed.
#
# Run: Invoke-Pester -Path tests\PS5RemoveFolder.Tests.ps1

#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

Describe 'Remove-PS5Folder' {
    BeforeAll {
        $modulePath = Join-Path $PSScriptRoot '..\PS5Tools\PS5Tools.psd1'
        Import-Module $modulePath -Force

        $fakeServer = {
            param($ControlPort, $DataPort, $CommandLogPath, $StopFilePath)

            $controlListener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $ControlPort)
            $dataListener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $DataPort)
            $controlListener.Start()
            $dataListener.Start()
            Set-Content -LiteralPath $CommandLogPath -Value ''

            $listing = @{
                '/data/tree'     = "total 2`r`ndrwxr-xr-x 2 0 0 65536 Oct 18 14:02 sub`r`n-rw-rw-rw- 1 0 0 12 Oct 18 14:02 a.txt"
                '/data/tree/sub' = "total 1`r`n-rw-rw-rw- 1 0 0 12 Oct 18 14:02 b.txt"
                '/data/badtree'  = "total 1`r`n-rw-rw-rw- 1 0 0 5 Oct 18 14:02 x.txt"
            }

            try {
                while ($true) {
                    $pending = $controlListener.BeginAcceptTcpClient($null, $null)
                    if (-not $pending.AsyncWaitHandle.WaitOne(250)) {
                        if (Test-Path -LiteralPath $StopFilePath) { break }
                        continue
                    }
                    $client = $controlListener.EndAcceptTcpClient($pending)
                    try {
                        $stream = $client.GetStream()
                        $reader = New-Object System.IO.StreamReader($stream)
                        $writer = New-Object System.IO.StreamWriter($stream)
                        $writer.AutoFlush = $true
                        $writer.NewLine = "`r`n"
                        $writer.WriteLine('220 ftpsrv-double ready')

                        while ($true) {
                            $line = $reader.ReadLine()
                            if ($null -eq $line) { break }

                            if ($line -eq 'QUIT') { $writer.WriteLine('221 bye'); continue }
                            if ($line -match '^USER ') { $writer.WriteLine('230 logged in'); continue }
                            if ($line -match '^TYPE ') { $writer.WriteLine('200 ok'); continue }
                            if ($line -eq 'PASV') {
                                # [int] casts ROUND in PowerShell: floor first
                                $p1 = [int][math]::Floor($DataPort / 256); $p2 = $DataPort % 256
                                $writer.WriteLine("227 Entering Passive Mode (127,0,0,1,$p1,$p2)")
                                continue
                            }
                            if ($line -match '^CWD ') {
                                $target = $line.Substring(4)
                                if ($target -eq '/') { $writer.WriteLine('250 cwd ok'); continue }
                                # only the trees the tests use exist
                                if ($listing.ContainsKey($target)) { $writer.WriteLine('250 cwd ok') }
                                else { $writer.WriteLine('550 no such directory') }
                                continue
                            }
                            if ($line -match '^LIST ') {
                                $target = $line.Substring(5)
                                if (-not $listing.ContainsKey($target)) { $writer.WriteLine('550 no such directory'); continue }
                                $writer.WriteLine('150 opening BINARY connection')
                                $data = $dataListener.AcceptTcpClient()
                                try {
                                    $payload = [System.Text.Encoding]::ASCII.GetBytes($listing[$target])
                                    $data.GetStream().Write($payload, 0, $payload.Length)
                                } finally { try { $data.Close() } catch { } }
                                $writer.WriteLine('226 transfer complete')
                                continue
                            }
                            if ($line -match '^DELE ') {
                                Add-Content -LiteralPath $CommandLogPath -Value $line
                                $writer.WriteLine('250 deleted')
                                continue
                            }
                            if ($line -match '^RMD ') {
                                Add-Content -LiteralPath $CommandLogPath -Value $line
                                # a non-empty parent refuses to go: the command must report it
                                if ($line -eq 'RMD /data/badtree') { $writer.WriteLine('550 Directory not empty'); continue }
                                $writer.WriteLine('250 removed')
                                continue
                            }
                            if ($line -match '^SIZE ') { $writer.WriteLine('213 12'); continue }
                            $writer.WriteLine('502 unknown command')
                        }
                    } catch { } finally {
                        try { $client.Close() } catch { }
                    }
                }
            } finally {
                $controlListener.Stop()
                $dataListener.Stop()
            }
        }

        $portPicker = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
        $portPicker.Start(); $global:ControlPort = ($portPicker.LocalEndpoint).Port; $portPicker.Stop()
        $dataPicker = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
        $dataPicker.Start(); $global:DataPort = ($dataPicker.LocalEndpoint).Port; $dataPicker.Stop()

        $global:CommandLogPath = Join-Path $TestDrive 'ftp-commands.log'
        $global:StopFilePath = Join-Path $TestDrive 'fake-server-stop'

        $global:ServerRunner = [powershell]::Create().AddScript($fakeServer).
            AddArgument($global:ControlPort).AddArgument($global:DataPort).
            AddArgument($global:CommandLogPath).AddArgument($global:StopFilePath)
        $global:ServerHandle = $global:ServerRunner.BeginInvoke()

        $deadline = (Get-Date).AddSeconds(10)
        $connected = $false
        while ((Get-Date) -lt $deadline) {
            $probe = New-Object System.Net.Sockets.TcpClient
            try {
                $task = $probe.ConnectAsync('127.0.0.1', $global:ControlPort)
                if ($task.Wait(200) -and $probe.Connected) { $connected = $true; break }
            } catch { } finally { $probe.Close() }
            Start-Sleep -Milliseconds 100
        }
        if (-not $connected) { throw 'fake ftpsrv did not bind in 10 s' }
    }

    AfterAll {
        New-Item -Path $global:StopFilePath -ItemType File -ErrorAction SilentlyContinue | Out-Null
        Start-Sleep -Milliseconds 600
        $global:ServerRunner.Stop()
        $global:ServerRunner.Dispose()
        Remove-Variable -Scope Global -Name ControlPort, DataPort, CommandLogPath, StopFilePath, ServerRunner, ServerHandle -ErrorAction SilentlyContinue
    }

    It 'refuses the FTP root' {
        { Remove-PS5Folder -Remote '/' -ComputerName '127.0.0.1' -Port 1 } |
            Should -Throw '*Refusing to delete the FTP root*'
    }

    It 'refuses a relative path' {
        { Remove-PS5Folder -Remote 'data/tree' -ComputerName '127.0.0.1' -Port 1 } |
            Should -Throw '*absolute path*'
    }

    It 'connects to nothing with -WhatIf' {
        # port 1 has no listener: if -WhatIf resolved the host or opened a session this would throw
        $result = Remove-PS5Folder -Remote '/data/tree' -ComputerName '127.0.0.1' -Port 1 -WhatIf
        $result | Should -BeNullOrEmpty
    }

    It 'deletes every file and then the directories, deepest first' {
        $result = Remove-PS5Folder -Remote '/data/tree/' -ComputerName '127.0.0.1' -Port $global:ControlPort

        $result.Remote | Should -Be '/data/tree'
        $result.Files | Should -Be 2
        $result.Directories | Should -Be 2
        $result.Problems | Should -BeNullOrEmpty

        $log = @(Get-Content -LiteralPath $global:CommandLogPath | Where-Object { $_ })
        $log | Should -Contain 'DELE /data/tree/a.txt'
        $log | Should -Contain 'DELE /data/tree/sub/b.txt'
        $log | Should -Contain 'RMD /data/tree/sub'
        $log | Should -Contain 'RMD /data/tree'

        # children before parents
        $log.IndexOf('DELE /data/tree/sub/b.txt') | Should -BeLessThan $log.IndexOf('RMD /data/tree/sub')
        $log.IndexOf('RMD /data/tree/sub') | Should -BeLessThan $log.IndexOf('RMD /data/tree')
    }

    It 'reports a refused RMD in Problems and keeps the run alive' {
        $result = Remove-PS5Folder -Remote '/data/badtree' -ComputerName '127.0.0.1' -Port $global:ControlPort -WarningAction SilentlyContinue

        $result.Files | Should -Be 1
        $result.Directories | Should -Be 0
        $result.Problems.Count | Should -Be 1
        $result.Problems[0] | Should -Match 'RMD /data/badtree'
        $result.Problems[0] | Should -Match '550'
    }

    It 'throws when the path is not a directory' {
        { Remove-PS5Folder -Remote '/data/missing' -ComputerName '127.0.0.1' -Port $global:ControlPort } |
            Should -Throw '*Not a directory*'
    }
}
