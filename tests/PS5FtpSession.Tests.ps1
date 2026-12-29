# FTP session integration tests, against a scripted fake ftpsrv.
#
# The double runs in a background runspace and reproduces every ftpsrv quirk the
# real client depends on: login on USER (230, PASS never needed), SIZE answering
# the UINT64_MAX sentinel for a missing path, MKD 550 for an existing directory,
# and a PASV reply advertising a host that is NOT the control host - the session
# must override it (the remote/tailscale fix) or the data channel never opens.
#
# Pester 6 isolates Describe/It/InModuleScope from outer variables, and the
# session factory is module-private: the blocks below run inside InModuleScope
# and every value they need crosses over as a global.

#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

Describe 'FTP session against the fake ftpsrv' {
    BeforeAll {
        $modulePath = Join-Path $PSScriptRoot '..\PS5Tools\PS5Tools.psd1'
        Import-Module $modulePath -Force

        $fakeServer = {
            param($ControlPort, $DataPort, $UploadCapturePath, $HeartbeatPath, $StopFilePath)

            $controlListener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $ControlPort)
            $dataListener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, $DataPort)
            $controlListener.Start()
            $dataListener.Start()
            # diagnostics: what actually got bound
            $boundInfo = "bound control=$($controlListener.LocalEndpoint) data=$($dataListener.LocalEndpoint) params control=$ControlPort data=$DataPort"
            Set-Content -LiteralPath $HeartbeatPath -Value $boundInfo
            Set-Content -LiteralPath (Join-Path $env:TEMP 'ps5tools-fake-heartbeat.txt') -Value $boundInfo
            try {
                while ($true) {
                    # non-blocking accept, so the stop file can end the loop from another runspace
                    $pending = $controlListener.BeginAcceptTcpClient($null, $null)
                    if (-not $pending.AsyncWaitHandle.WaitOne(250)) {
                        if (Test-Path -LiteralPath $StopFilePath) { break }
                        continue
                    }
                    $client = $controlListener.EndAcceptTcpClient($pending)
                    # one rude or broken client must never kill the listener
                    try {
                        $stream = $client.GetStream()
                        $reader = New-Object System.IO.StreamReader($stream)
                        $writer = New-Object System.IO.StreamWriter($stream)
                        $writer.AutoFlush = $true
                        $writer.NewLine = "`r`n"
                        $writer.WriteLine('220 ftpsrv-double ready')

                        $restart = 0
                        while ($true) {
                            $line = $reader.ReadLine()
                            if ($null -eq $line) { break }

                            if ($line -eq 'QUIT') { $writer.WriteLine('221 bye'); continue }
                            if ($line -match '^USER ') { $writer.WriteLine('230 logged in'); continue }
                            if ($line -match '^PASS ') { $writer.WriteLine('502 not implemented'); continue }
                            if ($line -match '^TYPE ') { $writer.WriteLine('200 ok'); continue }
                            if ($line -match '^REST (\d+)') { $restart = [int]$Matches[1]; $writer.WriteLine('350 restarting'); continue }
                            if ($line -eq 'SELF') { $writer.WriteLine('200 SELF decryption off'); continue }
                            if ($line -eq 'PASV') {
                                # [int] casts ROUND in PowerShell: floor first, or the
                                # advertised port lands 256 off for half of all ports
                                $p1 = [int][math]::Floor($DataPort / 256); $p2 = $DataPort % 256
                                # deliberately advertises a host that is not the control host:
                                # the session must dial the control-connection host instead
                                $writer.WriteLine("227 Entering Passive Mode (192,168,1,50,$p1,$p2)")
                                continue
                            }
                            if ($line -match '^SIZE /data/missing') { $writer.WriteLine('213 18446744073709551615'); continue }
                            if ($line -match '^SIZE /data/partial') { $writer.WriteLine('213 4'); continue }
                            if ($line -match '^SIZE ') { $writer.WriteLine('213 4194304'); continue }
                            if ($line -eq 'CWD /data') { $writer.WriteLine('250 cwd ok'); continue }
                            if ($line -match '^CWD ') { $writer.WriteLine('550 no such directory'); continue }
                            if ($line -eq 'MKD /data') { $writer.WriteLine('550 File exists'); continue }
                            if ($line -match '^MKD ') { $writer.WriteLine('257 created'); continue }
                            if ($line -match '^RNFR ') { $writer.WriteLine('350 ready for destination'); continue }
                            if ($line -match '^RNTO ') { $writer.WriteLine('250 renamed'); continue }
                            if ($line -match '^(STOR|APPE) ') {
                                # which verb arrived, for the resume tests
                                Set-Content -LiteralPath "$UploadCapturePath.cmd" -Value $line
                                $writer.WriteLine('150 opening BINARY connection')
                                $data = $dataListener.AcceptTcpClient()
                                try {
                                    $dataStream = $data.GetStream()
                                    $captured = New-Object System.IO.MemoryStream
                                    $buffer = New-Object byte[] 8192
                                    while (($read = $dataStream.Read($buffer, 0, $buffer.Length)) -gt 0) {
                                        $captured.Write($buffer, 0, $read)
                                    }
                                    [IO.File]::WriteAllBytes($UploadCapturePath, $captured.ToArray())
                                } finally { try { $data.Close() } catch { } }
                                $writer.WriteLine('226 transfer complete')
                                continue
                            }
                            if ($line -match '^RETR ') {
                                $writer.WriteLine('150 opening BINARY connection')
                                $data = $dataListener.AcceptTcpClient()
                                try {
                                    $payload = [System.Text.Encoding]::ASCII.GetBytes('hello from the ftpsrv double')
                                    $data.GetStream().Write($payload, $restart, $payload.Length - $restart)
                                } finally { try { $data.Close() } catch { } }
                                # a range reader hangs up early, which the real server may report as an error
                                $writer.WriteLine($(if ($restart) { '426 transfer aborted' } else { '226 transfer complete' }))
                                $restart = 0
                                continue
                            }
                            if ($line -match '^LIST ') {
                                $writer.WriteLine('150 opening BINARY connection')
                                $data = $dataListener.AcceptTcpClient()
                                try {
                                    $payload = [System.Text.Encoding]::ASCII.GetBytes("total 2`r`n-rw-r--r-- 1 root root 4194304 Jan 01 00:00 boot.log")
                                    $data.GetStream().Write($payload, 0, $payload.Length)
                                } finally { try { $data.Close() } catch { } }
                                $writer.WriteLine('226 transfer complete')
                                continue
                            }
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

        # Pick free ports: bind ephemeral, read the port, release, let the double bind it.
        $portPicker = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
        $portPicker.Start()
        $global:ControlPort = ($portPicker.LocalEndpoint).Port
        $portPicker.Stop()

        $dataPicker = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
        $dataPicker.Start()
        $global:DataPort = ($dataPicker.LocalEndpoint).Port
        $dataPicker.Stop()

        $global:UploadCapturePath = Join-Path $TestDrive 'upload-capture.bin'
        $global:UploadSourcePath = Join-Path $TestDrive 'upload-source.bin'
        $global:DownloadTargetPath = Join-Path $TestDrive 'downloaded.bin'
        $global:HeartbeatPath = Join-Path $TestDrive 'fake-server-heartbeat.txt'
        $global:StopFilePath = Join-Path $TestDrive 'fake-server-stop'

        $global:ServerRunner = [powershell]::Create().AddScript($fakeServer).
            AddArgument($global:ControlPort).AddArgument($global:DataPort).
            AddArgument($global:UploadCapturePath).AddArgument($global:HeartbeatPath).AddArgument($global:StopFilePath)
        $global:ServerHandle = $global:ServerRunner.BeginInvoke()

        # wait for the double to bind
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
        # the double's accept loop polls for the stop file, ends itself, and Stop()
        # returns - a listener handle cannot be shared across runspaces
        New-Item -Path $global:StopFilePath -ItemType File -ErrorAction SilentlyContinue | Out-Null
        Start-Sleep -Milliseconds 600
        $global:ServerRunner.Stop()
        $global:ServerRunner.Dispose()
        Remove-Variable -Scope Global -Name ControlPort, DataPort, UploadCapturePath, UploadSourcePath, DownloadTargetPath, ServerRunner, ServerHandle, HeartbeatPath, StopFilePath -ErrorAction SilentlyContinue
    }

    It 'logs in on USER and switches to binary mode' {
        InModuleScope PS5Tools {
            $session = New-PS5FtpSession -ComputerName 127.0.0.1 -Port $global:ControlPort
            try {
                $session.LastLine | Should -Be '200 ok'   # the TYPE I reply: the last step of the factory
            } finally { $session.Close() }
        }
    }

    It 'returns the size of a file and -1 for a missing path (sentinel quirk)' {
        InModuleScope PS5Tools {
            $session = New-PS5FtpSession -ComputerName 127.0.0.1 -Port $global:ControlPort
            try {
                $session.GetSize('/data/boot.log') | Should -Be 4194304
                $session.GetSize('/data/missing.bin') | Should -Be -1
            } finally { $session.Close() }
        }
    }

    It 'detects directories through CWD, not MKD or SIZE' {
        InModuleScope PS5Tools {
            $session = New-PS5FtpSession -ComputerName 127.0.0.1 -Port $global:ControlPort
            try {
                $session.TestDirectory('/data') | Should -BeTrue
                $session.TestDirectory('/data/missingdir') | Should -BeFalse
            } finally { $session.Close() }
        }
    }

    It 'creates a directory tree, tolerating existing parents (MKD 550 quirk)' {
        InModuleScope PS5Tools {
            $session = New-PS5FtpSession -ComputerName 127.0.0.1 -Port $global:ControlPort
            try {
                { $session.NewDirectoryTree('/data/newdir/sub') } | Should -Not -Throw
            } finally { $session.Close() }
        }
    }

    It 'moves an item with RNFR/RNTO' {
        InModuleScope PS5Tools {
            $session = New-PS5FtpSession -ComputerName 127.0.0.1 -Port $global:ControlPort
            try {
                { $session.Move('/data/from', '/data/to') } | Should -Not -Throw
            } finally { $session.Close() }
        }
    }

    It 'dials the data channel to the control host even when PASV advertises another IP' {
        InModuleScope PS5Tools {
            $session = New-PS5FtpSession -ComputerName 127.0.0.1 -Port $global:ControlPort
            try {
                $session.ListDirectory('/data') | Should -Match 'boot\.log'
            } finally { $session.Close() }
        }
    }

    It 'uploads a file and the bytes that arrive are exactly the local bytes' {
        InModuleScope PS5Tools {
            $expected = [System.Text.Encoding]::ASCII.GetBytes('payload bytes here')
            [IO.File]::WriteAllBytes($global:UploadSourcePath, $expected)
            $session = New-PS5FtpSession -ComputerName 127.0.0.1 -Port $global:ControlPort
            try {
                $total = $session.SendFile($global:UploadSourcePath, '/data/uploaded.bin')
                $total | Should -Be $expected.Length
                [System.Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($global:UploadCapturePath)) |
                    Should -Be 'payload bytes here'
            } finally { $session.Close() }
        }
    }

    It 'resumes with APPE from the offset, sends only the rest and shows progress' {
        InModuleScope PS5Tools {
            [IO.File]::WriteAllBytes($global:UploadSourcePath, [System.Text.Encoding]::ASCII.GetBytes('0123456789'))
            $session = New-PS5FtpSession -ComputerName 127.0.0.1 -Port $global:ControlPort
            try {
                $ProgressPreference = 'SilentlyContinue'
                $total = $session.SendFile($global:UploadSourcePath, '/data/partial.bin', 4, $true)
                $total | Should -Be 10
                (Get-Content -LiteralPath "$($global:UploadCapturePath).cmd") | Should -Be 'APPE /data/partial.bin'
                [System.Text.Encoding]::ASCII.GetString([IO.File]::ReadAllBytes($global:UploadCapturePath)) | Should -Be '456789'
            } finally { $session.Close() }
        }
    }

    It 'downloads a file the server streams over the data channel' {
        InModuleScope PS5Tools {
            $session = New-PS5FtpSession -ComputerName 127.0.0.1 -Port $global:ControlPort
            try {
                $total = $session.ReceiveFile('/data/down.bin', $global:DownloadTargetPath)
                $total | Should -BeGreaterThan 0
                (Get-Content -LiteralPath $global:DownloadTargetPath -Raw) | Should -Be 'hello from the ftpsrv double'
            } finally { $session.Close() }
        }
    }

    It 'reads a range, ignores the reply to hanging up and stays usable' {
        InModuleScope PS5Tools {
            $session = New-PS5FtpSession -ComputerName 127.0.0.1 -Port $global:ControlPort
            try {
                [System.Text.Encoding]::ASCII.GetString($session.ReadRange('/data/down.bin', 6, 4)) | Should -Be 'from'
                [System.Text.Encoding]::ASCII.GetString($session.ReadRange('/data/down.bin', 22, 100)) | Should -Be 'double'
                $session.GetSize('/data/boot.log') | Should -Be 4194304
            } finally { $session.Close() }
        }
    }

    It 'toggles SELF decryption off' {
        InModuleScope PS5Tools {
            $session = New-PS5FtpSession -ComputerName 127.0.0.1 -Port $global:ControlPort
            try {
                $session.DisableSelfDecryption() | Should -Match 'SELF'
            } finally { $session.Close() }
        }
    }
}
