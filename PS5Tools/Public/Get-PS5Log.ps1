function Get-PS5Log {
<#
.SYNOPSIS
Reads a console log (filter, context, tail, save), or streams the live kernel log.

.DESCRIPTION
Without -Live, downloads a log over FTP and prints the requested slice. -Log
picks a name from the catalogue (-List shows every name, path and remote size),
or pass any path with -Remote. -Pattern filters with a regex (case-insensitive),
-Context adds lines around each match separated by '--', -Tail keeps the last N
lines after filtering, -SaveTo keeps the downloaded file. After a ShadowMount+
crash, shadowmount-prev holds the run that crashed.

With -Live, streams the kernel log from klogsrv (TCP 3232) for -Seconds. That is
the only way to read it: nothing on the console writes it to a file, so start
the stream before the fault. klogsrv serves ONE client: if another consumer
holds it, nothing arrives.

.EXAMPLE
Get-PS5Log -Log shadowmount -Pattern 'Installing|REG|IMG' -Tail 20

.EXAMPLE
Get-PS5Log -Remote /data/lpz/config.txt

.EXAMPLE
Get-PS5Log -Log shadowmount-prev -Pattern 'error' -Context 2 -SaveTo .\shadowmount.log

.EXAMPLE
Get-PS5Log -Live -Seconds 60 -Pattern 'BGFT|PlayGoCore'
#>
    [CmdletBinding()]
    param(
        [string]$Log = '',
        [string]$Remote = '',
        [string]$Pattern = '',
        [int]$Context = 0,
        [int]$Tail = 0,
        [string]$SaveTo = '',
        [switch]$List,
        [switch]$Live,
        [int]$Seconds = 30,
        [string]$ComputerName = '',
        [int]$Port = 2121,
        [string]$Password = ''
    )

    $catalogue = Get-PS5LogCatalogue

    if ($Live) {
        $target = Resolve-PS5Host -ComputerName $ComputerName -ProbePort 2121
        $client = New-PS5TcpConnection -ComputerName $target -Port 3232
        try {
            $stream = $client.GetStream()
            $stream.ReadTimeout = 1000
            $buffer = New-Object byte[] 8192
            [long]$total = 0
            $pending = ''
            $deadline = [DateTime]::UtcNow.AddSeconds($Seconds)
            Write-Host "[streaming klogsrv on $target for ${Seconds}s]"
            while ([DateTime]::UtcNow -lt $deadline) {
                try { $read = $stream.Read($buffer, 0, $buffer.Length) } catch { continue }   # read timeout: keep waiting
                if ($read -le 0) { Write-Host '[klogsrv closed the connection]'; break }
                $total += $read
                $chunk = Split-PS5LogChunk -Text ($pending + [System.Text.Encoding]::UTF8.GetString($buffer, 0, $read))
                $pending = $chunk.Rest
                foreach ($line in $chunk.Lines) {
                    if (-not $Pattern -or $line -match $Pattern) { Write-Output $line }
                }
            }
            if ($pending -and (-not $Pattern -or $pending -match $Pattern)) { Write-Output $pending }
            if ($total -eq 0) {
                Write-Output '[0 bytes received: nothing was logged, or another client holds klogsrv, which serves one at a time]'
            }
        } finally { $client.Close() }
        return
    }

    if ($Log) {
        if (-not $catalogue.Contains($Log)) { throw "Unknown -Log '$Log'. Known: $($catalogue.Keys -join ', '). For the kernel log use -Live -Seconds 60." }
        $Remote = $catalogue[$Log]
    }
    if (-not $Remote -and -not $List) { throw 'Pass -Log <name>, -Remote <path>, -List or -Live' }

    $localPath = if ($SaveTo) { $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($SaveTo) }
                  else { [System.IO.Path]::GetTempFileName() }

    $session = New-PS5FtpSession -ComputerName $ComputerName -Port $Port -Password $Password
    try {
        if ($List) {
            foreach ($key in $catalogue.Keys) {
                $size = $session.GetSize($catalogue[$key])
                $shown = if ($size -lt 0) { 'missing' } else { "$size bytes" }
                Write-Output ('{0,-16} {1,-42} {2}' -f $key, $catalogue[$key], $shown)
            }
            return
        }

        try {
            $null = $session.ReceiveFile($Remote, $localPath)
        } catch {
            if (-not $SaveTo) { Remove-Item -LiteralPath $localPath -ErrorAction SilentlyContinue }
            throw
        }
    } finally {
        $session.Close()
    }

    try {
        $lines = @(Get-Content -LiteralPath $localPath)
        $selected = Select-PS5LogLines -Lines $lines -Pattern $Pattern -Context $Context -Tail $Tail
        $selected
        if ($Pattern -and $selected.Count -eq 0) { Write-Output "[no lines match '$Pattern' in this log]" }
        if ($SaveTo) { Write-Output "[saved to $localPath]" }
    } finally {
        if (-not $SaveTo) { Remove-Item -LiteralPath $localPath -ErrorAction SilentlyContinue }
    }
}
