<#
.SYNOPSIS
    SchurikATAT Core (konsolidiert) — Logging, State, CLI/Arg-Parsing,
    Run-History, Cargo-Helper, Toast, Repo-Definitionen & -Erkennung,
    Clone-URL-Resolver, Build-Status, PreFlight, Artefakt-Kopie,
    Invoke-Step, Invoke-RepoRunner (Tabellen-Dispatch), UltimaRefresh,
    Doctor, Theme-Palette & XAML-Template, CLI-Eye-Candy & Xmas-Telemetry.
.NOTES
    Ersetzt core.ps1 + repos.ps1 + runner.ps1 + theme.ps1.
    Wird von Launcher, Show und Debug dot-sourced. patch-1.ps1 ist nur
    noch ein idempotenter Fallback und kann meist entfallen.
#>

# ============================================================================
# 0. State & Pfade
# ============================================================================
$script:DefaultBaseDir   = if ($script:DefaultBaseDir)   { $script:DefaultBaseDir }   elseif ($PSScriptRoot) { $PSScriptRoot } else { (Get-Location).Path }
$script:RunId            = if ($script:RunId)            { $script:RunId }            else { Get-Date -Format "yyyyMMdd_HHmm" }
$script:LogRootBase      = if ($script:LogRootBase)      { $script:LogRootBase }      else { Join-Path $script:DefaultBaseDir "_logs" }
$script:LogRoot          = if ($script:LogRoot)          { $script:LogRoot }          else { Join-Path $script:LogRootBase $script:RunId }
$script:LastRunFile      = if ($script:LastRunFile)      { $script:LastRunFile }      else { Join-Path $script:LogRootBase "last-run.json" }
$script:StepResults      = if ($script:StepResults)      { $script:StepResults }      else { New-Object System.Collections.Generic.List[object] }
$script:CurrentRepo      = if ($script:CurrentRepo)      { $script:CurrentRepo }      else { "" }
$script:DefaultGameExe   = if ($script:DefaultGameExe)   { $script:DefaultGameExe }   else { "C:\gamemode\CTA6xboxV1021\game_scarlett_master.exe" }
$script:DefaultTargetDir = if ($script:DefaultTargetDir) { $script:DefaultTargetDir } else { "C:\gamemode\CTA6xboxV1021" }

$script:SessionLogBuffer = New-Object System.Collections.Generic.List[string]
$script:OnLog            = $null

# ============================================================================
# 1. Logging & Level-Mapping
# ============================================================================
function Normalize-LogLevel {
  param([string]$Level)
  if ([string]::IsNullOrWhiteSpace($Level)) { return "INFO" }
  switch ($Level.Trim().ToUpperInvariant()) {
    "FAIL"    { return "ERR" }
    "ERROR"   { return "ERR" }
    "WARNING" { return "WARN" }
    "STEP"    { return "INFO" }
    "CMD"     { return "INFO" }
    "OK"      { return "INFO" }
    "DBG"     { return "INFO" }
    "DEBUG"   { return "INFO" }
    "ASK"     { return "INFO" }
    "ANS"     { return "INFO" }
    "CFG"     { return "INFO" }
    default   { return $Level.Trim().ToUpperInvariant() }
  }
}

function Write-Channel {
  param(
    [string]$Level = "INFO",
    [string]$Message = ""
  )
  $rawUpper = if ($Level) { $Level.Trim().ToUpperInvariant() } else { "INFO" }
  if ($rawUpper -eq "TELEMETRY") {
    if ($script:OnLog) { try { & $script:OnLog "TELEMETRY" $Message } catch { } }
    Write-Host ("  *** {0} ***" -f $Message) -ForegroundColor DarkMagenta
    return
  }

  $normLevel = Normalize-LogLevel -Level $Level
  $ts   = Get-Date -Format "HH:mm:ss"
  $line = "[$ts][$normLevel] $Message"
  try { $script:SessionLogBuffer.Add($line) | Out-Null } catch { }
  if ($script:OnLog) { try { & $script:OnLog $normLevel $Message } catch { } }

  switch ($normLevel) {
    "INFO"     { Write-Host "INFO: $Message" -ForegroundColor Cyan }
    "WARN"     { Write-Host "WARN: $Message" -ForegroundColor DarkYellow }
    "HOST"     { Write-Host $Message }
    "ERR"      { Write-Host "ERR:  $Message" -ForegroundColor Red }
    "PROGRESS" { Write-Host ("  *** PROGRESS * {0} ***" -f $Message) -ForegroundColor Magenta }
    "CHECK"    { Write-Host $Message }
    default    { Write-Host "$normLevel`: $Message" }
  }
}
function Info($m) { Write-Channel -Level INFO -Message $m }
function Warn($m) { Write-Channel -Level WARN -Message $m }
function Step($m) { Write-Channel -Level STEP -Message $m }

function Flush-SessionLog {
  try {
    if (-not (Test-Path $script:LogRoot)) { New-Item -ItemType Directory -Force -Path $script:LogRoot | Out-Null }
    $path = Join-Path $script:LogRoot "session.log"
    if ($script:SessionLogBuffer.Count -gt 0) {
      $script:SessionLogBuffer | Out-File -FilePath $path -Encoding utf8 -Append -Force
      $script:SessionLogBuffer.Clear()
    }
  } catch { }
}

function Invoke-LogRotation {
  param([string]$LogDir = $script:LogRootBase, [int]$MaxAgeDays = 7, [int]$MaxSizeMB = 50)
  if (-not (Test-Path $LogDir)) { return }
  Get-ChildItem $LogDir -File -ErrorAction SilentlyContinue | Where-Object {
    ($_.Extension -in ".log", ".old") -or ($_.Name -like "*.log.*")
  } | Where-Object {
    $_.LastWriteTime -lt (Get-Date).AddDays(-$MaxAgeDays) -or $_.Length -gt ($MaxSizeMB * 1MB)
  } | ForEach-Object {
    $stamp   = $_.LastWriteTime.ToString("yyyyMMdd_HHmm")
    $newName = "$($_.BaseName).$stamp.old$($_.Extension)"
    try { Move-Item -LiteralPath $_.FullName -Destination (Join-Path $LogDir $newName) -Force } catch { }
  }
  Get-ChildItem $LogDir -Directory -ErrorAction SilentlyContinue | Where-Object {
    $_.LastWriteTime -lt (Get-Date).AddDays(-$MaxAgeDays)
  } | ForEach-Object {
    try { Remove-Item $_.FullName -Recurse -Force -ErrorAction SilentlyContinue } catch { }
  }
}

# ============================================================================
# 2. CLI-Arg-Parser & Extra-Args
# ============================================================================
function Split-CommandLineArgs {
  param([string]$InputLine)
  if ([string]::IsNullOrWhiteSpace($InputLine)) { return @() }
  $tokens   = New-Object 'System.Collections.Generic.List[string]'
  $sb       = New-Object System.Text.StringBuilder
  $inQuotes = $false
  $quoteCh  = [char]0
  for ($i = 0; $i -lt $InputLine.Length; $i++) {
    $ch = $InputLine[$i]
    if ($inQuotes) {
      if ($ch -eq $quoteCh) { $inQuotes = $false } else { [void]$sb.Append($ch) }
    } else {
      if ($ch -eq '"' -or $ch -eq "'") { $inQuotes = $true; $quoteCh = $ch }
      elseif ([char]::IsWhiteSpace($ch)) {
        if ($sb.Length -gt 0) { $tokens.Add($sb.ToString()); $sb.Clear() | Out-Null }
      } else { [void]$sb.Append($ch) }
    }
  }
  if ($sb.Length -gt 0) { $tokens.Add($sb.ToString()) }
  return @($tokens)
}

function Format-ExtraArgs([string[]]$ArgsList) {
  if (-not $ArgsList -or $ArgsList.Count -eq 0) { return "" }
  $quoted = foreach ($item in $ArgsList) {
    if ($null -eq $item) { continue }
    $s = [string]$item
    if ($s -match '\s') { '"' + ($s -replace '"', '\"') + '"' } else { $s }
  }
  if (-not $quoted) { return "" }
  return " " + ($quoted -join " ")
}

# ============================================================================
# 3. Run-History, Xmas-Telemetry & Cargo-Helper
# ============================================================================
function Add-StepResult {
  param([string]$Repo, [string]$Step, [int]$ExitCode, [TimeSpan]$Duration, [string]$LogPath)
  $script:StepResults.Add([PSCustomObject]@{
    Repo = $Repo; Step = $Step; ExitCode = $ExitCode; Duration = $Duration; LogPath = $LogPath
  }) | Out-Null
}

function Get-LiveSystemPulse {
  $memFreeMB = 0; $memTotMB = 0
  try {
    $os = Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue
    if ($os) {
      $memFreeMB = [math]::Round($os.FreePhysicalMemory / 1024)
      $memTotMB  = [math]::Round($os.TotalVisibleMemorySize / 1024)
    }
  } catch { }
  $procMB = [math]::Round((Get-Process -Id $PID).WorkingSet64 / 1MB, 1)
  return @{ FreeMB = $memFreeMB; TotalMB = $memTotMB; ProcMB = $procMB }
}

function Get-RepoQuickGitMeta {
  param([string]$RepoPath)
  if ([string]::IsNullOrWhiteSpace($RepoPath) -or -not (Test-Path (Join-Path $RepoPath ".git"))) {
    return "no-git"
  }
  try {
    $br  = (& git -c safe.directory=* -C $RepoPath rev-parse --abbrev-ref HEAD 2>$null | Select-Object -First 1)
    $sha = (& git -c safe.directory=* -C $RepoPath rev-parse --short HEAD 2>$null | Select-Object -First 1)
    if ($br -and $sha) { return "$($br.Trim())@$($sha.Trim())" }
  } catch { }
  return "git"
}

function Show-RunSummary {
  param([string]$Title = "RUN-SUMMARY")
  if ($script:StepResults.Count -eq 0) { return }
  Write-Host ""
  Write-Host ("  *** " + ("*" * 64) + " ***") -ForegroundColor Yellow
  Write-Host ("  ***  {0}  (RunId: {1})  ***" -f $Title, $script:RunId) -ForegroundColor Cyan
  Write-Host ("  *** " + ("*" * 64) + " ***") -ForegroundColor Yellow
  $groups = $script:StepResults | Group-Object Repo
  $failTotal = 0
  foreach ($g in $groups) {
    Write-Host ""
    Write-Host ("  * REPO: {0}" -f $g.Name) -ForegroundColor White
    foreach ($r in $g.Group) {
      $dur = "{0:mm\:ss}" -f $r.Duration
      if ($r.ExitCode -eq 0) {
        Write-Host ("    [* OK  *] {0,-14} {1,7}" -f $r.Step, $dur) -ForegroundColor Green
      } else {
        $failTotal++
        Write-Host ("    [* FAIL*] {0,-14} {1,7}  Exit={2}  Log: {3}" -f $r.Step, $dur, $r.ExitCode, $r.LogPath) -ForegroundColor Red
      }
    }
  }
  Write-Host ""
  Write-Host ("  " + ("-" * 70)) -ForegroundColor DarkCyan
  if ($failTotal -eq 0) {
    Write-Host ("  *** ERGEBNIS: Alle {0} Steps OK * Frohes Kompilieren! ***" -f $script:StepResults.Count) -ForegroundColor Green
  } else {
    Write-Host ("  *** ERGEBNIS: {0} von {1} Steps FEHLGESCHLAGEN ***" -f $failTotal, $script:StepResults.Count) -ForegroundColor Red
  }
  Write-Host ("  " + ("-" * 70)) -ForegroundColor DarkCyan
  try {
    if (-not (Test-Path $script:LogRoot)) { New-Item -ItemType Directory -Force -Path $script:LogRoot | Out-Null }
    $script:StepResults | ConvertTo-Json -Depth 4 |
      Out-File -FilePath (Join-Path $script:LogRoot "summary.json") -Encoding utf8 -Force
    if ($script:SessionLogBuffer.Count -gt 0) {
      $script:SessionLogBuffer | Out-File -FilePath (Join-Path $script:LogRoot "session.log") -Encoding utf8 -Append -Force
    }
  } catch { }
}

function Show-SessionInterimStats {
  param(
    [string]$Label = "ZWISCHENSTAND",
    [string]$CurrentRepo = $script:CurrentRepo,
    [int]$RepoIndex = 0,
    [int]$RepoTotal = 0,
    [string]$Phase = ""
  )
  $rawSteps  = if ($null -ne $script:StepResults) { $script:StepResults.ToArray() } else { @() }
  $all       = @($rawSteps | Where-Object { $null -ne $_ })
  $okCount   = @($all | Where-Object { ([int]$_.ExitCode) -eq 0 }).Count
  $failCount = @($all | Where-Object { ([int]$_.ExitCode) -ne 0 }).Count
  $totalSec  = ($all | ForEach-Object {
  if ($_.Duration -is [TimeSpan]) { [double]$_.Duration.TotalSeconds } else { 0.0 } } | Measure-Object -Sum).Sum
  
  $elapsedStr = [TimeSpan]::FromSeconds([math]::Max(0, [double]$totalSec)).ToString("mm\:ss")
  $rate = if ($totalSec -gt 0.5) { [math]::Round(($all.Count / ($totalSec / 60.0)), 1) } else { 0.0 }
  $stamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"

  $pulse = Get-LiveSystemPulse
  $gitMeta = if ($CurrentRepo -and $script:DefaultBaseDir) {
    Get-RepoQuickGitMeta -RepoPath (Join-Path $script:DefaultBaseDir $CurrentRepo)
  } else { "" }

  $pct = if ($RepoTotal -gt 0 -and $RepoIndex -gt 0) { [int](($RepoIndex / $RepoTotal) * 100) } else { 100 }
  $filled = [math]::Min(16, [math]::Max(0, [int]($pct / 6.25)))
  $bar = ("*" * $filled) + ("." * (16 - $filled))

  # Bewusst NUR Write-Host: geht NICHT in SessionLogBuffer oder session.log
  Write-Host ("  *** [{0}] * {1} * Run:{2} ***" -f $stamp, $Label, $script:RunId) -ForegroundColor Cyan
  if ($RepoTotal -gt 0 -and $RepoIndex -gt 0) {
    Write-Host ("  *** Fortschritt: [{0}] {1,3}% ({2}/{3}) | Repo: {4} ({5}) ***" -f `
      $bar, $pct, $RepoIndex, $RepoTotal, $CurrentRepo, $gitMeta) -ForegroundColor Magenta
  } elseif (-not [string]::IsNullOrWhiteSpace($CurrentRepo)) {
    Write-Host ("  *** Aktives Repo: {0} ({1}) {2} ***" -f `
      $CurrentRepo, $gitMeta, $(if ($Phase) { "| Phase: $Phase" } else { "" })) -ForegroundColor Magenta
  }
  Write-Host ("  *** Steps: {0} (OK:{1} | FAIL:{2}) | Zeit: {3} | Tempo: {4} Steps/min | PS-RAM: {5} MB | Frei: {6}/{7} MB ***" -f `
    $all.Count, $okCount, $failCount, $elapsedStr, $rate, $pulse.ProcMB, $pulse.FreeMB, $pulse.TotalMB) -ForegroundColor DarkCyan
}

function Save-Invocation {
  param([hashtable]$Params)
  try {
    if (-not (Test-Path $script:LogRootBase)) { New-Item -ItemType Directory -Force -Path $script:LogRootBase | Out-Null }
    @{
      RunId     = $script:RunId
      Timestamp = (Get-Date -Format "o")
      Params    = $Params
    } | ConvertTo-Json -Depth 6 |
      Out-File -FilePath $script:LastRunFile -Encoding utf8 -Force
  } catch { }
}

function Get-LastInvocation {
  if (-not (Test-Path $script:LastRunFile)) { return $null }
  try { return Get-Content -LiteralPath $script:LastRunFile -Raw -Encoding utf8 | ConvertFrom-Json } catch { return $null }
}

function Show-RunHistory {
  param([int]$Limit = 10)
  if (-not (Test-Path $script:LogRootBase)) { return @() }
  $runs = Get-ChildItem $script:LogRootBase -Directory -ErrorAction SilentlyContinue |
    Where-Object { $_.Name -match '^\d{8}_\d{4,6}$' } |
    Sort-Object Name -Descending | Select-Object -First $Limit
  $history = @()
  foreach ($r in $runs) {
    $summaryPath = Join-Path $r.FullName "summary.json"
    $ok = 0; $fail = 0; $total = 0
    if (Test-Path $summaryPath) {
      try {
        $items = Get-Content -LiteralPath $summaryPath -Raw -Encoding utf8 | ConvertFrom-Json
        $total = @($items).Count
        $ok    = @($items | Where-Object { $_.ExitCode -eq 0 }).Count
        $fail  = @($items | Where-Object { $_.ExitCode -ne 0 }).Count
      } catch { }
    }
    $history += [PSCustomObject]@{
      RunId = $r.Name; Path = $r.FullName; Time = $r.LastWriteTime
      Ok = $ok; Fail = $fail; Total = $total
    }
  }
  return $history
}

function Read-CargoToml {
  param([Parameter(Mandatory)][string]$TomlPath)
  $result = @{ PackageName = $null; WorkspaceMembers = @(); HasVictoryDep = $false; Raw = "" }
  if (-not (Test-Path $TomlPath)) { return $result }
  try {
    $lines = Get-Content -LiteralPath $TomlPath -Encoding utf8 -ErrorAction Stop
    $result.Raw = ($lines -join "`n")
    $inPackage = $false
    $inWorkspaceBlock = $false
    $inWorkspaceMembers = $false
    foreach ($raw in $lines) {
      $line = $raw.Trim()
      if ($line -match '^\[(.+)\]$') {
        $section = $Matches[1].Trim()
        $inPackage          = ($section -eq "package")
        $inWorkspaceMembers = ($section -eq "workspace.members")
        $inWorkspaceBlock   = ($section -eq "workspace")
        continue
      }
      if ($inPackage -and $line -match '^\s*name\s*=\s*"([^"]+)"') { $result.PackageName = $Matches[1] }
      if ($inWorkspaceMembers -or $inWorkspaceBlock) {
        if ($line -match '^\s*members\s*=\s*\[([^\]]*)\]') {
          $Matches[1] -split ',' | ForEach-Object {
            $m = $_.Trim().Trim('"').Trim("'")
            if ($m) { $result.WorkspaceMembers += $m }
          }
        } elseif ($inWorkspaceMembers -and $line -match '^\s*"([^"]+)"') {
          $result.WorkspaceMembers += $Matches[1]
        }
      }
      if ($line -match 'victory\s*=' -or $line -match 'victory\s*\.') { $result.HasVictoryDep = $true }
    }
  } catch { }
  return $result
}

# ============================================================================
# 4. Toast (Windows.UI.Notifications)
# ============================================================================
function Send-ToastNotification {
  param(
    [string]$Title = "SchurikATAT",
    [string]$Message = "Run fertig.",
    [ValidateSet("info","success","warning","error")][string]$Kind = "info"
  )
  try {
    Add-Type -AssemblyName Windows.UI.Notifications, Windows.Data.Xml.Dom -ErrorAction Stop
    $appId   = "SchurikATAT.Launcher"
    $regPath = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Notifications\Settings\$appId"
    if (-not (Test-Path $regPath)) {
      New-Item -Path $regPath -Force | Out-Null
      New-ItemProperty -Path $regPath -Name "ShowInActionCenter" -Value 1 -PropertyType DWord -Force | Out-Null
    }
    $xml = @"
<toast><visual><binding template="ToastGeneric">
<text>$([System.Security.SecurityElement]::Escape($Title))</text>
<text>$([System.Security.SecurityElement]::Escape($Message))</text>
</binding></visual></toast>
"@
    $xmlDoc = New-Object Windows.Data.Xml.Dom.XmlDocument
    $xmlDoc.LoadXml($xml)
    $toast = New-Object Windows.UI.Notifications.ToastNotification $xmlDoc
    [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($appId).Show($toast)
  } catch {
    try { Write-Channel -Level INFO -Message "(Toast nicht verfügbar)" } catch { }
  }
}

# ============================================================================
# 5. Repo-Definitionen (Daten-getrieben)
# ============================================================================
$script:RepoDefinitions = @{
  Larp = @{
    ReleaseBuildCmd   = "cargo build --release -p larp"
    DiagBuildCmd      = "cargo build --release -p larp"
    ExpectedExeNames  = @("larp.exe")
    RequiredScripts   = @("series-s.cmd","series-x.cmd","configure.cmd")
    PlayScriptRelPath = "series-x.cmd"
    ShaderExe         = $null
    ShaderVerb        = $null
    PlayExeFallback   = "larp.exe"
    CacheLocalApp     = "Larp"
    EnvPrefix         = "LARP_"
    Description       = "larp (cargo build --release -p larp, larp.exe, series-s/series-x)"
  }
  VictoryBogdy = @{
    ReleaseBuildCmd   = "pwsh -NoProfile -File .\scripts\BUILD_AMD.ps1 -CpuTarget znver2"
    DiagBuildCmd      = "pwsh -NoProfile -File .\scripts\BUILD_AMD.ps1 -CpuTarget generic"
    ExpectedExeNames  = @("victory-amd.exe","VIctory-Bogdy-Launcher.exe")
    RequiredScripts   = @("scripts\BUILD_AMD.ps1","scripts\INSTALL_AMD_FSR.ps1")
    PlayScriptRelPath = "scripts\PLAY_AMD.ps1"
    ShaderExe         = "victory-amd.exe"
    ShaderVerb        = "preload"
    PlayExeFallback   = "victory-amd.exe"
    CacheLocalApp     = "victory-bogdy"
    EnvPrefix         = "VICTORY_"
    Description       = "Victory Bogdy (BUILD_AMD.ps1 + victory-amd.exe, AMD Ryzen/Radeon)"
  }
  Leila = @{
    ReleaseBuildCmd   = "powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\build.ps1"
    DiagBuildCmd      = "powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\build.ps1"
    ExpectedExeNames  = @("leila.exe")
    RequiredScripts   = @("scripts\build.ps1","engine\patches")
    PlayScriptRelPath = $null
    ShaderExe         = $null
    ShaderVerb        = $null
    PlayExeFallback   = "leila.exe"
    CacheLocalApp     = "Leila"
    EnvPrefix         = "LEILA_"
    Description       = "Leila V2 (scripts\build.ps1 -> portable leila.exe, Rust + Node)"
  }
  LeonidaD3D12 = @{
    ReleaseBuildCmd   = "cargo build --release --locked --manifest-path d3d12\Cargo.toml"
    DiagBuildCmd      = "cargo build --profile diag --locked --manifest-path d3d12\Cargo.toml"
    ExpectedExeNames  = @("leonida.exe")
    RequiredScripts   = @("scripts\play-d3d12.ps1","d3d12\Cargo.toml")
    PlayScriptRelPath = "scripts\play-d3d12.ps1"
    PlayGameParam     = "-Game"
    ShaderExe         = "leonida.exe"
    ShaderVerb        = "preload"
    PlayExeFallback   = "leonida.exe"
    CacheLocalApp     = "Leonida"
    EnvPrefix         = "LEONIDA_"
    Description       = "Leonida Continued (d3d12\leonida.exe + scripts\play-d3d12.ps1)"
  }
  VILauncher = @{
    ReleaseBuildCmd   = "pnpm install --frozen-lockfile; pnpm tauri build"
    DiagBuildCmd      = "pnpm ci:check"
    ExpectedExeNames  = @("VILauncher.exe")
    RequiredScripts   = @("src-tauri\Cargo.toml","package.json")
    PlayScriptRelPath = $null
    ShaderExe         = $null
    ShaderVerb        = $null
    PlayExeFallback   = "VILauncher.exe"
    CacheLocalApp     = "VILauncher"
    EnvPrefix         = "VILAUNCHER_"
    Description       = "VILauncher 2.0 (Tauri 2 + React + Rust, pnpm tauri build)"
  }
  Foxhound = @{
    ReleaseBuildCmd   = "cargo build --release --locked -p victory"
    DiagBuildCmd      = "cargo build --profile diag -p victory --features diagnostics --locked"
    ExpectedExeNames  = @("Foxhound.exe","victory.exe")
    RequiredScripts   = @("scripts\build-launcher.ps1","scripts\play-foxhound.ps1","scripts\get-d3d12.ps1")
    PlayScriptRelPath = "scripts\play-foxhound.ps1"
    ShaderExe         = "Foxhound.exe"
    ShaderVerb        = "preload"
    PlayExeFallback   = "Foxhound.exe"
    CacheLocalApp     = "Foxhound"
    EnvPrefix         = "FOXHOUND_"
    Description       = "Foxhound (Foxhound.exe + victory.exe, Title Profiles, DLSS/FSR & FG)"
    PostBuildLauncher = "scripts\build-launcher.ps1"
  }
  Victory = @{
    ReleaseBuildCmd   = "cargo build --release --locked -p victory"
    DiagBuildCmd      = "cargo build --profile diag -p victory --features diagnostics --locked"
    ExpectedExeNames  = @("victory.exe")
    RequiredScripts   = @("victory.example.toml","harness\world-run.sh")
    PlayScriptRelPath = $null
    ShaderExe         = "victory.exe"
    ShaderVerb        = "preload"
    PlayExeFallback   = "victory.exe"
    CacheLocalApp     = "victory"
    EnvPrefix         = "VICTORY_"
    Description       = "Victory (victory.exe play / preload, kein scripts\play.ps1)"
  }
  Darner = @{
    ReleaseBuildCmd   = "cargo build --release --locked -p darner-cli -p darner-gui"
    DiagBuildCmd      = "cargo build --profile diag -p darner-cli -p darner-gui --locked"
    ExpectedExeNames  = @("darner-cli.exe","darner-gui.exe")
    RequiredScripts   = @("scripts\play-darner.ps1","scripts\darner-direct.ps1","scripts\darner-presets.ps1","scripts\verify-darner.ps1")
    PlayScriptRelPath = "scripts\play-darner.ps1"
    ShaderExe         = "darner-cli.exe"
    ShaderVerb        = "warmup"
    GuiExe            = "darner-gui.exe"
    CacheLocalApp     = "Darner"
    EnvPrefix         = "DARNER_"
    Description       = "Darner (darner-cli.exe + darner-gui.exe)"
  }
  Mandy = @{
    ReleaseBuildCmd   = "cargo build --release --locked -p mandy-cli -p mandy-gui"
    DiagBuildCmd      = "cargo build --profile diag -p mandy-cli -p mandy-gui --locked"
    ExpectedExeNames  = @("mandy-cli.exe","mandy-gui.exe")
    RequiredScripts   = @("scripts\play-mandy.ps1","scripts\mandy-nvidia.ps1","scripts\mandy-presets.ps1","scripts\verify-mandy.ps1")
    PlayScriptRelPath = "scripts\play-mandy.ps1"
    ShaderExe         = "mandy-cli.exe"
    ShaderVerb        = "warmup"
    GuiExe            = "mandy-gui.exe"
    CacheLocalApp     = "Mandy"
    EnvPrefix         = "MANDY_"
    Description       = "Mandy (mandy-cli.exe + mandy-gui.exe)"
  }
  Xcl = @{
    ReleaseBuildCmd   = "cargo build --release --locked -p xcl-cli -p xcl-gui"
    DiagBuildCmd      = "cargo build --profile diag -p xcl-cli -p xcl-gui --locked"
    ExpectedExeNames  = @("xcl-cli.exe","xcl-gui.exe")
    RequiredScripts   = @("scripts\play-xcl.ps1","scripts\xcl-presets.ps1","scripts\verify-xcl.ps1")
    PlayScriptRelPath = "scripts\play-xcl.ps1"
    ShaderExe         = "xcl-cli.exe"
    ShaderVerb        = "warmup"
    GuiExe            = "xcl-gui.exe"
    CacheLocalApp     = "Xcl"
    EnvPrefix         = "XCL_"
    Description       = "Xcl (xcl-cli.exe + xcl-gui.exe)"
  }
  Tate = @{
    ReleaseBuildCmd   = "cargo build --release --locked -p tate-cli -p tate-gui"
    DiagBuildCmd      = "cargo build --profile diag -p tate-cli -p tate-gui --locked"
    ExpectedExeNames  = @("tate-cli.exe","tate-gui.exe")
    RequiredScripts   = @("scripts\play-tate.ps1","scripts\tate-presets.ps1","scripts\verify-tate.ps1")
    PlayScriptRelPath = "scripts\play-tate.ps1"
    ShaderExe         = "tate-cli.exe"
    ShaderVerb        = "warmup"
    GuiExe            = "tate-gui.exe"
    CacheLocalApp     = "Tate"
    EnvPrefix         = "TATE_"
    Description       = "Tate (tate-cli.exe + tate-gui.exe)"
  }
  ReVictory = @{
    ReleaseBuildCmd   = "cargo build --release --locked --workspace"
    DiagBuildCmd      = "cargo build --profile diag --locked --workspace"
    ExpectedExeNames  = @("revictory.exe")
    RequiredScripts   = @("scripts\play.ps1","scripts\windows")
    PlayScriptRelPath = "scripts\play.ps1"
    CacheLocalApp     = "ReVictory"
    EnvPrefix         = "REVICTORY_"
    Description       = "ReVictory / Workspace-Repo (scripts\play.ps1 + scripts\windows)"
  }
  LeonidaRepo = @{
    ReleaseBuildCmd   = "cargo build --release --locked --workspace"
    DiagBuildCmd      = "cargo build --profile diag --locked --workspace"
    ExpectedExeNames  = @()
    RequiredScripts   = @("scripts\play.ps1","scripts\windows")
    PlayScriptRelPath = "scripts\play.ps1"
    CacheLocalApp     = "Leonida"
    EnvPrefix         = "LEONIDA_"
    Description       = "Leonida-Repo (scripts\play.ps1 + scripts\windows)"
  }
  Shatter = @{
    ReleaseBuildCmd   = "cargo build --release --locked --workspace"
    DiagBuildCmd      = "cargo build --profile diag --locked --workspace"
    ExpectedExeNames  = @()
    RequiredScripts   = @("scripts\play.ps1","scripts\windows")
    PlayScriptRelPath = "scripts\play.ps1"
    CacheLocalApp     = "Shatter"
    EnvPrefix         = "SHATTER_"
    Description       = "Shatter-Repo (scripts\play.ps1 + scripts\windows)"
  }
  Scarlett = @{
    ReleaseBuildCmd   = "cargo build --release --locked --workspace"
    DiagBuildCmd      = "cargo build --profile diag --locked --workspace"
    ExpectedExeNames  = @()
    RequiredScripts   = @("scripts\play.ps1","scripts\windows")
    PlayScriptRelPath = "scripts\play.ps1"
    CacheLocalApp     = "Scarlett"
    EnvPrefix         = "SCARLETT_"
    Description       = "Scarlett-Repo (scripts\play.ps1 + scripts\windows)"
  }
  Standard = @{
    ReleaseBuildCmd   = "cargo build --release --locked --workspace"
    DiagBuildCmd      = "cargo build --profile diag --locked --workspace"
    ExpectedExeNames  = @()
    RequiredScripts   = @("scripts\play.ps1")
    PlayScriptRelPath = "scripts\play.ps1"
    CacheLocalApp     = $null
    EnvPrefix         = $null
    Description       = "Standard-Repo (scripts\play.ps1)"
  }
}

# ============================================================================
# 6. Repo-Erkennung (Dateistruktur zuerst, Ordnername als Fallback)
# ============================================================================
function Get-RepoType {
  param(
    [Parameter(Mandatory)][string]$RepoName,
    [string]$RepoPath
  )
  $name = $RepoName.ToLowerInvariant()
  $path = if ($RepoPath) { $RepoPath } else { $RepoName }

  if ((Test-Path (Join-Path $path "series-s.cmd")) -or
      (Test-Path (Join-Path $path "series-x.cmd")) -or
      (Test-Path (Join-Path $path "configure.cmd")) -or
      ($name -match "(^|[-_])larp($|[-_0-9])")) { return "Larp" }

  if ((Test-Path (Join-Path $path "scripts\BUILD_AMD.ps1")) -or
      (Test-Path (Join-Path $path "scripts\INSTALL_AMD_FSR.ps1")) -or
      ($name -match "bogdy")) { return "VictoryBogdy" }

  if (((Test-Path (Join-Path $path "scripts\build.ps1")) -and (Test-Path (Join-Path $path "engine\patches"))) -or
      ($name -match "(^|[-_])leila($|[-_0-9])")) { return "Leila" }

  if ((Test-Path (Join-Path $path "scripts\play-d3d12.ps1")) -or
      ((Test-Path (Join-Path $path "d3d12\Cargo.toml")) -and (Test-Path (Join-Path $path "make_game.py")))) { return "LeonidaD3D12" }

  if (((Test-Path (Join-Path $path "src-tauri\Cargo.toml")) -and (Test-Path (Join-Path $path "package.json"))) -or
      ($name -match "vilauncher")) { return "VILauncher" }

  if ($name -match "(^|[-_])foxhound($|[-_0-9])" -or
      (Test-Path (Join-Path $path "scripts\play-foxhound.ps1")) -or
      (Test-Path (Join-Path $path "scripts\build-launcher.ps1"))) { return "Foxhound" }

  if ($name -match "(^|[-_])darner($|[-_0-9])" -or
      (Test-Path (Join-Path $path "scripts\play-darner.ps1")) -or
      (Test-Path (Join-Path $path "scripts\darner-direct.ps1"))) { return "Darner" }

  if ($name -match "(^|[-_])mandy($|[-_0-9])" -or
      (Test-Path (Join-Path $path "scripts\play-mandy.ps1")) -or
      (Test-Path (Join-Path $path "scripts\mandy-nvidia.ps1"))) { return "Mandy" }

  if ($name -match "(^|[-_])xcl($|[-_0-9])" -or
      (Test-Path (Join-Path $path "scripts\play-xcl.ps1")) -or
      (Test-Path (Join-Path $path "scripts\xcl-presets.ps1"))) { return "Xcl" }

  if ($name -match "(^|[-_])tate($|[-_0-9])" -or
      (Test-Path (Join-Path $path "scripts\play-tate.ps1")) -or
      (Test-Path (Join-Path $path "scripts\tate-presets.ps1"))) { return "Tate" }

  if (($name -match "(^|[-_])victory($|[-_0-9])" -and ($name -notmatch "revictory") -and ($name -notmatch "leonida")) -or
      ((Test-Path (Join-Path $path "harness\world-run.sh")) -and (-not (Test-Path (Join-Path $path "scripts\play.ps1")))) -or
      ((Test-Path (Join-Path $path "docs\asset-policy.md")) -and (-not (Test-Path (Join-Path $path "scripts\windows"))))) {
    return "Victory"
  }

  $cargoPath = Join-Path $path "Cargo.toml"
  $cargoText = ""
  if (Test-Path $cargoPath) {
    try { $cargoText = Get-Content -LiteralPath $cargoPath -Raw -ErrorAction Stop } catch { $cargoText = "" }
  }
  if ($name -match "revictory" -or ($cargoText -match 'name\s*=\s*"revictory"')) { return "ReVictory" }
  if ($name -match "leonida" -or ($cargoText -match 'victory[-_]leonida'))         { return "LeonidaRepo" }
  if ($name -match "shatter")                                                       { return "Shatter" }
  if ($name -match "scarlett")                                                      { return "Scarlett" }
  return "Standard"
}

function Get-TargetBuildStatus {
  param([Parameter(Mandatory)][string]$RepoPath)
  $targetRoots = @(
    (Join-Path $RepoPath "target"),
    (Join-Path $RepoPath "d3d12\target"),
    (Join-Path $RepoPath "src-tauri\target")
  ) | Where-Object { Test-Path $_ }

  $releaseExes  = @()
  $launcherExes = @()
  $diagExes     = @()
  foreach ($td in $targetRoots) {
    $releaseExes  += @(Get-ChildItem -Path (Join-Path $td "release")  -Filter "*.exe" -ErrorAction SilentlyContinue)
    $launcherExes += @(Get-ChildItem -Path (Join-Path $td "launcher") -Filter "*.exe" -ErrorAction SilentlyContinue)
    $diagExes     += @(Get-ChildItem -Path (Join-Path $td "diag")     -Filter "*.exe" -ErrorAction SilentlyContinue)
  }

  $hasRelease  = ($releaseExes.Count -gt 0)
  $hasLauncher = ($launcherExes.Count -gt 0)
  $hasDiag     = ($diagExes.Count -gt 0)
  $parts = @()
  if ($hasRelease)  { $parts += "release($($releaseExes.Count))" }
  if ($hasLauncher) { $parts += "launcher($($launcherExes.Count))" }
  if ($hasDiag)     { $parts += "diag($($diagExes.Count))" }
  return @{
    HasRelease  = $hasRelease
    HasLauncher = $hasLauncher
    HasDiag     = $hasDiag
    Text        = if ($parts.Count -gt 0) { "[" + ($parts -join ", ") + "]" } else { "[keine release/launcher/diag]" }
  }
}

function Get-RepoList {
  param(
    [Parameter(Mandatory)][string]$BaseDir,
    [switch]$IncludeHidden
  )
  if (-not (Test-Path $BaseDir)) { return @() }
  $skipNames = @("_logs", "_trash", ".git", ".github", "target", "node_modules", "__pycache__")
  $dirs = @(Get-ChildItem -Path $BaseDir -Directory -ErrorAction SilentlyContinue | Where-Object {
    if ($skipNames -contains $_.Name) { return $false }
    if (-not $IncludeHidden -and $_.Name.StartsWith(".")) { return $false }
    return $true
  })
  $list = foreach ($d in $dirs) {
    $type = Get-RepoType -RepoName $d.Name -RepoPath $d.FullName
    $def  = if ($script:RepoDefinitions.ContainsKey($type)) { $script:RepoDefinitions[$type] } else { $script:RepoDefinitions.Standard }
    $st   = Get-TargetBuildStatus -RepoPath $d.FullName
    [PSCustomObject]@{
      Name              = $d.Name
      FullName          = $d.FullName
      RepoType          = $type
      Description       = $def.Description
      TargetStatus      = $st.Text
      HasTargetRelease  = $st.HasRelease
      HasTargetLauncher = $st.HasLauncher
      HasTargetDiag     = $st.HasDiag
      Definition        = $def
    }
  }
  return @($list | Sort-Object Name)
}

function Show-RepoList {
  param(
    [Parameter(Mandatory)][string]$BaseDir,
    [switch]$IncludeHidden
  )
  $repos = Get-RepoList -BaseDir $BaseDir -IncludeHidden:$IncludeHidden
  if ($repos.Count -eq 0) { Warn "Keine Repositories unter '$BaseDir' gefunden."; return }
  Info "Repositories unter '$BaseDir' ($($repos.Count)):"
  $i = 0
  foreach ($r in $repos) {
    $i++
    Write-Host ("  [{0,2}] {1,-32} Typ: {2,-12} {3}" -f $i, $r.Name, $r.RepoType, $r.TargetStatus)
  }
}

# ============================================================================
# 7. Clone-URL-Resolver & Force-Clone
# ============================================================================
function Resolve-RepoCloneUrl {
  param(
    [Parameter(Mandatory)][string]$RepoName,
    [string]$DestinationPath
  )
  if ($DestinationPath -and (Test-Path (Join-Path $DestinationPath ".git"))) {
    try {
      $remoteUrl = (& git -c safe.directory=* -C $DestinationPath remote get-url origin 2>$null | Select-Object -First 1)
      if (-not [string]::IsNullOrWhiteSpace($remoteUrl)) { return $remoteUrl.Trim() }
    } catch { }
  }
  $envKey = ("SCHURIK_REPO_{0}_URL" -f ($RepoName.ToUpperInvariant() -replace '[^A-Z0-9]', '_'))
  $envVal = [Environment]::GetEnvironmentVariable($envKey)
  if (-not [string]::IsNullOrWhiteSpace($envVal)) { return $envVal.Trim() }
  $configCandidates = @()
  if ($script:DefaultBaseDir) {
    $configCandidates += (Join-Path $script:DefaultBaseDir "repos.json")
    $configCandidates += (Join-Path $script:DefaultBaseDir "clone-urls.json")
  }
  if ($PSScriptRoot) {
    $configCandidates += (Join-Path $PSScriptRoot "repos.json")
    $configCandidates += (Join-Path $PSScriptRoot "clone-urls.json")
  }
  foreach ($cfg in $configCandidates) {
    if (Test-Path -LiteralPath $cfg) {
      try {
        $obj = Get-Content -LiteralPath $cfg -Raw -Encoding utf8 | ConvertFrom-Json
        if ($obj -and ($obj.PSObject.Properties.Name -contains $RepoName)) {
          $u = [string]$obj.$RepoName
          if (-not [string]::IsNullOrWhiteSpace($u)) { return $u.Trim() }
        }
      } catch { }
    }
  }
  return $null
}
function Invoke-GitForceClone {
  param(
    [Parameter(Mandatory)][string]$RepoUrl,
    [Parameter(Mandatory)][string]$DestinationPath
  )
  if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
    throw "git ist nicht im PATH verfuegbar."
  }

  $parent = Split-Path -Parent $DestinationPath
  if ($parent -and (-not (Test-Path -LiteralPath $parent))) {
    New-Item -ItemType Directory -Force -Path $parent | Out-Null
  }

  $gitDir = Join-Path $DestinationPath ".git"
  if (Test-Path -LiteralPath $DestinationPath) {
    if (Test-Path -LiteralPath $gitDir) {
      # Remote-URL aktualisieren, falls uebergeben, und neuesten Stand forciert ueberziehen
      & git -c safe.directory=* -C $DestinationPath remote set-url origin $RepoUrl
      if ($LASTEXITCODE -ne 0) {
        throw "git remote set-url fehlgeschlagen (ExitCode=$LASTEXITCODE) fuer $DestinationPath"
      }

      & git -c safe.directory=* -C $DestinationPath fetch --prune --recurse-submodules origin
      if ($LASTEXITCODE -ne 0) {
        throw "git fetch fehlgeschlagen (ExitCode=$LASTEXITCODE) fuer $RepoUrl"
      }

      $branchRef = (& git -c safe.directory=* -C $DestinationPath symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>$null | Select-Object -First 1)
      $targetRef = if (-not [string]::IsNullOrWhiteSpace($branchRef)) { $branchRef.Trim() } else { "origin/HEAD" }

      & git -c safe.directory=* -C $DestinationPath reset --hard $targetRef
      if ($LASTEXITCODE -ne 0) {
        throw "git reset --hard $targetRef fehlgeschlagen (ExitCode=$LASTEXITCODE)"
      }

      & git -c safe.directory=* -C $DestinationPath clean -fdx -e "target/" -e "d3d12/target/" -e "src-tauri/target/"
      if ($LASTEXITCODE -ne 0) {
        throw "git clean fehlgeschlagen (ExitCode=$LASTEXITCODE)"
      }

      & git -c safe.directory=* -C $DestinationPath submodule update --init --recursive --force
      if ($LASTEXITCODE -ne 0) {
        throw "git submodule update fehlgeschlagen (ExitCode=$LASTEXITCODE)"
      }

      return $true
    }

    # Ordner existiert, hat aber kein .git: erst in Staging-Ordner klonen, dann sauber austauschen
    $stagingDir = Join-Path $parent ("._stage_{0}_{1}" -f (Split-Path -Leaf $DestinationPath), $PID)
    if (Test-Path -LiteralPath $stagingDir) {
      Remove-Item -LiteralPath $stagingDir -Recurse -Force -ErrorAction Stop
    }

    $proc = Start-Process -FilePath "git" -ArgumentList @("clone","--recursive",$RepoUrl,$stagingDir) -NoNewWindow -PassThru -Wait
    if ($proc.ExitCode -ne 0) {
      if (Test-Path -LiteralPath $stagingDir) { Remove-Item -LiteralPath $stagingDir -Recurse -Force -ErrorAction SilentlyContinue }
      throw "git clone in Staging fehlgeschlagen (ExitCode=$($proc.ExitCode)) fuer $RepoUrl"
    }

    $backupDir = Join-Path $parent ("._old_{0}_{1}" -f (Split-Path -Leaf $DestinationPath), $PID)
    if (Test-Path -LiteralPath $backupDir) { Remove-Item -LiteralPath $backupDir -Recurse -Force -ErrorAction Stop }

    Move-Item -LiteralPath $DestinationPath -Destination $backupDir -Force -ErrorAction Stop
    try {
      Move-Item -LiteralPath $stagingDir -Destination $DestinationPath -Force -ErrorAction Stop
      Remove-Item -LiteralPath $backupDir -Recurse -Force -ErrorAction SilentlyContinue
    } catch {
      if (-not (Test-Path -LiteralPath $DestinationPath) -and (Test-Path -LiteralPath $backupDir)) {
        Move-Item -LiteralPath $backupDir -Destination $DestinationPath -Force -ErrorAction SilentlyContinue
      }
      throw
    }
    return $true
  }

  # Ziel existiert noch gar nicht: direkt klonen
  $proc = Start-Process -FilePath "git" -ArgumentList @("clone","--recursive",$RepoUrl,$DestinationPath) -NoNewWindow -PassThru -Wait
  if ($proc.ExitCode -ne 0) {
    throw "git clone fehlgeschlagen (ExitCode=$($proc.ExitCode)) fuer $RepoUrl"
  }
  return $true
}
# ============================================================================
# 8. Invoke-Step (kein Runspace, direkt & sauber)
# ============================================================================
function Invoke-Step {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$Name,
    [Parameter(Mandatory)][string]$Cmd,
    [string]$WorkingDir = (Get-Location).Path,
    [hashtable]$EnvVars = @{},
    [int]$TimeoutSec = 0
  )

  $sw = [System.Diagnostics.Stopwatch]::StartNew()

  $logDir = if ($script:LogRoot) { $script:LogRoot }
            elseif ($script:LogRootBase) { Join-Path $script:LogRootBase $script:RunId }
            else { Join-Path ([System.IO.Path]::GetTempPath()) ("SchurikATAT_{0}" -f $PID) }
  try {
    if (-not (Test-Path -LiteralPath $logDir)) { New-Item -ItemType Directory -Force -Path $logDir | Out-Null }
  } catch { }

  $safeName = ($Name -replace '[^\w\-\.]', '_')
  $runId    = if ($script:RunId) { $script:RunId } else { (Get-Date -Format 'yyyyMMdd_HHmm') }
  $logPath  = Join-Path $logDir ("step_{0}_{1}.log" -f $safeName, $runId)

  try { Write-Channel -Level STEP -Message ("[{0}] {1}" -f $Name, $Cmd) } catch { }
  try { Write-Channel -Level CMD  -Message ("  cwd: {0}" -f $WorkingDir) } catch { }
  try { Add-Content -LiteralPath $logPath -Value ("# {0} | {1}" -f (Get-Date -Format 'o'), $Cmd) -Encoding utf8 -ErrorAction SilentlyContinue } catch { }

  $prevEnv = @{}
  $applied = @()
  $exit    = 1

  try {
    foreach ($k in $EnvVars.Keys) {
      $prevEnv[$k] = [Environment]::GetEnvironmentVariable($k)
      [Environment]::SetEnvironmentVariable($k, [string]$EnvVars[$k])
      $applied += $k
    }

    Push-Location -LiteralPath $WorkingDir
    try {
      $global:LASTEXITCODE = 0
      $sb = [scriptblock]::Create($Cmd)
      & $sb 2>&1 | ForEach-Object {
        $line = "$_"
        try { Add-Content -LiteralPath $logPath -Value $line -Encoding utf8 -ErrorAction SilentlyContinue } catch { }
        try { Write-Channel -Level HOST -Message $line } catch { }
      }
      $exit = if ($null -ne $global:LASTEXITCODE) { [int]$global:LASTEXITCODE } else { 0 }
    } finally {
      Pop-Location
    }
  } catch {
    try { Write-Channel -Level ERR -Message ("[{0}] Exception: {1}" -f $Name, $_.Exception.Message) } catch { }
    try { Add-Content -LiteralPath $logPath -Value ("ERR: {0}" -f $_.Exception.Message) -Encoding utf8 -ErrorAction SilentlyContinue } catch { }
    $exit = 1
  } finally {
    foreach ($k in $applied) {
      try { [Environment]::SetEnvironmentVariable($k, $prevEnv[$k]) } catch { }
    }
    $sw.Stop()
  }

  if ($exit -eq 0) {
    try { Write-Channel -Level OK -Message ("[{0}] OK in {1:mm\:ss}" -f $Name, $sw.Elapsed) } catch { }
  } else {
    try { Write-Channel -Level ERR -Message ("[{0}] FAIL (Exit {1}) in {2:mm\:ss}" -f $Name, $exit, $sw.Elapsed) } catch { }
  }

  try {
    Add-StepResult -Repo $script:CurrentRepo -Step $Name -ExitCode $exit -Duration $sw.Elapsed -LogPath $logPath
  } catch { }

  return $exit
}

# ============================================================================
# 9. PreFlight & Artefakt-Kopie
# ============================================================================
function Test-PreFlight {
  param(
    [Parameter(Mandatory)][string]$RepoPath,
    [string]$RepoType = "",
    [string]$GameExe,
    [bool]$RequireGameExe = $false,
    [bool]$Play = $false,
    [switch]$WhatIf
  )
  if ($Play) { $RequireGameExe = $true }
  if ([string]::IsNullOrWhiteSpace($RepoType)) {
    $RepoType = try { Get-RepoType -RepoName (Split-Path -Leaf $RepoPath) -RepoPath $RepoPath } catch { "Standard" }
    if ([string]::IsNullOrWhiteSpace($RepoType)) { $RepoType = "Standard" }
  }

  $ok = $true
  if (-not (Test-Path $RepoPath)) {
    Write-Channel -Level ERR -Message "Repo-Pfad existiert nicht: $RepoPath"
    $ok = $false
  }

  $def = if ($script:RepoDefinitions -and $script:RepoDefinitions.ContainsKey($RepoType)) {
    $script:RepoDefinitions[$RepoType]
  } else { $script:RepoDefinitions.Standard }

  foreach ($req in @($def.RequiredScripts)) {
    if ([string]::IsNullOrWhiteSpace($req)) { continue }
    $full = Join-Path $RepoPath $req
    if (-not (Test-Path $full)) { Warn "Fehlende empfohlene Datei/Skript in ${RepoType}: $req" }
  }

  if ($RequireGameExe) {
    if ([string]::IsNullOrWhiteSpace($GameExe) -or (-not (Test-Path -LiteralPath $GameExe))) {
      Write-Channel -Level ERR -Message "GameExe nicht gefunden: $GameExe"
      $ok = $false
    }
  }
  return $ok
}

function Copy-ExeArtifacts {
  param(
    [Parameter(Mandatory)][string]$RepoPath,
    [string]$TargetDir = "C:\gamemode\CTA6xboxV1021",
    [string]$BuildProfile = "release",
    [switch]$WhatIf
  )
  if ([string]::IsNullOrWhiteSpace($TargetDir)) {
    Warn "Kein Kopierziel (TargetDir) angegeben - ueberspringe Artefakt-Kopie."
    return
  }
  $repoName = Split-Path -Leaf ($RepoPath.TrimEnd('\', '/'))
  if ([string]::IsNullOrWhiteSpace($repoName)) {
    Warn "Konnte Repo-Namen nicht aus '$RepoPath' ermitteln - ueberspringe Artefakt-Kopie."
    return
  }
  $destRepoDir = Join-Path $TargetDir $repoName
  $targetRoots = @(
    (Join-Path $RepoPath "target"),
    (Join-Path $RepoPath "d3d12\target"),
    (Join-Path $RepoPath "src-tauri\target")
  )

  $searchDirs = @()
  foreach ($tr in $targetRoots) {
    if (-not (Test-Path -LiteralPath $tr)) { continue }
    if ($BuildProfile -eq "diag") {
      $searchDirs += (Join-Path $tr "diag")
      $searchDirs += (Join-Path $tr "release")
    } else {
      $searchDirs += (Join-Path $tr "release")
      $searchDirs += (Join-Path $tr "diag")
    }
    $searchDirs += (Join-Path $tr "launcher")
  }
  if (Test-Path -LiteralPath $RepoPath) {
    $searchDirs += $RepoPath
    $searchDirs += (Join-Path $RepoPath "dist")
  }

  $patterns  = @("*.exe", "*.pdp", "*.info")
  $artifacts = @()
  foreach ($d in ($searchDirs | Select-Object -Unique)) {
    if (-not (Test-Path -LiteralPath $d)) { continue }
    foreach ($pat in $patterns) {
      $artifacts += @(Get-ChildItem -LiteralPath $d -Filter $pat -File -ErrorAction SilentlyContinue)
    }
  }
  $artifacts = @($artifacts | Sort-Object FullName -Unique)
  if ($artifacts.Count -eq 0) {
    Warn "Keine .exe-, .pdp- oder .info-Dateien fuer '$repoName' gefunden."
    return
  }

  if (-not $WhatIf) {
    if (-not (Test-Path -LiteralPath $destRepoDir)) { New-Item -ItemType Directory -Force -Path $destRepoDir | Out-Null }
  } else {
    Info "[WhatIf] Zielordner sicherstellen: $destRepoDir"
  }

  foreach ($file in $artifacts) {
    $destFile = Join-Path $destRepoDir $file.Name
    if ($WhatIf) {
      Info "[WhatIf] Kopiere $($file.FullName) -> $destFile"
    } else {
      Copy-Item -LiteralPath $file.FullName -Destination $destFile -Force
      Info "Kopiert: $($file.Name) -> $destRepoDir"
    }
  }
}

# ============================================================================
# 10. Invoke-RepoRunner (Tabellen-Dispatch + Xmas-Phasen-Ticker)
# ============================================================================
function Invoke-RepoRunner {
  param(
    [Parameter(Mandatory)][string]$RepoName,
    [string]$BaseDir = $script:DefaultBaseDir,
    [string]$GameExe = $script:DefaultGameExe,
    [Nullable[bool]]$BuildAll = $null,
    [Nullable[bool]]$Shaders = $null,
    [Nullable[bool]]$WarmAll = $null,
    [Nullable[bool]]$Warm = $null,
    [Nullable[bool]]$Play = $null,
    [Nullable[bool]]$CopyArtifacts = $null,
    [string]$BuildProfile = "release",
    [switch]$ForceClone,
    [switch]$LaunchGui,
    [switch]$NoBuild,
    [hashtable]$EnvVars = @{},
    [string[]]$ExtraArgs = @(),
    [switch]$MandyNvidia,
    [string]$MandyAdapter = "",
    [string]$XclShaderPackage = "",
    [switch]$XclPrecompilePipelines,
    [switch]$DarnerDirect,
    [string]$DarnerAdapter = "",
    [string]$FoxhoundAdapter = "",
    [switch]$WhatIf
  )

  $repoPath = Join-Path $BaseDir $RepoName
  $repoType = Get-RepoType -RepoName $RepoName -RepoPath $repoPath
  $def      = if ($script:RepoDefinitions.ContainsKey($repoType)) { $script:RepoDefinitions[$repoType] } else { $script:RepoDefinitions.Standard }
  $copyDest = if ($script:DefaultTargetDir) { $script:DefaultTargetDir } elseif ($GameExe) { Split-Path -Parent $GameExe } else { $BaseDir }

  $prevRepo = $script:CurrentRepo
  $script:CurrentRepo = $RepoName
  try {
    $doBuild   = if ($NoBuild) { $false } elseif ($null -ne $BuildAll) { [bool]$BuildAll } else { $true }
    $doShaders = if ($null -ne $Shaders) { [bool]$Shaders } else { $false }
    $doWarmAll = if ($null -ne $WarmAll) { [bool]$WarmAll } else { $false }
    $doWarm    = if ($null -ne $Warm)    { [bool]$Warm }    else { $false }
    $doPlay    = if ($null -ne $Play)    { [bool]$Play }    else { $false }
    $doCopy    = if ($null -ne $CopyArtifacts) { [bool]$CopyArtifacts } else { $true }

    $gitMeta = Get-RepoQuickGitMeta -RepoPath $repoPath
    Info "Repo:       $RepoName [$repoType - $($def.Description)]"
    Info "Pfad:       $repoPath"
    $st = Get-TargetBuildStatus -RepoPath $repoPath
    Info "Target:     $($st.Text)"
    Info "Profil:     $BuildProfile"
    Info "Kopierziel: $copyDest"
    Write-Channel -Level TELEMETRY -Message ("[{0}] * Git: {1} * Profil: {2} * Build={3} Shaders={4} Copy={5} *" -f `
      $RepoName, $gitMeta, $BuildProfile, $doBuild, $doShaders, $doCopy)
    if ($WhatIf) { Warn "WhatIf aktiv - es wird nichts ausgefuehrt." }

    $prevEnv = @{}
    $appliedEnvKeys = @()
    try {
      if ($EnvVars -and $EnvVars.Count -gt 0) {
        foreach ($k in $EnvVars.Keys) {
          $prevEnv[$k] = [Environment]::GetEnvironmentVariable($k)
          [Environment]::SetEnvironmentVariable($k, [string]$EnvVars[$k])
          $appliedEnvKeys += $k
        }
      }
      if ($MandyNvidia -and (-not [Environment]::GetEnvironmentVariable("MANDY_NVIDIA"))) {
        $prevEnv["MANDY_NVIDIA"] = $null
        [Environment]::SetEnvironmentVariable("MANDY_NVIDIA", "1")
        $appliedEnvKeys += "MANDY_NVIDIA"
      }
      if (-not [string]::IsNullOrWhiteSpace($MandyAdapter)) {
        $prevEnv["MANDY_ADAPTER"] = [Environment]::GetEnvironmentVariable("MANDY_ADAPTER")
        [Environment]::SetEnvironmentVariable("MANDY_ADAPTER", $MandyAdapter)
        $appliedEnvKeys += "MANDY_ADAPTER"
      }
      if (-not [string]::IsNullOrWhiteSpace($DarnerAdapter)) {
        $prevEnv["DARNER_ADAPTER"] = [Environment]::GetEnvironmentVariable("DARNER_ADAPTER")
        [Environment]::SetEnvironmentVariable("DARNER_ADAPTER", $DarnerAdapter)
        $appliedEnvKeys += "DARNER_ADAPTER"
      }
      if (-not [string]::IsNullOrWhiteSpace($FoxhoundAdapter)) {
        $prevEnv["FOXHOUND_ADAPTER"] = [Environment]::GetEnvironmentVariable("FOXHOUND_ADAPTER")
        [Environment]::SetEnvironmentVariable("FOXHOUND_ADAPTER", $FoxhoundAdapter)
        $appliedEnvKeys += "FOXHOUND_ADAPTER"
      }

 if ($ForceClone) {
        Write-Channel -Level TELEMETRY -Message ("[{0}] * PHASE: FORCE-CLONE *" -f $RepoName)
        $url = Resolve-RepoCloneUrl -RepoName $RepoName -DestinationPath $repoPath
        if ($url) {
          if ($WhatIf) {
            Info "[WhatIf] Force-Clone $url -> $repoPath"
          } else {
            $swClone = [System.Diagnostics.Stopwatch]::StartNew()
            $cloneLog = Join-Path $script:LogRoot ("step_force-clone_{0}_{1}.log" -f ($RepoName -replace '[^\w\-\.]', '_'), $script:RunId)
            try {
              [void](Invoke-GitForceClone -RepoUrl $url -DestinationPath $repoPath)
              $swClone.Stop()
              Add-StepResult -Repo $RepoName -Step "force-clone" -ExitCode 0 -Duration $swClone.Elapsed -LogPath $cloneLog
              Info "[force-clone] OK in $($swClone.Elapsed.ToString('mm\:ss'))"
            } catch {
              $swClone.Stop()
              Add-StepResult -Repo $RepoName -Step "force-clone" -ExitCode 1 -Duration $swClone.Elapsed -LogPath $cloneLog
              Write-Channel -Level ERR -Message ("[force-clone] {0}" -f $_.Exception.Message)
            }
          }
        } else {
          Warn "ForceClone angefordert, aber keine Clone-URL fuer '$RepoName' gefunden."
        }
      }





      Write-Channel -Level TELEMETRY -Message ("[{0}] * PHASE: PREFLIGHT *" -f $RepoName)
      $preOk = Test-PreFlight -RepoPath $repoPath -RepoType $repoType -GameExe $GameExe -RequireGameExe:([bool]$doPlay)
      if (-not $preOk -and (-not $WhatIf)) {
        Add-StepResult -Repo $RepoName -Step "preflight" -ExitCode 1 -Duration ([TimeSpan]::Zero) -LogPath ""
        return
      }

      $extraStr = Format-ExtraArgs -ExtraArgs $ExtraArgs

      Push-Location -LiteralPath $repoPath
      try {
        # --- Build ---
        if ($doBuild) {
          Write-Channel -Level TELEMETRY -Message ("[{0}] * PHASE: BUILD ({1}) *" -f $RepoName, $BuildProfile)
          $buildCmd = if ($BuildProfile -eq "diag") { $def.DiagBuildCmd } else { $def.ReleaseBuildCmd }
          if ($WhatIf) {
            Info "[WhatIf] build -> $buildCmd"
            Add-StepResult -Repo $RepoName -Step "build" -ExitCode 0 -Duration ([TimeSpan]::Zero) -LogPath ""
          } else {
            Invoke-Step -Name "build" -Cmd $buildCmd -WorkingDir $repoPath
          }
        }

        # --- Optional Post-Build-Launcher (Foxhound) ---
        if ($def.PostBuildLauncher) {
          $blScript = Join-Path $repoPath $def.PostBuildLauncher
          if ((Test-Path $blScript) -or $WhatIf) {
            Write-Channel -Level TELEMETRY -Message ("[{0}] * PHASE: LAUNCHER-BUILD *" -f $RepoName)
            if ($WhatIf) {
              Info "[WhatIf] launcher-build -> $($def.PostBuildLauncher)"
              Add-StepResult -Repo $RepoName -Step "launcher-build" -ExitCode 0 -Duration ([TimeSpan]::Zero) -LogPath ""
            } else {
              Invoke-Step -Name "launcher-build" -Cmd "& `"$blScript`"" -WorkingDir $repoPath
            }
          }
        }

        # --- Shader-Preload (generisch über ShaderExe/ShaderVerb) ---
        if (($doShaders -or $doWarmAll -or $doWarm) -and $def.ShaderExe) {
          Write-Channel -Level TELEMETRY -Message ("[{0}] * PHASE: SHADERS ({1}) *" -f $RepoName, $def.ShaderVerb)
          $shaderExe = $null
          foreach ($cand in @(
            (Join-Path $repoPath ("target\{0}\{1}" -f $BuildProfile, $def.ShaderExe)),
            (Join-Path $repoPath ("target\release\{0}" -f $def.ShaderExe)),
            (Join-Path $repoPath ("target\diag\{0}" -f $def.ShaderExe)),
            (Join-Path $repoPath ("d3d12\target\{0}\{1}" -f $BuildProfile, $def.ShaderExe)),
            (Join-Path $repoPath ("d3d12\target\release\{0}" -f $def.ShaderExe))
          )) {
            if (Test-Path $cand) { $shaderExe = $cand; break }
          }

          if ($shaderExe -or $WhatIf) {
            $exeTarget = if ($shaderExe) { $shaderExe } else { $def.ShaderExe }
            $verb = if ($def.ShaderVerb) { $def.ShaderVerb } else { "preload" }
            if ($repoType -eq "Xcl") {
              $pkgArg = if (-not [string]::IsNullOrWhiteSpace($XclShaderPackage)) { " --package `"$XclShaderPackage`"" } else { "" }
              $preArg = if ($XclPrecompilePipelines) { " --precompile-pipelines" } else { "" }
              $shaderCmd = "& `"$exeTarget`" $verb `"$GameExe`"$pkgArg$preArg"
            } else {
              $shaderCmd = "& `"$exeTarget`" $verb `"$GameExe`""
            }
            if ($WhatIf) {
              Info "[WhatIf] shaders -> $shaderCmd"
              Add-StepResult -Repo $RepoName -Step "shaders" -ExitCode 0 -Duration ([TimeSpan]::Zero) -LogPath ""
            } else {
              Invoke-Step -Name "shaders" -Cmd $shaderCmd -WorkingDir $repoPath
            }
          } else {
            Warn "$($def.ShaderExe) nicht gefunden unter target\$BuildProfile / release / diag - ueberspringe Shader-Schritt."
          }
        }

        # --- GUI-Launch (generisch über GuiExe) ---
        if ($LaunchGui -and $def.GuiExe) {
          $guiExe = Join-Path $repoPath ("target\{0}\{1}" -f $BuildProfile, $def.GuiExe)
          if (-not (Test-Path $guiExe)) { $guiExe = Join-Path $repoPath ("target\release\{0}" -f $def.GuiExe) }
          if ((Test-Path $guiExe) -or $WhatIf) {
            Write-Channel -Level TELEMETRY -Message ("[{0}] * PHASE: GUI *" -f $RepoName)
            $guiCmd = "& `"$guiExe`"$extraStr"
            if ($WhatIf) {
              Info "[WhatIf] gui -> $guiCmd"
              Add-StepResult -Repo $RepoName -Step "gui" -ExitCode 0 -Duration ([TimeSpan]::Zero) -LogPath ""
            } else {
              Invoke-Step -Name "gui" -Cmd $guiCmd -WorkingDir $repoPath
            }
          }
        }

        # --- Play (Script bevorzugt, sonst Exe-Fallback) ---
        if ($doPlay) {
          Write-Channel -Level TELEMETRY -Message ("[{0}] * PHASE: PLAY *" -f $RepoName)
          $playScript = if ($def.PlayScriptRelPath) { Join-Path $repoPath $def.PlayScriptRelPath } else { $null }
          if ($repoType -eq "Darner" -and $DarnerDirect) {
            $alt = Join-Path $repoPath "scripts\darner-direct.ps1"
            if (Test-Path $alt) { $playScript = $alt }
          }
          if ($playScript -and (Test-Path $playScript)) {
            $gameParamName = if ($def.PlayGameParam) { $def.PlayGameParam } else { "-GameExe" }
            $gameParamVal  = if ($gameParamName -eq "-Game") { Split-Path -Parent $GameExe } else { $GameExe }
            $playCmd = "& `"$playScript`" $gameParamName `"$gameParamVal`"$extraStr"
            if ($WhatIf) {
              Info "[WhatIf] play -> $playCmd"
              Add-StepResult -Repo $RepoName -Step "play" -ExitCode 0 -Duration ([TimeSpan]::Zero) -LogPath ""
            } else {
              Invoke-Step -Name "play" -Cmd $playCmd -WorkingDir $repoPath
            }
          } elseif ($def.PlayExeFallback) {
            $playExe = $null
            foreach ($cand in @(
              (Join-Path $repoPath ("target\{0}\{1}" -f $BuildProfile, $def.PlayExeFallback)),
              (Join-Path $repoPath ("target\release\{0}" -f $def.PlayExeFallback)),
              (Join-Path $repoPath ("target\diag\{0}" -f $def.PlayExeFallback)),
              (Join-Path $repoPath ("d3d12\target\{0}\{1}" -f $BuildProfile, $def.PlayExeFallback)),
              (Join-Path $repoPath ("d3d12\target\release\{0}" -f $def.PlayExeFallback)),
              (Join-Path $repoPath ("src-tauri\target\{0}\{1}" -f $BuildProfile, $def.PlayExeFallback)),
              (Join-Path $repoPath ("src-tauri\target\release\{0}" -f $def.PlayExeFallback)),
              (Join-Path $repoPath $def.PlayExeFallback)
            )) {
              if (Test-Path $cand) { $playExe = $cand; break }
            }
            if ($playExe -or $WhatIf) {
              $exeTarget = if ($playExe) { $playExe } else { $def.PlayExeFallback }
              $playCmd = "& `"$exeTarget`" play `"$GameExe`"$extraStr"
              if ($WhatIf) {
                Info "[WhatIf] play -> $playCmd"
                Add-StepResult -Repo $RepoName -Step "play" -ExitCode 0 -Duration ([TimeSpan]::Zero) -LogPath ""
              } else {
                Invoke-Step -Name "play" -Cmd $playCmd -WorkingDir $repoPath
              }
            } else {
              Warn "Kein Play-Script und keine Play-Exe fuer $RepoName gefunden."
            }
          } else {
            Warn "Kein Play-Script fuer $RepoName hinterlegt."
          }
        }

        # --- Artefakt-Kopie ---
        if ($doCopy) {
          Write-Channel -Level TELEMETRY -Message ("[{0}] * PHASE: COPY -> {1} *" -f $RepoName, $copyDest)
          Info "Kopiere .exe-Artefakte forciert nach: $copyDest"
          Copy-ExeArtifacts -RepoPath $repoPath -TargetDir $copyDest -BuildProfile $BuildProfile -WhatIf:$WhatIf
        }
      } finally {
        Pop-Location
      }
    } finally {
      foreach ($k in $appliedEnvKeys) {
        [Environment]::SetEnvironmentVariable($k, $prevEnv[$k])
      }
    }
    Info "Fertig."
  } finally {
    $script:CurrentRepo = $prevRepo
  }
}

# ============================================================================
# 11. UltimaRefresh & Doctor
# ============================================================================
function Invoke-UltimaRefresh {
  param(
    [string]$BaseDir = $script:DefaultBaseDir,
    [string]$GameExe = $script:DefaultGameExe,
    [string]$BuildProfile = "release",
    [hashtable]$EnvVars = @{},
    [switch]$ForceClone,
    [switch]$WhatIf
  )
  $repos = @(Get-RepoList -BaseDir $BaseDir)
  $tot = $repos.Count
  if ($tot -eq 0) { Warn "Keine Repositories fuer UltimaRefresh in $BaseDir gefunden."; return }
  Info "Starte UltimaRefresh fuer $tot Repository(ies)..."
  $idx = 0
  foreach ($r in $repos) {
    $idx++
    Write-Channel -Level PROGRESS -Message ("{0}/{1}|{2}" -f $idx, $tot, $r.Name)
    Step ("UltimaRefresh [$idx/$tot]: " + $r.Name)
    Invoke-RepoRunner -RepoName $r.Name -BaseDir $BaseDir -GameExe $GameExe `
      -BuildAll $true -Shaders $true -WarmAll $true -Warm $true `
      -Play $false -CopyArtifacts $true -BuildProfile $BuildProfile `
      -ForceClone:$ForceClone -EnvVars $EnvVars -WhatIf:$WhatIf
    Show-SessionInterimStats -Label "XMAS-ULTIMA" -CurrentRepo $r.Name -RepoIndex $idx -RepoTotal $tot
  }
}

function Invoke-Doctor {
  param(
    [string]$BaseDir = $script:DefaultBaseDir,
    [string]$GameExe = $script:DefaultGameExe,
    [string]$LogRoot
  )
  $problems = New-Object System.Collections.Generic.List[string]
  $warnings = New-Object System.Collections.Generic.List[string]

  Write-Host ""
  Write-Host "========================================================================" -ForegroundColor Cyan
  Write-Host "  SCHURIKATAT DOCTOR" -ForegroundColor Cyan
  Write-Host "========================================================================" -ForegroundColor Cyan

  Write-Host ""
  Write-Host "  Toolchain" -ForegroundColor White
  foreach ($tool in @("cargo","rustc","git")) {
    $cmd = Get-Command $tool -ErrorAction SilentlyContinue
    if ($cmd) { Write-Host ("  [ OK ] {0,-7} - {1}" -f $tool, $cmd.Source) -ForegroundColor Green }
    else { $msg = "$tool nicht gefunden im PATH"; Write-Host ("  [ERR ] {0}" -f $msg) -ForegroundColor Red; $problems.Add($msg) }
  }
  foreach ($optTool in @("node","pnpm")) {
    $cmd = Get-Command $optTool -ErrorAction SilentlyContinue
    if ($cmd) { Write-Host ("  [ OK ] {0,-7} - {1}" -f $optTool, $cmd.Source) -ForegroundColor Green }
    else { Write-Host ("  [INFO] {0,-7} - nicht im PATH (nur fuer Leila/VILauncher noetig)" -f $optTool) -ForegroundColor DarkGray }
  }

  Write-Host ""
  Write-Host "  Verzeichnisse" -ForegroundColor White
  if (Test-Path -LiteralPath $BaseDir) { Write-Host ("  [ OK ] BaseDir - {0}" -f $BaseDir) -ForegroundColor Green }
  else { $msg = "BaseDir fehlt: $BaseDir"; Write-Host ("  [ERR ] {0}" -f $msg) -ForegroundColor Red; $problems.Add($msg) }

  if (-not [string]::IsNullOrWhiteSpace($GameExe) -and (Test-Path -LiteralPath $GameExe)) {
    Write-Host ("  [ OK ] GameExe - {0}" -f $GameExe) -ForegroundColor Green
  } else {
    $msg = "GameExe - fehlt: $GameExe (Play nicht moeglich)"
    Write-Host ("  [WARN] {0}" -f $msg) -ForegroundColor Yellow
    $warnings.Add($msg)
  }

  $logDir = if ($LogRoot) { $LogRoot } else { Join-Path $BaseDir "_logs" }
  try {
    if (-not (Test-Path -LiteralPath $logDir)) { New-Item -ItemType Directory -Force -Path $logDir | Out-Null }
    $probe = Join-Path $logDir (".doctor_write_test_{0}.tmp" -f $PID)
    Set-Content -LiteralPath $probe -Value "ok" -Encoding utf8 -ErrorAction Stop
    Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
    Write-Host ("  [ OK ] _logs beschreibbar - {0}" -f $logDir) -ForegroundColor Green
  } catch {
    $msg = "_logs nicht beschreibbar: $logDir ($($_.Exception.Message))"
    Write-Host ("  [ERR ] {0}" -f $msg) -ForegroundColor Red
    $problems.Add($msg)
  }

  $repos = @(Get-RepoList -BaseDir $BaseDir)
  Write-Host ""
  Write-Host "  Repositories" -ForegroundColor White
  Write-Host ("  [INFO] {0} Repo(s) unter {1}" -f $repos.Count, $BaseDir) -ForegroundColor Gray
  foreach ($r in $repos) {
    $color = if ($r.HasTargetRelease) { "Green" } else { "DarkGray" }
    Write-Host ("    - {0,-32} {1,-12} {2}" -f $r.Name, $r.RepoType, $r.TargetStatus) -ForegroundColor $color
  }

  Write-Host ""
  Write-Host "========================================================================" -ForegroundColor Cyan
  if ($problems.Count -eq 0) {
    Write-Host "  DOCTOR: OK" -ForegroundColor Green
  } else {
    Write-Host ("  DOCTOR: {0} Problem(e), {1} Warnung(en)" -f $problems.Count, $warnings.Count) -ForegroundColor Red
  }
  Write-Host "========================================================================" -ForegroundColor Cyan
  Write-Host ""

  return @{
    Ok       = ($problems.Count -eq 0)
    Problems = @($problems)
    Warnings = @($warnings)
  }
}

# ============================================================================
# 12. Theme-Palette & XAML-Template
# ============================================================================
function Get-ThemePalette {
  param([switch]$LightMode)
  if ($LightMode) {
    return @{
      BgWindow="#F0F2F5"; BgPanel="#FFFFFF"; BgInput="#F8FAFC"; BgLog="#282C34"
      BgHeader="#E4E7EC"; BgHover="#EEF2F6"; BgSelected="#DCEBFA"; BgActiveRepo="#E3F2FD"
      FgPrimary="#282C34"; FgSecondary="#5A6374"; FgLog="#DCDFE4"; FgMuted="#7B8494"
      Border="#CBD2D9"; Accent="#61AFEF"; AccentHover="#4A9BE0"
      ButtonBg="#E4E7EC"; ButtonFg="#282C34"; HeaderBg="#E4E7EC"
      BadgeBgUnknown="#E4E7EC"; BadgeFgUnknown="#5A6374"
      BadgeBgOk="#E2F3E4"; BadgeFgOk="#2E7D32"
      BadgeBgPull="#E0F0FC"; BadgeFgPull="#1976D2"
      BadgeBgPush="#FCE4E6"; BadgeFgPush="#C62828"
      BadgeBgDirty="#FDF3DC"; BadgeFgDirty="#B27800"
      TypeBadgeBg="#EDF2F7"; TypeBadgeFg="#3B4252"
      LogOk="#98C379"; LogInfo="#56B6C2"; LogWarn="#E5C07B"
      LogErr="#E06C75"; LogCmd="#61AFEF"; LogAsk="#E5C07B"
      LogAns="#98C379"; LogHost="#5A6374"; LogCfg="#C678DD"
    }
  }
  return @{
    BgWindow="#282C34"; BgPanel="#21252B"; BgInput="#2C313A"; BgLog="#282C34"
    BgHeader="#21252B"; BgHover="#2C313A"; BgSelected="#323846"; BgActiveRepo="#243B4E"
    FgPrimary="#DCDFE4"; FgSecondary="#5A6374"; FgLog="#DCDFE4"; FgMuted="#7F8796"
    Border="#3E4451"; Accent="#528BFF"; AccentHover="#61AFEF"
    ButtonBg="#2C313A"; ButtonFg="#DCDFE4"; HeaderBg="#21252B"
    BadgeBgUnknown="#2C313A"; BadgeFgUnknown="#5A6374"
    BadgeBgOk="#243829"; BadgeFgOk="#98C379"
    BadgeBgPull="#1F3447"; BadgeFgPull="#61AFEF"
    BadgeBgPush="#442429"; BadgeFgPush="#E06C75"
    BadgeBgDirty="#3E3523"; BadgeFgDirty="#E5C07B"
    TypeBadgeBg="#2C313A"; TypeBadgeFg="#C678DD"
    LogOk="#98C379"; LogInfo="#56B6C2"; LogWarn="#E5C07B"
    LogErr="#E06C75"; LogCmd="#61AFEF"; LogAsk="#E5C07B"
    LogAns="#98C379"; LogHost="#5A6374"; LogCfg="#C678DD"
  }
}

function Get-XamlTemplate {
  return @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="SchurikATAT" Background="{{BgWindow}}">
  <Grid Background="{{BgPanel}}">
    <TextBlock Text="Theme-Test" Foreground="{{FgPrimary}}"/>
  </Grid>
</Window>
"@
}

function Expand-XamlTemplate {
  param(
    [Parameter(Mandatory)][string]$Template,
    [Parameter(Mandatory)][hashtable]$Palette
  )
  $out = $Template
  foreach ($kv in $Palette.GetEnumerator()) {
    $out = $out.Replace("{{$($kv.Key)}}", [string]$kv.Value)
  }
  if ($out -match '\{\{([A-Za-z]+)\}\}') {
    $missing = [regex]::Matches($out, '\{\{([A-Za-z]+)\}\}') |
               ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique
    throw "Expand-XamlTemplate: Unbekannte Keys: $($missing -join ', ')"
  }
  return $out
}

# ============================================================================
# 13. CLI-Eye-Candy
# ============================================================================
function Write-SectionLine {
  param(
    [int]$Width = 72,
    [ConsoleColor]$Color = [ConsoleColor]::DarkGray,
    [string]$Char = "-"
  )
  Write-Host ("  " + ($Char * [Math]::Max(10, $Width))) -ForegroundColor $Color
}

function Show-LauncherBanner {
  param(
    [string]$RunId = "",
    [string]$BaseDir = "",
    [string]$Profile = "release",
    [int]$RepoCount = -1,
    [string]$GameExe = "",
    [string]$LastRunId = ""
  )
  Write-Host ""
  Write-SectionLine -Width 72 -Color DarkCyan -Char "="
  $title = "  *** SCHURIKATAT LAUNCHER ***"
  $meta  = @()
  if (-not [string]::IsNullOrWhiteSpace($Profile)) { $meta += "Profil: $Profile" }
  if (-not [string]::IsNullOrWhiteSpace($RunId))   { $meta += "Run: $RunId" }
  if ($meta.Count -gt 0) {
    Write-Host ("{0,-34}  {1}" -f $title, ($meta -join " | ")) -ForegroundColor Cyan
  } else {
    Write-Host $title -ForegroundColor Cyan
  }
  Write-SectionLine -Width 72 -Color DarkGray -Char "-"
  if (-not [string]::IsNullOrWhiteSpace($BaseDir)) {
    Write-Host ("  Repos-Basis : {0}" -f $BaseDir) -ForegroundColor Gray
  }
  if ($RepoCount -ge 0) {
    $exeState = if ([string]::IsNullOrWhiteSpace($GameExe)) { "n/a" }
                elseif (Test-Path -LiteralPath $GameExe) { "OK" }
                else { "FEHLT" }
    $exeColor = if ($exeState -eq "OK") { "Green" } elseif ($exeState -eq "FEHLT") { "DarkYellow" } else { "DarkGray" }
    Write-Host -NoNewline ("  Erkannt     : {0} Repo(s)  |  GameExe: " -f $RepoCount) -ForegroundColor Gray
    Write-Host -NoNewline $exeState -ForegroundColor $exeColor
    if (-not [string]::IsNullOrWhiteSpace($LastRunId)) {
      Write-Host ("  |  Letzter Run: {0}" -f $LastRunId) -ForegroundColor DarkCyan
    } else {
      Write-Host ""
    }
  }
  Write-SectionLine -Width 72 -Color DarkGray -Char "-"
}

function Get-RepoBuildBadge {
  param($Repo)
  $parts = @()
  if ($Repo.HasTargetRelease)  { $parts += "R" }
  if ($Repo.HasTargetLauncher) { $parts += "L" }
  if ($Repo.HasTargetDiag)     { $parts += "D" }
  if ($parts.Count -eq 0) {
    return @{ Tag = "[ -- ]"; Color = [ConsoleColor]::DarkGray }
  }
  return @{
    Tag   = ("[{0,-4}]" -f ($parts -join "/"))
    Color = [ConsoleColor]::Green
  }
}