# Desktop UI plumbing: the background runner and the small pure helpers.
#
# WPF event handlers run as scriptblocks bound to this module, so every handler
# keeps its state in the one module-scope table below ($script:PS5Gui) and never
# in function locals. Nothing here runs on a non-UI thread except the commands
# themselves, which run in one persistent background runspace; the UI polls it
# with a DispatcherTimer.

$script:PS5Gui = @{}

# ---- pure helpers -----------------------------------------------------------

function Format-PS5CommandLine {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Command,
        [hashtable]$Parameters = @{}
    )

    $quote = { param($value)
        if ($value -is [int] -or $value -is [long]) { "$value" }
        else { "'" + ("$value" -replace "'", "''") + "'" }
    }
    $parts = @($Command)
    foreach ($name in ($Parameters.Keys | Sort-Object)) {
        $value = $Parameters[$name]
        if ($value -is [bool] -or $value -is [switch]) {
            if ($value) { $parts += "-$name" } else { $parts += "-${name}:`$false" }
        }
        elseif ($value -is [array]) { $parts += "-$name " + ((@($value) | ForEach-Object { & $quote $_ }) -join ',') }
        else { $parts += "-$name " + (& $quote $value) }
    }
    return ($parts -join ' ')
}

# "/" + name is "/name", not "//name".
function Join-PS5RemotePath {
    [CmdletBinding()]
    param([string]$Directory, [string]$Name)
    return $Directory.TrimEnd('/') + '/' + $Name
}

function Get-PS5RemoteParent {
    [CmdletBinding()]
    param([string]$Path)
    $trimmed = $Path.TrimEnd('/')
    $slash = $trimmed.LastIndexOf('/')
    if ($slash -le 0) { return '/' }
    return $trimmed.Substring(0, $slash)
}

function Format-PS5Size {
    [CmdletBinding()]
    param([long]$Bytes)
    if ($Bytes -ge 1GB) { return '{0:N1} GB' -f ($Bytes / 1GB) }
    if ($Bytes -ge 1MB) { return '{0:N1} MB' -f ($Bytes / 1MB) }
    if ($Bytes -ge 1KB) { return '{0:N1} KB' -f ($Bytes / 1KB) }
    return "$Bytes bytes"
}

# ---- output box -------------------------------------------------------------

function Add-PS5GuiOutput {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Text)

    $g = $script:PS5Gui
    $box = $g.OutputBox
    $box.AppendText($Text.TrimEnd("`r", "`n") + "`r`n")
    if ($box.Text.Length -gt 400000) { $box.Text = $box.Text.Substring($box.Text.Length - 300000) }
    $box.ScrollToEnd()
}

# Runs one UI action; whatever it throws lands in the output box, never in WPF.
function Invoke-PS5GuiAction {
    [CmdletBinding()]
    param([string]$Name)

    try { & $script:PS5Gui.Actions[$Name] }
    catch { Add-PS5GuiOutput "ERROR: $($_.Exception.Message)" }
}

# ---- background runner ------------------------------------------------------

function Open-PS5GuiRunspace {
    [CmdletBinding()]
    param()

    $g = $script:PS5Gui
    $state = [initialsessionstate]::CreateDefault()
    try { $state.ExecutionPolicy = 'Bypass' } catch { }
    $manifest = Join-Path $ExecutionContext.SessionState.Module.ModuleBase 'PS5Tools.psd1'
    $state.ImportPSModule(@($manifest))
    $g.Runspace = [runspacefactory]::CreateRunspace($state)
    $g.Runspace.Open()
}

function Set-PS5GuiBusy {
    [CmdletBinding()]
    param([bool]$Busy)

    $g = $script:PS5Gui
    $g.MainTabs.IsEnabled = -not $Busy
    $g.ReconnectButton.IsEnabled = -not $Busy
    $g.StopButton.IsEnabled = $Busy
    $g.WorkingLabel.Visibility = if ($Busy) { 'Visible' } else { 'Collapsed' }
    if (-not $Busy) { Set-PS5GuiProgress $null }
}

# Shows the newest Write-Progress record of the running job; $null or a
# Completed record hides the bar.
function Set-PS5GuiProgress {
    [CmdletBinding()]
    param([System.Management.Automation.ProgressRecord]$Record)

    $g = $script:PS5Gui
    if (-not $Record -or $Record.RecordType -eq 'Completed') {
        $g.JobProgress.Visibility = 'Collapsed'
        $g.JobProgressText.Text = ''
        return
    }
    $g.JobProgress.Visibility = 'Visible'
    $g.JobProgress.IsIndeterminate = $Record.PercentComplete -lt 0
    if ($Record.PercentComplete -ge 0) { $g.JobProgress.Value = $Record.PercentComplete }
    $g.JobProgressText.Text = Format-PS5GuiProgressText -Record $Record
}

function Format-PS5GuiProgressText {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][System.Management.Automation.ProgressRecord]$Record)

    $text = $Record.Activity
    if ($Record.StatusDescription -and $Record.StatusDescription -ne 'Processing') { $text += ": $($Record.StatusDescription)" }
    if ($Record.PercentComplete -ge 0) { $text = "$($Record.PercentComplete)%  $text" }
    if ($Record.SecondsRemaining -ge 0) { $text += ", about $(Format-PS5Duration $Record.SecondsRemaining) left" }
    return $text
}

# Steps: @{ Command = '<public command>'; Parameters = @{ ... } }. -ComputerName is
# added from the connected host. -Quiet keeps plain output out of the box (for
# commands whose result is shown somewhere else, like the file list).
# Returns $true when the job started.
function Start-PS5GuiJob {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object[]]$Steps,
        [scriptblock]$OnDone,
        [switch]$Quiet
    )

    $g = $script:PS5Gui
    if ($g.Job) { Add-PS5GuiOutput 'Please wait for the current job to finish (or press Stop).'; return $false }
    if (-not $g.Runspace) { Add-PS5GuiOutput 'The background worker is not ready yet.'; return $false }

    $ps = [powershell]::Create()
    $ps.Runspace = $g.Runspace
    $echo = New-Object System.Collections.Generic.List[string]
    $first = $true
    foreach ($step in $Steps) {
        $parameters = @{}
        if ($step.Parameters) { foreach ($key in $step.Parameters.Keys) { $parameters[$key] = $step.Parameters[$key] } }
        $echo.Add('> ' + (Format-PS5CommandLine -Command $step.Command -Parameters $parameters))
        if ((Get-Command $step.Command).Parameters.ContainsKey('ComputerName')) {
            if (-not $g.Host) {
                $ps.Dispose()
                Add-PS5GuiOutput 'No PS5 is connected. Turn it on, run the jailbreak, then press Reconnect.'
                return $false
            }
            $parameters['ComputerName'] = $g.Host
        }
        if (-not $first) { [void]$ps.AddStatement() }
        $first = $false
        [void]$ps.AddCommand($step.Command)
        if ($parameters.Count -gt 0) { [void]$ps.AddParameters($parameters) }
    }
    foreach ($line in $echo) { Add-PS5GuiOutput $line }

    $inputCollection = New-Object 'System.Management.Automation.PSDataCollection[psobject]'
    $inputCollection.Complete()
    $output = New-Object 'System.Management.Automation.PSDataCollection[psobject]'
    $g.Job = @{
        PS       = $ps
        Output   = $output
        Handle   = $ps.BeginInvoke($inputCollection, $output)
        OnDone   = $OnDone
        Quiet    = [bool]$Quiet
        All      = New-Object System.Collections.ArrayList
        Stopping = $false
    }
    Set-PS5GuiBusy $true
    return $true
}

function Stop-PS5GuiJob {
    [CmdletBinding()]
    param()

    $job = $script:PS5Gui.Job
    if ($job -and -not $job.Stopping) {
        $job.Stopping = $true
        [void]$job.PS.BeginStop($null, $null)
    }
}

# Moves everything the job has produced so far into the output box.
function Read-PS5GuiJobStreams {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)]$Job)

    foreach ($record in $Job.PS.Streams.Information.ReadAll()) { Add-PS5GuiOutput "$($record.MessageData)" }
    foreach ($record in $Job.PS.Streams.Warning.ReadAll()) { Add-PS5GuiOutput "WARNING: $($record.Message)" }
    foreach ($record in $Job.PS.Streams.Error.ReadAll()) {
        $message = if ($record.Exception) { $record.Exception.Message } else { "$record" }
        Add-PS5GuiOutput "ERROR: $message"
    }

    $batch = New-Object System.Collections.ArrayList
    $flush = {
        if ($batch.Count -gt 0) { Add-PS5GuiOutput ((($batch | Out-String -Width 160) -split "`r?`n" | Where-Object { $_ }) -join "`r`n"); $batch.Clear() }
    }
    foreach ($item in $Job.Output.ReadAll()) {
        [void]$Job.All.Add($item)
        if ($Job.Quiet) { continue }
        $base = if ($item -is [System.Management.Automation.PSObject]) { $item.BaseObject } else { $item }
        if ($base -is [string]) { & $flush; Add-PS5GuiOutput $base } else { [void]$batch.Add($item) }
    }
    & $flush
}

# Called by the DispatcherTimer every ~150 ms.
function Update-PS5GuiJob {
    [CmdletBinding()]
    param()

    $g = $script:PS5Gui
    $job = $g.Job
    if (-not $job) { return }

    $finished = $job.Handle.IsCompleted
    Read-PS5GuiJobStreams -Job $job
    $progress = $job.PS.Streams.Progress.ReadAll()
    if ($progress.Count -gt 0) { Set-PS5GuiProgress $progress[$progress.Count - 1] }
    if (-not $finished) { return }

    $succeeded = $true
    try { $null = $job.PS.EndInvoke($job.Handle) }
    catch {
        $succeeded = $false
        if (-not $job.Stopping) { Add-PS5GuiOutput "ERROR: $($_.Exception.GetBaseException().Message)" }
    }
    if ($job.PS.HadErrors) { $succeeded = $false }
    Read-PS5GuiJobStreams -Job $job
    $job.PS.Dispose()
    $g.Job = $null
    Set-PS5GuiBusy $false
    Add-PS5GuiOutput $(if ($job.Stopping) { '[stopped]' } elseif ($succeeded) { '[done]' } else { '[failed]' })

    if ($job.OnDone) {
        try { & $job.OnDone @($job.All) $succeeded }
        catch { Add-PS5GuiOutput "ERROR: $($_.Exception.Message)" }
    }
}

# ---- dialogs ----------------------------------------------------------------

function Confirm-PS5Gui {
    [CmdletBinding()]
    param([string]$Text)
    $answer = [System.Windows.MessageBox]::Show($script:PS5Gui.Window, $Text, 'PS5 Tools', 'YesNo', 'Question')
    return $answer -eq 'Yes'
}

function Select-PS5GuiFolder {
    [CmdletBinding()]
    param([string]$Description = '', [string]$SelectedPath = '')
    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = $Description
    if ($SelectedPath) { $dialog.SelectedPath = $SelectedPath }
    if ($dialog.ShowDialog() -eq 'OK') { return $dialog.SelectedPath }
}

function Select-PS5GuiFile {
    [CmdletBinding()]
    param([string]$Filter = 'All files|*.*', [switch]$Multiple, [switch]$Save)
    $dialog = if ($Save) { New-Object Microsoft.Win32.SaveFileDialog } else { New-Object Microsoft.Win32.OpenFileDialog }
    $dialog.Filter = $Filter
    if ($Multiple) { $dialog.Multiselect = $true }
    if ($dialog.ShowDialog($script:PS5Gui.Window)) { return @($dialog.FileNames) }
}

# ---- window -----------------------------------------------------------------

# Builds the window from the XAML and registers every named control in $script:PS5Gui.
function New-PS5GuiWindow {
    [CmdletBinding()]
    param()

    $xamlPath = Join-Path $ExecutionContext.SessionState.Module.ModuleBase 'Gui\MainWindow.xaml'
    $text = Get-Content -LiteralPath $xamlPath -Raw -Encoding UTF8
    $reader = New-Object System.Xml.XmlNodeReader ([xml]$text)
    $window = [System.Windows.Markup.XamlReader]::Load($reader)

    $script:PS5Gui = @{
        Window = $window; Host = $null; Runspace = $null; Job = $null; Timer = $null; Started = $false; ListedPath = '/'; Actions = @{}
        AutoloadItems = New-Object 'System.Collections.ObjectModel.ObservableCollection[string]'; PayloadsLoadedFor = $null
    }
    foreach ($match in [regex]::Matches($text, 'x:Name="([^"]+)"')) {
        $script:PS5Gui[$match.Groups[1].Value] = $window.FindName($match.Groups[1].Value)
    }
    $script:PS5Gui.AutoloadList.ItemsSource = $script:PS5Gui.AutoloadItems
    $script:PS5Gui.LogBox.ItemsSource = @((Get-PS5LogCatalogue).Keys)
    $script:PS5Gui.LogBox.SelectedIndex = 0
    return $window
}

function Set-PS5GuiStatus {
    [CmdletBinding()]
    param([string]$Address)

    $g = $script:PS5Gui
    $g.Host = $Address
    if ($Address) {
        $g.StatusDot.Fill = [System.Windows.Media.Brushes]::SeaGreen
        $g.StatusText.Text = "Connected to $Address"
    }
    else {
        $g.StatusDot.Fill = [System.Windows.Media.Brushes]::Firebrick
        $g.StatusText.Text = 'No PS5 found. Turn it on, run the jailbreak, then Reconnect, or add its address in Settings.'
    }
    Set-PS5GuiPldmgrLink
}

function Connect-PS5Gui {
    [CmdletBinding()]
    param()

    $g = $script:PS5Gui
    $g.Host = $null
    $g.StatusDot.Fill = [System.Windows.Media.Brushes]::Gray
    $g.StatusText.Text = 'Looking for your PS5...'
    $started = Start-PS5GuiJob -Steps @(@{ Command = 'Resolve-PS5Console'; Parameters = @{} }) -OnDone {
        param($all, $ok)
        $address = @($all | ForEach-Object { "$_" } | Where-Object { $_ }) | Select-Object -First 1
        Set-PS5GuiStatus $address
        Import-PS5GuiSettings
        if ($address) { Update-PS5GuiFiles }
    }
    if (-not $started) { Set-PS5GuiStatus $null }
}

function Import-PS5GuiSettings {
    [CmdletBinding()]
    param()

    $g = $script:PS5Gui
    $config = Get-PS5Config
    $g.HostsBox.Text = @($config.Hosts) -join "`r`n"
    $g.ConfigPathText.Text = $config.Path
    $g.EnvHostsText.Text = if ($config.EnvironmentHosts.Count -gt 0) {
        "Also tried first, from environment variables: $($config.EnvironmentHosts -join ', ')"
    } else { '' }
}

function Update-PS5GuiFiles {
    [CmdletBinding()]
    param()

    $g = $script:PS5Gui
    $path = $g.PathBox.Text.Trim()
    if (-not $path) { $path = '/' }
    $g.PathBox.Text = $path
    [void](Start-PS5GuiJob -Quiet -Steps @(@{ Command = 'Get-PS5ChildItem'; Parameters = @{ Remote = $path } }) -OnDone {
        param($all, $ok)
        if (-not $ok) { return }
        $g = $script:PS5Gui
        $listing = (@($all | ForEach-Object { "$_" })) -join "`n"
        $entries = @(ConvertFrom-PS5FtpListing -Listing $listing | Sort-Object @{ Expression = 'IsDirectory'; Descending = $true }, Name)
        $g.ListedPath = $g.PathBox.Text
        $g.FilesList.ItemsSource = @($entries | ForEach-Object {
            [pscustomobject]@{
                Name        = $_.Name
                IsDirectory = $_.IsDirectory
                SizeText    = if ($_.IsDirectory) { 'folder' } else { Format-PS5Size $_.Size }
            }
        })
    })
}

# One job, then refresh the file list when it finishes.
function Start-PS5GuiFileJob {
    [CmdletBinding()]
    param([object[]]$Steps)
    [void](Start-PS5GuiJob -Steps $Steps -OnDone { Update-PS5GuiFiles })
}

# ---- Payloads tab -----------------------------------------------------------

# pldmgr and elfldr carry every payload command; stopping either cuts the GUI off
# until the next jailbreak. pldmgr's own page refuses the same two.
function Test-PS5ProtectedProcess {
    [CmdletBinding()]
    param([string]$Name)
    return @('pldmgr.elf', 'elfldr.elf') -contains $Name
}

# What the autoload list calls a payload: its slot (local/kstuff) since pldmgr 0.6, its file name before.
function Get-PS5AutoloadEntry {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][object]$Payload)
    if ($Payload.Slot) { return $Payload.Slot }
    return $Payload.Name
}

# Checks an autoload list before it is saved. Returns @{ Message; Blocking }
# items: blocking ones stop the save, the rest are shown as warnings.
function Test-PS5AutoloadList {
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()][string[]]$AutoloadList = @(),
        [AllowEmptyCollection()][string[]]$Installed = @()
    )

    # "!3000" is pldmgr's pause: it may repeat and is no payload
    $list = @($AutoloadList | Where-Object { $_ -and $_ -notmatch '^!\d+$' })
    if ($list.Count -eq 0) {
        return [pscustomobject]@{ Message = 'The autoload list is empty; add at least one payload.'; Blocking = $true }
    }
    $duplicates = @($list | Group-Object | Where-Object Count -gt 1 | ForEach-Object Name)
    if ($duplicates.Count -gt 0) {
        [pscustomobject]@{ Message = "Listed more than once: $($duplicates -join ', '). Remove the extra copy."; Blocking = $true }
    }
    $kstuff = @($list | Where-Object { $_ -match 'kstuff' })
    if ($kstuff.Count -gt 1) {
        [pscustomobject]@{ Message = "More than one kstuff build ($($kstuff -join ', ')). kstuff replaces, it does not stack: keep one."; Blocking = $true }
    }
    elseif ($kstuff.Count -eq 1 -and $list[0] -ne $kstuff[0]) {
        [pscustomobject]@{ Message = "$($kstuff[0]) is not first. Nothing else launches properly until the kernel is patched."; Blocking = $false }
    }
    elseif ($kstuff.Count -eq 0) {
        [pscustomobject]@{ Message = 'There is no kstuff in the list.'; Blocking = $false }
    }
    $real = @($Installed | Where-Object { $_ })
    if ($real.Count -gt 0) {
        $missing = @($list | Where-Object { $real -notcontains $_ })
        if ($missing.Count -gt 0) {
            [pscustomobject]@{ Message = "Not installed in Payload Manager: $($missing -join ', ')."; Blocking = $false }
        }
    }
}

function Set-PS5GuiPldmgrLink {
    [CmdletBinding()]
    param()

    $g = $script:PS5Gui
    if ($g.Host) {
        $g.PldmgrLinkText.Text = Get-PS5PldmgrUrl -ComputerName $g.Host
        $g.PldmgrLink.IsEnabled = $true
    }
    else {
        $g.PldmgrLinkText.Text = '(connect to a PS5 first)'
        $g.PldmgrLink.IsEnabled = $false
    }
}

function Set-PS5GuiInstalled {
    [CmdletBinding()]
    param([object[]]$Payloads)
    $script:PS5Gui.InstalledList.ItemsSource = @($Payloads | Sort-Object Name)
}

function Set-PS5GuiProcesses {
    [CmdletBinding()]
    param([object[]]$Processes)
    $script:PS5Gui.ProcessesList.ItemsSource = @($Processes | ForEach-Object {
        [pscustomobject]@{ Id = $_.Id; Name = $_.Name; MemoryText = ('{0:N1} MB' -f $_.MemoryMB) }
    })
}

function Set-PS5GuiAutoloadItems {
    [CmdletBinding()]
    param([AllowEmptyCollection()][string[]]$Names = @())
    $items = $script:PS5Gui.AutoloadItems
    $items.Clear()
    foreach ($name in $Names) { if ($name) { $items.Add($name) } }
}

function Move-PS5GuiAutoloadItem {
    [CmdletBinding()]
    param([int]$Offset)

    $g = $script:PS5Gui
    $index = $g.AutoloadList.SelectedIndex
    if ($index -lt 0) { Add-PS5GuiOutput 'Select a payload in the autoload list first.'; return }
    $target = $index + $Offset
    if ($target -lt 0 -or $target -ge $g.AutoloadItems.Count) { return }
    $g.AutoloadItems.Move($index, $target)
    $g.AutoloadList.SelectedIndex = $target
    $g.AutoloadList.ScrollIntoView($g.AutoloadList.SelectedItem)
}

function Get-PS5GuiProcessStep {
    [CmdletBinding()]
    param()
    $parameters = @{}
    if ($script:PS5Gui.ProcessesAllCheck.IsChecked) { $parameters.All = $true }
    return @{ Command = 'Get-PS5Process'; Parameters = $parameters }
}

function Split-PS5GuiPayloadResults {
    [CmdletBinding()]
    param([AllowEmptyCollection()][object[]]$Results = @())

    $split = @{ Payloads = @(); Processes = @(); Autoload = @() }
    foreach ($item in $Results) {
        if ($null -eq $item) { continue }
        $base = $item.PSObject.BaseObject
        if ($base -is [string]) { $split.Autoload += $base }
        elseif ($item.PSObject.Properties['Path']) { $split.Payloads += $item }
        elseif ($item.PSObject.Properties['Id']) { $split.Processes += $item }
    }
    return $split
}

# Installed, running and autoload in one job. The three results are told apart
# by shape: payloads have a Path, processes an Id, autoload entries are strings.
function Update-PS5GuiPayloads {
    [CmdletBinding()]
    param()

    $steps = @(
        @{ Command = 'Get-PS5Payload'; Parameters = @{} }
        (Get-PS5GuiProcessStep)
        @{ Command = 'Get-PS5Autoload'; Parameters = @{} }
    )
    $started = Start-PS5GuiJob -Quiet -Steps $steps -OnDone {
        param($all, $ok)
        $split = Split-PS5GuiPayloadResults @($all)
        $payloads = $split.Payloads; $processes = $split.Processes; $autoload = $split.Autoload
        if ($payloads.Count -gt 0 -or $ok) { Set-PS5GuiInstalled $payloads }
        if ($processes.Count -gt 0 -or $ok) { Set-PS5GuiProcesses $processes }
        if ($autoload.Count -gt 0 -or $ok) { Set-PS5GuiAutoloadItems $autoload }
        Add-PS5GuiOutput "Installed: $($payloads.Count). Running: $($processes.Count). In autoload: $($autoload.Count)."
    }
    if ($started) { $script:PS5Gui.PayloadsLoadedFor = $script:PS5Gui.Host }
}

function Update-PS5GuiProcesses {
    [CmdletBinding()]
    param()
    [void](Start-PS5GuiJob -Quiet -Steps @(Get-PS5GuiProcessStep) -OnDone {
        param($all, $ok)
        if ($ok) { Set-PS5GuiProcesses @($all) }
    })
}

function Update-PS5GuiAutoload {
    [CmdletBinding()]
    param()
    [void](Start-PS5GuiJob -Quiet -Steps @(@{ Command = 'Get-PS5Autoload'; Parameters = @{} }) -OnDone {
        param($all, $ok)
        if ($ok) { Set-PS5GuiAutoloadItems @($all | ForEach-Object { "$_" }) }
    })
}

function Get-PS5GuiLogParameters {
    [CmdletBinding()]
    param()

    $g = $script:PS5Gui
    $name = $g.LogBox.Text.Trim()
    if (-not $name) { throw 'Pick a log first.' }
    $parameters = @{}
    if ($name.StartsWith('/')) { $parameters.Remote = $name } else { $parameters.Log = $name }
    if ($g.LogPatternBox.Text.Trim()) { $parameters.Pattern = $g.LogPatternBox.Text.Trim() }
    $tail = 0
    if (-not [int]::TryParse($g.LogTailBox.Text.Trim(), [ref]$tail)) { throw '"Last lines" must be a number (0 = all).' }
    if ($tail -gt 0) { $parameters.Tail = $tail }
    return $parameters
}

function Initialize-PS5GuiHandlers {
    [CmdletBinding()]
    param()

    $g = $script:PS5Gui
    $actions = $g.Actions

    # ---- connection / output
    $actions.ReconnectButton = { Connect-PS5Gui }
    $actions.StopButton = { Stop-PS5GuiJob }
    $actions.ClearButton = { $script:PS5Gui.OutputBox.Clear() }

    # ---- Files
    $actions.RefreshButton = { Update-PS5GuiFiles }
    $actions.OpenButton = { Update-PS5GuiFiles }
    $actions.PathBox_Enter = { Update-PS5GuiFiles }
    $actions.UpButton = {
        $g = $script:PS5Gui
        $g.PathBox.Text = Get-PS5RemoteParent $g.PathBox.Text
        Update-PS5GuiFiles
    }
    $actions.FilesList_DoubleClick = {
        $g = $script:PS5Gui
        $item = $g.FilesList.SelectedItem
        if ($item -and $item.IsDirectory) {
            $g.PathBox.Text = Join-PS5RemotePath $g.ListedPath $item.Name
            Update-PS5GuiFiles
        }
    }
    $actions.UploadFilesButton = {
        $g = $script:PS5Gui
        $files = Select-PS5GuiFile -Multiple
        if (-not $files) { return }
        $folder = $g.ListedPath
        Start-PS5GuiFileJob @($files | ForEach-Object {
            @{ Command = 'Send-PS5Item'; Parameters = @{ Local = $_; Remote = (Join-PS5RemotePath $folder (Split-Path -Leaf $_)) } }
        })
    }
    $actions.UploadFolderButton = {
        $g = $script:PS5Gui
        $local = Select-PS5GuiFolder -Description 'Folder to upload'
        if (-not $local) { return }
        $leaf = Split-Path -Leaf $local
        if (-not $leaf) { Add-PS5GuiOutput 'Pick a folder, not a whole drive.'; return }
        Start-PS5GuiFileJob @(@{ Command = 'Send-PS5Folder'; Parameters = @{ LocalRoot = $local; RemoteRoot = (Join-PS5RemotePath $g.ListedPath $leaf) } })
    }
    $actions.DownloadButton = {
        $g = $script:PS5Gui
        $selected = @($g.FilesList.SelectedItems)
        if ($selected.Count -eq 0) { Add-PS5GuiOutput 'Select the files to download first.'; return }
        $folders = @($selected | Where-Object { $_.IsDirectory })
        if ($folders.Count -gt 0) { Add-PS5GuiOutput "Folders cannot be downloaded, skipping: $(($folders | ForEach-Object Name) -join ', ')" }
        $files = @($selected | Where-Object { -not $_.IsDirectory })
        if ($files.Count -eq 0) { return }
        $destination = Select-PS5GuiFolder -Description 'Save the files in'
        if (-not $destination) { return }
        $listed = $g.ListedPath
        [void](Start-PS5GuiJob -Steps @($files | ForEach-Object {
            @{ Command = 'Receive-PS5Item'; Parameters = @{ Remote = (Join-PS5RemotePath $listed $_.Name); Local = (Join-Path $destination $_.Name) } }
        }))
    }
    $actions.NewFolderButton = {
        $g = $script:PS5Gui
        $name = [Microsoft.VisualBasic.Interaction]::InputBox('Name for the new folder:', 'New folder', '')
        if (-not $name.Trim()) { return }
        Start-PS5GuiFileJob @(@{ Command = 'New-PS5Directory'; Parameters = @{ Remote = (Join-PS5RemotePath $g.ListedPath $name.Trim()) } })
    }
    $actions.RenameButton = {
        $g = $script:PS5Gui
        $selected = @($g.FilesList.SelectedItems)
        if ($selected.Count -ne 1) { Add-PS5GuiOutput 'Select exactly one item to rename or move.'; return }
        $from = Join-PS5RemotePath $g.ListedPath $selected[0].Name
        $to = [Microsoft.VisualBasic.Interaction]::InputBox('New full path:', 'Rename / move', $from)
        if (-not $to.Trim() -or $to.Trim() -eq $from) { return }
        Start-PS5GuiFileJob @(@{ Command = 'Move-PS5Item'; Parameters = @{ Remote = $from; To = $to.Trim() } })
    }
    $actions.UnpackButton = {
        $g = $script:PS5Gui
        $files = @($g.FilesList.SelectedItems | Where-Object { -not $_.IsDirectory -and $_.Name -like '*.nsz' })
        if ($files.Count -eq 0) { Add-PS5GuiOutput 'Select the .nsz files to unpack first.'; return }
        Add-PS5GuiOutput 'The console does the unpacking and goes on with the current file when you press Stop. The .nsz stays.'
        $listed = $g.ListedPath
        Start-PS5GuiFileJob @($files | ForEach-Object {
            @{ Command = 'Expand-PS5Nsz'; Parameters = @{ Remote = (Join-PS5RemotePath $listed $_.Name) } }
        })
    }
    $actions.InstallPkgButton = {
        $g = $script:PS5Gui
        $files = @($g.FilesList.SelectedItems | Where-Object { -not $_.IsDirectory -and $_.Name -like '*.pkg' })
        if ($files.Count -eq 0) { Add-PS5GuiOutput 'Select the .pkg files to install first.'; return }
        if (-not (Confirm-PS5Gui ("Install on the PS5? This can disturb a running game.`n`n" + (($files | ForEach-Object Name) -join "`n")))) { return }
        Add-PS5GuiOutput 'The console does the installing and goes on when you press Stop. The .pkg stays.'
        $listed = $g.ListedPath
        Start-PS5GuiFileJob @($files | ForEach-Object {
            @{ Command = 'Install-PS5Pkg'; Parameters = @{ Remote = (Join-PS5RemotePath $listed $_.Name) } }
        })
    }
    $actions.DeleteButton = {
        $g = $script:PS5Gui
        $selected = @($g.FilesList.SelectedItems)
        if ($selected.Count -eq 0) { Add-PS5GuiOutput 'Select what to delete first.'; return }
        if (-not (Confirm-PS5Gui ("Delete from the PS5? This cannot be undone.`n`n" + (($selected | ForEach-Object Name) -join "`n")))) { return }
        $listed = $g.ListedPath
        Start-PS5GuiFileJob @($selected | ForEach-Object {
            $full = Join-PS5RemotePath $listed $_.Name
            if ($_.IsDirectory) { @{ Command = 'Remove-PS5Folder'; Parameters = @{ Remote = $full; Confirm = $false } } }
            else { @{ Command = 'Remove-PS5Item'; Parameters = @{ Remote = $full } } }
        })
    }

    # ---- Payloads
    $actions.PayloadBrowseButton = {
        $file = Select-PS5GuiFile -Filter 'Payloads (*.elf)|*.elf|All files|*.*'
        if ($file) { $script:PS5Gui.PayloadFileBox.Text = $file[0] }
    }
    $actions.PayloadSendButton = {
        $file = $script:PS5Gui.PayloadFileBox.Text.Trim()
        if (-not $file) { Add-PS5GuiOutput 'Choose a payload file first.'; return }
        [void](Start-PS5GuiJob -Steps @(@{ Command = 'Send-PS5Elf'; Parameters = @{ File = $file } }))
    }
    $actions.PayloadsRefreshButton = { Update-PS5GuiPayloads }
    $actions.PldmgrLink_Navigate = {
        $g = $script:PS5Gui
        if (-not $g.Host) { Add-PS5GuiOutput 'No PS5 is connected.'; return }
        $url = Get-PS5PldmgrUrl -ComputerName $g.Host
        Add-PS5GuiOutput "Opening $url"
        Start-Process $url
    }
    $actions.PayloadStartButton = {
        $item = $script:PS5Gui.InstalledList.SelectedItem
        if (-not $item) { Add-PS5GuiOutput 'Select an installed payload first.'; return }
        [void](Start-PS5GuiJob -Steps @(@{ Command = 'Invoke-PS5Payload'; Parameters = @{ Name = $item.Name } }) -OnDone {
            param($all, $ok)
            if ($ok) { Update-PS5GuiProcesses }
        })
    }
    $actions.ProcessesRefreshButton = { Update-PS5GuiProcesses }
    $actions.ProcessesAllCheck_Changed = { Update-PS5GuiProcesses }
    $actions.ProcessStopButton = {
        $item = $script:PS5Gui.ProcessesList.SelectedItem
        if (-not $item) { Add-PS5GuiOutput 'Select a running process first.'; return }
        if (Test-PS5ProtectedProcess $item.Name) {
            Add-PS5GuiOutput "$($item.Name) cannot be stopped from here: PS5 Tools needs it to talk to the console."
            return
        }
        if (-not (Confirm-PS5Gui "Stop $($item.Name) (process $($item.Id)) on the PS5?")) { return }
        [void](Start-PS5GuiJob -Steps @(@{ Command = 'Stop-PS5Process'; Parameters = @{ Id = [int]$item.Id } }) -OnDone { Update-PS5GuiProcesses })
    }
    $actions.AutoloadAddButton = {
        $g = $script:PS5Gui
        $item = $g.InstalledList.SelectedItem
        if (-not $item) { Add-PS5GuiOutput 'Select an installed payload first.'; return }
        $entry = Get-PS5AutoloadEntry $item
        if ($g.AutoloadItems.Contains($entry)) { Add-PS5GuiOutput "$entry is already in the autoload list."; return }
        $g.AutoloadItems.Add($entry)
        $g.AutoloadList.SelectedIndex = $g.AutoloadItems.Count - 1
        Add-PS5GuiOutput "Added $entry to the end of the list. Press Save to PS5 to keep it."
    }
    $actions.AutoloadUpButton = { Move-PS5GuiAutoloadItem -1 }
    $actions.AutoloadDownButton = { Move-PS5GuiAutoloadItem 1 }
    $actions.AutoloadRemoveButton = {
        $g = $script:PS5Gui
        $index = $g.AutoloadList.SelectedIndex
        if ($index -lt 0) { Add-PS5GuiOutput 'Select a payload in the autoload list first.'; return }
        $g.AutoloadItems.RemoveAt($index)
        if ($g.AutoloadItems.Count -gt 0) { $g.AutoloadList.SelectedIndex = [Math]::Min($index, $g.AutoloadItems.Count - 1) }
    }
    $actions.AutoloadLoadButton = { Update-PS5GuiAutoload }
    $actions.AutoloadSaveButton = {
        $g = $script:PS5Gui
        $lines = @($g.AutoloadItems)
        $installed = @($g.InstalledList.ItemsSource | ForEach-Object { $_.Slot; $_.Name })
        $problems = @(Test-PS5AutoloadList -AutoloadList $lines -Installed $installed)
        $blocking = @($problems | Where-Object Blocking)
        if ($blocking.Count -gt 0) { foreach ($p in $blocking) { Add-PS5GuiOutput $p.Message }; return }
        $text = "Save this autoload order on the PS5?`n`n" + (($lines | ForEach-Object -Begin { $n = 0 } -Process { $n++; "$n. $_" }) -join "`n")
        foreach ($p in $problems) { $text += "`n`nWarning: $($p.Message)" }
        $text += "`n`nIt takes effect after the next power-cycle and jailbreak."
        if (-not (Confirm-PS5Gui $text)) { return }
        [void](Start-PS5GuiJob -Steps @(@{ Command = 'Set-PS5Autoload'; Parameters = @{ AutoloadList = $lines } }) -OnDone { Update-PS5GuiAutoload })
    }

    # ---- Logs
    $actions.LogReadButton = {
        [void](Start-PS5GuiJob -Steps @(@{ Command = 'Get-PS5Log'; Parameters = (Get-PS5GuiLogParameters) }))
    }
    $actions.LogListButton = {
        [void](Start-PS5GuiJob -Steps @(@{ Command = 'Get-PS5Log'; Parameters = @{ List = $true } }))
    }
    $actions.LogLiveButton = {
        [void](Start-PS5GuiJob -Steps @(@{ Command = 'Get-PS5Log'; Parameters = @{ Live = $true; Seconds = 30 } }))
    }
    $actions.LogSaveButton = {
        $parameters = Get-PS5GuiLogParameters
        $file = Select-PS5GuiFile -Save -Filter 'Text files (*.txt;*.log)|*.txt;*.log|All files|*.*'
        if (-not $file) { return }
        $parameters.SaveTo = $file[0]
        [void](Start-PS5GuiJob -Steps @(@{ Command = 'Get-PS5Log'; Parameters = $parameters }))
    }

    # ---- Saves
    $actions.SavesListButton = {
        [void](Start-PS5GuiJob -Quiet -Steps @(@{ Command = 'Get-PS5Save'; Parameters = @{} }) -OnDone {
            param($all, $ok)
            if ($ok) { $script:PS5Gui.SavesList.ItemsSource = @($all) }
        })
    }
    $actions.SavesExportButton = {
        $item = $script:PS5Gui.SavesList.SelectedItem
        if (-not $item) { Add-PS5GuiOutput 'Select a save in the list first (List saves).'; return }
        $default = Join-Path ([Environment]::GetFolderPath('MyDocuments')) "PS5-Saves\$($item.TitleId)"
        $destination = Select-PS5GuiFolder -Description 'Save the export in' -SelectedPath $default
        if (-not $destination) { return }
        [void](Start-PS5GuiJob -Steps @(@{ Command = 'Receive-PS5Save'; Parameters = @{ TitleId = "$($item.TitleId)"; Destination = $destination } }))
    }
    $actions.SavesUnmountButton = {
        [void](Start-PS5GuiJob -Steps @(@{ Command = 'Dismount-PS5Save'; Parameters = @{} }))
    }
    $actions.GtaExportBrowse = {
        $folder = Select-PS5GuiFolder -Description 'Folder with the exported saves'
        if ($folder) { $script:PS5Gui.GtaExportBox.Text = $folder }
    }
    $actions.GtaPcBrowse = {
        $folder = Select-PS5GuiFolder -Description 'GTA VI save folder on this PC'
        if ($folder) { $script:PS5Gui.GtaPcBox.Text = $folder }
    }
    $actions.GtaCheckButton = {
        $pc = $script:PS5Gui.GtaPcBox.Text.Trim()
        if (-not $pc) { Add-PS5GuiOutput 'Choose the PC save folder first.'; return }
        [void](Start-PS5GuiJob -Steps @(@{ Command = 'Test-PS5Gta6Save'; Parameters = @{ Path = $pc } }))
    }
    $actions.GtaInstallButton = {
        $g = $script:PS5Gui
        $export = $g.GtaExportBox.Text.Trim(); $pc = $g.GtaPcBox.Text.Trim()
        if (-not $export -or -not $pc) { Add-PS5GuiOutput 'Choose both the exported saves and the PC save folder first.'; return }
        $parameters = @{ Path = $export; Destination = $pc }
        $preview = [bool]$g.GtaPreviewCheck.IsChecked
        if ($preview) { $parameters.WhatIf = $true }
        elseif (-not (Confirm-PS5Gui "Copy the exported saves into $pc ?")) { return }
        [void](Start-PS5GuiJob -Steps @(@{ Command = 'Install-PS5Gta6Save'; Parameters = $parameters }) -OnDone { if ($script:PS5Gui.GtaPreviewCheck.IsChecked) { Add-PS5GuiOutput 'Preview only - nothing was changed.' } })
    }
    $actions.GtaSendButton = {
        $g = $script:PS5Gui
        $pc = $g.GtaPcBox.Text.Trim()
        if (-not $pc) { Add-PS5GuiOutput 'Choose the PC save folder first.'; return }
        $parameters = @{ Path = $pc; Confirm = $false }
        $preview = [bool]$g.GtaPreviewCheck.IsChecked
        if ($preview) { $parameters.WhatIf = $true }
        elseif (-not (Confirm-PS5Gui 'Write the PC saves into the PS5 save images? A backup is made first.')) { return }
        [void](Start-PS5GuiJob -Steps @(@{ Command = 'Send-PS5Gta6Save'; Parameters = $parameters }) -OnDone { if ($script:PS5Gui.GtaPreviewCheck.IsChecked) { Add-PS5GuiOutput 'Preview only - nothing was changed.' } })
    }

    # ---- Power
    $actions.PowerStatusButton = { [void](Start-PS5GuiJob -Steps @(@{ Command = 'Invoke-PS5SsmCommand'; Parameters = @{ Command = 'STATUS' } })) }
    $actions.PowerRebootButton = { if (Confirm-PS5Gui 'Reboot the PS5?') { [void](Start-PS5GuiJob -Steps @(@{ Command = 'Invoke-PS5SsmCommand'; Parameters = @{ Command = 'REBOOT' } })) } }
    $actions.PowerShutdownButton = { if (Confirm-PS5Gui 'Shut down the PS5?') { [void](Start-PS5GuiJob -Steps @(@{ Command = 'Invoke-PS5SsmCommand'; Parameters = @{ Command = 'SHUTDOWN' } })) } }
    $actions.PowerRestButton = { if (Confirm-PS5Gui 'Put the PS5 in rest mode?') { [void](Start-PS5GuiJob -Steps @(@{ Command = 'Invoke-PS5SsmCommand'; Parameters = @{ Command = 'RESTMODE' } })) } }
    $actions.PowerEjectButton = { if (Confirm-PS5Gui 'Eject the disc?') { [void](Start-PS5GuiJob -Steps @(@{ Command = 'Dismount-PS5Disc'; Parameters = @{} })) } }

    # ---- Advanced
    $actions.AdvBootButton = { [void](Start-PS5GuiJob -Steps @(@{ Command = 'Watch-PS5Boot'; Parameters = @{} })) }
    $actions.AdvInstallButton = { [void](Start-PS5GuiJob -Steps @(@{ Command = 'Watch-PS5Install'; Parameters = @{} })) }
    $actions.AdvGlintButton = { [void](Start-PS5GuiJob -Steps @(@{ Command = 'Watch-PS5GlintStream'; Parameters = @{} })) }
    $actions.AdvLateLoadButton = {
        $name = $script:PS5Gui.AdvLateLoadBox.Text.Trim()
        if (-not $name) { Add-PS5GuiOutput 'Type the payload name first.'; return }
        [void](Start-PS5GuiJob -Steps @(@{ Command = 'Invoke-PS5LateLoad'; Parameters = @{ Payload = $name } }))
    }

    # ---- Settings
    $actions.FindButton = {
        [void](Start-PS5GuiJob -Steps @(@{ Command = 'Find-PS5Console'; Parameters = @{ Save = $true } }) -OnDone {
            Import-PS5GuiSettings
            Connect-PS5Gui
        })
    }
    $actions.SaveSettingsButton = {
        $lines = @($script:PS5Gui.HostsBox.Text -split "`r?`n")
        Set-PS5Config -Hosts $lines
        Add-PS5GuiOutput 'Settings saved.'
        Import-PS5GuiSettings
        Connect-PS5Gui
    }

    # ---- bind events
    foreach ($name in @($actions.Keys)) {
        $control = $g[$name]
        if ($control -is [System.Windows.Controls.Button]) {
            $control.Add_Click({ param($sender, $e) Invoke-PS5GuiAction $sender.Name })
        }
    }
    $actions.Window_Rendered = {
        $g = $script:PS5Gui
        if ($g.Started) { return }
        $g.Started = $true
        Open-PS5GuiRunspace
        Import-PS5GuiSettings
        Connect-PS5Gui
    }
    $g.Window.Add_ContentRendered({ Invoke-PS5GuiAction 'Window_Rendered' })
    $g.PathBox.Add_KeyDown({ param($sender, $e) if ($e.Key -eq 'Return') { Invoke-PS5GuiAction 'PathBox_Enter' } })
    $g.FilesList.Add_MouseDoubleClick({ Invoke-PS5GuiAction 'FilesList_DoubleClick' })
    $g.PldmgrLink.Add_Click({ Invoke-PS5GuiAction 'PldmgrLink_Navigate' })
    $g.ProcessesAllCheck.Add_Click({ Invoke-PS5GuiAction 'ProcessesAllCheck_Changed' })
    $g.InstalledList.Add_MouseDoubleClick({ Invoke-PS5GuiAction 'PayloadStartButton' })
    # First visit to Payloads for a console fills the tab. SelectionChanged bubbles up
    # from the lists inside the tabs too, so only the TabControl's own change counts.
    $actions.MainTabs_SelectionChanged = {
        $g = $script:PS5Gui
        if ($g.MainTabs.SelectedItem -eq $g.PayloadsTab -and $g.Host -and $g.PayloadsLoadedFor -ne $g.Host -and -not $g.Job) {
            Update-PS5GuiPayloads
        }
    }
    $g.MainTabs.Add_SelectionChanged({
        param($sender, $e)
        if ($e.OriginalSource -eq $sender) { Invoke-PS5GuiAction 'MainTabs_SelectionChanged' }
    })

    $actions.Timer_Tick = { Update-PS5GuiJob }
    $g.Timer = New-Object System.Windows.Threading.DispatcherTimer
    $g.Timer.Interval = [TimeSpan]::FromMilliseconds(150)
    $g.Timer.Add_Tick({ Invoke-PS5GuiAction 'Timer_Tick' })
    $g.Timer.Start()
}

function Close-PS5Gui {
    [CmdletBinding()]
    param()

    $g = $script:PS5Gui
    if ($g.Timer) { $g.Timer.Stop() }
    if ($g.Job) { try { [void]$g.Job.PS.BeginStop($null, $null) } catch { } }   # Stop() would block the close on a socket read
    if ($g.Runspace) { try { [void]$g.Runspace.CloseAsync() } catch { } }
}
