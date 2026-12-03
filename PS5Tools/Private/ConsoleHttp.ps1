# HTTP against services running on the console (pldmgr :8084, PKG Manager :8844).
#
# curl.exe is the transport on purpose: it ignores the WinINET proxy settings that
# Invoke-WebRequest honors, so a configured system proxy can never break calls to
# a LAN or tailnet address. Returns the response body, or $null when the request
# fails or times out (with the reason on the verbose stream).

function Invoke-PS5ConsoleHttp {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ComputerName,
        [Parameter(Mandatory = $true)][int]$Port,
        [ValidateSet('GET', 'POST')][string]$Method = 'GET',
        [Parameter(Mandatory = $true)][string]$Path,
        [string]$Body = '',
        [int]$TimeoutSec = 10
    )

    $url = "http://${ComputerName}:${Port}${Path}"
    # pldmgr's mutation routes (/set_config, /upload, ...) sit behind a CSRF
    # guard: without the X-PLDMGR-Request marker (or a same-origin header) the
    # write is dropped, and some builds still answer "OK". Send it always.
    $arguments = @('-s', '--max-time', "$TimeoutSec", '-X', $Method, '-H', 'X-PLDMGR-Request: 1')
    if ($Body) {
        $arguments += @('-H', 'Content-Type: application/json', '--data', $Body)
    }
    $arguments += $url

    $output = & curl.exe @arguments 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $output) {
        Write-Verbose "HTTP $Method $url failed (curl exit $LASTEXITCODE)"
        return $null
    }
    return ($output -join "`n")
}

function Receive-PS5HttpFile {
    # Binary GET from a console service straight to disk (curl -o). Returns the
    # bytes written so the caller can compare it with the size the service
    # advertised: a truncated download or an error page can never pass as a file.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ComputerName,
        [Parameter(Mandatory = $true)][int]$Port,
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Destination,
        [int]$TimeoutSec = 120
    )

    $url = "http://${ComputerName}:${Port}${Path}"
    $output = & curl.exe -s --max-time $TimeoutSec -H 'X-PLDMGR-Request: 1' -o $Destination -w '%{size_download}' $url 2>$null
    if ($LASTEXITCODE -ne 0) {
        throw "HTTP GET $url failed (curl exit $LASTEXITCODE)"
    }
    return [int64]$output
}
