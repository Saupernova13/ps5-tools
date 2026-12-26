# pldmgr (PS5 Payload Manager, :8084) client. pldmgr rewrites autoload.txt
# atomically; never hand-edit that file, always go through Set-PS5PldmgrConfig.

function Get-PS5PldmgrConfig {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$ComputerName)

    $raw = Invoke-PS5ConsoleHttp -ComputerName $ComputerName -Port 8084 -Method GET -Path '/get_config' -TimeoutSec 4
    if (-not $raw) { throw "pldmgr did not answer on ${ComputerName}:8084 (get_config)" }
    return ($raw | ConvertFrom-Json)
}

function New-PS5AutoloadBody {
    # The exact JSON pldmgr's set_config expects: one AUTOLOAD_LIST string, comma
    # separated, in boot order.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string[]]$AutoloadList)

    return '{"AUTOLOAD_LIST":"' + ($AutoloadList -join ',') + '"}'
}

function Set-PS5PldmgrConfig {
    # The guard header (ConsoleHttp.ps1) is what makes this work at all. A
    # success reply is not trusted: read the list back and compare, so a
    # silently dropped write can never be reported as success again. The list
    # takes effect at the NEXT pldmgr start; the one loading now still finishes.
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ComputerName,
        [Parameter(Mandatory = $true)][string[]]$AutoloadList
    )

    $body = New-PS5AutoloadBody -AutoloadList $AutoloadList
    $raw = Invoke-PS5ConsoleHttp -ComputerName $ComputerName -Port 8084 -Method POST -Path '/set_config' -Body $body -TimeoutSec 4
    if (-not $raw) { throw "pldmgr did not accept set_config on ${ComputerName}:8084" }

    $config = Get-PS5PldmgrConfig -ComputerName $ComputerName
    $stored = @()
    if ($config.AUTOLOAD_LIST) { $stored = @($config.AUTOLOAD_LIST -split ',') }
    if (($stored -join ',') -ne (@($AutoloadList) -join ',')) {
        throw ("pldmgr accepted set_config but stored a different autoload list.`n" +
               "wanted: $($AutoloadList -join ',')`n" +
               "stored: $($stored -join ',')")
    }
    return $raw
}

function Invoke-PS5LoadPayloadByName {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ComputerName,
        [Parameter(Mandatory = $true)][string]$PayloadName
    )

    $raw = Invoke-PS5ConsoleHttp -ComputerName $ComputerName -Port 8084 -Method POST -Path "/loadpayload:$PayloadName" -TimeoutSec 10
    if ($null -eq $raw) { throw "pldmgr did not answer loadpayload:${PayloadName} on ${ComputerName}:8084" }
    # 0.6 answers failures as plain text (HTTP 400/500) that curl -s hands back as success
    if ("$raw".Trim() -ne 'OK') { throw "pldmgr refused loadpayload:${PayloadName}: $("$raw".Trim())" }
    return $raw
}

function Get-PS5PldmgrUrl {
    # The address of pldmgr's own web page for a console.
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$ComputerName)
    return "http://${ComputerName}:8084/"
}

function ConvertFrom-PS5PayloadList {
    # /list_payloads JSON -> one object per installed payload. pldmgr loads by
    # file name, path or (0.6) slot such as local/kstuff; the slot is what the
    # autoload list holds. 0.5 had only paths plus a meta object keyed by file name.
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Json)

    if (-not $Json -or -not $Json.Trim()) { return }
    $data = $Json | ConvertFrom-Json
    if ($data.items) {
        foreach ($item in @($data.items)) {
            if (-not $item) { continue }
            [pscustomobject]@{
                Name        = "$($item.filename)"
                DisplayName = "$($item.filename)"
                Version     = ''
                Description = ''
                Path        = "$($item.path)"
                Slot        = "$($item.slot)"
            }
        }
        foreach ($usb in @($data.usb)) {
            if ($usb -isnot [string] -or -not $usb) { continue }
            [pscustomobject]@{
                Name        = ($usb -split '/')[-1]
                DisplayName = ($usb -split '/')[-1]
                Version     = ''
                Description = ''
                Path        = $usb
                Slot        = $usb
            }
        }
        return
    }
    foreach ($path in @($data.payloads)) {
        if (-not $path) { continue }
        $name = ($path -split '/')[-1]
        $meta = $null
        if ($data.meta) { $property = $data.meta.PSObject.Properties[$name]; if ($property) { $meta = $property.Value } }
        [pscustomobject]@{
            Name        = $name
            DisplayName = if ($meta -and $meta.display_name) { "$($meta.display_name)" } else { $name }
            Version     = if ($meta) { "$($meta.version)" } else { '' }
            Description = if ($meta) { "$($meta.description)" } else { '' }
            Path        = $path
            Slot        = ''
        }
    }
}

function ConvertFrom-PS5ProcessList {
    # /processes_list JSON -> one object per process. IsPayload is pldmgr's
    # is_daemon flag: the payloads and the jailbreak's own daemons, not the
    # console's system processes.
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Json)

    if (-not $Json -or -not $Json.Trim()) { return }
    $data = $Json | ConvertFrom-Json
    foreach ($process in @($data.processes)) {
        if (-not $process) { continue }
        [pscustomobject]@{
            Id        = [int]$process.pid
            Name      = "$($process.name)"
            MemoryMB  = [double]$process.memory
            IsPayload = [bool]$process.is_daemon
        }
    }
}

function Get-PS5PayloadListRaw {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$ComputerName)

    return (Invoke-PS5ConsoleHttp -ComputerName $ComputerName -Port 8084 -Method GET -Path '/list_payloads' -TimeoutSec 10)
}

function Get-PS5ProcessListRaw {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$ComputerName)

    return (Invoke-PS5ConsoleHttp -ComputerName $ComputerName -Port 8084 -Method GET -Path '/processes_list' -TimeoutSec 10)
}

# A payload that crashes takes the running title down with its unsaved progress.
function Assert-PS5NoTitleRunning {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$ComputerName)

    $raw = Get-PS5ProcessListRaw -ComputerName $ComputerName
    if (-not $raw) { throw "pldmgr did not answer, so running titles cannot be checked. Close any game first, or use -Force." }
    if (@(ConvertFrom-PS5ProcessList -Json $raw | Where-Object { $_.Name -eq 'eboot.bin' }).Count -gt 0) {
        throw "A title is running. Close the game or app (PS5SX2 counts as one) first, or use -Force."
    }
}

function Stop-PS5ProcessById {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ComputerName,
        [Parameter(Mandatory = $true)][int]$Id
    )

    return (Invoke-PS5ConsoleHttp -ComputerName $ComputerName -Port 8084 -Method POST -Path "/process_kill?pid=$Id" -TimeoutSec 10)
}
