# Small text files on the console: how a payload of ours gets its job and reports back.

# Returns '' when the file does not exist.
function Read-PS5RemoteText {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ComputerName,
        [Parameter(Mandatory = $true)][string]$Remote
    )

    $temp = [System.IO.Path]::GetTempFileName()
    try {
        return Invoke-PS5FtpOperation -ComputerName $ComputerName -Operation {
            param($session)
            if ($session.GetSize($Remote) -lt 0) { return '' }
            $null = $session.ReceiveFile($Remote, $temp)
            return [System.IO.File]::ReadAllText($temp)
        }
    } finally {
        Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue
    }
}

# Writes UTF-8 without a byte order mark and replaces a file that is already there.
function Write-PS5RemoteText {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ComputerName,
        [Parameter(Mandatory = $true)][string]$Remote,
        [Parameter(Mandatory = $true)][string]$Text
    )

    $temp = [System.IO.Path]::GetTempFileName()
    try {
        [System.IO.File]::WriteAllText($temp, $Text)
        $null = Invoke-PS5FtpOperation -ComputerName $ComputerName -Operation {
            param($session)
            $session.SendFile($temp, $Remote)
        }
    } finally {
        Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue
    }
}
