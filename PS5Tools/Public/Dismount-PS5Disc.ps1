function Dismount-PS5Disc {
<#
.SYNOPSIS
Ejects the disc in software, for a console whose eject button does not work.

.DESCRIPTION
Sends the bundled disc-eject payload to elfldr, then reads the result it writes
to /data/disc-eject.txt. Needs no SystemStateManager. Refuses while a title is
running, because a payload that crashes takes the title down with its unsaved
progress. This changes the console: confirm with the user first. An errno 5
result means the drive itself reports an I/O error, which no software eject fixes.

.PARAMETER Force
Send the payload even while a title is running, or when the process list cannot be read.

.PARAMETER WaitSec
How long to wait for the payload's result file.

.EXAMPLE
Dismount-PS5Disc -WhatIf

.EXAMPLE
Dismount-PS5Disc
#>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [switch]$Force,
        [int]$WaitSec = 30,
        [string]$ComputerName = ''
    )

    $target = Resolve-PS5Host -ComputerName $ComputerName -ProbePort 2121
    $resultPath = '/data/disc-eject.txt'

    if (-not $Force) {
        $raw = Get-PS5ProcessListRaw -ComputerName $target
        if (-not $raw) { throw "pldmgr did not answer, so running titles cannot be checked. Close any game first, or use -Force." }
        if (@(ConvertFrom-PS5ProcessList -Json $raw | Where-Object { $_.Name -eq 'eboot.bin' }).Count -gt 0) {
            throw "A title is running. Close the game or app (PS5SX2 counts as one) first, or use -Force."
        }
    }

    if (-not $PSCmdlet.ShouldProcess($target, 'Eject the disc')) { return }

    # an old result must never be read as the new one
    Invoke-PS5FtpOperation -ComputerName $target -Operation {
        param($session)
        $null = $session.Invoke("DELE $resultPath")
        if ($session.LastCode -ge 400 -and $session.GetSize($resultPath) -ge 0) {
            throw "Could not delete the previous result ${resultPath}: $($session.LastLine)"
        }
    }

    $elf = Join-Path (Split-Path -Parent $PSScriptRoot) 'Payloads\disc-eject\disc-eject.elf'
    $null = Invoke-PS5ElfSend -ComputerName $target -Path $elf

    $result = $null
    $deadline = (Get-Date).AddSeconds($WaitSec)
    do {
        Start-Sleep -Seconds 1
        $temp = [System.IO.Path]::GetTempFileName()
        try {
            $text = Invoke-PS5FtpOperation -ComputerName $target -Operation {
                param($session)
                if ($session.GetSize($resultPath) -lt 0) { return '' }
                $null = $session.ReceiveFile($resultPath, $temp)
                return (Get-Content -LiteralPath $temp -Raw)
            }
            # the payload creates then writes the file: an empty or partial line is not final
            $result = ConvertFrom-PS5DiscEjectResult -Text "$text"
        } catch {
            $result = $null  # dropped poll or partial line: retry until the deadline
        } finally {
            Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue
        }
    } while (-not $result -and (Get-Date) -lt $deadline)

    if (-not $result) {
        throw "The disc-eject payload was sent but reported nothing within ${WaitSec}s. Try: Get-PS5Log -Live -Pattern 'disc-eject'"
    }
    if (-not $result.Ejected) {
        $message = "Eject failed on $($result.Device): open=$($result.OpenError) allow=$($result.AllowError) eject=$($result.EjectError)."
        if ($result.OpenError -eq 5 -or $result.EjectError -eq 5) { $message += ' Errno 5: the drive itself reports an I/O error.' }
        throw $message
    }
    return $result
}
