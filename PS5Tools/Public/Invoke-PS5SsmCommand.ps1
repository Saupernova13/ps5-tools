function Invoke-PS5SsmCommand {
<#
.SYNOPSIS
Sends one command to the SystemStateManager payload (TCP 9112) and prints its reply.

.DESCRIPTION
Commands: STATUS, REBOOT, SHUTDOWN, RESTMODE, EJECT, QUIT. The server only runs
while its payload is up. EJECT blocks ~43 s on the console before answering
(the default wait covers it). QUIT kills the SystemStateManager server;
relaunch its payload to get it back. REBOOT, SHUTDOWN, RESTMODE and EJECT
change the console: confirm with the user first. Rest mode panics the kernel
while a test-family kstuff is active - full power-off instead.
To eject a disc without SystemStateManager, use Dismount-PS5Disc.

.EXAMPLE
Invoke-PS5SsmCommand -Command STATUS

.EXAMPLE
Invoke-PS5SsmCommand -Command EJECT
#>
    [CmdletBinding()]
    param(
        [ValidateSet('STATUS', 'REBOOT', 'SHUTDOWN', 'RESTMODE', 'EJECT', 'QUIT')][string]$Command = 'STATUS',
        [int]$WaitSec = 0,
        [string]$ComputerName = '',
        [int]$Port = 9112
    )

    # ValidateSet is case-insensitive; the server's command parser may not be
    $Command = $Command.ToUpperInvariant()
    # EJECT blocks ~43 s on the console before answering
    if ($WaitSec -le 0) { $WaitSec = if ($Command -eq 'EJECT') { 150 } else { 6 } }

    $target = Resolve-PS5Host -ComputerName $ComputerName -ProbePort 9112
    $client = New-PS5TcpConnection -ComputerName $target -Port $Port
    try {
        $stream = $client.GetStream()
        $stream.ReadTimeout = $WaitSec * 1000
        $stream.WriteTimeout = 10000
        $message = [System.Text.Encoding]::ASCII.GetBytes($Command + "`n")
        $stream.Write($message, 0, $message.Length)
        $stream.Flush()
        Write-Host "[sent $Command to $target, waiting up to ${WaitSec}s]"

        # read until the reply line ends, the server closes, or the timeout hits
        $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
        $reply = New-Object System.Text.StringBuilder
        $buffer = New-Object byte[] 4096
        $timedOut = $false
        try {
            while ($true) {
                $read = $stream.Read($buffer, 0, $buffer.Length)
                if ($read -le 0) { break }
                [void]$reply.Append([System.Text.Encoding]::ASCII.GetString($buffer, 0, $read))
                if ($reply.ToString().Contains("`n")) { break }
            }
        } catch {
            # read timeout surfaces as an IOException wrapped by PowerShell
            $timedOut = $true
        }
        $elapsed = [int]$stopwatch.Elapsed.TotalSeconds
        $text = $reply.ToString().Trim()
        if ($text) { return "REPLY after ${elapsed}s: $text" }
        if ($timedOut) { return "NO REPLY after ${elapsed}s" }
        return "connection closed after ${elapsed}s without reply"
    } finally {
        $client.Close()
    }
}
