function Remove-PS5Item {
<#
.SYNOPSIS
Deletes a file (or, with -Directory, an empty directory) on the console.

.DESCRIPTION
DELE for files, RMD with -Directory. Non-empty directories are refused by
ftpsrv; use Remove-PS5Folder to delete a whole tree. This changes the console:
state what will be deleted and confirm with the user first.

.EXAMPLE
Remove-PS5Item -Remote /data/homebrew/manual.lst

.EXAMPLE
Remove-PS5Item -Remote /data/_install -Directory
#>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Remote,
        [switch]$Directory,
        [string]$ComputerName = '',
        [int]$Port = 2121,
        [string]$Password = ''
    )

    Invoke-PS5FtpOperation -ComputerName $ComputerName -Port $Port -Password $Password -Operation {
        param($session)
        $verb = if ($Directory) { 'RMD' } else { 'DELE' }
        $label = if ($Directory) { 'RMDIR' } else { 'DELETE' }
        $reply = $session.Invoke("$verb $Remote")
        if ($session.LastCode -ge 400) { throw "$verb failed: $reply" }
        return "$label OK $Remote"
    }
}
