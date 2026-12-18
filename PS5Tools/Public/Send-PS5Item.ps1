function Send-PS5Item {
<#
.SYNOPSIS
Uploads a local file to the console.

.DESCRIPTION
Streams the file to ftpsrv, so multi-GB packages work, with a progress bar.
Uploads are byte-exact (only downloads pass through SELF decryption). The
remote size is checked against the local one afterwards. A dropped upload is
resumed by re-running the same command with -Resume. This changes the console.

.PARAMETER Local
Local file path.

.PARAMETER Remote
Remote destination path.

.PARAMETER Resume
Continue from the bytes already on the console (APPE). A missing remote file
starts from zero, a complete one is left alone, a remote file larger than the
local one is an error.

.EXAMPLE
Send-PS5Item -Local C:\Games\Game.iso -Remote /data/PCSX2/games/Game.iso

.EXAMPLE
Send-PS5Item -Local D:\Games\PS5\Game.pkg -Remote /data/_install/Game.pkg -Resume
#>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Local,
        [Parameter(Mandatory = $true)][string]$Remote,
        [switch]$Resume,
        [string]$ComputerName = '',
        [int]$Port = 2121,
        [string]$Password = ''
    )

    if (-not (Test-Path -LiteralPath $Local -PathType Leaf)) { throw "Local file not found: $Local" }
    $LocalPath = (Resolve-Path -LiteralPath $Local).ProviderPath

    Invoke-PS5FtpOperation -ComputerName $ComputerName -Port $Port -Password $Password -Operation {
        param($session)
        $length = (Get-Item -LiteralPath $LocalPath).Length
        $offset = 0L
        if ($Resume) {
            $offset = $session.GetSize($Remote)
            if ($offset -gt $length) { throw "Remote $Remote is larger than the local file ($offset > $length bytes); refusing to truncate it" }
            if ($offset -eq $length) { return "UPLOAD OK $Remote ($length bytes, already complete)" }
            if ($offset -lt 0) { $offset = 0L }
        }
        $total = $session.SendFile($LocalPath, $Remote, $offset, $true)
        $remoteSize = $session.GetSize($Remote)
        if ($remoteSize -lt $length) { throw "Upload of $Remote ended with $remoteSize bytes on the console, expected $length" }
        # ftpsrv reports a SELF file's (eboot.bin, .prx) decrypted size, which is larger
        if ($remoteSize -gt $length) { Write-Warning "$Remote reports $remoteSize bytes, local $length (SELF file? verify with Receive-PS5Item -DisableSelfDecryption)" }
        return "UPLOAD OK $Remote ($total bytes)"
    }
}
