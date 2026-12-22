function Send-PS5Folder {
<#
.SYNOPSIS
Uploads a local directory tree to the console, then verifies remote sizes.

.DESCRIPTION
Creates the remote directory tree, uploads every file, and re-checks sizes.
Files whose remote size already matches are skipped unless -Force; -VerifyOnly
only runs the check. Remote sizes come from one listing per directory, not a
SIZE command per file. Reports progress with Write-Progress (files, bytes and
an estimate of the time left). A failed transfer is recorded, the FTP session is rebuilt,
and the run continues, so an interrupted folder send resumes with a second call
(unchanged files are skipped). Returns a summary object with an Uploaded,
Skipped, Total, Seconds and Problems list; every problem is also written as a
warning, so `$?` is false only on a total failure to connect.

.DESCRIPTION
A size mismatch on a SELF file (eboot.bin, .prx) is ftpsrv reporting the
decrypted size, not a failed upload: confirm with Receive-PS5Item
-DisableSelfDecryption and a hash comparison.

.EXAMPLE
Send-PS5Folder -LocalRoot C:\dump\PPSA00000-app0 -RemoteRoot /data/_install/PPSA00000

.EXAMPLE
Send-PS5Folder -LocalRoot C:\dump\app0 -RemoteRoot /data/app0 -VerifyOnly
#>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$LocalRoot,
        [Parameter(Mandatory = $true)][string]$RemoteRoot,
        [switch]$VerifyOnly,
        [switch]$Force,
        [string]$ComputerName = '',
        [int]$Port = 2121,
        [string]$Password = ''
    )

    if (-not (Test-Path -LiteralPath $LocalRoot -PathType Container)) { throw "Local directory not found: $LocalRoot" }
    if (-not $RemoteRoot.StartsWith('/')) { throw "-RemoteRoot must be an absolute path, e.g. /data/PCSX2" }
    $localRootFull = (Resolve-Path -LiteralPath $LocalRoot).ProviderPath.TrimEnd('\')
    $remoteRootTrimmed = $RemoteRoot.TrimEnd('/')

    $toRemotePath = {
        param($fullName)
        return ($remoteRootTrimmed + '/' + $fullName.Substring($localRootFull.Length).TrimStart('\', '/').Replace('\', '/'))
    }

    $files = @(Get-ChildItem -LiteralPath $localRootFull -Recurse -File)
    [long]$bytesTotal = 0
    foreach ($file in $files) { $bytesTotal += $file.Length }
    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $uploaded = 0
    $skipped = 0
    [long]$skippedBytes = 0
    $problems = @()
    $failedPaths = @{}

    # One LIST per remote directory instead of a SIZE per file: a tree of 200k
    # small files otherwise spends most of its time on SIZE round trips.
    # name -> size, case-sensitive like the console's filesystem.
    $remoteSizes = @{}
    $getRemoteSize = {
        param($ftp, $remotePath)
        $slash = $remotePath.LastIndexOf('/')
        $dir = $remotePath.Substring(0, $slash)
        if (-not $remoteSizes.ContainsKey($dir)) {
            $sizes = New-Object 'System.Collections.Generic.Dictionary[string,long]' ([System.StringComparer]::Ordinal)
            $listing = $null
            # 550: the directory is not there yet. Anything else is a broken session.
            try { $listing = $ftp.ListDirectory($dir) } catch { if ($ftp.LastCode -ne 550) { throw } }
            foreach ($entry in (ConvertFrom-PS5FtpListing -Listing $listing)) {
                if (-not $entry.IsDirectory) { $sizes[$entry.Name] = $entry.Size }
            }
            $remoteSizes[$dir] = $sizes
        }
        $size = 0L
        if ($remoteSizes[$dir].TryGetValue($remotePath.Substring($slash + 1), [ref]$size)) { return $size }
        return -1L
    }

    $progressWatch = [System.Diagnostics.Stopwatch]::StartNew()
    $writeProgress = {
        param($activity, $filesDone, $bytesDone, [switch]$Now)
        if (-not $Now -and $progressWatch.ElapsedMilliseconds -lt 250) { return }
        $progressWatch.Restart()
        $p = Get-PS5TransferProgress -FilesDone $filesDone -FilesTotal $files.Count -BytesDone $bytesDone -BytesTotal $bytesTotal `
            -SkippedFiles $skipped -SkippedBytes $skippedBytes -ElapsedSeconds $stopwatch.Elapsed.TotalSeconds
        Write-Progress -Activity $activity -Status $p.Status -PercentComplete $p.Percent -SecondsRemaining $p.SecondsRemaining
    }

    $session = New-PS5FtpSession -ComputerName $ComputerName -Port $Port -Password $Password
    try {
        if (-not $VerifyOnly) {
            Write-Progress -Activity "Uploading to $remoteRootTrimmed" -Status 'Creating folders'
            $session.NewDirectoryTree($RemoteRoot)
            # Get-ChildItem -Recurse lists a parent before its children
            foreach ($dir in Get-ChildItem -LiteralPath $localRootFull -Recurse -Directory) {
                # 550 when it already exists
                $null = $session.Invoke("MKD $(& $toRemotePath $dir.FullName)")
            }

            $filesDone = 0
            [long]$bytesDone = 0
            foreach ($file in $files) {
                & $writeProgress "Uploading to $remoteRootTrimmed" $filesDone $bytesDone
                $remote = & $toRemotePath $file.FullName
                try {
                    if (-not $Force -and (& $getRemoteSize $session $remote) -eq $file.Length) {
                        $skipped++
                        $skippedBytes += $file.Length
                    } else {
                        $null = $session.SendFile($file.FullName, $remote)
                        $uploaded++
                    }
                } catch {
                    $failedPaths[$remote] = "$_"
                    $problems += "$remote : $_"
                    Write-Warning $problems[-1]
                    # a broken transfer leaves unread replies on the control connection; start fresh
                    $session.Close()
                    $session = New-PS5FtpSession -ComputerName $ComputerName -Port $Port -Password $Password
                }
                $filesDone++
                $bytesDone += $file.Length
            }
            & $writeProgress "Uploading to $remoteRootTrimmed" $filesDone $bytesDone -Now
        }

        # Size check, against fresh listings. A mismatch on a SELF file (eboot.bin,
        # .prx) is ftpsrv reporting the decrypted size; confirm with
        # Receive-PS5Item -DisableSelfDecryption and a hash.
        $remoteSizes.Clear()
        $checked = 0
        foreach ($file in $files) {
            if ($progressWatch.ElapsedMilliseconds -ge 250) {
                $progressWatch.Restart()
                Write-Progress -Activity "Checking sizes in $remoteRootTrimmed" -Status ('{0:N0} of {1:N0} files' -f $checked, $files.Count) `
                    -PercentComplete ([int](100 * $checked / [math]::Max(1, $files.Count)))
            }
            $checked++
            $remote = & $toRemotePath $file.FullName
            if ($failedPaths.ContainsKey($remote)) { continue }
            $size = & $getRemoteSize $session $remote
            if ($size -lt 0) { $problems += "$remote : missing"; Write-Warning $problems[-1]; continue }
            if ($size -ne $file.Length) {
                $problems += "$remote : remote $size != local $($file.Length) (SELF file? verify with Receive-PS5Item -DisableSelfDecryption)"
                Write-Warning $problems[-1]
            }
        }
    } finally {
        Write-Progress -Activity "Uploading to $remoteRootTrimmed" -Completed
        $session.Close()
    }

    $stopwatch.Stop()
    return [pscustomobject]@{
        Total    = $files.Count
        Uploaded = $uploaded
        Skipped  = $skipped
        Seconds  = [math]::Round($stopwatch.Elapsed.TotalSeconds, 1)
        Problems = $problems
    }
}
