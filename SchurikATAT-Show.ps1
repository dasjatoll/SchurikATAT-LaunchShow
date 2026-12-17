<#
.SYNOPSIS
    SchurikATAT Show - STA WPF-Dashboard mit sauberem Job-, Timer- und Prozess-Lifecycle
    sowie flackernder Weihnachts-Telemetry (ohne Session-Log-Spam).
#>

[CmdletBinding()]
param(
  [string]$BaseDir   = "C:\gamemode\claude-theft-auto-mods\launcher\clones",
  [string]$GameExe   = "C:\gamemode\CTA6xboxV1021\game_scarlett_master.exe",
  [switch]$LightMode
)

if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne [System.Threading.ApartmentState]::STA) {
  $argList = @('-NoProfile','-STA','-ExecutionPolicy','Bypass','-File',$PSCommandPath)
  foreach ($kv in $PSBoundParameters.GetEnumerator()) {
    if ($kv.Value -is [switch]) { if ($kv.Value) { $argList += "-$($kv.Key)" } }
    else { $argList += "-$($kv.Key)"; $argList += [string]$kv.Value }
  }
  & (Get-Process -Id $PID).Path @argList
  return
}

Add-Type -AssemblyName PresentationFramework, PresentationCore, WindowsBase

Add-Type -MemberDefinition @"
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool SetForegroundWindow(System.IntPtr hWnd);
[System.Runtime.InteropServices.DllImport("user32.dll")]
public static extern bool ShowWindowAsync(System.IntPtr hWnd, int nCmdShow);
"@ -Name "Win32FocusHelper" -Namespace "SchurikATAT.Native" -ErrorAction SilentlyContinue

function Focus-ExistingDashboardWindow {
  try {
    $cur = Get-Process -Id $PID -ErrorAction SilentlyContinue
    if (-not $cur) { return }
    $other = Get-Process -Name $cur.ProcessName -ErrorAction SilentlyContinue |
             Where-Object { $_.Id -ne $PID -and $_.MainWindowHandle -ne [System.IntPtr]::Zero } |
             Select-Object -First 1
    if ($other) {
      [void][SchurikATAT.Native.Win32FocusHelper]::ShowWindowAsync($other.MainWindowHandle, 9)
      [void][SchurikATAT.Native.Win32FocusHelper]::SetForegroundWindow($other.MainWindowHandle)
    }
  } catch { }
}

$script:BaseDir             = $BaseDir
$script:GameExe             = $GameExe
$script:LightMode           = [bool]$LightMode
$script:CoreScript          = Join-Path $PSScriptRoot "core.ps1"
$script:ThemeScript         = Join-Path $PSScriptRoot "theme.ps1"
$script:PatchScript         = Join-Path $PSScriptRoot "patch-1.ps1"
$script:Controls            = @{}
$script:AllRepoItems        = @()
$script:LogQueue            = New-Object 'System.Collections.Concurrent.ConcurrentQueue[string]'
$script:LogChars            = 0
$script:RunWarnCount        = 0
$script:RunErrCount         = 0
$script:CurrentPS           = $null
$script:CurrentRS           = $null
$script:CurrentAsync        = $null
$script:CurrentOnDone       = $null
$script:Cancelled           = $false
$script:RestartPending      = $false
$script:JobState            = "Idle"
$script:TrackedPids         = New-Object 'System.Collections.Generic.HashSet[int]'
$script:SingleInstanceMutex = $null
$script:PulseTickCounter    = 0
$script:XmasFrames          = @("***", "* .*", ".* *", "***")

$script:JobTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:JobTimer.Interval = [TimeSpan]::FromMilliseconds(200)

$script:LogTimer = New-Object System.Windows.Threading.DispatcherTimer
$script:LogTimer.Interval = [TimeSpan]::FromMilliseconds(150)

try {
  $createdNew = $false
  $script:SingleInstanceMutex = New-Object System.Threading.Mutex($true, "Global\SchurikATAT_Show_Dashboard", [ref]$createdNew)
  if (-not $createdNew) {
    Focus-ExistingDashboardWindow
    [System.Windows.MessageBox]::Show(
      "SchurikATAT-Show laeuft bereits. Das bestehende Fenster wurde in den Vordergrund geholt.",
      "Hinweis", "OK", "Information"
    ) | Out-Null
    try { $script:SingleInstanceMutex.Dispose() } catch { }
    return
  }
} catch { }

$logDir = Join-Path $BaseDir "_logs\show-sessions"
try {
  if (-not (Test-Path $logDir)) { New-Item -ItemType Directory -Force -Path $logDir | Out-Null }
  $existingLogs = @(Get-ChildItem -Path $logDir -Filter "show_*.log" -File -ErrorAction SilentlyContinue)
  $script:SessionLogNumber = $existingLogs.Count + 1
  $script:SessionStamp     = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
  $fileStamp               = Get-Date -Format "yyyyMMdd_HHmmss"
  $script:SessionLogPath   = Join-Path $logDir ("show_#{0:D4}_{1}_{2}.log" -f $script:SessionLogNumber, $fileStamp, $PID)
} catch {
  $script:SessionLogNumber = 1
  $script:SessionStamp     = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
  $script:SessionLogPath   = Join-Path ([System.IO.Path]::GetTempPath()) ("SchurikATAT_show_#{0:D4}_{1}.log" -f $script:SessionLogNumber, $PID)
}

foreach ($dep in @($script:CoreScript, $script:ThemeScript)) {
  if (-not (Test-Path $dep)) {
    [System.Windows.MessageBox]::Show("Erforderliche Datei nicht gefunden: $dep", "Fehler", "OK", "Error") | Out-Null
    return
  }
}

try {
  . $script:CoreScript
  . $script:ThemeScript -BaseDir $BaseDir -LightMode:$LightMode
} catch {
  [System.Windows.MessageBox]::Show("Initialisierung fehlgeschlagen:`n$($_.Exception.Message)", "Fehler", "OK", "Error") | Out-Null
  return
}

if (Test-Path -LiteralPath $script:PatchScript) {
  try {
    . $script:PatchScript
    Write-Host "INFO: patch-1.ps1 geladen." -ForegroundColor Cyan
  } catch {
    Write-Host "WARN: patch-1.ps1 konnte nicht geladen werden: $($_.Exception.Message)" -ForegroundColor Yellow
  }
} else {
  Write-Host "WARN: patch-1.ps1 nicht gefunden unter $script:PatchScript" -ForegroundColor Yellow
}

$script:ItemTypeName = "SchurikRepoItem_v3"
if (-not ($script:ItemTypeName -as [type])) {
  Add-Type -TypeDefinition @"
using System.ComponentModel;
public class SchurikRepoItem_v3 : INotifyPropertyChanged {
    private bool _isSelected;
    private bool _isActive;
    private string _name, _repoType, _targetStatus;
    private string _badgeText = "?", _badgeBg = "#2C313A", _badgeFg = "#5A6374", _badgeTooltip = "";
    public string Name { get { return _name; } set { _name = value; OnChanged("Name"); OnChanged("SummaryLine"); } }
    public string RepoType { get { return _repoType; } set { _repoType = value; OnChanged("RepoType"); OnChanged("SummaryLine"); } }
    public string TargetStatus { get { return _targetStatus; } set { _targetStatus = value; OnChanged("TargetStatus"); OnChanged("SummaryLine"); } }
    public string SummaryLine { get { return (RepoType ?? "") + " | " + (TargetStatus ?? ""); } }
    public bool IsSelected { get { return _isSelected; } set { if (_isSelected != value) { _isSelected = value; OnChanged("IsSelected"); } } }
    public bool IsActive { get { return _isActive; } set { if (_isActive != value) { _isActive = value; OnChanged("IsActive"); } } }
    public string BadgeText { get { return _badgeText; } set { _badgeText = value ?? "?"; OnChanged("BadgeText"); } }
    public string BadgeBg { get { return _badgeBg; } set { _badgeBg = value ?? "#2C313A"; OnChanged("BadgeBg"); } }
    public string BadgeFg { get { return _badgeFg; } set { _badgeFg = value ?? "#5A6374"; OnChanged("BadgeFg"); } }
    public string BadgeTooltip { get { return _badgeTooltip; } set { _badgeTooltip = value ?? ""; OnChanged("BadgeTooltip"); } }
    public event PropertyChangedEventHandler PropertyChanged;
    protected void OnChanged(string p) { if (PropertyChanged != null) PropertyChanged(this, new PropertyChangedEventArgs(p)); }
}
"@
}

function Update-RunCounters {
  if ($script:Controls.ContainsKey("TxtWarnCount")) {
    $script:Controls.TxtWarnCount.Text = "Warn: $($script:RunWarnCount)"
  }
  if ($script:Controls.ContainsKey("TxtErrCount")) {
    $script:Controls.TxtErrCount.Text = "Err: $($script:RunErrCount)"
  }
}

function Reset-RunCounters {
  $script:RunWarnCount = 0
  $script:RunErrCount  = 0
  Update-RunCounters
}

function Set-ActiveRepoHighlight {
  param([string]$RepoName = "")
  foreach ($ri in $script:AllRepoItems) {
    $ri.IsActive = (-not [string]::IsNullOrWhiteSpace($RepoName)) -and ($ri.Name -ieq $RepoName)
  }
  if (-not [string]::IsNullOrWhiteSpace($RepoName)) {
    $hit = $script:Controls.LstRepos.Items | Where-Object { $_.Name -ieq $RepoName } | Select-Object -First 1
    if ($hit) {
      try { $script:Controls.LstRepos.ScrollIntoView($hit) } catch { }
    }
  }
}

function Write-SessionLogLine {
  param([string]$Line)
  if (-not $script:SessionLogPath) { return }
  try { Add-Content -Path $script:SessionLogPath -Value $Line -Encoding utf8 } catch { }
}

function Get-LogBrush {
  param([string]$Level)
  $key = switch ($Level.ToUpperInvariant()) {
    "OK"   { "LogOk" }
    "INFO" { "LogInfo" }
    "WARN" { "LogWarn" }
    "ERR"  { "LogErr" }
    "FAIL" { "LogErr" }
    "STEP" { "LogCmd" }
    "CMD"  { "LogCmd" }
    "ASK"  { "LogAsk" }
    "ANS"  { "LogAns" }
    "CFG"  { "LogCfg" }
    "HOST" { "LogHost" }
    default { "FgLog" }
  }
  return Get-ThemeBrush -HexOrKey $key
}

function Get-RichLogText {
  $rtb = $script:Controls.TxtLog
  return [string](New-Object System.Windows.Documents.TextRange($rtb.Document.ContentStart, $rtb.Document.ContentEnd)).Text
}

function Append-ColoredLogLine {
  param([string]$Level, [string]$FormattedLine)
  $rtb = $script:Controls.TxtLog
  if ($script:LogChars -gt 500000) {
    $rtb.Document.Blocks.Clear()
    $script:LogChars = 0
  }
  $up = $Level.ToUpperInvariant()
  if ($up -eq "WARN") { $script:RunWarnCount++; Update-RunCounters }
  elseif ($up -in @("ERR","FAIL")) { $script:RunErrCount++; Update-RunCounters }

  $para = New-Object System.Windows.Documents.Paragraph
  $run  = New-Object System.Windows.Documents.Run($FormattedLine)
  $run.Foreground = Get-LogBrush -Level $Level
  if ($up -in @("OK","ERR","FAIL","CMD","STEP","ASK","ANS","CFG")) {
    $run.FontWeight = [System.Windows.FontWeights]::SemiBold
  }
  [void]$para.Inlines.Add($run)
  [void]$rtb.Document.Blocks.Add($para)
  $script:LogChars += $FormattedLine.Length
}

function Append-Log {
  param([string]$Level, [string]$Message)
  $script:LogQueue.Enqueue(("{0}|{1}|{2}" -f (Get-Date -Format 'HH:mm:ss.fff'), $Level, $Message))
}

function Confirm-And-Log {
  param(
    [string]$Title,
    [string]$Text,
    [System.Windows.MessageBoxImage]$Icon = [System.Windows.MessageBoxImage]::Warning
  )
  $res = [System.Windows.MessageBox]::Show($script:window, $Text, $Title, [System.Windows.MessageBoxButton]::YesNo, $Icon)
  $ans = if ($res -eq [System.Windows.MessageBoxResult]::Yes) { "Ja" } else { "Nein" }
  Append-Log -Level "ASK" -Message ("[{0}] {1}" -f $Title, ($Text -replace "`r?`n", " / "))
  Append-Log -Level "ANS" -Message ("[{0}] Antwort: {1}" -f $Title, $ans)
  Flush-LogQueue
  return ($res -eq [System.Windows.MessageBoxResult]::Yes)
}

function Update-Progress {
  param([string]$Message)
  try {
    $parts = $Message -split '\|', 2
    $ab = $parts[0] -split '/'
    if ($ab.Count -ne 2) { return }
    $cur = [int]$ab[0]; $tot = [int]$ab[1]
    $pct = if ($tot -gt 0) { [int](($cur / $tot) * 100) } else { 0 }
    $repo = if ($parts.Count -gt 1) { $parts[1] } else { "" }
    Set-ActiveRepoHighlight -RepoName $repo
    $script:Controls.PgrProgress.Visibility = "Visible"
    $script:Controls.PgrProgress.IsIndeterminate = $false
    $script:Controls.PgrProgress.Value = $pct
    $script:Controls.TxtProgressLabel.Text = "*** Repo $cur/$tot - $repo ***"
    $script:Controls.TxtProgressPct.Text = "$pct %"
  } catch { }
}

function Flush-LogQueue {
  $item = $null; $lastProgress = $null; $addedAny = $false; $n = 0
  while ($n -lt 1000 -and $script:LogQueue.TryDequeue([ref]$item)) {
    $n++
    $p = $item -split '\|', 3
    if ($p.Count -lt 3) {
      Append-ColoredLogLine -Level "INFO" -FormattedLine $item
      Write-SessionLogLine $item
      $addedAny = $true
      continue
    }
    if ($p[1] -eq 'PROGRESS') {
      $lastProgress = $p[2]
      Write-SessionLogLine ("[{0}][PROGRESS] {1}" -f $p[0], $p[2])
      continue
    }
    if ($p[1] -eq 'ACTIVE_REPO') {
      Set-ActiveRepoHighlight -RepoName $p[2]
      continue
    }
    if ($p[1] -eq 'TELEMETRY') {
      $line = "[{0}][***] {1}" -f $p[0], $p[2]
      Append-ColoredLogLine -Level "CFG" -FormattedLine $line
      Set-Status -Text ("*** {0} ***" -f $p[2]) -Tone "active"
      $addedAny = $true
      continue
    }
    $line = "[{0}][{1}] {2}" -f $p[0], $p[1], $p[2]
    Append-ColoredLogLine -Level $p[1] -FormattedLine $line
    Write-SessionLogLine $line
    $addedAny = $true
  }
  if ($addedAny) { $script:Controls.TxtLog.ScrollToEnd() }
  if ($lastProgress) { Update-Progress $lastProgress }
}

function Clear-Log {
  $item = $null
  while ($script:LogQueue.TryDequeue([ref]$item)) { }
  $script:LogChars = 0
  Reset-RunCounters
  $script:Controls.TxtLog.Document.Blocks.Clear()
}

function Set-Status {
  param(
    [string]$Text,
    [ValidateSet("neutral","active","ok","err")][string]$Tone = "neutral"
  )
  $script:Controls.TxtStatus.Text = $Text
  if ($script:Theme) {
    $key = switch ($Tone) {
      "active" { "LogCmd" }
      "ok"     { "LogOk" }
      "err"    { "LogErr" }
      default  { "FgSecondary" }
    }
    try {
      $script:Controls.TxtStatus.Foreground = Get-ThemeBrush -HexOrKey $key
    } catch { }
  }
}

function Get-Checked { param($chk) if ($null -eq $chk.IsChecked) { return $false }; return [bool]$chk.IsChecked }
function Get-ComboValue {
  param($cmb)
  if ($cmb.SelectedItem -and $cmb.SelectedItem.Content) { return [string]$cmb.SelectedItem.Content }
  return [string]$cmb.Text
}

function Get-BadgeColors {
  param([string]$Kind)
  switch ($Kind) {
    "Ok"    { @{Bg=$script:Theme.BadgeBgOk;    Fg=$script:Theme.BadgeFgOk} }
    "Pull"  { @{Bg=$script:Theme.BadgeBgPull;  Fg=$script:Theme.BadgeFgPull} }
    "Push"  { @{Bg=$script:Theme.BadgeBgPush;  Fg=$script:Theme.BadgeFgPush} }
    "Dirty" { @{Bg=$script:Theme.BadgeBgDirty; Fg=$script:Theme.BadgeFgDirty} }
    default { @{Bg=$script:Theme.BadgeBgUnknown; Fg=$script:Theme.BadgeFgUnknown} }
  }
}

function Show-LogTab {
  $script:Controls.TxtLog.Visibility = "Visible"
  $script:Controls.LstHistory.Visibility = "Collapsed"
  if ($script:Controls.ContainsKey("TxtHistoryHint")) {
    $script:Controls.TxtHistoryHint.Text = ""
  }
}

function Update-SelectedCount {
  $total = @($script:AllRepoItems).Count
  $sel   = @($script:AllRepoItems | Where-Object { $_.IsSelected }).Count
  $shown = @($script:Controls.LstRepos.Items).Count
  if ($script:Controls.ContainsKey("TxtSelectedCount")) {
    $script:Controls.TxtSelectedCount.Text = "*** Ausgewaehlt: $sel / $total (sichtbar: $shown) ***"
  }
}

function Apply-RepoFilter {
  $f = if ($script:Controls.ContainsKey("TxtRepoFilter")) { $script:Controls.TxtRepoFilter.Text.Trim() } else { "" }
  $script:Controls.LstRepos.Items.Clear()
  foreach ($ri in $script:AllRepoItems) {
    if ([string]::IsNullOrWhiteSpace($f) -or ($ri.Name -like "*$f*") -or ($ri.RepoType -like "*$f*") -or ($ri.TargetStatus -like "*$f*")) {
      $script:Controls.LstRepos.Items.Add($ri) | Out-Null
    }
  }
  Update-SelectedCount
}

function Set-SelectionAll {
  param([bool]$Selected)
  foreach ($ri in $script:AllRepoItems) { $ri.IsSelected = $Selected }
  Update-SelectedCount
  Append-Log -Level "CMD" -Message ($(if ($Selected) { "Alle Repositories ausgewaehlt" } else { "Alle Repositories abgewaehlt" }))
}

function Set-Busy {
  param([bool]$Busy)
  foreach ($n in 'BtnStart','BtnUltima','BtnRepeat','BtnDoctor','BtnUpdates','BtnReload','BtnSelectAll','BtnSelectNone') {
    if ($script:Controls.ContainsKey($n)) { $script:Controls[$n].IsEnabled = (-not $Busy) }
  }
  $script:Controls.BtnCancel.IsEnabled = $Busy
  if ($Busy) {
    $script:Controls.PgrProgress.Visibility = "Visible"
    $script:Controls.PgrProgress.IsIndeterminate = $true
    $script:Controls.PgrProgress.Value = 0
    $script:Controls.TxtProgressLabel.Text = "*** Job laeuft ***"
    $script:Controls.TxtProgressPct.Text = ""
  } else {
    Set-ActiveRepoHighlight -RepoName ""
    $script:Controls.PgrProgress.IsIndeterminate = $false
    $script:Controls.PgrProgress.Visibility = "Collapsed"
  }
}

function Get-PowerShellHostExecutable {
  $candidates = @(
    (Get-Command pwsh -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source -ErrorAction SilentlyContinue),
    (Join-Path $PSHOME "pwsh.exe"),
    (Join-Path $PSHOME "powershell.exe"),
    (Get-Process -Id $PID -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Path -ErrorAction SilentlyContinue)
  ) | Where-Object { -not [string]::IsNullOrWhiteSpace($_) -and (Test-Path -LiteralPath $_) }
  return ($candidates | Select-Object -First 1)
}

function Invoke-SyncRunspace {
  param([Parameter(Mandatory)][scriptblock]$Script, [object[]]$ArgList = @(), [string]$ErrorPrefix = "Runspace")
  $ps = $null; $rs = $null
  try {
    $rs = [runspacefactory]::CreateRunspace(); $rs.Open()
    $ps = [PowerShell]::Create(); $ps.Runspace = $rs
    $null = $ps.AddScript($Script.ToString())
    foreach ($a in $ArgList) { $null = $ps.AddArgument($a) }
    $out = @($ps.Invoke())
    if ($ps.Streams.Error.Count -gt 0) {
      Append-Log -Level "ERR" -Message ("{0}: {1}" -f $ErrorPrefix, $ps.Streams.Error[0])
      return $null
    }
    return $out
  } catch {
    Append-Log -Level "ERR" -Message ("{0}: {1}" -f $ErrorPrefix, $_.Exception.Message)
    return $null
  } finally {
    if ($ps) { try { $ps.Dispose() } catch { } }
    if ($rs) { try { $rs.Close(); $rs.Dispose() } catch { } }
    Flush-LogQueue
  }
}

function Register-ProcessTree {
  param([int]$RootPid)
  if ($RootPid -le 0) { return }
  try {
    $allProcs = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue)
    $q = New-Object 'System.Collections.Generic.Queue[int]'
    $q.Enqueue($RootPid)
    while ($q.Count -gt 0) {
      $curPid = $q.Dequeue()
      [void]$script:TrackedPids.Add($curPid)
      foreach ($child in ($allProcs | Where-Object { $_.ParentProcessId -eq $curPid })) {
        if (-not $script:TrackedPids.Contains([int]$child.ProcessId)) { $q.Enqueue([int]$child.ProcessId) }
      }
    }
  } catch { }
}

function Stop-TrackedProcesses {
  param([string]$Reason)
  $baseEsc = [regex]::Escape($script:BaseDir)
  $allProcs = @(Get-CimInstance Win32_Process -ErrorAction SilentlyContinue)

  foreach ($p in $allProcs) {
    $procId = [int]$p.ProcessId
    if ($procId -eq $PID) { continue }
    $isTracked = $script:TrackedPids.Contains($procId)
    $isWorker  = ($p.Name -in @("cargo.exe","rustc.exe","git.exe","powershell.exe","pwsh.exe","cmd.exe")) -and
                 $p.CommandLine -and ($p.CommandLine -match $baseEsc)
    if ($isTracked -or $isWorker) {
      try {
        Append-Log -Level "WARN" -Message ("Beende Prozess PID {0} ({1}) wegen: {2}" -f $procId, $p.Name, $Reason)
        & taskkill.exe /F /T /PID $procId 2>$null | Out-Null
        Stop-Process -Id $procId -Force -ErrorAction SilentlyContinue
      } catch { }
    }
  }
  $script:TrackedPids.Clear()
}

function Stop-ActiveJobClean {
  param([string]$Reason = "Abbruch")
  if ($script:JobState -eq "Cancelling" -and -not $script:CurrentPS -and -not $script:CurrentRS) {
    Stop-TrackedProcesses -Reason $Reason
    Flush-LogQueue
    Set-Busy $false
    return
  }

  $script:JobState  = "Cancelling"
  $script:Cancelled = $true
  if ($script:JobTimer) { try { $script:JobTimer.Stop() } catch { } }

  $ps = $script:CurrentPS; $rs = $script:CurrentRS
  $script:CurrentPS = $null; $script:CurrentRS = $null; $script:CurrentAsync = $null; $script:CurrentOnDone = $null

  if ($ps) { try { $ps.Stop() } catch { }; try { $ps.Dispose() } catch { } }
  if ($rs) { try { $rs.Close(); $rs.Dispose() } catch { } }

  Stop-TrackedProcesses -Reason $Reason
  $script:JobState = "Idle"
  Flush-LogQueue
  Set-Busy $false
}

function Invoke-SelfRestart {
  if (-not (Confirm-And-Log -Title "Dashboard neu starten" -Text "Laufende Jobs werden sauber beendet und SchurikATAT-Show wird neu gestartet. Fortfahren?" -Icon ([System.Windows.MessageBoxImage]::Question))) { return }
  $script:RestartPending = $true
  Stop-ActiveJobClean -Reason "Restart"
  $script:window.Close()
}

function Start-BgJob {
  param([Parameter(Mandatory)][scriptblock]$Script, [object[]]$ArgList = @(), [scriptblock]$OnDone, [string]$JobLabel = "Job")
  if ($script:CurrentPS -or $script:JobState -eq "Running") {
    Set-Status -Text "Es laeuft bereits ein Job." -Tone "active"
    Append-Log -Level "WARN" -Message ("Start abgelehnt ({0}) - es laeuft bereits ein Job." -f $JobLabel)
    return
  }

  $script:JobState = "Running"
  $script:TrackedPids.Clear()
  Set-Busy $true
  Show-LogTab
  $script:Cancelled = $false
  Set-Status -Text ("*** Aktiv: {0} ***" -f $JobLabel) -Tone "active"
  Append-Log -Level "CMD" -Message ("Starte Hintergrund-Job: {0}" -f $JobLabel)

  $rs = [runspacefactory]::CreateRunspace()
  $rs.ThreadOptions = "UseNewThread"
  $rs.Open()

  $ps = [PowerShell]::Create(); $ps.Runspace = $rs
  $null = $ps.AddScript($Script.ToString())
  foreach ($a in $ArgList) { $null = $ps.AddArgument($a) }

  $script:CurrentRS = $rs; $script:CurrentPS = $ps; $script:CurrentOnDone = $OnDone
  $script:CurrentAsync = $ps.BeginInvoke()
  $script:JobTimer.Start()
}

$script:JobTimer.Add_Tick({
  try {
    $ps = $script:CurrentPS
    if (-not $ps) { $script:JobTimer.Stop(); return }
    $async = $script:CurrentAsync
    $state = $ps.InvocationStateInfo.State.ToString()
    if (-not $async.IsCompleted -and $state -notin @('Stopped','Failed','Completed')) { return }

    $script:JobTimer.Stop()
    $onDone = $script:CurrentOnDone; $cancelled = $script:Cancelled; $rs = $script:CurrentRS
    $result = @(); $err = $null
    try { $result = @($ps.EndInvoke($async)) } catch { $err = $_.Exception.Message }

    foreach ($w in $ps.Streams.Warning)     { Append-Log -Level "WARN" -Message ("Stream-Warnung: " + [string]$w) }
    foreach ($v in $ps.Streams.Verbose)     { Append-Log -Level "DBG"  -Message ("Stream-Verbose: " + [string]$v) }
    foreach ($i in $ps.Streams.Information) { Append-Log -Level "INFO" -Message ("Stream-Info: " + [string]$i) }
    foreach ($e in $ps.Streams.Error)       { Append-Log -Level "ERR"  -Message ("Stream-Fehler: " + [string]$e) }

    $ps.Dispose()
    if ($rs) { try { $rs.Close(); $rs.Dispose() } catch { } }

    $script:CurrentPS = $null; $script:CurrentRS = $null; $script:CurrentAsync = $null; $script:CurrentOnDone = $null
    $script:Cancelled = $false; $script:JobState = "Completed"
    Flush-LogQueue; Set-Busy $false

    if ($cancelled) {
      Append-Log -Level "WARN" -Message "Job wurde abgebrochen."
      Set-Status -Text "Abgebrochen." -Tone "neutral"
    } elseif ($err) {
      Append-Log -Level "ERR" -Message "Job-Ausnahme: $err"
      Set-Status -Text "Fehler." -Tone "err"
    } else {
      Append-Log -Level "OK" -Message "*** Hintergrund-Job beendet. ***"
      Flush-LogQueue
      if ($onDone) { & $onDone $result }
    }
    $script:JobState = "Idle"
  } catch {
    Append-Log -Level "ERR" -Message "JobTimer: $($_.Exception.Message)"
    Flush-LogQueue; $script:JobState = "Idle"; Set-Busy $false
  }
})

$script:LogTimer.Add_Tick({
  try {
    Flush-LogQueue
    $script:PulseTickCounter++
    if (($script:PulseTickCounter % 7) -eq 0) {
      $frameIdx = [int]([math]::Floor($script:PulseTickCounter / 7)) % $script:XmasFrames.Count
      $star  = $script:XmasFrames[$frameIdx]
      $now   = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
      $ramMB = [math]::Round((Get-Process -Id $PID).WorkingSet64 / 1MB, 0)
      if ($script:window) {
        $script:window.Title = ("{0} SchurikATAT Show — Session #{1:D4} · {2} · RAM {3}MB · State: {4} {0}" -f `
          $star, $script:SessionLogNumber, $now, $ramMB, $script:JobState)
      }
    }
  } catch { }
})

function Get-GitBadgeInfo {
  param([string]$RepoPath)
  $unknown = Get-BadgeColors "Unknown"
  $def = @{ Text = "?"; Bg = $unknown.Bg; Fg = $unknown.Fg; Tip = "Kein Git-Repository" }
  if ([string]::IsNullOrWhiteSpace($RepoPath) -or (-not (Test-Path -LiteralPath (Join-Path $RepoPath ".git")))) {
    return $def
  }
  if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
    return $def
  }
  try {
    $dirtyLines = @(& git -c safe.directory=* -C $RepoPath status --porcelain=v1 2>$null)
    if ($dirtyLines.Count -gt 0) {
      $c = Get-BadgeColors "Dirty"
      return @{ Text = "*"; Bg = $c.Bg; Fg = $c.Fg; Tip = "Dirty ($($dirtyLines.Count) Aenderung(en))" }
    }

    $countsRaw = (& git -c safe.directory=* -C $RepoPath rev-list --left-right --count "@{u}...HEAD" 2>$null | Select-Object -First 1)
    if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($countsRaw)) {
      $parts = ($countsRaw.Trim() -split '\s+')
      if ($parts.Count -ge 2) {
        $behind = [int]$parts[0]
        $ahead  = [int]$parts[1]
        if ($ahead -gt 0 -and $behind -gt 0) {
          $c = Get-BadgeColors "Push"
          return @{ Text = "^$ahead/v$behind"; Bg = $c.Bg; Fg = $c.Fg; Tip = "Ahead $ahead / Behind $behind" }
        }
        if ($ahead -gt 0) {
          $c = Get-BadgeColors "Push"
          return @{ Text = "^$ahead"; Bg = $c.Bg; Fg = $c.Fg; Tip = "Ahead $ahead Commit(s)" }
        }
        if ($behind -gt 0) {
          $c = Get-BadgeColors "Pull"
          return @{ Text = "v$behind"; Bg = $c.Bg; Fg = $c.Fg; Tip = "Behind $behind Commit(s)" }
        }
      }
    }

    $c = Get-BadgeColors "Ok"
    return @{ Text = "OK"; Bg = $c.Bg; Fg = $c.Fg; Tip = "Clean" }
  } catch {
    return $def
  }
}

function Load-Repos {
  Append-Log -Level "CMD" -Message ("Lade Repositories aus BaseDir: {0}" -f $script:BaseDir)
  $prevSelected = @{}
  foreach ($it in $script:AllRepoItems) {
    if ($it.IsSelected) { $prevSelected[$it.Name] = $true }
  }
  $script:AllRepoItems = @()

  $result = Invoke-SyncRunspace -ErrorPrefix "Repo-Laden" -ArgList @($script:BaseDir, $script:CoreScript) -Script {
    param($base, $corePath)
    . $corePath
    Get-RepoList -BaseDir $base | ForEach-Object {
      $gitMeta = Get-RepoQuickGitMeta -RepoPath ([string]$_.FullName)
      [PSCustomObject]@{
        Name=[string]$_.Name; FullName=[string]$_.FullName; RepoType=[string]$_.RepoType;
        TargetStatus=("{0} * {1}" -f [string]$_.TargetStatus, $gitMeta)
      }
    }
  }
  if ($null -eq $result) { return }

  $count = 0
  foreach ($item in $result) {
    $ri = New-Object $script:ItemTypeName
    $ri.Name = [string]$item.Name; $ri.RepoType = [string]$item.RepoType; $ri.TargetStatus = [string]$item.TargetStatus
    $ri.IsSelected = $prevSelected.ContainsKey([string]$item.Name)
    $gb = Get-GitBadgeInfo -RepoPath ([string]$item.FullName)
    $ri.BadgeText = $gb.Text; $ri.BadgeBg = $gb.Bg; $ri.BadgeFg = $gb.Fg; $ri.BadgeTooltip = $gb.Tip
    $script:AllRepoItems += $ri; $count++
  }
  Apply-RepoFilter
  Set-Status -Text "*** $count Repos geladen. ***" -Tone "neutral"
  Append-Log -Level "OK" -Message ("{0} Repositories geladen." -f $count)
  Flush-LogQueue
}

function Load-History {
  Append-Log -Level "CMD" -Message "Lade Run-History..."
  $result = Invoke-SyncRunspace -ErrorPrefix "Load-History" -ArgList @($script:BaseDir, $script:CoreScript) -Script {
    param($base, $corePath)
    . $corePath
    $script:LogRootBase = Join-Path $base "_logs"
    Show-RunHistory -Limit 20
  }
  if ($null -eq $result) { return }
  $script:Controls.LstHistory.Items.Clear()
  foreach ($r in $result) {
    $isOk = ($r.Fail -eq 0 -and $r.Total -gt 0)
    $rt = if ($isOk) { "OK" } elseif ($r.Total -eq 0) { "(leer)" } else { "FEHLER" }
    $stColors = if ($isOk) { Get-BadgeColors "Ok" } elseif ($r.Total -eq 0) { Get-BadgeColors "Unknown" } else { Get-BadgeColors "Push" }
    $time = try { $r.Time.ToString("yyyy-MM-dd HH:mm:ss") } catch { [string]$r.Time }
    $logNo = 0
    try {
      $logFiles = @(Get-ChildItem -Path $r.Path -Filter "step_*.log" -File -ErrorAction SilentlyContinue)
      $logNo = $logFiles.Count
    } catch { }
    $entry = [PSCustomObject]@{
      LogNo      = $logNo
      RunId      = [string]$r.RunId
      Path       = [string]$r.Path
      TimeText   = $time
      StatusText = $rt
      StatusBg   = $stColors.Bg
      StatusFg   = $stColors.Fg
      RatioText  = "$($r.Ok)/$($r.Total)"
    }
    $script:Controls.LstHistory.Items.Add($entry) | Out-Null
  }
  if ($script:Controls.ContainsKey("TxtHistoryHint")) {
    $script:Controls.TxtHistoryHint.Text = "Doppelklick auf Eintrag laedt Details ins Log"
  }
  Append-Log -Level "OK" -Message ("History geladen ({0} Eintraege)." -f $script:Controls.LstHistory.Items.Count)
  Flush-LogQueue
}

function Show-HistoryEntryDetails {
  param($Entry)
  if (-not $Entry -or [string]::IsNullOrWhiteSpace($Entry.Path)) { return }
  Show-LogTab
  Clear-Log
  Append-Log -Level "CMD" -Message ("Run-Details: {0} | {1} | Logs={2} | {3}" -f $Entry.RunId, $Entry.TimeText, $Entry.LogNo, $Entry.Path)

  $summaryPath = Join-Path $Entry.Path "summary.json"
  if (Test-Path -LiteralPath $summaryPath) {
    try {
      $items = @(Get-Content -LiteralPath $summaryPath -Raw -Encoding utf8 | ConvertFrom-Json)
      foreach ($it in $items) {
        $lvl = if ([int]$it.ExitCode -eq 0) { "OK" } else { "ERR" }
        Append-Log -Level $lvl -Message ("[{0}] Step={1} Exit={2} Dur={3} Log={4}" -f $it.Repo, $it.Step, $it.ExitCode, $it.Duration, $it.LogPath)
      }
    } catch {
      Append-Log -Level "WARN" -Message ("summary.json konnte nicht gelesen werden: {0}" -f $_.Exception.Message)
    }
  }

  $sessionPath = Join-Path $Entry.Path "session.log"
  if (Test-Path -LiteralPath $sessionPath) {
    Append-Log -Level "INFO" -Message "--- session.log ---"
    try {
      Get-Content -LiteralPath $sessionPath -Tail 80 -Encoding utf8 -ErrorAction Stop | ForEach-Object {
        Append-Log -Level "HOST" -Message ([string]$_)
      }
    } catch { }
  }
  Set-Status -Text ("Run {0} angezeigt ({1})." -f $Entry.RunId, $Entry.StatusText) -Tone $(if ($Entry.StatusText -eq "OK") { "ok" } elseif ($Entry.StatusText -eq "FEHLER") { "err" } else { "neutral" })
  Flush-LogQueue
}

function Start-Doctor {
  Clear-Log; Set-Status -Text "*** Doctor laeuft... ***" -Tone "active"

  Start-BgJob -JobLabel "Invoke-Doctor" -ArgList @($script:CoreScript, $script:PatchScript, $script:BaseDir, $script:GameExe, $script:LogQueue) -Script {
    param($cp, $pp, $bd, $ge, $q)
    . $cp
    if (Test-Path -LiteralPath $pp) { . $pp }
    $script:OnLog = { param($l,$m) $q.Enqueue(("{0}|{1}|{2}" -f (Get-Date -Format 'HH:mm:ss.fff'), $l, $m)) }.GetNewClosure()
    $r = Invoke-Doctor -BaseDir $bd -GameExe $ge -LogRoot (Join-Path $bd "_logs")
    @{ Ok=$r.Ok; Problems=@($r.Problems).Count; Warnings=@($r.Warnings).Count }
  } -OnDone {
    param($result)
    $last = if ($result -and $result.Count -gt 0) { $result[-1] } else { $null }
    if ($last) {
      $msg = "Doctor: OK=$($last.Ok) | Prob=$($last.Problems) | Warn=$($last.Warnings)"
      Set-Status -Text $msg -Tone $(if ($last.Problems -gt 0) { "err" } else { "ok" })
      Append-Log -Level $(if ($last.Problems -gt 0) { "ERR" } else { "OK" }) -Message $msg
    } else { Set-Status -Text "Doctor: kein Result." -Tone "neutral" }
    Flush-LogQueue
  }
}

function Start-UpdateCheck {
  Clear-Log; Set-Status -Text "*** Clone-Check laeuft... ***" -Tone "active"
  Start-BgJob -JobLabel "Update-Check" -ArgList @($script:CoreScript, $script:PatchScript, $script:BaseDir, $script:LogQueue) -Script {
    param($cp, $pp, $bd, $q)
    . $cp
    if (Test-Path -LiteralPath $pp) { . $pp }
    $script:OnLog = { param($l,$m) $q.Enqueue(("{0}|{1}|{2}" -f (Get-Date -Format 'HH:mm:ss.fff'), $l, $m)) }.GetNewClosure()
    $items = @(); $ready = 0; $missingUrl = 0; $noGit = 0
    foreach ($r in (Get-RepoList -BaseDir $bd)) {
      $hasGit = Test-Path (Join-Path $r.FullName ".git")
      $url = Resolve-RepoCloneUrl -RepoName $r.Name -DestinationPath $r.FullName
      if (-not $hasGit) { $noGit++ }
      if ([string]::IsNullOrWhiteSpace($url)) { $missingUrl++; Write-Channel -Level WARN -Message ("{0}: keine Clone-URL ermittelt" -f $r.Name) }
      else { $ready++; Write-Channel -Level INFO -Message ("{0}: Clone-URL bereit -> {1}" -f $r.Name, $url) }
      $items += [PSCustomObject]@{ Name=[string]$r.Name; FullName=[string]$r.FullName; HasGit=[bool]$hasGit; CloneUrl=[string]$url }
    }
    @{ Ready=$ready; MissingUrl=$missingUrl; NoGit=$noGit; Repos=$items }
  } -OnDone {
    param($result)
    $last = if ($result -and $result.Count -gt 0) { $result[-1] } else { $null }
    if (-not ($last -and $last.Repos)) { Set-Status -Text "Clone-Check: kein Result." -Tone "neutral"; return }
    $cloneCandidates = @()
    foreach ($rs in $last.Repos) {
      $hasUrl = -not [string]::IsNullOrWhiteSpace($rs.CloneUrl)
      if ($hasUrl) { $cloneCandidates += [string]$rs.Name }
      foreach ($it in $script:AllRepoItems) {
        if ($it.Name -ne $rs.Name) { continue }
        $kind = if ($hasUrl) { if ($rs.HasGit) { "Ok" } else { "Pull" } } else { "Unknown" }
        $text = if ($hasUrl) { if ($rs.HasGit) { "URL OK" } else { "Neu" } } else { "Keine URL" }
        $tip  = if ($hasUrl) { "Clone-URL: $($rs.CloneUrl)" } else { "Keine Clone-URL gefunden" }
        $c = Get-BadgeColors $kind
        $it.BadgeText=$text; $it.BadgeBg=$c.Bg; $it.BadgeFg=$c.Fg; $it.BadgeTooltip=$tip
        break
      }
    }
    $summary = "Clone-Check: {0} bereit | {1} ohne URL | {2} ohne .git" -f $last.Ready, $last.MissingUrl, $last.NoGit
    Set-Status -Text $summary -Tone "neutral"
    Append-Log -Level "INFO" -Message $summary
    Flush-LogQueue

    if ($cloneCandidates.Count -gt 0) {
      $listText = ($cloneCandidates | ForEach-Object { " - $_" }) -join "`n"
      if (Confirm-And-Log -Title "Force-Clone ausfuehren" -Text "Fuer $($cloneCandidates.Count) Repository(ies) liegt eine Clone-URL vor:`n`n$listText`n`nJetzt forciert neu klonen?") {
        Start-BgJob -JobLabel "Force-Clone" -ArgList @($script:CoreScript, $script:PatchScript, $script:BaseDir, $cloneCandidates, $script:LogQueue) -Script {
          param($cp, $pp, $bd, $names, $q)
          . $cp
          if (Test-Path -LiteralPath $pp) { . $pp }
          $script:OnLog = { param($l,$m) $q.Enqueue(("{0}|{1}|{2}" -f (Get-Date -Format 'HH:mm:ss.fff'), $l, $m)) }.GetNewClosure()
          $okCount = 0; $errCount = 0
          foreach ($name in $names) {
            $dest = Join-Path $bd $name
            $url  = Resolve-RepoCloneUrl -RepoName $name -DestinationPath $dest
            try { if (Invoke-GitForceClone -RepoUrl $url -DestinationPath $dest) { $okCount++ } else { $errCount++ } }
            catch { Write-Channel -Level ERR -Message ("{0}: Force-Clone fehlgeschlagen - {1}" -f $name, $_.Exception.Message); $errCount++ }
          }
          @{ Ok=$okCount; Err=$errCount }
        } -OnDone {
          param($res)
          $rLast = if ($res -and $res.Count -gt 0) { $res[-1] } else { $null }
          if ($rLast) {
            $msg = "Force-Clone: {0} OK | {1} Fehler" -f $rLast.Ok, $rLast.Err
            Set-Status -Text $msg -Tone $(if ($rLast.Err -gt 0) { "err" } else { "ok" })
            Append-Log -Level $(if ($rLast.Err -gt 0) { "ERR" } else { "OK" }) -Message $msg
          }
          Flush-LogQueue; Load-Repos
        }
      } else {
        Append-Log -Level "INFO" -Message "Force-Clone uebersprungen."
        Flush-LogQueue
      }
    }
  }
}

function Start-RunspaceJob {
  param([Parameter(Mandatory)][string]$Action, [string[]]$SelectedRepos = @())

  $profile   = Get-ComboValue $script:Controls.CmbProfile
  $whatIf    = Get-Checked $script:Controls.ChkWhatIf
  $extraRaw  = $script:Controls.TxtExtraArgs.Text.Trim()
  $extra     = @(Split-CommandLineArgs -InputLine $extraRaw)
  $actionSel = Get-ComboValue $script:Controls.CmbAction
  $doPlay    = ($actionSel -eq "Play")
  $doGui     = ($actionSel -eq "LaunchGui")
  $build     = Get-Checked $script:Controls.ChkBuild
  $shaders   = Get-Checked $script:Controls.ChkShaders
  $warmAll   = Get-Checked $script:Controls.ChkWarmAll
  $copy      = Get-Checked $script:Controls.ChkCopy

  Clear-Log
  if ($SelectedRepos.Count -gt 0) { Set-ActiveRepoHighlight -RepoName $SelectedRepos[0] }
  Append-Log -Level "CFG" -Message ("*** Action={0} | Mode={1} | Profile={2} | WhatIf={3} | Build={4} | Shaders={5} | WarmAll={6} | Copy={7} | Extra='{8}' | Repos=[{9}] ***" -f `
    $Action, $actionSel, $profile, $whatIf, $build, $shaders, $warmAll, $copy, $extraRaw, ($SelectedRepos -join ", "))
  Flush-LogQueue

  $jobArgs = @(
    $script:CoreScript, $script:PatchScript,
    $Action, $script:BaseDir, $script:GameExe, $profile,
    $build, $shaders, $warmAll, $copy, $doPlay, $doGui, $whatIf, $extra, $SelectedRepos, $script:LogQueue
  )

  Start-BgJob -JobLabel "Run-$Action" -ArgList $jobArgs -Script {
    param($cp,$pp,$action,$bd,$ge,$profile,$build,$shaders,$warmAll,$copy,$play,$gui,$whatIf,$extra,$repos,$q)
    . $cp
    if (Test-Path -LiteralPath $pp) { . $pp }
    $script:LogRootBase = Join-Path $bd "_logs"
    $script:LogRoot     = Join-Path $script:LogRootBase $script:RunId
    $script:LastRunFile = Join-Path $script:LogRootBase "last-run.json"
    $script:OnLog = {
      param($l,$m)
      $q.Enqueue(("{0}|{1}|{2}" -f (Get-Date -Format 'HH:mm:ss.fff'), $l, $m))
      if ($m -match '^Repo:\s+([^\s\[]+)') {
        $q.Enqueue(("{0}|ACTIVE_REPO|{1}" -f (Get-Date -Format 'HH:mm:ss.fff'), $Matches[1]))
      }
    }.GetNewClosure()

    if ($action -eq "ultima") {
      Invoke-UltimaRefresh -BaseDir $bd -GameExe $ge -BuildProfile $profile -WhatIf:$whatIf
    } elseif ($action -eq "repeat") {
      $last = Get-LastInvocation
      if (-not $last) { Write-Channel -Level WARN -Message "Kein last-run.json gefunden." }
      else {
        $p = $last.Params
        $rList = if ($p.Repos) { @($p.Repos) } elseif ($p.RepoName) { @($p.RepoName) } else { @() }
        $totR = $rList.Count; $idxR = 0
        foreach ($r in $rList) {
          $idxR++
          if ($totR -gt 0) { Write-Channel -Level PROGRESS -Message ("{0}/{1}|{2}" -f $idxR, $totR, $r) }
          $gitMeta = Get-RepoQuickGitMeta -RepoPath (Join-Path $bd $r)
          Write-Channel -Level TELEMETRY -Message ("[{0}/{1}] Repo: {2} ({3})" -f $idxR, $totR, $r, $gitMeta)
          Invoke-RepoRunner -RepoName $r -BaseDir $bd -GameExe $ge `
            -BuildAll ([bool]$p.BuildAll) -Shaders ([bool]$p.Shaders) -WarmAll ([bool]$p.WarmAll) -Warm $false `
            -Play ([bool]$p.Play) -CopyArtifacts ([bool]$p.CopyArtifacts) -BuildProfile $profile `
            -LaunchGui:([bool]$p.LaunchGui) -ExtraArgs @($p.ExtraArgs) -WhatIf:$whatIf
        }
      }
    } else {
      Save-Invocation -Params @{
        Repos = @($repos); RepoName = ($repos -join ","); BaseDir = $bd; GameExe = $ge
        BuildProfile = $profile; BuildAll = $build; Shaders = $shaders; WarmAll = $warmAll
        CopyArtifacts = $copy; Play = $play; LaunchGui = $gui; ExtraArgs = @($extra)
      }
      $totR = @($repos).Count; $idxR = 0
      foreach ($r in $repos) {
        $idxR++
        if ($totR -gt 0) { Write-Channel -Level PROGRESS -Message ("{0}/{1}|{2}" -f $idxR, $totR, $r) }
        $gitMeta = Get-RepoQuickGitMeta -RepoPath (Join-Path $bd $r)
        Write-Channel -Level TELEMETRY -Message ("[{0}/{1}] Repo: {2} ({3})" -f $idxR, $totR, $r, $gitMeta)
        Invoke-RepoRunner -RepoName $r -BaseDir $bd -GameExe $ge `
          -BuildAll $build -Shaders $shaders -WarmAll $warmAll -Warm $false `
          -Play $play -CopyArtifacts $copy -BuildProfile $profile `
          -LaunchGui:$gui -ExtraArgs $extra -WhatIf:$whatIf
      }
    }
    @{ StepResults=$script:StepResults; LogRoot=$script:LogRoot }
  } -OnDone {
    param($result)
    $last = if ($result -and $result.Count -gt 0) { $result[-1] } else { $null }
    if ($last -and $last.StepResults) {
      $failed = @($last.StepResults | Where-Object { $_.ExitCode -ne 0 }).Count
      $ok     = @($last.StepResults | Where-Object { $_.ExitCode -eq 0 }).Count
      $msg = "*** Fertig | OK: $ok | Err: $failed | $($last.LogRoot) ***"
      Set-Status -Text $msg -Tone $(if ($failed -gt 0) { "err" } else { "ok" })
      Append-Log -Level $(if ($failed -gt 0) { "ERR" } else { "OK" }) -Message $msg
    } else {
      Set-Status -Text "*** Fertig. ***" -Tone "ok"
      Append-Log -Level "OK" -Message "Run beendet."
    }
    Flush-LogQueue; Load-Repos
  }
}

$script:Controls.BtnReload.Add_Click({ Load-Repos })
$script:Controls.BtnDoctor.Add_Click({ Start-Doctor })
$script:Controls.BtnUpdates.Add_Click({ Start-UpdateCheck })
$script:Controls.BtnSelectAll.Add_Click({ Set-SelectionAll $true })
$script:Controls.BtnSelectNone.Add_Click({ Set-SelectionAll $false })
$script:Controls.TxtRepoFilter.Add_TextChanged({ Apply-RepoFilter })

$script:Controls.BtnClearLog.Add_Click({ Append-Log -Level "CMD" -Message "Live-Log geleert."; Flush-LogQueue; Clear-Log })
$script:Controls.BtnCopyLog.Add_Click({
  try {
    Flush-LogQueue
    [System.Windows.Clipboard]::SetText((Get-RichLogText))
    Set-Status -Text "Live-Log in Zwischenablage kopiert." -Tone "ok"
    Append-Log -Level "OK" -Message "Live-Log in Zwischenablage kopiert."
    Flush-LogQueue
  } catch {
    Append-Log -Level "ERR" -Message "Log kopieren fehlgeschlagen: $($_.Exception.Message)"
    Flush-LogQueue
  }
})
$script:Controls.BtnOpenLogs.Add_Click({
  $d = Join-Path $script:BaseDir "_logs"
  Append-Log -Level "CMD" -Message ("Oeffne Log-Verzeichnis: {0}" -f $d); Flush-LogQueue
  if (Test-Path $d) { Start-Process explorer.exe $d }
  else { [System.Windows.MessageBox]::Show("Noch keine Logs: $d", "Hinweis", "OK", "Information") | Out-Null }
})
$script:Controls.BtnStart.Add_Click({
  $sel = @($script:AllRepoItems | Where-Object { $_.IsSelected } | ForEach-Object { [string]$_.Name })
  if ($sel.Count -eq 0) {
    [System.Windows.MessageBox]::Show($script:window, "Bitte mindestens ein Repo auswaehlen.", "Keine Auswahl", "OK", "Warning") | Out-Null
    return
  }
  Start-RunspaceJob -Action "start" -SelectedRepos $sel
})
$script:Controls.BtnUltima.Add_Click({ Start-RunspaceJob -Action "ultima" })
$script:Controls.BtnRepeat.Add_Click({ Start-RunspaceJob -Action "repeat" })
$script:Controls.BtnCancel.Add_Click({
  if ($script:CurrentPS -and (Confirm-And-Log -Title "Job abbrechen" -Text "Laufenden Hintergrund-Job und zugehoerige Prozesse jetzt abbrechen?")) {
    Stop-ActiveJobClean -Reason "Benutzer-Abbruch"
    Set-Status -Text "Abgebrochen." -Tone "neutral"
  }
})
$script:Controls.BtnRestart.Add_Click({ Invoke-SelfRestart })
$script:Controls.BtnTabLog.Add_Click({ Show-LogTab })
$script:Controls.BtnTabHistory.Add_Click({
  Load-History
  $script:Controls.TxtLog.Visibility = "Collapsed"
  $script:Controls.LstHistory.Visibility = "Visible"
})
$script:Controls.LstHistory.Add_MouseDoubleClick({
  param($s, $e)
  $selItem = $script:Controls.LstHistory.SelectedItem
  if ($selItem) { Show-HistoryEntryDetails -Entry $selItem }
})

$script:window.Add_Closing({
  param($s, $e)
  if ($script:RestartPending) { return }
  if ($script:CurrentPS) {
    if (-not (Confirm-And-Log -Title "Beenden bestaetigen" -Text "Ein Job laeuft noch. Wirklich beenden und Prozesse stoppen?")) {
      $e.Cancel = $true; return
    }
    Stop-ActiveJobClean -Reason "Fenster geschlossen"
  }
})

$script:window.Add_Closed({
  if ($script:LogTimer) { try { $script:LogTimer.Stop() } catch { } }
  Stop-ActiveJobClean -Reason "Window Closed"
  Append-Log -Level "INFO" -Message "Dashboard geschlossen."; Flush-LogQueue
  if ($script:SingleInstanceMutex) {
    try { $script:SingleInstanceMutex.ReleaseMutex() } catch { }
    try { $script:SingleInstanceMutex.Dispose() } catch { }
    $script:SingleInstanceMutex = $null
  }
  if ($script:RestartPending) {
    Start-Sleep -Milliseconds 400
    $hostExe = Get-PowerShellHostExecutable
    $scriptFile = if (-not [string]::IsNullOrWhiteSpace($PSCommandPath)) { $PSCommandPath } else { Join-Path $PSScriptRoot "SchurikATAT-Show.ps1" }
    $restartArgs = @('-NoProfile','-STA','-ExecutionPolicy','Bypass','-File',$scriptFile,'-BaseDir',$script:BaseDir,'-GameExe',$script:GameExe)
    if ($script:LightMode) { $restartArgs += '-LightMode' }
    if ($hostExe -and (Test-Path -LiteralPath $scriptFile)) {
      try {
        Start-Process -FilePath $hostExe -ArgumentList $restartArgs | Out-Null
      } catch {
        Write-SessionLogLine ("[{0}][ERR] Restart fehlgeschlagen: {1}" -f (Get-Date -Format 'HH:mm:ss.fff'), $_.Exception.Message)
      }
    } else {
      Write-SessionLogLine ("[{0}][ERR] Restart fehlgeschlagen: Host='{1}', Script='{2}'" -f (Get-Date -Format 'HH:mm:ss.fff'), $hostExe, $scriptFile)
    }
  }
})

$script:window.Add_Loaded({
  if ($script:window) {
    $script:window.Title = ("*** SchurikATAT Show — Session #{0:D4} · {1} ***" -f $script:SessionLogNumber, $script:SessionStamp)
  }
  Append-Log -Level "OK" -Message ("*** SchurikATAT Showboard bereit ({0}) | Session #{1:D4} | {2} | Log: {3} ***" -f `
    $(if ($script:LightMode) {'Light'} else {'Dark'}), $script:SessionLogNumber, $script:SessionStamp, $script:SessionLogPath)
  Flush-LogQueue
})

Set-Busy $false
Load-Repos
$script:LogTimer.Start()

try {
  $null = $script:window.ShowDialog()
} finally {
  if ($script:LogTimer) { try { $script:LogTimer.Stop() } catch { } }
  Stop-ActiveJobClean -Reason "Finally"
  if ($script:SingleInstanceMutex) {
    try { $script:SingleInstanceMutex.ReleaseMutex() } catch { }
    try { $script:SingleInstanceMutex.Dispose() } catch { }
    $script:SingleInstanceMutex = $null
  }
}