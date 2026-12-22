function Remove-PS5Folder {
<#
.SYNOPSIS
Deletes a directory and everything under it on the console.

.DESCRIPTION
Recursive DELE-then-RMD over one FTP session. Remove-PS5Item only removes an
empty directory and ftpsrv refuses RMD on anything else, so a tree has to be
emptied depth first. Directories are removed in reverse discovery order, which
puts every child before its parent.

A refused DELE or RMD is recorded in Problems and the run continues, so a
partially removed tree can simply be deleted again. Every problem is also
written as a warning. Deleting the FTP root is refused.

This changes the console: state what will be deleted and confirm with the user
first. -WhatIf reports the target without connecting.

.PARAMETER Remote
Absolute remote directory, e.g. /user/app/PPSA00000 or /data/_install/PPSA00000.

.PARAMETER ComputerName
Console address used exactly as given. When omitted, PS5_HOST is probed first,
then PS5_HOST_FALLBACK, and the first address that answers wins.

.EXAMPLE
Remove-PS5Folder -Remote /user/app/PPSA00000

.EXAMPLE
Remove-PS5Folder -Remote /data/_install/PPSA00000 -WhatIf

.EXAMPLE
$result = Remove-PS5Folder -Remote /user/appmeta/PPSA00000
if ($result.Problems) { $result.Problems }
#>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)][string]$Remote,
        [string]$ComputerName = '',
        [int]$Port = 2121,
        [string]$Password = ''
    )

    $path = $Remote.TrimEnd('/')
    if ($path -eq '') { throw 'Refusing to delete the FTP root.' }
    if (-not $path.StartsWith('/')) { throw "-Remote must be an absolute path, e.g. /user/app/PPSA00000" }

    if (-not $PSCmdlet.ShouldProcess($path, 'Delete directory tree on the console')) { return }

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $problems = @()
    $fileCount = 0
    $directoryCount = 0

    $session = New-PS5FtpSession -ComputerName $ComputerName -Port $Port -Password $Password
    try {
        if (-not $session.TestDirectory($path)) { throw "Not a directory on the console: $path" }

        # Depth first: delete every file as its directory is listed, and remember
        # each directory so the RMDs can run from the deepest one upwards.
        $directories = [System.Collections.Generic.List[string]]::new()
        $pending = [System.Collections.Generic.Stack[string]]::new()
        $pending.Push($path)

        while ($pending.Count -gt 0) {
            $current = $pending.Pop()
            $directories.Add($current)

            foreach ($entry in (ConvertFrom-PS5FtpListing -Listing $session.ListDirectory($current))) {
                $child = "$current/$($entry.Name)"
                if ($entry.IsDirectory) { $pending.Push($child); continue }

                $null = $session.Invoke("DELE $child")
                if ($session.LastCode -ge 400) {
                    $problems += "DELE $child : $($session.LastCode) $($session.LastLine)"
                    Write-Warning $problems[-1]
                }
                else { $fileCount++ }
            }
        }

        for ($i = $directories.Count - 1; $i -ge 0; $i--) {
            $null = $session.Invoke("RMD $($directories[$i])")
            if ($session.LastCode -ge 400) {
                $problems += "RMD $($directories[$i]) : $($session.LastCode) $($session.LastLine)"
                Write-Warning $problems[-1]
            }
            else { $directoryCount++ }
        }
    } finally {
        $session.Close()
    }

    $stopwatch.Stop()
    return [pscustomobject][ordered]@{
        Remote      = $path
        Files       = $fileCount
        Directories = $directoryCount
        Seconds     = [math]::Round($stopwatch.Elapsed.TotalSeconds, 1)
        Problems    = $problems
    }
}
