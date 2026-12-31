# The FTP session: a connected, logged-in client against ftpsrv on the console.
#
# The class owns the socket and the reply state; every command goes through
# Invoke() so LastCode/LastLine always describe the last reply. The factory
# (New-PS5FtpSession) owns connection policy: address resolution, connect
# timeout, and the login dance with ftpsrv's quirks.

class PS5FtpSession {
    [string]$ComputerName
    [int]$LastCode
    [string]$LastLine
    hidden [System.Net.Sockets.TcpClient]$Client
    hidden [System.IO.StreamReader]$Reader
    hidden [System.IO.StreamWriter]$Writer

    PS5FtpSession([System.Net.Sockets.TcpClient]$client, [string]$computerName) {
        $this.Client = $client
        $this.ComputerName = $computerName
        $stream = $client.GetStream()
        $this.Reader = New-Object System.IO.StreamReader($stream)
        $this.Writer = New-Object System.IO.StreamWriter($stream)
        $this.Writer.AutoFlush = $true
        $this.Writer.NewLine = "`r`n"
    }

    # Reads one reply without sending anything (server banner, transfer completion).
    [string] ReadReply() {
        $reply = Read-PS5FtpReply $this.Reader
        $this.LastCode = $reply.Code
        $this.LastLine = $reply.Line
        return $reply.Text
    }

    # Sends one FTP command and reads its reply.
    [string] Invoke([string]$command) {
        $this.Writer.WriteLine($command)
        return $this.ReadReply()
    }

    # Opens the passive data channel. Always dialed back to the control-connection
    # host: the IP ftpsrv advertises is its own interface address, unreachable when
    # the control connection came in over tailscale.
    [System.Net.Sockets.TcpClient] OpenData() {
        $pasv = $this.Invoke('PASV')
        $endpoint = Get-PS5FtpPasvEndpoint $pasv
        $data = New-PS5TcpConnection $this.ComputerName $endpoint.Port
        $data.ReceiveTimeout = 60000
        $data.SendTimeout = 120000
        return $data
    }

    # Sends a transfer command (STOR/RETR/LIST), hands the data connection to
    # $dataWork (invoked as: & $dataWork $data $state - scriptblocks execute in
    # the invoking scope's child, so they must take everything by parameter and
    # return their result, never close over the calling method's locals), then
    # reads the completion reply and enforces its code. Returns $dataWork's result.
    [object] InvokeTransfer([string]$command, [scriptblock]$dataWork, [object]$state) {
        $data = $this.OpenData()
        $reply = $this.Invoke($command)
        if ($this.LastCode -ge 400) { $data.Close(); throw "${command} failed: $reply" }
        $result = $null
        try {
            $result = & $dataWork $data $state
        } finally { $data.Close() }
        $completion = $this.ReadReply()
        if ($this.LastCode -ge 400) { throw "${command} completion failed: $completion" }
        return $result
    }

    [long] SendFile([string]$localPath, [string]$remotePath) {
        return $this.SendFile($localPath, $remotePath, 0, $false)
    }

    # $offset > 0 appends from that byte of the local file (APPE) to resume a
    # dropped upload; $progress shows one Write-Progress bar (off for folder
    # uploads, which have their own). Returns the bytes on the remote side after.
    [long] SendFile([string]$localPath, [string]$remotePath, [long]$offset, [bool]$progress) {
        # open the local file first so a bad path never creates an empty remote file
        $stream = [System.IO.File]::OpenRead($localPath)
        try {
            if ($offset -gt 0) { [void]$stream.Seek($offset, [System.IO.SeekOrigin]::Begin) }
            $verb = if ($offset -gt 0) { 'APPE' } else { 'STOR' }
            $state = @{
                Stream = $stream; Offset = $offset; Length = $stream.Length; Remote = $remotePath
                Progress = $progress; Clock = [System.Diagnostics.Stopwatch]::StartNew(); LastShown = -1.0
            }
            $sent = [long]$this.InvokeTransfer("$verb $remotePath", {
                param($data, $s)
                $dataStream = $data.GetStream()
                $buffer = New-Object byte[] 1048576
                [long]$total = 0
                while (($read = $s.Stream.Read($buffer, 0, $buffer.Length)) -gt 0) {
                    $dataStream.Write($buffer, 0, $read)
                    $total += $read
                    $elapsed = $s.Clock.Elapsed.TotalSeconds
                    if ($s.Progress -and ($elapsed - $s.LastShown) -ge 1.0) {
                        $s.LastShown = $elapsed
                        $rate = $total / [math]::Max($elapsed, 0.001)
                        $done = $s.Offset + $total
                        $left = [int](($s.Length - $done) / [math]::Max($rate, 1))
                        Write-Progress -Activity "Uploading $($s.Remote)" `
                            -Status ('{0} of {1}, {2:N2} MB/s' -f (Format-PS5Size $done), (Format-PS5Size $s.Length), ($rate / 1MB)) `
                            -PercentComplete ([int][math]::Min(100, 100 * $done / [math]::Max($s.Length, 1))) -SecondsRemaining $left
                    }
                }
                $dataStream.Flush()
                return $total
            }, $state)
            if ($progress) { Write-Progress -Activity "Uploading $remotePath" -Completed }
            return $offset + $sent
        } finally { $stream.Close() }
    }

    [long] ReceiveFile([string]$remotePath, [string]$localPath) {
        return [long]$this.InvokeTransfer("RETR $remotePath", {
            param($data, $targetPath)
            $dataStream = $data.GetStream()
            $fileStream = [System.IO.File]::Create($targetPath)
            try {
                $buffer = New-Object byte[] 1048576
                [long]$total = 0
                while (($read = $dataStream.Read($buffer, 0, $buffer.Length)) -gt 0) {
                    $fileStream.Write($buffer, 0, $read)
                    $total += $read
                }
                return $total
            } finally { $fileStream.Close() }
        }, $localPath)
    }

    # Part of a file: REST then RETR, hanging up once enough has arrived.
    [byte[]] ReadRange([string]$remotePath, [long]$offset, [int]$count) {
        $buffer = New-Object byte[] $count
        $total = 0
        $data = $this.OpenData()
        try {
            $reply = $this.Invoke("REST $offset")
            if ($this.LastCode -ge 400) { throw "REST failed: $reply" }
            $reply = $this.Invoke("RETR $remotePath")
            if ($this.LastCode -ge 400) { throw "RETR $remotePath failed: $reply" }
            $stream = $data.GetStream()
            do { $read = $stream.Read($buffer, $total, $count - $total); $total += $read } while ($read -gt 0 -and $total -lt $count)
        } finally { $data.Close() }
        # the completion reply may be a 4xx because we hung up: take it off the line, ignore its code
        [void]$this.ReadReply()
        [array]::Resize([ref]$buffer, $total)
        return $buffer
    }

    [string] ListDirectory([string]$remotePath) {
        return [string]$this.InvokeTransfer("LIST $remotePath", {
            param($data, $ignored)
            $reader = New-Object System.IO.StreamReader($data.GetStream())
            return $reader.ReadToEnd()
        }, $null)
    }

    # Remote file size in bytes, or -1 when the path does not exist. ftpsrv
    # reports decrypted sizes for SELF files (eboot.bin, .prx), so uploads are
    # byte-exact but downloads verify only with decryption off (DisableSelfDecryption).
    [long] GetSize([string]$remotePath) {
        $reply = $this.Invoke("SIZE $remotePath")
        return (ConvertFrom-PS5FtpSizeReply -ReplyLine $this.LastLine -ReplyCode $this.LastCode)
    }

    # True when the path is a directory. ftpsrv answers MKD with 550 for an
    # existing directory and SIZE with a block count, so CWD is the reliable probe.
    [bool] TestDirectory([string]$remotePath) {
        $this.Invoke("CWD $remotePath") | Out-Null
        if ($this.LastCode -lt 400) { $this.Invoke('CWD /') | Out-Null; return $true }
        return $false
    }

    # Creates every component of an absolute path; existing directories are fine.
    [void] NewDirectoryTree([string]$remotePath) {
        $partial = ''
        foreach ($part in ($remotePath.Trim('/') -split '/' | Where-Object { $_ })) {
            $partial += "/$part"
            $reply = $this.Invoke("MKD $partial")
            if ($this.LastCode -ge 400 -and -not $this.TestDirectory($partial)) {
                throw "MKD failed, $partial is not a directory: $reply"
            }
        }
    }

    # RNFR/RNTO; works for files and directories on the same filesystem.
    [void] Move([string]$fromPath, [string]$toPath) {
        $reply = $this.Invoke("RNFR $fromPath")
        if ($this.LastCode -ge 400) { throw "RNFR failed: $reply" }
        $reply = $this.Invoke("RNTO $toPath")
        if ($this.LastCode -ge 400) { throw "RNTO failed: $reply" }
    }

    # ftpsrv decrypts SELF files on download by default; the SELF command toggles
    # serving the original bytes for this connection. Send it once, on a fresh
    # session, before the RETR.
    [string] DisableSelfDecryption() {
        $reply = $this.Invoke('SELF')
        if ($this.LastCode -ge 400) { throw "SELF toggle failed: $reply" }
        return $reply
    }

    [void] Close() {
        try { $this.Invoke('QUIT') } catch { }
        try { $this.Client.Close() } catch { }
    }
}

function New-PS5FtpSession {
    # Connects, logs in and switches to binary mode. Throws with a diagnosis on
    # any step. ftpsrv auto-logs in on USER (230), so PASS is only sent when the
    # server actually asks for one.
    [CmdletBinding()]
    param(
        [string]$ComputerName = '',
        [int]$Port = 2121,
        [string]$Password = ''
    )

    $target = Resolve-PS5Host -ComputerName $ComputerName -ProbePort $Port
    $client = New-PS5TcpConnection -ComputerName $target -Port $Port
    $client.ReceiveTimeout = 30000
    $client.SendTimeout = 30000
    $client.GetStream().ReadTimeout = 60000
    $client.GetStream().WriteTimeout = 120000

    $session = [PS5FtpSession]::new($client, $target)
    $failed = $true
    try {
        $banner = $session.ReadReply()
        if ($session.LastCode -ge 400) { throw "FTP banner rejected: $banner" }

        $reply = $session.Invoke('USER anonymous')
        if ($session.LastCode -ge 400) { throw "Login failed: $reply" }
        if ($session.LastCode -ne 230) {
            $reply = $session.Invoke("PASS $(if ($Password) { $Password } else { 'anonymous' })")
            if ($session.LastCode -ge 400) { throw "Login failed: $reply" }
        }

        $reply = $session.Invoke('TYPE I')
        if ($session.LastCode -ge 400) { throw "TYPE I failed: $reply" }
        $failed = $false
        return $session
    } finally {
        if ($failed) { $session.Close() }
    }
}

# Runs $Operation with a fresh logged-in session and always closes it. The
# pattern behind every one-shot FTP command.
function Invoke-PS5FtpOperation {
    [CmdletBinding()]
    param(
        [string]$ComputerName = '',
        [int]$Port = 2121,
        [string]$Password = '',
        [Parameter(Mandatory = $true)][scriptblock]$Operation
    )

    $session = New-PS5FtpSession -ComputerName $ComputerName -Port $Port -Password $Password
    try {
        return (& $Operation $session)
    } finally {
        $session.Close()
    }
}
