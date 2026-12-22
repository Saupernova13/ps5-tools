# TCP plumbing: connections with timeouts, port probes, and deadline polling.
# TcpClient.Connect has no timeout and hangs ~21 s on an absent host, so every
# connect in the suite goes through New-PS5TcpConnection.

function New-PS5TcpConnection {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ComputerName,
        [Parameter(Mandatory = $true)][int]$Port,
        [int]$TimeoutMs = 5000
    )

    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $task = $client.ConnectAsync($ComputerName, $Port)
        if (-not $task.Wait($TimeoutMs)) { throw "timed out after $($TimeoutMs / 1000)s" }
    } catch {
        $client.Close()
        $message = $_.Exception.GetBaseException().Message
        throw "Cannot connect to ${ComputerName}:$Port ($message). Is the console on and the payload running?"
    }
    return $client
}

# True when a TCP port answers within the timeout. Silent on failure.
function Test-PS5Port {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ComputerName,
        [Parameter(Mandatory = $true)][int]$Port,
        [int]$TimeoutMs = 3000
    )

    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $task = $client.ConnectAsync($ComputerName, $Port)
        if ($task.Wait($TimeoutMs) -and $client.Connected) { return $true }
    } catch { } finally { $client.Close() }
    return $false
}

# The first target that answers on the port, or $null. A console can be known by
# more than one address (LAN, tailscale), so callers pass them all.
function Find-PS5AnsweringHost {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string[]]$Targets,
        [Parameter(Mandatory = $true)][int]$Port,
        [int]$TimeoutMs = 300
    )

    foreach ($target in $Targets) {
        if (Test-PS5Port $target $Port $TimeoutMs) { return $target }
    }
    return $null
}

# Polls every target until one answers on the port, and returns that target.
# Returns $null when the deadline passes first. The shared probe loop behind the
# watcher commands: a console is caught wherever it answers (LAN or tailscale).
function Wait-PS5Port {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string[]]$Targets,
        [Parameter(Mandatory = $true)][int]$Port,
        [Parameter(Mandatory = $true)][datetime]$Deadline,
        [int]$PollMs = 250,
        [int]$ProbeMs = 300
    )

    while ((Get-Date) -lt $Deadline) {
        $target = Find-PS5AnsweringHost -Targets $Targets -Port $Port -TimeoutMs $ProbeMs
        if ($target) { return $target }
        Start-Sleep -Milliseconds $PollMs
    }
    return $null
}

# True once every target is simultaneously unreachable on the port, or $false at
# the deadline. Used to detect "the current console session went down".
function Wait-PS5PortGone {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string[]]$Targets,
        [Parameter(Mandatory = $true)][int]$Port,
        [Parameter(Mandatory = $true)][datetime]$Deadline,
        [int]$PollMs = 500
    )

    while ((Get-Date) -lt $Deadline) {
        if (-not (Find-PS5AnsweringHost -Targets $Targets -Port $Port)) { return $true }
        Start-Sleep -Milliseconds $PollMs
    }
    return $false
}
