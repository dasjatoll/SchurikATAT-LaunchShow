<#
.SYNOPSIS
    SchurikATATv2 (All-in-One) — Konsolidierter Einstiegspunkt fuer CLI, Interaktives Menue,
    Doctor, Lint, QuickStart sowie STA WPF-Dashboard (-show / -launch).
    Enthaelt integrierte Fehlerbehebung & Debug-Diagnostik (Crash-Dump, CallStack,
    Umgebungs-/Datei-/Runspace-Snapshots) bei Problemen mit Skript oder Dateien.
#>

[CmdletBinding(DefaultParameterSetName = 'Launcher')]
param(
  [Parameter(ParameterSetName = 'Show')]
  [switch]$show,

  [Parameter(ParameterSetName = 'Show')]
  [switch]$launch,

  [switch]$LightMode,

  [string]$RepoName = "",
  [string]$BaseDir  = "C:\gamemode\claude-theft-auto-mods\launcher\clones",
  [string]$GameExe  = "C:\gamemode\CTA6xboxV1021\game_scarlett_master.exe",

  [Nullable[bool]]$BuildAll      = $null,
  [Nullable[bool]]$Shaders       = $null,
  [Nullable[bool]]$WarmAll       = $null,
  [Nullable[bool]]$Warm          = $null,
  [Nullable[bool]]$Play          = $null,
  [Nullable[bool]]$CopyArtifacts = $null,

  [ValidateSet("Play","LaunchGui","BuildOnly")]
  [string]$Action = "BuildOnly",

  [ValidateSet("release","diag")]
  [string]$BuildProfile = "release",

  [switch]$UltimaRefresh,
  [switch]$LaunchGui,
  [switch]$ForceClone,
  [hashtable]$EnvVars = @{},
  [string[]]$ExtraArgs = @(),
  [switch]$MandyNvidia,
  [string]$MandyAdapter = "",
  [string]$XclShaderPackage = "",
  [switch]$XclPrecompilePipelines,
  [switch]$DarnerDirect,
  [string]$DarnerAdapter = "",
  [string]$FoxhoundAdapter = "",

  [switch]$NoBuild,
  [switch]$RepeatLast,
  [switch]$Doctor,
  [switch]$Lint,
  [switch]$WhatIf,
  [switch]$Menu,

  # Fehlerbehebung & erweiterte Debug-Optionen
  [switch]$DebugMode,
  [switch]$Repair,
  [switch]$RepairFiles
)

# ============================================================================
# 0. State, Pfade & Fehlerbehebungs-/Debug-Subsystem
# ============================================================================
$script:ScriptVersion    = "2.0.0-all-in-one"
$script:EntryScriptPath  = if (-not [string]::IsNullOrWhiteSpace($PSCommandPath)) { $PSCommandPath } else { Join-Path (Get-Location).Path "SchurikATATv2.ps1" }
$script:EntryScriptDir   = if (-not [string]::IsNullOrWhiteSpace($PSScriptRoot)) { $PSScriptRoot } else { Split-Path -Parent $script:EntryScriptPath }

$script:DefaultBaseDir   = if (-not [string]::IsNullOrWhiteSpace($BaseDir)) { $BaseDir } elseif ($script:EntryScriptDir) { $script:EntryScriptDir } else { (Get-Location).Path }
$script:RunId            = Get-Date -Format "yyyyMMdd_HHmm"
$script:LogRootBase      = Join-Path $script:DefaultBaseDir "_logs"
$script:LogRoot          = Join-Path $script:LogRootBase $script:RunId
$script:LastRunFile      = Join-Path $script:LogRootBase "last-run.json"
$script:StepResults      = New-Object System.Collections.Generic.List[object]
$script:CurrentRepo      = ""
$script:DefaultGameExe   = $GameExe
$script:DefaultTargetDir = "C:\gamemode\CTA6xboxV1021"

$script:SessionLogBuffer  = New-Object System.Collections.Generic.List[string]
$script:DebugRingBuffer   = New-Object System.Collections.Concurrent.ConcurrentQueue[string]
$script:OnLog             = $null
$script:LastInternalError = $null
$script:CloneTimeoutMs    = 600000
$script:DebugEnabled      = [bool]($DebugMode -or $Repair -or $RepairFiles -or ($env:SCHURIK_DEBUG -eq "1"))

if ($script:DefaultTargetDir -and -not (Test-Path -LiteralPath $script:DefaultTargetDir) -and
    $script:DefaultGameExe -and (Test-Path -LiteralPath $script:DefaultGameExe)) {
  $script:DefaultTargetDir = Split-Path -Parent $script:DefaultGameExe
}

function Write-DebugTrace {
  param(
    [string]$Area = "CORE",
    [string]$Message = "",
    [System.Management.Automation.ErrorRecord]$ErrorRecord = $null
  )
  $ts = Get-Date -Format "HH:mm:ss.fff"
  $line = "[$ts][DEBUG][$Area] $Message"
  if ($ErrorRecord) {
    $ex = $ErrorRecord.Exception
    $inv = $ErrorRecord.InvocationInfo
    $pos = if ($inv) { $inv.PositionMessage -replace "`r?`n", " | " } else { "" }
    $line += (" || ExType={0} | Msg={1} | Pos={2} | ScriptStack={3}" -f `
      $(if ($ex) { $ex.GetType().FullName } else { "n/a" }),
      $(if ($ex) { $ex.Message -replace "`r?`n", " / " } else { [string]$ErrorRecord }),
      $pos,
      ($ErrorRecord.ScriptStackTrace -replace "`r?`n", " <- "))
  }
  $script:DebugRingBuffer.Enqueue($line) | Out-Null
  while ($script:DebugRingBuffer.Count -gt 2000) {
    $drop = $null
    [void]$script:DebugRingBuffer.TryDequeue([ref]$drop)
  }
  try {
    $dDir = Join-Path $script:LogRootBase "debug"
    if (-not (Test-Path -LiteralPath $dDir)) { New-Item -ItemType Directory -Force -Path $dDir | Out-Null }
    $dFile = Join-Path $dDir ("debug_{0}_{1}.log" -f $script:RunId, $PID)
    Add-Content -LiteralPath $dFile -Value $line -Encoding utf8 -ErrorAction SilentlyContinue
  } catch { }
  if ($script:DebugEnabled) {
    try { Write-Host $line -ForegroundColor DarkGray } catch { }
  }
}

function Export-CrashDebugBundle {
  param(
    [string]$Reason = "UnhandledError",
    [System.Management.Automation.ErrorRecord]$ErrorRecord = $null
  )
  try {
    $crashDir = Join-Path $script:LogRootBase "crashes"
    if (-not (Test-Path -LiteralPath $crashDir)) { New-Item -ItemType Directory -Force -Path $crashDir | Out-Null }
    $stamp = Get-Date -Format "yyyyMMdd_HHmmss_fff"
    $bundlePath = Join-Path $crashDir ("crash_{0}_PID{1}.txt" -f $stamp, $PID)

    $sb = New-Object System.Text.StringBuilder
    [void]$sb.AppendLine("=== SCHURIKATATv2 DEBUG & CRASH BUNDLE ===")
    [void]$sb.AppendLine("Timestamp      : $(Get-Date -Format 'o')")
    [void]$sb.AppendLine("Reason         : $Reason")
    [void]$sb.AppendLine("Version        : $script:ScriptVersion")
    [void]$sb.AppendLine("ScriptPath     : $script:EntryScriptPath")
    [void]$sb.AppendLine("PWD            : $((Get-Location).Path)")
    [void]$sb.AppendLine("PSVersion      : $($PSVersionTable.PSVersion) | PSEdition: $($PSVersionTable.PSEdition)")
    [void]$sb.AppendLine("ApartmentState : $([System.Threading.Thread]::CurrentThread.GetApartmentState())")
    [void]$sb.AppendLine("PID / Host     : $PID / $env:COMPUTERNAME ($env:USERNAME)")
    [void]$sb.AppendLine("BaseDir        : $script:DefaultBaseDir (Exists: $(Test-Path -LiteralPath $script:DefaultBaseDir))")
    [void]$sb.AppendLine("GameExe        : $script:DefaultGameExe (Exists: $(Test-Path -LiteralPath $script:DefaultGameExe))")
    [void]$sb.AppendLine("TargetDir      : $script:DefaultTargetDir (Exists: $(Test-Path -LiteralPath $script:DefaultTargetDir))")
    [void]$sb.AppendLine("LogRoot        : $script:LogRoot")
    [void]$sb.AppendLine("LastInternalErr: $script:LastInternalError")

    if (Test-Path -LiteralPath $script:EntryScriptPath) {
      try {
        $fi = Get-Item -LiteralPath $script:EntryScriptPath -Force
        $hash = (Get-FileHash -LiteralPath $script:EntryScriptPath -Algorithm SHA256 -ErrorAction SilentlyContinue).Hash
        $tokens = $null; $parseErr = $null
        [void][System.Management.Automation.Language.Parser]::ParseFile($script:EntryScriptPath, [ref]$tokens, [ref]$parseErr)
        $errCount = if ($parseErr) { @($parseErr).Count } else { 0 }
        [void]$sb.AppendLine("ScriptSize/MTime: $($fi.Length) Bytes | $($fi.LastWriteTime) | SHA256=$hash | ParseErrors=$errCount")
        if ($errCount -gt 0) {
          foreach ($pe in $parseErr) {
            [void]$sb.AppendLine("  [AST-PARSE-ERR] Line $($pe.Extent.StartLineNumber), Col $($pe.Extent.StartColumnNumber): $($pe.Message)")
          }
        }
      } catch {
        [void]$sb.AppendLine("ScriptInspectErr: $($_.Exception.Message)")
      }
    }

    if ($ErrorRecord) {
      [void]$sb.AppendLine("--- ERROR RECORD ---")
      [void]$sb.AppendLine("Message        : $($ErrorRecord.Exception.Message)")
      [void]$sb.AppendLine("ExceptionType  : $($ErrorRecord.Exception.GetType().FullName)")
      [void]$sb.AppendLine("FullyQualified : $($ErrorRecord.FullyQualifiedErrorId)")
      if ($ErrorRecord.InvocationInfo) {
        [void]$sb.AppendLine("Command        : $($ErrorRecord.InvocationInfo.MyCommand)")
        [void]$sb.AppendLine("Line/Offset    : $($ErrorRecord.InvocationInfo.ScriptLineNumber)/$($ErrorRecord.InvocationInfo.OffsetInLine)")
        [void]$sb.AppendLine("PositionMsg    :`n$($ErrorRecord.InvocationInfo.PositionMessage)")
      }
      [void]$sb.AppendLine("ScriptStackTrace:`n$($ErrorRecord.ScriptStackTrace)")
      if ($ErrorRecord.Exception.InnerException) {
        [void]$sb.AppendLine("InnerException : $($ErrorRecord.Exception.InnerException.GetType().FullName): $($ErrorRecord.Exception.InnerException.Message)")
      }
    }

    [void]$sb.AppendLine("--- RECENT DEBUG RING BUFFER ---")
    $arr = $script:DebugRingBuffer.ToArray()
    foreach ($dLine in $arr) { [void]$sb.AppendLine($dLine) }

    [void]$sb.AppendLine("--- RECENT SESSION LOG BUFFER ---")
    foreach ($sLine in $script:SessionLogBuffer) { [void]$sb.AppendLine($sLine) }

    Set-Content -LiteralPath $bundlePath -Value $sb.ToString() -Encoding utf8 -Force
    return $bundlePath
  } catch {
    return $null
  }
}

function Invoke-FileDiagnosticsAndRepair {
  param(
    [string]$TargetFile = $script:EntryScriptPath,
    [string]$BaseDir = $script:DefaultBaseDir,
    [string]$GameExe = $script:DefaultGameExe,
    [switch]$ApplyRepair
  )
  Write-Host ""
  Write-Host "========================================================================" -ForegroundColor Magenta
  Write-Host "  SCHURIKATATv2 FILE-DIAGNOSTICS & AUTO-REPAIR" -ForegroundColor Magenta
  Write-Host "========================================================================" -ForegroundColor Magenta

  $issues = New-Object System.Collections.Generic.List[string]
  $fixes  = New-Object System.Collections.Generic.List[string]

  if (-not (Test-Path -LiteralPath $TargetFile)) {
    $msg = "Skriptdatei nicht gefunden: $TargetFile"
    Write-Host "  [ERR ] $msg" -ForegroundColor Red
    $issues.Add($msg)
  } else {
    $fi = Get-Item -LiteralPath $TargetFile -Force
    Write-Host ("  [ OK ] Datei: {0} ({1:N0} Bytes, Geaendert: {2})" -f $fi.FullName, $fi.Length, $fi.LastWriteTime) -ForegroundColor Green

    $rawBytes = [System.IO.File]::ReadAllBytes($fi.FullName)
    $hasUtf8Bom = ($rawBytes.Length -ge 3 -and $rawBytes[0] -eq 0xEF -and $rawBytes[1] -eq 0xBB -and $rawBytes[2] -eq 0xBF)
    $hasUtf16Le = ($rawBytes.Length -ge 2 -and $rawBytes[0] -eq 0xFF -and $rawBytes[1] -eq 0xFE)
    $hasUtf16Be = ($rawBytes.Length -ge 2 -and $rawBytes[0] -eq 0xFE -and $rawBytes[1] -eq 0xFF)
    $hasNullByte = ($rawBytes -contains 0)

    if ($hasNullByte -and (-not $hasUtf16Le) -and (-not $hasUtf16Be)) {
      $msg = "Unerwartete NULL-Bytes (0x00) in der Datei erkannt (korruptes Encoding/Abschnitt)."
      Write-Host "  [ERR ] $msg" -ForegroundColor Red
      $issues.Add($msg)
    }

    $text = if ($hasUtf16Le) { [System.Text.Encoding]::Unicode.GetString($rawBytes) }
            elseif ($hasUtf16Be) { [System.Text.Encoding]::BigEndianUnicode.GetString($rawBytes) }
            else { [System.Text.Encoding]::UTF8.GetString($rawBytes) }

    $crlfCount = ([regex]::Matches($text, "`r`n")).Count
    $lfOnlyCount = ([regex]::Matches($text, "(?<!`r)`n")).Count
    Write-Host ("  [INFO] Encoding: BOM-UTF8={0}, UTF16-LE={1}, UTF16-BE={2} | Zeilenenden: CRLF={3}, LF-only={4}" -f `
      $hasUtf8Bom, $hasUtf16Le, $hasUtf16Be, $crlfCount, $lfOnlyCount) -ForegroundColor Gray

    if ((-not $hasUtf8Bom) -or $hasUtf16Le -or $hasUtf16Be -or $lfOnlyCount -gt 0) {
      $msg = "Encoding oder Zeilenende nicht einheitlich (empfohlen: UTF-8 mit BOM + CRLF fuer Windows PowerShell)."
      Write-Host "  [WARN] $msg" -ForegroundColor Yellow
      $issues.Add($msg)

      if ($ApplyRepair) {
        try {
          $backupDir = Join-Path $script:LogRootBase "backups"
          if (-not (Test-Path -LiteralPath $backupDir)) { New-Item -ItemType Directory -Force -Path $backupDir | Out-Null }
          $bakPath = Join-Path $backupDir ("{0}.{1}.bak" -f (Split-Path -Leaf $fi.FullName), (Get-Date -Format "yyyyMMdd_HHmmss"))
          Copy-Item -LiteralPath $fi.FullName -Destination $bakPath -Force
          $cleanText = ($text -replace "`0", "") -replace "`r?`n", "`r`n"
          $utf8Bom = New-Object System.Text.UTF8Encoding($true)
          [System.IO.File]::WriteAllText($fi.FullName, $cleanText, $utf8Bom)
          $fixMsg = "Datei neu als UTF-8 mit BOM + CRLF gespeichert (Backup: $bakPath)."
          Write-Host "  [FIX ] $fixMsg" -ForegroundColor Green
          $fixes.Add($fixMsg)
        } catch {
          $errFix = "Auto-Repair der Datei fehlgeschlagen: $($_.Exception.Message)"
          Write-Host "  [ERR ] $errFix" -ForegroundColor Red
          $issues.Add($errFix)
        }
      }
    }

    $tokens = $null; $parseErr = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($fi.FullName, [ref]$tokens, [ref]$parseErr)
    if ($parseErr -and @($parseErr).Count -gt 0) {
      foreach ($pe in $parseErr) {
        $msg = "PowerShell AST-Syntaxfehler Zeile $($pe.Extent.StartLineNumber): $($pe.Message)"
        Write-Host "  [ERR ] $msg" -ForegroundColor Red
        $issues.Add($msg)
      }
    } else {
      Write-Host "  [ OK ] PowerShell AST-Parser: 0 Syntaxfehler." -ForegroundColor Green
    }
  }

  foreach ($dirCheck in @(
    @{ Name = "BaseDir"; Path = $BaseDir; Create = $false },
    @{ Name = "LogRootBase"; Path = (Join-Path $BaseDir "_logs"); Create = $true },
    @{ Name = "DebugDir"; Path = (Join-Path (Join-Path $BaseDir "_logs") "debug"); Create = $true },
    @{ Name = "CrashDir"; Path = (Join-Path (Join-Path $BaseDir "_logs") "crashes"); Create = $true }
  )) {
    if (Test-Path -LiteralPath $dirCheck.Path) {
      Write-Host ("  [ OK ] {0}: {1}" -f $dirCheck.Name, $dirCheck.Path) -ForegroundColor Green
    } else {
      $msg = "$($dirCheck.Name) fehlt: $($dirCheck.Path)"
      Write-Host "  [WARN] $msg" -ForegroundColor Yellow
      $issues.Add($msg)
      if ($ApplyRepair -and $dirCheck.Create) {
        try {
          New-Item -ItemType Directory -Force -Path $dirCheck.Path | Out-Null
          $fixMsg = "$($dirCheck.Name) angelegt: $($dirCheck.Path)"
          Write-Host "  [FIX ] $fixMsg" -ForegroundColor Green
          $fixes.Add($fixMsg)
        } catch {
          Write-Host "  [ERR ] Konnte $($dirCheck.Name) nicht anlegen: $($_.Exception.Message)" -ForegroundColor Red
        }
      }
    }
  }

  if (-not [string]::IsNullOrWhiteSpace($GameExe)) {
    if (Test-Path -LiteralPath $GameExe) {
      Write-Host ("  [ OK ] GameExe vorhanden: {0}" -f $GameExe) -ForegroundColor Green
    } else {
      Write-Host ("  [WARN] GameExe nicht gefunden: {0}" -f $GameExe) -ForegroundColor Yellow
    }
  }

  Write-Host "========================================================================" -ForegroundColor Magenta
  Write-Host ("  Ergebnis: {0} Befund(e), {1} Reparatur(en) durchgefuehrt." -f $issues.Count, $fixes.Count) -ForegroundColor $(if ($issues.Count -eq 0) { "Green" } else { "Yellow" })
  Write-Host "========================================================================" -ForegroundColor Magenta
  Write-Host ""
  return @{
    Issues = @($issues)
    Fixes  = @($fixes)
  }
}

trap {
  $errRec = $_
  $errMsg = if ($errRec -and $errRec.Exception) { $errRec.Exception.Message } else { [string]$errRec }
  $posMsg = if ($errRec -and $errRec.InvocationInfo) { $errRec.InvocationInfo.PositionMessage } else { "" }
  Write-DebugTrace -Area "TRAP" -Message "Unbehandelter Fehler abgefangen: $errMsg" -ErrorRecord $errRec
  $bundle = Export-CrashDebugBundle -Reason "TrapAborted" -ErrorRecord $errRec
  try {
    if (Get-Command Write-Channel -ErrorAction SilentlyContinue) {
      Write-Channel -Level ERR -Message "Abgebrochen: $errMsg"
      if ($posMsg) { Write-Channel -Level ERR -Message $posMsg }
      if ($bundle) { Write-Channel -Level INFO -Message "Debug-Bundle gespeichert: $bundle" }
    } else {
      Write-Host "ERR: Abgebrochen: $errMsg" -ForegroundColor Red
      if ($bundle) { Write-Host "INFO: Debug-Bundle gespeichert: $bundle" -ForegroundColor Cyan }
    }
  } catch { }
  try { if (Get-Command Flush-SessionLog -ErrorAction SilentlyContinue) { Flush-SessionLog } } catch { }
  try {
    while ((Get-Location).Provider.Name -eq 'FileSystem' -and $PWD.Path -ne $script:EntryScriptDir -and (Test-Path -LiteralPath $script:EntryScriptDir)) {
      Pop-Location -ErrorAction Stop
    }
  } catch { }
  throw
}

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

function Set-InternalError {
  param([string]$Message)
  if ($Message) {
    $script:LastInternalError = [string]$Message
    Write-DebugTrace -Area "INTERNAL" -Message $Message
  }
}

function Write-Channel {
  param(
    [string]$Level = "INFO",
    [string]$Message = ""
  )
  $rawUpper = if ($Level) { $Level.Trim().ToUpperInvariant() } else { "INFO" }
  if ($rawUpper -eq "TELEMETRY") {
    if ($script:OnLog) { try { & $script:OnLog "TELEMETRY" $Message } catch { Set-InternalError "OnLog-Telemetry: $($_.Exception.Message)" } }
    Write-Host ("  *** {0} ***" -f $Message) -ForegroundColor DarkMagenta
    return
  }

  $normLevel = Normalize-LogLevel -Level $Level
  $onLogLevel = if ($rawUpper -in @("OK","STEP","CMD","DBG","DEBUG","ASK","ANS","CFG")) { $rawUpper } else { $normLevel }
  $ts   = Get-Date -Format "HH:mm:ss"
  $line = "[$ts][$rawUpper] $Message"
  try {
    $script:SessionLogBuffer.Add($line) | Out-Null
    if ($script:SessionLogBuffer.Count -ge 500) { Flush-SessionLog }
  } catch { Set-InternalError "SessionLogBuffer: $($_.Exception.Message)" }
  if ($script:OnLog) { try { & $script:OnLog $onLogLevel $Message } catch { Set-InternalError "OnLog: $($_.Exception.Message)" } }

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
  } catch { Set-InternalError "Flush-SessionLog: $($_.Exception.Message)" }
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
    try { Move-Item -LiteralPath $_.FullName -Destination (Join-Path $LogDir $newName) -Force } catch { Write-DebugTrace -Area "LOGROT" -Message "Move fehlgeschlagen: $($_.Exception.Message)" }
  }
  Get-ChildItem $LogDir -Directory -ErrorAction SilentlyContinue | Where-Object {
    $_.Name -notin @("show-sessions","debug","crashes","backups") -and $_.LastWriteTime -lt (Get-Date).AddDays(-$MaxAgeDays)
  } | ForEach-Object {
    try { Remove-Item $_.FullName -Recurse -Force -ErrorAction SilentlyContinue } catch { Write-DebugTrace -Area "LOGROT" -Message "RemoveDir fehlgeschlagen: $($_.Exception.Message)" }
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
        if ($r.LogPath -and (Test-Path -LiteralPath $r.LogPath)) {
          try {
            $tail = @(Get-Content -LiteralPath $r.LogPath -Tail 8 -ErrorAction SilentlyContinue)
            foreach ($tl in $tail) {
              Write-Host ("              | {0}" -f $tl) -ForegroundColor DarkRed
            }
          } catch { }
        }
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
    if ($_.Duration -is [TimeSpan]) { [double]$_.Duration.TotalSeconds } else { 0.0 }
  } | Measure-Object -Sum).Sum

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
    try { Write-Channel -Level INFO -Message "(Toast nicht verfuegbar)" } catch { }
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
    ReleaseBuildCmd   = "cargo build --release --locked -p darner"
    DiagBuildCmd      = "cargo build --profile diag -p darner"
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
# 6. Repo-Erkennung
# ============================================================================

function Get-RepoType {
    param(
        [Parameter(Mandatory)] [string]$RepoName,
        [Parameter(Mandatory)] [string]$RepoPath
    )

    $n = $RepoName.ToLowerInvariant()

    if ($n -like '*darner*')    { return 'Darner' }
    if ($n -like '*revictory*') { return 'ReVictory' }
    if ($n -like '*larp*')      { return 'Larp' }
    if ($n -like '*leonida*')   { return 'LeonidaRepo' }
    if ($n -like '*shatter*')   { return 'Shatter' }
    if ($n -like '*scarlett*')  { return 'Scarlett' }

    # Victory erst ganz am Ende als spezifischen bzw. Fallback-Match pruefen
    if ($n -like '*victory*')   { return 'Victory' }

    return 'GenericCargo'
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
  if ($script:EntryScriptDir) {
    $configCandidates += (Join-Path $script:EntryScriptDir "repos.json")
    $configCandidates += (Join-Path $script:EntryScriptDir "clone-urls.json")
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
      & git -c "safe.directory=$DestinationPath" -C $DestinationPath remote set-url origin $RepoUrl
      if ($LASTEXITCODE -ne 0) { throw "git remote set-url fehlgeschlagen (ExitCode=$LASTEXITCODE) fuer $DestinationPath" }

      & git -c "safe.directory=$DestinationPath" -C $DestinationPath fetch --prune --recurse-submodules origin
      if ($LASTEXITCODE -ne 0) { throw "git fetch fehlgeschlagen (ExitCode=$LASTEXITCODE) fuer $RepoUrl" }

      $branchRef = (& git -c "safe.directory=$DestinationPath" -C $DestinationPath symbolic-ref --quiet --short refs/remotes/origin/HEAD 2>$null | Select-Object -First 1)
      $targetRef = if (-not [string]::IsNullOrWhiteSpace($branchRef)) { $branchRef.Trim() } else { "origin/HEAD" }

      & git -c "safe.directory=$DestinationPath" -C $DestinationPath reset --hard $targetRef
      if ($LASTEXITCODE -ne 0) { throw "git reset --hard $targetRef fehlgeschlagen (ExitCode=$LASTEXITCODE)" }

      & git -c "safe.directory=$DestinationPath" -C $DestinationPath clean -fdx -e "target/" -e "d3d12/target/" -e "src-tauri/target/"
      if ($LASTEXITCODE -ne 0) { throw "git clean fehlgeschlagen (ExitCode=$LASTEXITCODE)" }

      & git -c "safe.directory=$DestinationPath" -C $DestinationPath submodule update --init --recursive --force
      if ($LASTEXITCODE -ne 0) { throw "git submodule update fehlgeschlagen (ExitCode=$LASTEXITCODE)" }

      return $true
    }

    $stagingDir = Join-Path $parent ("._stage_{0}_{1}" -f (Split-Path -Leaf $DestinationPath), $PID)
    if (Test-Path -LiteralPath $stagingDir) { Remove-Item -LiteralPath $stagingDir -Recurse -Force -ErrorAction Stop }

    $proc = Start-Process -FilePath "git" -ArgumentList @("clone","--recursive",$RepoUrl,$stagingDir) -NoNewWindow -PassThru
    if (-not $proc.WaitForExit($script:CloneTimeoutMs)) {
      try { & taskkill.exe /F /T /PID $proc.Id 2>$null | Out-Null } catch { }
      if (Test-Path -LiteralPath $stagingDir) { Remove-Item -LiteralPath $stagingDir -Recurse -Force -ErrorAction SilentlyContinue }
      throw "git clone in Staging: Zeitueberschreitung (Timeout $($script:CloneTimeoutMs) ms) fuer $RepoUrl"
    }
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

  $proc = Start-Process -FilePath "git" -ArgumentList @("clone","--recursive",$RepoUrl,$DestinationPath) -NoNewWindow -PassThru
  if (-not $proc.WaitForExit($script:CloneTimeoutMs)) {
    try { & taskkill.exe /F /T /PID $proc.Id 2>$null | Out-Null } catch { }
    throw "git clone: Zeitueberschreitung (Timeout $($script:CloneTimeoutMs) ms) fuer $RepoUrl"
  }
  if ($proc.ExitCode -ne 0) {
    throw "git clone fehlgeschlagen (ExitCode=$($proc.ExitCode)) fuer $RepoUrl"
  }
  return $true
}

# ============================================================================
# 8. Invoke-Step & Invoke-StepWithTimeout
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

  Write-DebugTrace -Area "STEP" -Message ("Starte Step '{0}' in '{1}': {2}" -f $Name, $WorkingDir, $Cmd)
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
      if ($TimeoutSec -gt 0) {
        $exit = Invoke-StepWithTimeout -Name $Name -Cmd $Cmd -TimeoutSec $TimeoutSec -WorkingDir $WorkingDir -LogPath $logPath
      } else {
        $global:LASTEXITCODE = 0
        $sb = [scriptblock]::Create($Cmd)
        & $sb 2>&1 | ForEach-Object {
          $line = "$_"
          try { Add-Content -LiteralPath $logPath -Value $line -Encoding utf8 -ErrorAction SilentlyContinue } catch { }
          try { Write-Channel -Level HOST -Message $line } catch { }
        }
        $exit = if ($null -ne $global:LASTEXITCODE) { [int]$global:LASTEXITCODE } else { 0 }
      }
    } finally {
      Pop-Location
    }
  } catch {
    Write-DebugTrace -Area "STEP-ERR" -Message ("[{0}] Exception: {1}" -f $Name, $_.Exception.Message) -ErrorRecord $_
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
    try { Write-Channel -Level ERR -Message ("[{0}] FAIL (Exit {1}) in {2:mm\:ss} | Log: {3}" -f $Name, $exit, $sw.Elapsed, $logPath) } catch { }
  }

  try {
    Add-StepResult -Repo $script:CurrentRepo -Step $Name -ExitCode $exit -Duration $sw.Elapsed -LogPath $logPath
  } catch { }

  return $exit
}

function Invoke-StepWithTimeout {
  [CmdletBinding()]
  param(
    [Parameter(Mandatory)][string]$Name,
    [Parameter(Mandatory)][string]$Cmd,
    [Parameter(Mandatory)][int]$TimeoutSec,
    [string]$WorkingDir = (Get-Location).Path,
    [string]$LogPath = ""
  )
  $rs = $null; $ps = $null; $timedOut = $false
  $exit = 1
  try {
    $rs = [runspacefactory]::CreateRunspace()
    $rs.Open()
    $ps = [PowerShell]::Create()
    $ps.Runspace = $rs
    $scriptText = @"
try {
  if (Test-Path -LiteralPath `"$WorkingDir`") { Push-Location -LiteralPath `"$WorkingDir`" }
  else { Push-Location (Get-Location).Path }
  `$global:LASTEXITCODE = 0
$Cmd
} catch {
  Write-Error `$_
  `$global:LASTEXITCODE = 1
}
'STAGEEXIT:' + [string]`$global:LASTEXITCODE
"@
    $ps.AddScript($scriptText)
    $async = $ps.BeginInvoke()
    if (-not $async.AsyncWaitHandle.WaitOne([int]($TimeoutSec * 1000))) {
      $timedOut = $true
      try { $ps.Stop() } catch { }
    }
    $outLines = New-Object 'System.Collections.Generic.List[string]'
    if (-not $timedOut) {
      try {
        foreach ($o in $ps.EndInvoke($async)) {
          $line = [string]$o
          if ($line.StartsWith('STAGEEXIT:')) { $exit = [int]([string]$line.Substring('STAGEEXIT:'.Length)); continue }
          $outLines.Add($line)
        }
      } catch { $exit = 1 }
    }
    foreach ($err in $ps.Streams.Error) {
      $outLines.Add(("ERR: " + [string]$err))
      $exit = 1
    }
    foreach ($line in $outLines) {
      try { Add-Content -LiteralPath $LogPath -Value $line -Encoding utf8 -ErrorAction SilentlyContinue } catch { }
      try { Write-Channel -Level HOST -Message $line } catch { }
    }
    if ($timedOut) {
      $msg = "[{0}] Timeout nach {1}s - Prozess gestoppt." -f $Name, $TimeoutSec
      try { Add-Content -LiteralPath $LogPath -Value ("TIMEOUT: {0}" -f $msg) -Encoding utf8 -ErrorAction SilentlyContinue } catch { }
      try { Write-Channel -Level ERR -Message $msg } catch { }
      $exit = 124
    }
  } catch {
    try { Write-Channel -Level ERR -Message ("[{0}] Timeout-Helfer: {1}" -f $Name, $_.Exception.Message) } catch { }
    $exit = 1
  } finally {
    if ($ps) { try { $ps.Dispose() } catch { } }
    if ($rs) { try { $rs.Close(); $rs.Dispose() } catch { } }
  }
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

  foreach ($g in ($artifacts | Group-Object -Property Name | Where-Object { $_.Count -gt 1 })) {
    $srcs = ($g.Group | ForEach-Object { $_.DirectoryName }) -join ", "
    Warn "Dateinamen-Kollision: '$($g.Name)' in mehreren Quellen -> nur letzte Quelle wird kopiert. Quellen: $srcs"
  }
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
# 10. Invoke-RepoRunner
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
  Write-Host "  SCHURIKATATv2 DOCTOR" -ForegroundColor Cyan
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
  Write-Host "  Verzeichnisse & Datei-Integritaet" -ForegroundColor White
  if (Test-Path -LiteralPath $script:EntryScriptPath) {
    $tokens = $null; $parseErr = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($script:EntryScriptPath, [ref]$tokens, [ref]$parseErr)
    if ($parseErr -and @($parseErr).Count -gt 0) {
      $msg = "Skript-Syntaxfehler in $($script:EntryScriptPath): $($parseErr[0].Message)"
      Write-Host ("  [ERR ] {0}" -f $msg) -ForegroundColor Red; $problems.Add($msg)
    } else {
      Write-Host ("  [ OK ] Skript-AST - {0}" -f $script:EntryScriptPath) -ForegroundColor Green
    }
  }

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

# ============================================================================
# 13. CLI-Eye-Candy & Milestone-Telemetry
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
  $title = "  *** SCHURIKATATv2 LAUNCHER ***"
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

function Get-GtaMilestoneStats {
  param([string]$GameExe = $script:DefaultGameExe)

  $now = Get-Date
  $milestones = @(
    @{ Key = "Release"; Label = "GTA 6 Release";        Date = [datetime]::ParseExact("2026-11-19 00:00:00", "yyyy-MM-dd HH:mm:ss", $null) },
    @{ Key = "Recomp";  Label = "Recomps Start";        Date = [datetime]::ParseExact("2026-11-21 00:00:00", "yyyy-MM-dd HH:mm:ss", $null) },
    @{ Key = "Master";  Label = "game_scarlett_master"; Date = [datetime]::ParseExact("2026-11-23 00:00:00", "yyyy-MM-dd HH:mm:ss", $null) }
  )

  $items = foreach ($m in $milestones) {
    $span = $now - $m.Date
    $days = [math]::Floor($span.TotalDays)
    $hrs  = $span.Hours
    $mins = $span.Minutes
    $sign = if ($span.TotalSeconds -ge 0) { "+" } else { "-" }
    [PSCustomObject]@{
      Key        = $m.Key
      Label      = $m.Label
      DateStr    = $m.Date.ToString("dd.MM.yyyy")
      Days       = [math]::Abs($days)
      Hours      = [math]::Abs($hrs)
      Minutes    = [math]::Abs($mins)
      ShortText  = ("{0}: {1}{2}d {3}h (seit {4})" -f $m.Label, $sign, [math]::Abs($days), [math]::Abs($hrs), $m.Date.ToString("dd.MM.yy"))
      CompactTag = ("{0} {1}{2}d" -f $m.Key, $sign, [math]::Abs($days))
    }
  }

  $exeInfo = "n/a"
  if (-not [string]::IsNullOrWhiteSpace($GameExe) -and (Test-Path -LiteralPath $GameExe)) {
    try {
      $fi = Get-Item -LiteralPath $GameExe -ErrorAction Stop
      $mb = [math]::Round($fi.Length / 1MB, 1)
      $exeInfo = "{0} ({1} MB | Geaendert: {2})" -f $fi.Name, $mb, $fi.LastWriteTime.ToString("dd.MM.yyyy HH:mm")
    } catch {
      $exeInfo = Split-Path -Leaf $GameExe
    }
  } elseif (-not [string]::IsNullOrWhiteSpace($GameExe)) {
    $exeInfo = "{0} (nicht gefunden unter {1})" -f (Split-Path -Leaf $GameExe), $GameExe
  }

  return [PSCustomObject]@{
    Items       = $items
    CompactLine = ($items.CompactTag -join " | ")
    FullLine    = ($items.ShortText -join "  ||  ")
    GameExeInfo = $exeInfo
  }
}

function Write-MilestoneBanner {
  param([string]$GameExe = $script:DefaultGameExe)
  $ms = Get-GtaMilestoneStats -GameExe $GameExe
  Write-Host "  --- MILESTONE-TELEMETRY (CTA6 / SCARLETT / RECOMP) -------------------" -ForegroundColor DarkCyan
  foreach ($it in $ms.Items) {
    Write-Host ("  * {0,-22} : seit {1}  ->  {2} Tage, {3} Std., {4} Min." -f $it.Label, $it.DateStr, $it.Days, $it.Hours, $it.Minutes) -ForegroundColor Yellow
  }
  Write-Host ("  * Master-Binary          : {0}" -f $ms.GameExeInfo) -ForegroundColor Cyan
  Write-SectionLine -Width 72 -Color DarkGray -Char "-"
}

# ============================================================================
# 14. CLI- & Menue-Helfer
# ============================================================================
function Show-LauncherHeader {
  param(
    [string]$RunId = $script:RunId,
    [string]$BaseDir = $script:DefaultBaseDir,
    [string]$Profile = "release",
    [int]$RepoCount = -1,
    [string]$GameExe = $script:DefaultGameExe
  )
  $lastId = ""
  $lastTs = ""
  try {
    $last = Get-LastInvocation
    if ($last -and $last.RunId) {
      $lastId = [string]$last.RunId
      if ($last.Timestamp) { $lastTs = [string]$last.Timestamp }
    }
  } catch { }

  Show-LauncherBanner -RunId $RunId -BaseDir $BaseDir -Profile $Profile -RepoCount $RepoCount -GameExe $GameExe -LastRunId $lastId
  $nowStr = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
  $pulse = Get-LiveSystemPulse
  Write-Host ("  *** XMAS-TELEMETRY LIVE * {0} * Host: {1} * PS-RAM: {2} MB * Frei: {3}/{4} MB ***" -f $nowStr, $env:COMPUTERNAME, $pulse.ProcMB, $pulse.FreeMB, $pulse.TotalMB) -ForegroundColor Yellow
  Write-Host ("  *** Ziel-Artefakte : {0} | Logs: {1} ***" -f $script:DefaultTargetDir, $script:LogRoot) -ForegroundColor DarkCyan
  if ($lastTs) {
    Write-Host ("  *** Letzter Lauf   : {0} ({1}) ***" -f $lastId, $lastTs) -ForegroundColor DarkGray
  }
  Write-MilestoneBanner -GameExe $GameExe
}

function Resolve-RunnerAction {
  param(
    [string]$Action,
    [bool]$LaunchGui,
    [Nullable[bool]]$Play
  )
  $doPlay = ($Action -eq "Play")
  $doGui  = ($Action -eq "LaunchGui")
  if ($LaunchGui) { $doPlay = $false; $doGui = $true }
  if ($null -ne $Play -and $Play) { $doPlay = $true; $doGui = $false }
  return @{ Play = $doPlay; Gui = $doGui }
}

function Finish-RunWithSummary {
  param(
    [string]$Title = "QUICKSTART-SUMMARY",
    [string]$ToastPrefix = "Run"
  )
  Flush-SessionLog
  if ($script:StepResults.Count -eq 0) { return }
  Show-RunSummary -Title $Title
  Write-MilestoneBanner -GameExe $script:DefaultGameExe
  $failed = @($script:StepResults | Where-Object { $_.ExitCode -ne 0 }).Count
  if ($failed -eq 0) {
    Send-ToastNotification -Title "SchurikATATv2" -Message "$ToastPrefix OK ($($script:StepResults.Count) Steps)" -Kind success
  } else {
    Send-ToastNotification -Title "SchurikATATv2" -Message "$ToastPrefix`: $failed Fehler" -Kind error
  }
}

function Format-PaddedCell {
  param(
    [string]$Text,
    [int]$Width,
    [switch]$Truncate
  )
  $s = if ($null -eq $Text) { "" } else { [string]$Text }
  if ($Width -le 0) { return $s }
  if ($Truncate -and $s.Length -gt $Width) {
    if ($Width -gt 1) { $s = $s.Substring(0, $Width - 1) + "~" }
    else { $s = $s.Substring(0, $Width) }
  }
  if ($s.Length -lt $Width) { return $s.PadRight($Width) }
  return $s
}

function Invoke-InteractiveMenu {
  param(
    [string]$BaseDir = $script:DefaultBaseDir,
    [string]$GameExe = $script:DefaultGameExe,
    [switch]$WhatIf
  )

  $repos = @(Get-RepoList -BaseDir $BaseDir)
  if ($repos.Count -eq 0) { Warn "Keine Repos in $BaseDir."; return }

  Show-LauncherHeader -RunId $script:RunId -BaseDir $BaseDir -Profile "interaktiv" -RepoCount $repos.Count -GameExe $GameExe
  Info "Verfuegbare Repos ($($repos.Count)) — Uebersicht inkl. Typ, Build-Status, Git-Stand & Beschreibung:"

  $nameColWidth   = 28
  $typeColWidth   = 14
  $statusColWidth = 26

  $idx = 0
  foreach ($r in $repos) {
    $idx++
    $badge = Get-RepoBuildBadge -Repo $r
    $gitTag   = Get-RepoQuickGitMeta -RepoPath $r.FullName
    $nameCell = Format-PaddedCell -Text $r.Name         -Width $nameColWidth   -Truncate
    $typeCell = Format-PaddedCell -Text $r.RepoType     -Width $typeColWidth   -Truncate
    $statCell = Format-PaddedCell -Text $r.TargetStatus -Width $statusColWidth -Truncate

    Write-Host -NoNewline ("  [{0,2}] " -f $idx) -ForegroundColor Cyan
    Write-Host -NoNewline ("{0} " -f $badge.Tag) -ForegroundColor $badge.Color
    Write-Host -NoNewline ("{0} " -f $nameCell) -ForegroundColor White
    Write-Host -NoNewline ("({0}) " -f $typeCell) -ForegroundColor Magenta
    Write-Host -NoNewline ("{0} " -f $statCell) -ForegroundColor DarkGray
    Write-Host ("* {0}" -f $gitTag) -ForegroundColor DarkCyan
    if (-not [string]::IsNullOrWhiteSpace($r.Description)) {
      Write-Host ("         -> {0}" -f $r.Description) -ForegroundColor DarkGray
    }
  }

  Write-Host ""
  Write-Host "  [Auswahl-Hilfe] Nummern (z.B. 1,3,5) | Repo-Namen | 'a' = alle Repos | 'u' = Ultima-Refresh" -ForegroundColor DarkGray
  $sel = Read-Host "Repo-Nummer(n) oder Name (Komma-getrennt, 'a' fuer alle, 'u' fuer Ultima-Refresh)"
  if ([string]::IsNullOrWhiteSpace($sel)) { Info "Abgebrochen."; return }
  if ($sel -ieq "u") {
    Invoke-UltimaRefresh -BaseDir $BaseDir -GameExe $GameExe -BuildProfile "release" -ForceClone -WhatIf:$WhatIf
    return
  }

  $selectedRepos = @()
  if ($sel -ieq "a") {
    $selectedRepos = @($repos | ForEach-Object { $_.Name })
  } else {
    foreach ($part in ($sel -split ',')) {
      $trim = $part.Trim()
      if ($trim -match '^\d+$') {
        $i = [int]$trim - 1
        if ($i -ge 0 -and $i -lt $repos.Count) { $selectedRepos += $repos[$i].Name }
        else { Warn "Index ausserhalb: $trim" }
      } else {
        $hit = $repos | Where-Object { $_.Name -ieq $trim } | Select-Object -First 1
        if ($hit) { $selectedRepos += $hit.Name } else { Warn "Repo nicht gefunden: $trim" }
      }
    }
  }
  if ($selectedRepos.Count -eq 0) { Warn "Keine gueltigen Repos gewaehlt."; return }

  Write-Host ""
  Write-Host "  [Profil-Auswahl] release = optimierter Standard-Build | diag = Debug/Diagnostics-Profil" -ForegroundColor DarkGray
  $profSel = Read-Host "Profil [1] release (default), [2] diag"
  $profile = if ($profSel -eq "2") { "diag" } else { "release" }

  Write-Host ""
  Write-Host "  [Pipeline-Flags] Enter uebernimmt den Grossbuchstaben-Standard:" -ForegroundColor DarkGray
  $bClone   = (Read-Host "ForceClone (Git reset --hard + clean -fdx + Submodules)? (j/N)") -match '^(j|y)$'
  $bWhatIf  = (Read-Host "WhatIf     (Trockenlauf ohne Befehle/Kopieren)?        (j/N)") -match '^(j|y)$'
  $bBuild   = -not ((Read-Host "Build      (Cargo/Script-Kompilierung ausfuehren)?      (J/n)") -match '^(n|no)$')
  $bShaders = (Read-Host "Shaders    (Shader-Preload / Warmup gegen GameExe)?    (j/N)") -match '^(j|y)$'
  $bWarmAll = (Read-Host "WarmAll    (Erweiterter Pipeline-Cache-Warmup)?        (j/N)") -match '^(j|y)$'
  $bCopy    = -not ((Read-Host "Copy       (.exe/.pdp/.info nach CTA6xboxV1021 kopieren)? (J/n)") -match '^(n|no)$')
  $extraArr = @(Split-CommandLineArgs -InputLine (Read-Host "Extra-Argumente fuer Play/GUI (Enter = keine)"))

  Write-Host ""
  Write-SectionLine -Width 72
  Write-Host "  Repos      : $($selectedRepos -join ', ')"
  Write-Host "  Profil     : $profile | ForceClone: $bClone | WhatIf: $bWhatIf"
  Write-Host "  Flags      : Build=$bBuild, Shaders=$bShaders, WarmAll=$bWarmAll, Copy=$bCopy"
  Write-Host "  Kopierziel : $($script:DefaultTargetDir)"
  Write-Host "  GameExe    : $GameExe"
  Write-Host "  ExtraArgs  : $(if ($extraArr.Count) { $extraArr -join ' ' } else { '(keine)' })"
  Write-SectionLine -Width 72
  Write-Host ""
  if ((Read-Host "Ausfuehren? (J/n)") -match '^(n|no)$') { Info "Abgebrochen."; return }

  $totSel = $selectedRepos.Count
  $curIdx = 0
  foreach ($repo in $selectedRepos) {
    $curIdx++
    Write-Host ""
    Step ("=== [$curIdx/$totSel] " + $repo + " ===")
    Invoke-RepoRunner -RepoName $repo -BaseDir $BaseDir -GameExe $GameExe `
      -BuildAll $bBuild -Shaders $bShaders -WarmAll $bWarmAll -Warm $false `
      -Play $false -CopyArtifacts $bCopy -BuildProfile $profile `
      -ForceClone:$bClone -LaunchGui:$false -ExtraArgs $extraArr -WhatIf:$WhatIf

    Show-SessionInterimStats -Label "XMAS-ZWISCHENSTAND" -CurrentRepo $repo -RepoIndex $curIdx -RepoTotal $totSel
  }

  Show-RunSummary -Title "INTERAKTIV-SUMMARY"
}

function Invoke-ScriptLint {
  param([string]$ScriptPath = $script:EntryScriptPath)
  $pssa = Get-Module -ListAvailable -Name PSScriptAnalyzer | Select-Object -First 1
  if (-not $pssa) {
    Warn "PSScriptAnalyzer ist nicht installiert (Install-Module PSScriptAnalyzer -Scope CurrentUser -Force)."
    return $false
  }
  Import-Module PSScriptAnalyzer -Force
  if (-not (Test-Path -LiteralPath $ScriptPath)) {
    Warn "Datei nicht gefunden fuer Lint: $ScriptPath"
    return $false
  }
  Info "PSScriptAnalyzer laeuft ueber: $ScriptPath"
  $findings = @(Invoke-ScriptAnalyzer -Path $ScriptPath -Severity Warning,Error -ErrorAction Stop)
  if (-not $findings -or $findings.Count -eq 0) { Info "Keine Warnungen/Fehler gefunden."; return $true }
  $findings | Sort-Object ScriptName, Line |
    Select-Object RuleName, Severity, Line, Message |
    Format-Table -AutoSize -Wrap | Out-String -Width 200 | Write-Host
  $errors = @($findings | Where-Object { $_.Severity -eq "Error" }).Count
  if ($errors -gt 0) { Warn "$errors Fehler gefunden."; return $false }
  return $true
}

# ============================================================================
# 15. STA WPF-Dashboard (-show / -launch)
# ============================================================================
function Invoke-ShowDashboard {
  param(
    [string]$BaseDir   = $script:DefaultBaseDir,
    [string]$GameExe   = $script:DefaultGameExe,
    [switch]$LightMode,
    [switch]$DebugMode
  )

  if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -ne [System.Threading.ApartmentState]::STA) {
    $argList = @('-NoProfile','-STA','-ExecutionPolicy','Bypass','-File',$script:EntryScriptPath,'-show')
    foreach ($kv in $PSBoundParameters.GetEnumerator()) {
      if ($kv.Key -in @('show','launch')) { continue }
      if ($kv.Value -is [switch]) { if ($kv.Value) { $argList += "-$($kv.Key)" } }
      else { $argList += "-$($kv.Key)"; $argList += [string]$kv.Value }
    }
    $hostExe = (Get-Process -Id $PID).Path
    Write-DebugTrace -Area "STA-RELAUNCH" -Message "Wechsle in STA-Apartment via $hostExe $($argList -join ' ')"
    & $hostExe @argList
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
        "SchurikATATv2-Show laeuft bereits. Das bestehende Fenster wurde in den Vordergrund geholt.",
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
    $script:SessionLogPath   = Join-Path ([System.IO.Path]::GetTempPath()) ("SchurikATATv2_show_#{0:D4}_{1}.log" -f $script:SessionLogNumber, $PID)
  }

  $script:Theme      = Get-ThemePalette -LightMode:$LightMode
  $script:BrushCache = @{}

  function Get-ThemeBrush {
    param([Parameter(Mandatory)][string]$HexOrKey)
    if ([string]::IsNullOrWhiteSpace($HexOrKey)) { return $null }
    $hex = if ($script:Theme -and $script:Theme.ContainsKey($HexOrKey)) {
      [string]$script:Theme[$HexOrKey]
    } else {
      $HexOrKey
    }
    if ($script:BrushCache.ContainsKey($hex)) { return $script:BrushCache[$hex] }
    $brush = [System.Windows.Media.Brush](New-Object System.Windows.Media.BrushConverter).ConvertFromString($hex)
    if ($brush.CanFreeze) { $brush.Freeze() }
    $script:BrushCache[$hex] = $brush
    return $brush
  }

  $xamlTemplate = @"
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="SchurikATATv2 Showboard" Height="940" Width="1520"
        WindowStartupLocation="CenterScreen"
        Background="{{BgWindow}}">
  <Window.Resources>
    <Style TargetType="TextBlock">
      <Setter Property="Foreground" Value="{{FgPrimary}}"/>
      <Setter Property="FontFamily" Value="Consolas"/>
    </Style>
    <Style TargetType="CheckBox">
      <Setter Property="Foreground" Value="{{FgPrimary}}"/>
      <Setter Property="FontFamily" Value="Consolas"/>
      <Setter Property="VerticalAlignment" Value="Center"/>
    </Style>
    <Style TargetType="Button">
      <Setter Property="Background" Value="{{ButtonBg}}"/>
      <Setter Property="Foreground" Value="{{ButtonFg}}"/>
      <Setter Property="BorderBrush" Value="{{Border}}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="Padding" Value="9,4"/>
      <Setter Property="FontFamily" Value="Consolas"/>
      <Setter Property="Cursor" Value="Hand"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="Button">
            <Border x:Name="Bd" Background="{TemplateBinding Background}"
                    BorderBrush="{TemplateBinding BorderBrush}"
                    BorderThickness="{TemplateBinding BorderThickness}"
                    CornerRadius="3" Padding="{TemplateBinding Padding}">
              <ContentPresenter HorizontalAlignment="Center" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="{{AccentHover}}"/>
                <Setter Property="Foreground" Value="#282C34"/>
              </Trigger>
              <Trigger Property="IsPressed" Value="True">
                <Setter TargetName="Bd" Property="Background" Value="{{Accent}}"/>
              </Trigger>
              <Trigger Property="IsEnabled" Value="False">
                <Setter TargetName="Bd" Property="Opacity" Value="0.45"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="ComboBox">
      <Setter Property="Background" Value="{{BgInput}}"/>
      <Setter Property="Foreground" Value="{{FgPrimary}}"/>
      <Setter Property="BorderBrush" Value="{{Border}}"/>
      <Setter Property="FontFamily" Value="Consolas"/>
      <Setter Property="Padding" Value="4,2"/>
    </Style>
    <Style TargetType="ComboBoxItem">
      <Setter Property="Background" Value="{{BgInput}}"/>
      <Setter Property="Foreground" Value="{{FgPrimary}}"/>
      <Setter Property="Padding" Value="6,3"/>
      <Setter Property="FontFamily" Value="Consolas"/>
    </Style>
    <Style TargetType="TextBox">
      <Setter Property="Background" Value="{{BgInput}}"/>
      <Setter Property="Foreground" Value="{{FgPrimary}}"/>
      <Setter Property="BorderBrush" Value="{{Border}}"/>
      <Setter Property="BorderThickness" Value="1"/>
      <Setter Property="FontFamily" Value="Consolas"/>
      <Setter Property="Padding" Value="4,3"/>
      <Setter Property="CaretBrush" Value="{{Accent}}"/>
    </Style>
    <Style TargetType="ListBox">
      <Setter Property="Background" Value="{{BgPanel}}"/>
      <Setter Property="Foreground" Value="{{FgPrimary}}"/>
      <Setter Property="BorderBrush" Value="{{Border}}"/>
      <Setter Property="BorderThickness" Value="1"/>
    </Style>
    <Style TargetType="ListBoxItem">
      <Setter Property="Background" Value="Transparent"/>
      <Setter Property="Foreground" Value="{{FgPrimary}}"/>
      <Setter Property="Padding" Value="4,2"/>
      <Setter Property="Template">
        <Setter.Value>
          <ControlTemplate TargetType="ListBoxItem">
            <Border x:Name="ItemBd" Background="{TemplateBinding Background}"
                    BorderBrush="Transparent" BorderThickness="1"
                    CornerRadius="3" Padding="{TemplateBinding Padding}" Margin="0,1,0,1">
              <ContentPresenter HorizontalAlignment="Stretch" VerticalAlignment="Center"/>
            </Border>
            <ControlTemplate.Triggers>
              <Trigger Property="IsMouseOver" Value="True">
                <Setter TargetName="ItemBd" Property="Background" Value="{{BgHover}}"/>
              </Trigger>
              <Trigger Property="IsSelected" Value="True">
                <Setter TargetName="ItemBd" Property="Background" Value="{{BgSelected}}"/>
                <Setter TargetName="ItemBd" Property="BorderBrush" Value="{{Accent}}"/>
              </Trigger>
            </ControlTemplate.Triggers>
          </ControlTemplate>
        </Setter.Value>
      </Setter>
    </Style>
    <Style TargetType="ProgressBar">
      <Setter Property="Background" Value="{{BgInput}}"/>
      <Setter Property="Foreground" Value="{{Accent}}"/>
      <Setter Property="BorderBrush" Value="{{Border}}"/>
      <Setter Property="BorderThickness" Value="1"/>
    </Style>
  </Window.Resources>

  <Grid Margin="8" Background="{{BgWindow}}">
    <Grid.ColumnDefinitions>
      <ColumnDefinition Width="490"/>
      <ColumnDefinition Width="8"/>
      <ColumnDefinition Width="*"/>
    </Grid.ColumnDefinitions>
    <Grid.RowDefinitions>
      <RowDefinition Height="Auto"/>
      <RowDefinition Height="*"/>
    </Grid.RowDefinitions>

    <Border Grid.Row="0" Grid.Column="0" Background="{{BgPanel}}" BorderBrush="{{Border}}" BorderThickness="1" CornerRadius="4" Padding="8">
      <StackPanel>
        <DockPanel LastChildFill="True">
          <TextBlock Text="Repositories" FontWeight="Bold" FontSize="13" Foreground="{{LogCmd}}" VerticalAlignment="Center" DockPanel.Dock="Left" Margin="0,0,10,0"/>
          <TextBlock x:Name="TxtBaseDir" FontSize="11" Foreground="{{FgSecondary}}" TextTrimming="CharacterEllipsis" VerticalAlignment="Center"/>
        </DockPanel>

        <WrapPanel Margin="0,6,0,0">
          <Button x:Name="BtnReload" Content="Neu laden" ToolTip="Liest alle Repositories im BaseDir neu ein"/>
          <Button x:Name="BtnDoctor" Content="Doctor" Margin="5,0,0,0" ToolTip="Prueft cargo, rustc, git, GameExe und Schreibrechte"/>
          <Button x:Name="BtnUpdates" Content="Updates pruefen" Margin="5,0,0,0" ToolTip="Prueft Clone-URLs und bietet optionalen Force-Clone an"/>
          <Button x:Name="BtnRepair" Content="Datei-Check" Margin="5,0,0,0" ToolTip="Prueft Encoding, AST-Syntax und legt Log-Ordner an"/>
          <Button x:Name="BtnSelectAll" Content="Alle an" Margin="8,0,0,0"/>
          <Button x:Name="BtnSelectNone" Content="Alle ab" Margin="5,0,0,0"/>
        </WrapPanel>

        <Grid Margin="0,6,0,0">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <TextBox x:Name="TxtRepoFilter" Grid.Column="0" Margin="0,0,8,0" ToolTip="Filtert nach Repo-Name, Typ, Status oder Beschreibung"/>
          <TextBlock x:Name="TxtSelectedCount" Grid.Column="1" Text="Ausgewaehlt: 0" FontSize="11" Foreground="{{LogOk}}" VerticalAlignment="Center"/>
        </Grid>

        <WrapPanel Margin="0,6,0,0">
          <TextBlock Text="Legende:" FontSize="10" Foreground="{{FgSecondary}}" VerticalAlignment="Center" Margin="0,0,6,0"/>
          <Border Background="{{BadgeBgUnknown}}" CornerRadius="9" Padding="6,1" Margin="0,0,4,0"><TextBlock Text="?"  Foreground="{{BadgeFgUnknown}}" FontWeight="Bold" FontSize="10"/></Border>
          <Border Background="{{BadgeBgOk}}"      CornerRadius="9" Padding="6,1" Margin="0,0,4,0"><TextBlock Text="OK" Foreground="{{BadgeFgOk}}"      FontWeight="Bold" FontSize="10"/></Border>
          <Border Background="{{BadgeBgPull}}"    CornerRadius="9" Padding="6,1" Margin="0,0,4,0"><TextBlock Text="vN" Foreground="{{BadgeFgPull}}"    FontWeight="Bold" FontSize="10"/></Border>
          <Border Background="{{BadgeBgPush}}"    CornerRadius="9" Padding="6,1" Margin="0,0,4,0"><TextBlock Text="^N" Foreground="{{BadgeFgPush}}"    FontWeight="Bold" FontSize="10"/></Border>
          <Border Background="{{BadgeBgDirty}}"   CornerRadius="9" Padding="6,1" Margin="0,0,4,0"><TextBlock Text="*"  Foreground="{{BadgeFgDirty}}"   FontWeight="Bold" FontSize="10"/></Border>
        </WrapPanel>

        <Border Background="{{BgInput}}" BorderBrush="{{Border}}" BorderThickness="1" CornerRadius="3" Padding="6,5" Margin="0,6,0,0">
          <StackPanel>
            <TextBlock x:Name="TxtMilestoneBar" Text="Lade Meilenstein-Zaehler..." FontSize="10.5" FontWeight="Bold" Foreground="{{LogWarn}}" TextWrapping="Wrap"/>
            <TextBlock x:Name="TxtGameExeInfo" Text="" FontSize="10" Foreground="{{LogInfo}}" Margin="0,3,0,0" TextTrimming="CharacterEllipsis"/>
          </StackPanel>
        </Border>
      </StackPanel>
    </Border>

    <ListBox Grid.Row="1" Grid.Column="0" x:Name="LstRepos" Margin="0,6,0,0">
      <ListBox.ItemTemplate>
        <DataTemplate>
          <Border x:Name="RowCard" Background="Transparent" BorderBrush="Transparent" BorderThickness="1" CornerRadius="3" Padding="3,2" ToolTip="{Binding BadgeTooltip}">
            <Grid Margin="1">
              <Grid.ColumnDefinitions>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="Auto"/>
                <ColumnDefinition Width="*"/>
              </Grid.ColumnDefinitions>

              <Border Grid.Column="0"
                      Background="{Binding BadgeBg, FallbackValue=#2C313A}"
                      CornerRadius="9" Padding="7,2" MinWidth="48"
                      VerticalAlignment="Top" Margin="0,1,8,0">
                <TextBlock Text="{Binding BadgeText, FallbackValue=?}"
                           Foreground="{Binding BadgeFg, FallbackValue=#5A6374}"
                           FontWeight="Bold" FontSize="11"
                           HorizontalAlignment="Center"/>
              </Border>

              <CheckBox Grid.Column="1" IsChecked="{Binding IsSelected, Mode=TwoWay}"
                        VerticalAlignment="Top" Margin="0,3,6,0"/>

              <StackPanel Grid.Column="2" Margin="2,0,0,0">
                <DockPanel LastChildFill="True">
                  <Border DockPanel.Dock="Right" Background="{{TypeBadgeBg}}" CornerRadius="4" Padding="6,1" Margin="6,0,0,0" VerticalAlignment="Center">
                    <TextBlock Text="{Binding RepoType, FallbackValue='Standard'}" FontSize="10" Foreground="{{TypeBadgeFg}}" FontWeight="SemiBold"/>
                  </Border>
                  <TextBlock Text="{Binding Name, FallbackValue='(leer)'}" FontWeight="SemiBold" TextTrimming="CharacterEllipsis"/>
                </DockPanel>
                <TextBlock Text="{Binding TargetStatus, FallbackValue=''}" FontSize="10" Foreground="{{FgSecondary}}" TextWrapping="Wrap" Margin="0,1,0,0"/>
              </StackPanel>
            </Grid>
          </Border>
          <DataTemplate.Triggers>
            <DataTrigger Binding="{Binding IsActive}" Value="True">
              <Setter TargetName="RowCard" Property="Background" Value="{{BgActiveRepo}}"/>
              <Setter TargetName="RowCard" Property="BorderBrush" Value="{{LogInfo}}"/>
            </DataTrigger>
          </DataTemplate.Triggers>
        </DataTemplate>
      </ListBox.ItemTemplate>
    </ListBox>

    <Border Grid.Row="0" Grid.Column="2" Background="{{BgPanel}}" BorderBrush="{{Border}}" BorderThickness="1" CornerRadius="4" Padding="8">
      <StackPanel>
        <DockPanel LastChildFill="True">
          <StackPanel Orientation="Horizontal" DockPanel.Dock="Right" VerticalAlignment="Center">
            <Border Background="{{BadgeBgDirty}}" CornerRadius="8" Padding="7,1" Margin="0,0,6,0">
              <TextBlock x:Name="TxtWarnCount" Text="Warn: 0" FontSize="10" FontWeight="Bold" Foreground="{{LogWarn}}"/>
            </Border>
            <Border Background="{{BadgeBgPush}}" CornerRadius="8" Padding="7,1">
              <TextBlock x:Name="TxtErrCount" Text="Err: 0" FontSize="10" FontWeight="Bold" Foreground="{{LogErr}}"/>
            </Border>
          </StackPanel>
          <TextBlock Text="Aktionen &amp; Optionen" FontWeight="Bold" FontSize="13" Foreground="{{LogCfg}}" VerticalAlignment="Center"/>
        </DockPanel>

        <WrapPanel Margin="0,6,0,0">
          <TextBlock Text="Profil:" VerticalAlignment="Center" Margin="0,0,5,0"/>
          <ComboBox x:Name="CmbProfile" Width="105" SelectedIndex="0" ToolTip="release = optimierter Standard-Build | diag = Debug/Diagnostics">
            <ComboBoxItem Content="release"/>
            <ComboBoxItem Content="diag"/>
          </ComboBox>
          <TextBlock Text="Aktion:" VerticalAlignment="Center" Margin="12,0,5,0"/>
          <ComboBox x:Name="CmbAction" Width="125" SelectedIndex="0" ToolTip="Play = Build + Starten | LaunchGui = Repo-GUI starten | Nur bauen = nur Build/Shaders/Copy">
            <ComboBoxItem Content="Play"/>
            <ComboBoxItem Content="LaunchGui"/>
            <ComboBoxItem Content="Nur bauen"/>
          </ComboBox>
          <CheckBox x:Name="ChkWhatIf" Content="WhatIf" Foreground="{{LogWarn}}" Margin="14,0,0,0" ToolTip="Trockenlauf ohne Befehlsausfuehrung"/>
          <CheckBox x:Name="ChkBuild" Content="Build" IsChecked="True" Margin="12,0,0,0" ToolTip="Kompiliert das ausgewaehlte Repository"/>
          <CheckBox x:Name="ChkShaders" Content="Shaders" Margin="12,0,0,0" ToolTip="Fuehrt Shader-Preload / Warmup gegen GameExe aus"/>
          <CheckBox x:Name="ChkWarmAll" Content="WarmAll" Margin="12,0,0,0" ToolTip="Erweiterter Pipeline-Cache-Warmup"/>
          <CheckBox x:Name="ChkCopy" Content="Copy" IsChecked="True" Margin="12,0,0,0" ToolTip="Kopiert .exe, .pdp und .info nach C:\gamemode\CTA6xboxV1021"/>
        </WrapPanel>

        <Grid Margin="0,6,0,0">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="*"/>
          </Grid.ColumnDefinitions>
          <TextBlock Text="Extra-Args:" FontSize="11" Foreground="{{FgSecondary}}" VerticalAlignment="Center" Margin="0,0,8,0"/>
          <TextBox x:Name="TxtExtraArgs" Grid.Column="1" ToolTip="Zusaetzliche CLI-Argumente fuer Play / GUI"/>
        </Grid>

        <WrapPanel Margin="0,6,0,0">
          <Button x:Name="BtnStart" Content="&gt;  Start" FontWeight="Bold" ToolTip="Startet gewaehlte Repos mit den oben gesetzten Optionen"/>
          <Button x:Name="BtnUltima" Content="Ultima Refresh" Margin="6,0,0,0" ToolTip="Baut alle Repos (Release + Shaders + WarmAll + Copy)"/>
          <Button x:Name="BtnRepeat" Content="Repeat Last" Margin="6,0,0,0" ToolTip="Wiederholt den letzten gespeicherten Lauf aus last-run.json"/>
          <Button x:Name="BtnCancel" Content="Cancel" Margin="6,0,0,0" IsEnabled="False" ToolTip="Bricht laufende Jobs und Kindprozesse sauber ab"/>
          <Button x:Name="BtnRestart" Content="Restart Show" Margin="6,0,0,0"/>
          <Button x:Name="BtnClearLog" Content="Log leeren" Margin="12,0,0,0"/>
          <Button x:Name="BtnCopyLog" Content="Log kopieren" Margin="6,0,0,0"/>
          <Button x:Name="BtnOpenLogs" Content="Logs oeffnen" Margin="6,0,0,0"/>
        </WrapPanel>

        <TextBlock x:Name="TxtStatus" Text="Bereit." FontStyle="Italic" Foreground="{{LogOk}}" Margin="0,6,0,0"/>
        <TextBlock x:Name="TxtEnvSummary" Text="" FontSize="10" Foreground="{{FgMuted}}" Margin="0,2,0,0" TextTrimming="CharacterEllipsis"/>

        <Grid Margin="0,6,0,0">
          <Grid.ColumnDefinitions>
            <ColumnDefinition Width="Auto"/>
            <ColumnDefinition Width="*"/>
            <ColumnDefinition Width="Auto"/>
          </Grid.ColumnDefinitions>
          <TextBlock x:Name="TxtProgressLabel" Grid.Column="0" Text="" FontSize="11" Margin="0,0,10,0" VerticalAlignment="Center"/>
          <ProgressBar x:Name="PgrProgress" Grid.Column="1" Height="12" Visibility="Collapsed"/>
          <TextBlock x:Name="TxtProgressPct" Grid.Column="2" Text="" Foreground="{{LogCmd}}" FontWeight="Bold" FontSize="11" Margin="10,0,0,0" VerticalAlignment="Center"/>
        </Grid>
      </StackPanel>
    </Border>

    <Border Grid.Row="1" Grid.Column="2" Background="{{BgPanel}}" BorderBrush="{{Border}}" BorderThickness="1" CornerRadius="4" Margin="0,6,0,0">
      <Grid>
        <Grid.RowDefinitions>
          <RowDefinition Height="Auto"/>
          <RowDefinition Height="*"/>
        </Grid.RowDefinitions>
        <Border Grid.Row="0" Background="{{HeaderBg}}" Padding="8,5" BorderBrush="{{Border}}" BorderThickness="0,0,0,1">
          <DockPanel LastChildFill="True">
            <TextBlock x:Name="TxtHistoryHint" DockPanel.Dock="Right" Text="" FontSize="10" Foreground="{{FgSecondary}}" VerticalAlignment="Center"/>
            <StackPanel Orientation="Horizontal">
              <Button x:Name="BtnTabLog" Content="Live-Log" FontWeight="Bold" Margin="0,0,6,0"/>
              <Button x:Name="BtnTabHistory" Content="Run-History"/>
            </StackPanel>
          </DockPanel>
        </Border>
        <Grid Grid.Row="1">
          <RichTextBox x:Name="TxtLog" IsReadOnly="True"
                       Background="{{BgLog}}" Foreground="{{FgLog}}" BorderThickness="0"
                       VerticalScrollBarVisibility="Auto" HorizontalScrollBarVisibility="Auto"
                       FontFamily="Consolas" FontSize="10.5"
                       Padding="8">
            <RichTextBox.Resources>
              <Style TargetType="{x:Type Paragraph}">
                <Setter Property="Margin" Value="0,0,0,2"/>
              </Style>
            </RichTextBox.Resources>
          </RichTextBox>
          <ListBox x:Name="LstHistory" Visibility="Collapsed" Background="{{BgLog}}" BorderThickness="0" Padding="6">
            <ListBox.ItemTemplate>
              <DataTemplate>
                <Border Background="{{BgPanel}}" BorderBrush="{{Border}}" BorderThickness="1" CornerRadius="3" Padding="8,5" Margin="0,2,0,2">
                  <DockPanel LastChildFill="True">
                    <Border DockPanel.Dock="Left" Background="{Binding StatusBg}" CornerRadius="8" Padding="8,2" MinWidth="64" Margin="0,0,10,0" VerticalAlignment="Center">
                      <TextBlock Text="{Binding StatusText}" Foreground="{Binding StatusFg}" FontWeight="Bold" FontSize="10" HorizontalAlignment="Center"/>
                    </Border>
                    <TextBlock DockPanel.Dock="Right" Text="{Binding RatioText}" Foreground="{{LogCmd}}" FontWeight="Bold" FontSize="11" Margin="10,0,0,0" VerticalAlignment="Center"/>
                    <StackPanel VerticalAlignment="Center">
                      <TextBlock Text="{Binding RunId}" FontWeight="SemiBold" FontSize="11"/>
                      <TextBlock Text="{Binding TimeText}" FontSize="10" Foreground="{{FgSecondary}}"/>
                    </StackPanel>
                  </DockPanel>
                </Border>
              </DataTemplate>
            </ListBox.ItemTemplate>
          </ListBox>
        </Grid>
      </Grid>
    </Border>
  </Grid>
</Window>
"@

  $xamlRaw = $xamlTemplate
  foreach ($kv in $script:Theme.GetEnumerator()) {
    $xamlRaw = $xamlRaw.Replace("{{$($kv.Key)}}", $kv.Value)
  }
  if ($xamlRaw -match '\{\{[A-Za-z]+\}\}') {
    $missing = [regex]::Matches($xamlRaw, '\{\{([A-Za-z]+)\}\}') |
               ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique
    throw "Show: Unbekannte Theme-Keys: $($missing -join ', ')"
  }

  $stringReader = New-Object System.IO.StringReader $xamlRaw
  $xmlReader    = [System.Xml.XmlReader]::Create($stringReader)
  try {
    $window = [Windows.Markup.XamlReader]::Load($xmlReader)
  } finally {
    $xmlReader.Dispose()
    $stringReader.Dispose()
  }
  $script:window = $window

  $RequiredControls = @(
    "TxtBaseDir","BtnReload","BtnDoctor","BtnUpdates","BtnRepair",
    "BtnSelectAll","BtnSelectNone","TxtSelectedCount","TxtRepoFilter","LstRepos",
    "TxtMilestoneBar","TxtGameExeInfo","TxtEnvSummary",
    "CmbProfile","CmbAction","ChkWhatIf",
    "ChkBuild","ChkShaders","ChkWarmAll","ChkCopy","TxtExtraArgs",
    "BtnStart","BtnUltima","BtnRepeat","BtnCancel","BtnRestart",
    "BtnClearLog","BtnCopyLog","BtnOpenLogs","TxtStatus",
    "TxtWarnCount","TxtErrCount","TxtHistoryHint",
    "BtnTabLog","BtnTabHistory","TxtLog","LstHistory","PgrProgress","TxtProgressLabel","TxtProgressPct"
  )
  $script:Controls = @{}
  $missingCtrl = @()
  foreach ($name in $RequiredControls) {
    $c = $script:window.FindName($name)
    if ($null -eq $c) { $missingCtrl += $name } else { $script:Controls[$name] = $c }
  }
  if ($missingCtrl.Count -gt 0) {
    throw "Show: Controls nicht im XAML gefunden: $($missingCtrl -join ', ')"
  }
  if ($script:Controls.ContainsKey("TxtBaseDir") -and $BaseDir) {
    $script:Controls.TxtBaseDir.Text = $BaseDir
  }

  $script:ItemTypeName = "SchurikRepoItem_v2"
  if (-not ($script:ItemTypeName -as [type])) {
    Add-Type -TypeDefinition @"
using System.ComponentModel;
public class SchurikRepoItem_v2 : INotifyPropertyChanged {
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
    if ($script:Controls.ContainsKey("TxtWarnCount")) { $script:Controls.TxtWarnCount.Text = "Warn: $($script:RunWarnCount)" }
    if ($script:Controls.ContainsKey("TxtErrCount"))  { $script:Controls.TxtErrCount.Text  = "Err: $($script:RunErrCount)" }
  }
  function Reset-RunCounters { $script:RunWarnCount = 0; $script:RunErrCount = 0; Update-RunCounters }
  function Set-ActiveRepoHighlight {
    param([string]$RepoName = "")
    foreach ($ri in $script:AllRepoItems) { $ri.IsActive = (-not [string]::IsNullOrWhiteSpace($RepoName)) -and ($ri.Name -ieq $RepoName) }
    if (-not [string]::IsNullOrWhiteSpace($RepoName)) {
      $hit = $script:Controls.LstRepos.Items | Where-Object { $_.Name -ieq $RepoName } | Select-Object -First 1
      if ($hit) { try { $script:Controls.LstRepos.ScrollIntoView($hit) } catch { } }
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
    if ($script:LogChars -gt 500000) { $rtb.Document.Blocks.Clear(); $script:LogChars = 0 }
    $up = $Level.ToUpperInvariant()
    if ($up -eq "WARN") { $script:RunWarnCount++; Update-RunCounters }
    elseif ($up -in @("ERR","FAIL")) { $script:RunErrCount++; Update-RunCounters }

    $para = New-Object System.Windows.Documents.Paragraph
    $run  = New-Object System.Windows.Documents.Run($FormattedLine)
    $run.Foreground = Get-LogBrush -Level $Level
    if ($up -in @("OK","ERR","FAIL","CMD","STEP","ASK","ANS","CFG")) { $run.FontWeight = [System.Windows.FontWeights]::SemiBold }
    [void]$para.Inlines.Add($run)
    [void]$rtb.Document.Blocks.Add($para)
    $script:LogChars += $FormattedLine.Length
  }
  function Append-Log {
    param([string]$Level, [string]$Message)
    $script:LogQueue.Enqueue(("{0}|{1}|{2}" -f (Get-Date -Format 'HH:mm:ss.fff'), $Level, $Message))
  }
  function Confirm-And-Log {
    param([string]$Title, [string]$Text, [System.Windows.MessageBoxImage]$Icon = [System.Windows.MessageBoxImage]::Warning)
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
        Append-ColoredLogLine -Level "INFO" -FormattedLine $item; Write-SessionLogLine $item; $addedAny = $true; continue
      }
      if ($p[1] -eq 'PROGRESS') { $lastProgress = $p[2]; Write-SessionLogLine ("[{0}][PROGRESS] {1}" -f $p[0], $p[2]); continue }
      if ($p[1] -eq 'ACTIVE_REPO') { Set-ActiveRepoHighlight -RepoName $p[2]; continue }
      if ($p[1] -eq 'TELEMETRY') {
        $line = "[{0}][***] {1}" -f $p[0], $p[2]
        Append-ColoredLogLine -Level "CFG" -FormattedLine $line
        Set-Status -Text ("*** {0} ***" -f $p[2]) -Tone "active"
        $addedAny = $true; continue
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
    $script:LogChars = 0; Reset-RunCounters; $script:Controls.TxtLog.Document.Blocks.Clear()
  }
  function Set-Status {
    param([string]$Text, [ValidateSet("neutral","active","ok","err")][string]$Tone = "neutral")
    $script:Controls.TxtStatus.Text = $Text
    if ($script:Theme) {
      $key = switch ($Tone) { "active" { "LogCmd" } "ok" { "LogOk" } "err" { "LogErr" } default { "FgSecondary" } }
      try { $script:Controls.TxtStatus.Foreground = Get-ThemeBrush -HexOrKey $key } catch { }
    }
  }
  function Get-Checked { param($chk) if ($null -eq $chk.IsChecked) { return $false }; return [bool]$chk.IsChecked }
  function Get-ComboValue { param($cmb) if ($cmb.SelectedItem -and $cmb.SelectedItem.Content) { return [string]$cmb.SelectedItem.Content }; return [string]$cmb.Text }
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
    if ($script:Controls.ContainsKey("TxtHistoryHint")) { $script:Controls.TxtHistoryHint.Text = "" }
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
    foreach ($n in 'BtnStart','BtnUltima','BtnRepeat','BtnDoctor','BtnUpdates','BtnRepair','BtnReload','BtnSelectAll','BtnSelectNone') {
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
      Stop-TrackedProcesses -Reason $Reason; Flush-LogQueue; Set-Busy $false; return
    }
    $script:JobState = "Cancelling"; $script:Cancelled = $true
    if ($script:JobTimer) { try { $script:JobTimer.Stop() } catch { } }
    $ps = $script:CurrentPS; $rs = $script:CurrentRS
    $script:CurrentPS = $null; $script:CurrentRS = $null; $script:CurrentAsync = $null; $script:CurrentOnDone = $null
    if ($ps) { try { $ps.Stop() } catch { }; try { $ps.Dispose() } catch { } }
    if ($rs) { try { $rs.Close(); $rs.Dispose() } catch { } }
    Stop-TrackedProcesses -Reason $Reason
    $script:JobState = "Idle"; Flush-LogQueue; Set-Busy $false
  }

  function Invoke-SelfRestart {
    if (-not (Confirm-And-Log -Title "Dashboard neu starten" -Text "Laufende Jobs werden sauber beendet und SchurikATATv2-Show wird neu gestartet. Fortfahren?" -Icon ([System.Windows.MessageBoxImage]::Question))) { return }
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
    $script:JobState = "Running"; $script:TrackedPids.Clear(); Set-Busy $true; Show-LogTab; $script:Cancelled = $false
    Set-Status -Text ("*** Aktiv: {0} ***" -f $JobLabel) -Tone "active"
    Append-Log -Level "CMD" -Message ("Starte Hintergrund-Job: {0}" -f $JobLabel)

    $rs = [runspacefactory]::CreateRunspace(); $rs.ThreadOptions = "UseNewThread"; $rs.Open()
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
        Append-Log -Level "WARN" -Message "Job wurde abgebrochen."; Set-Status -Text "Abgebrochen." -Tone "neutral"
      } elseif ($err) {
        Append-Log -Level "ERR" -Message "Job-Ausnahme: $err"; Set-Status -Text "Fehler." -Tone "err"
      } else {
        Append-Log -Level "OK" -Message "*** Hintergrund-Job beendet. ***"; Flush-LogQueue
        if ($onDone) { & $onDone $result }
      }
      $script:JobState = "Idle"
    } catch {
      Append-Log -Level "ERR" -Message "JobTimer: $($_.Exception.Message)"
      Flush-LogQueue; $script:JobState = "Idle"; Set-Busy $false
    }
  })

  function Update-DashboardMilestones {
    $ms = Get-GtaMilestoneStats -GameExe $script:GameExe
    if ($script:Controls.ContainsKey("TxtMilestoneBar")) { $script:Controls.TxtMilestoneBar.Text = $ms.FullLine }
    if ($script:Controls.ContainsKey("TxtGameExeInfo"))  { $script:Controls.TxtGameExeInfo.Text  = "Master-Binary: $($ms.GameExeInfo)" }
    if ($script:Controls.ContainsKey("TxtEnvSummary")) {
      $pulse = Get-LiveSystemPulse
      $script:Controls.TxtEnvSummary.Text = ("Host: {0} | TargetDir: {1} | Session-Log: #{2:D4} | Frei RAM: {3}/{4} MB" -f `
        $env:COMPUTERNAME, $script:DefaultTargetDir, $script:SessionLogNumber, $pulse.FreeMB, $pulse.TotalMB)
    }
    return $ms
  }

  $script:LogTimer.Add_Tick({
    try {
      Flush-LogQueue
      $script:PulseTickCounter++
      if (($script:PulseTickCounter % 7) -eq 0) {
        $frameIdx = [int]([math]::Floor($script:PulseTickCounter / 7)) % $script:XmasFrames.Count
        $star  = $script:XmasFrames[$frameIdx]
        $now   = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
        $ramMB = [math]::Round((Get-Process -Id $PID).WorkingSet64 / 1MB, 0)
        $ms    = Update-DashboardMilestones
        $msTag = if ($ms) { " · $($ms.CompactLine)" } else { "" }
        if ($script:window) {
          $script:window.Title = ("{0} SchurikATATv2 Show #{1:D4} · {2} · RAM {3}MB · {4}{5} {0}" -f `
            $star, $script:SessionLogNumber, $now, $ramMB, $script:JobState, $msTag)
        }
      }
    } catch { }
  })

  function Get-GitBadgeInfo {
    param([string]$RepoPath)
    $unknown = Get-BadgeColors "Unknown"
    $def = @{ Text = "?"; Bg = $unknown.Bg; Fg = $unknown.Fg; Tip = "Kein Git-Repository" }
    if ([string]::IsNullOrWhiteSpace($RepoPath) -or (-not (Test-Path -LiteralPath (Join-Path $RepoPath ".git")))) { return $def }
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) { return $def }
    try {
      $dirtyLines = @(& git -c "safe.directory=$RepoPath" -C $RepoPath status --porcelain=v1 2>$null)
      if ($dirtyLines.Count -gt 0) {
        $c = Get-BadgeColors "Dirty"
        return @{ Text = "*"; Bg = $c.Bg; Fg = $c.Fg; Tip = "Dirty ($($dirtyLines.Count) Aenderung(en))" }
      }
      $countsRaw = (& git -c "safe.directory=$RepoPath" -C $RepoPath rev-list --left-right --count "@{u}...HEAD" 2>$null | Select-Object -First 1)
      if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($countsRaw)) {
        $parts = ($countsRaw.Trim() -split '\s+')
        if ($parts.Count -ge 2) {
          $behind = [int]$parts[0]; $ahead = [int]$parts[1]
          if ($ahead -gt 0 -and $behind -gt 0) { $c = Get-BadgeColors "Push"; return @{ Text = "^$ahead/v$behind"; Bg = $c.Bg; Fg = $c.Fg; Tip = "Ahead $ahead / Behind $behind" } }
          if ($ahead -gt 0) { $c = Get-BadgeColors "Push"; return @{ Text = "^$ahead"; Bg = $c.Bg; Fg = $c.Fg; Tip = "Ahead $ahead Commit(s)" } }
          if ($behind -gt 0) { $c = Get-BadgeColors "Pull"; return @{ Text = "v$behind"; Bg = $c.Bg; Fg = $c.Fg; Tip = "Behind $behind Commit(s)" } }
        }
      }
      $c = Get-BadgeColors "Ok"
      return @{ Text = "OK"; Bg = $c.Bg; Fg = $c.Fg; Tip = "Clean" }
    } catch { return $def }
  }

  function Load-Repos {
    Append-Log -Level "CMD" -Message ("Lade Repositories aus BaseDir: {0}" -f $script:BaseDir)
    $prevSelected = @{}
    foreach ($it in $script:AllRepoItems) { if ($it.IsSelected) { $prevSelected[$it.Name] = $true } }
    $script:AllRepoItems = @()

    $result = Invoke-SyncRunspace -ErrorPrefix "Repo-Laden" -ArgList @($script:BaseDir, $script:EntryScriptPath) -Script {
      param($base, $entryPath)
      . $entryPath
      Get-RepoList -BaseDir $base | ForEach-Object {
        $gitMeta = Get-RepoQuickGitMeta -RepoPath ([string]$_.FullName)
        [PSCustomObject]@{
          Name=[string]$_.Name; FullName=[string]$_.FullName; RepoType=[string]$_.RepoType;
          TargetStatus=("{0} * {1}`n{2}" -f [string]$_.TargetStatus, $gitMeta, [string]$_.Description)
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
      $ri.BadgeText = $gb.Text; $ri.BadgeBg = $gb.Bg; $ri.BadgeFg = $gb.Fg; $ri.BadgeTooltip = ("{0} | Pfad: {1}" -f $gb.Tip, [string]$item.FullName)
      $script:AllRepoItems += $ri; $count++
    }
    Apply-RepoFilter
    Set-Status -Text "*** $count Repos geladen. ***" -Tone "neutral"
    Append-Log -Level "OK" -Message ("{0} Repositories geladen." -f $count)
    Flush-LogQueue
  }

  function Load-History {
    Append-Log -Level "CMD" -Message "Lade Run-History..."
    $result = Invoke-SyncRunspace -ErrorPrefix "Load-History" -ArgList @($script:BaseDir, $script:EntryScriptPath) -Script {
      param($base, $entryPath)
      . $entryPath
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
      try { $logFiles = @(Get-ChildItem -Path $r.Path -Filter "step_*.log" -File -ErrorAction SilentlyContinue); $logNo = $logFiles.Count } catch { }
      $entry = [PSCustomObject]@{
        LogNo = $logNo; RunId = [string]$r.RunId; Path = [string]$r.Path; TimeText = $time
        StatusText = $rt; StatusBg = $stColors.Bg; StatusFg = $stColors.Fg; RatioText = "$($r.Ok)/$($r.Total)"
      }
      $script:Controls.LstHistory.Items.Add($entry) | Out-Null
    }
    if ($script:Controls.ContainsKey("TxtHistoryHint")) { $script:Controls.TxtHistoryHint.Text = "Doppelklick auf Eintrag laedt Details ins Log" }
    Append-Log -Level "OK" -Message ("History geladen ({0} Eintraege)." -f $script:Controls.LstHistory.Items.Count)
    Flush-LogQueue
  }

  function Show-HistoryEntryDetails {
    param($Entry)
    if (-not $Entry -or [string]::IsNullOrWhiteSpace($Entry.Path)) { return }
    Show-LogTab; Clear-Log
    Append-Log -Level "CMD" -Message ("Run-Details: {0} | {1} | Logs={2} | {3}" -f $Entry.RunId, $Entry.TimeText, $Entry.LogNo, $Entry.Path)

    $summaryPath = Join-Path $Entry.Path "summary.json"
    if (Test-Path -LiteralPath $summaryPath) {
      try {
        $items = @(Get-Content -LiteralPath $summaryPath -Raw -Encoding utf8 | ConvertFrom-Json)
        foreach ($it in $items) {
          $lvl = if ([int]$it.ExitCode -eq 0) { "OK" } else { "ERR" }
          Append-Log -Level $lvl -Message ("[{0}] Step={1} Exit={2} Dur={3} Log={4}" -f $it.Repo, $it.Step, $it.ExitCode, $it.Duration, $it.LogPath)
        }
      } catch { Append-Log -Level "WARN" -Message ("summary.json konnte nicht gelesen werden: {0}" -f $_.Exception.Message) }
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
    Start-BgJob -JobLabel "Invoke-Doctor" -ArgList @($script:EntryScriptPath, $script:BaseDir, $script:GameExe, $script:LogQueue) -Script {
      param($ep, $bd, $ge, $q)
      . $ep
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

  function Start-FileRepairCheck {
    Show-LogTab; Clear-Log
    Append-Log -Level "CMD" -Message "Pruefe Datei-Integritaet, Encoding und AST-Syntax..."
    $res = Invoke-FileDiagnosticsAndRepair -TargetFile $script:EntryScriptPath -BaseDir $script:BaseDir -GameExe $script:GameExe -ApplyRepair
    foreach ($fx in $res.Fixes) { Append-Log -Level "OK" -Message "Reparatur: $fx" }
    foreach ($is in $res.Issues) { Append-Log -Level "WARN" -Message "Befund: $is" }
    $msg = "Datei-Check: $($res.Issues.Count) Befund(e), $($res.Fixes.Count) Reparatur(en)"
    Set-Status -Text $msg -Tone $(if ($res.Fixes.Count -gt 0) { "ok" } else { "neutral" })
    Flush-LogQueue
  }

  function Start-UpdateCheck {
    Clear-Log; Set-Status -Text "*** Clone-Check laeuft... ***" -Tone "active"
    Start-BgJob -JobLabel "Update-Check" -ArgList @($script:EntryScriptPath, $script:BaseDir, $script:LogQueue) -Script {
      param($ep, $bd, $q)
      . $ep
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
      Set-Status -Text $summary -Tone "neutral"; Append-Log -Level "INFO" -Message $summary; Flush-LogQueue

      if ($cloneCandidates.Count -gt 0) {
        $listText = ($cloneCandidates | ForEach-Object { " - $_" }) -join "`n"
        if (Confirm-And-Log -Title "Force-Clone ausfuehren" -Text "Fuer $($cloneCandidates.Count) Repository(ies) liegt eine Clone-URL vor:`n`n$listText`n`nJetzt forciert neu klonen?") {
          Start-BgJob -JobLabel "Force-Clone" -ArgList @($script:EntryScriptPath, $script:BaseDir, $cloneCandidates, $script:LogQueue) -Script {
            param($ep, $bd, $names, $q)
            . $ep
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
          Append-Log -Level "INFO" -Message "Force-Clone uebersprungen."; Flush-LogQueue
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
      $script:EntryScriptPath,
      $Action, $script:BaseDir, $script:GameExe, $profile,
      $build, $shaders, $warmAll, $copy, $doPlay, $doGui, $whatIf, $extra, $SelectedRepos, $script:LogQueue
    )

    Start-BgJob -JobLabel "Run-$Action" -ArgList $jobArgs -Script {
      param($ep,$action,$bd,$ge,$profile,$build,$shaders,$warmAll,$copy,$play,$gui,$whatIf,$extra,$repos,$q)
      . $ep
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
  $script:Controls.BtnRepair.Add_Click({ Start-FileRepairCheck })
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
      $restartArgs = @('-NoProfile','-STA','-ExecutionPolicy','Bypass','-File',$script:EntryScriptPath,'-show','-BaseDir',$script:BaseDir,'-GameExe',$script:GameExe)
      if ($script:LightMode) { $restartArgs += '-LightMode' }
      if ($hostExe -and (Test-Path -LiteralPath $script:EntryScriptPath)) {
        try { Start-Process -FilePath $hostExe -ArgumentList $restartArgs | Out-Null }
        catch { Write-SessionLogLine ("[{0}][ERR] Restart fehlgeschlagen: {1}" -f (Get-Date -Format 'HH:mm:ss.fff'), $_.Exception.Message) }
      }
    }
  })

  $script:window.Add_Loaded({
    $ms = Update-DashboardMilestones
    if ($script:window) {
      $script:window.Title = ("*** SchurikATATv2 Show - Session #{0:D4} · {1} ***" -f $script:SessionLogNumber, $script:SessionStamp)
    }
    Append-Log -Level "OK" -Message ("*** SchurikATATv2 Showboard bereit ({0}) | Session #{1:D4} | {2} | Log: {3} ***" -f `
      $(if ($script:LightMode) {'Light'} else {'Dark'}), $script:SessionLogNumber, $script:SessionStamp, $script:SessionLogPath)
    if ($ms) {
      foreach ($it in $ms.Items) {
        Append-Log -Level "CFG" -Message ("Zaehler | {0,-22} : {1} Tage, {2} Std., {3} Min. (seit {4})" -f $it.Label, $it.Days, $it.Hours, $it.Minutes, $it.DateStr)
      }
      Append-Log -Level "INFO" -Message ("Master-Binary : {0}" -f $ms.GameExeInfo)
    }
    Append-Log -Level "INFO" -Message ("Ziel-Ordner   : {0} | Basis-Pfad: {1}" -f $script:DefaultTargetDir, $script:BaseDir)
    Append-Log -Level "INFO" -Message "Workflow      : Repos links anhaken -> Profil & Aktion waehlen -> 'Start' baut, waermt Shader vor und kopiert Artefakte."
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
}

# ============================================================================
# 16. CLI-Einstiegspunkt (nur wenn direkt ausgefuehrt, nicht bei Dot-Sourcing)
# ============================================================================
function Invoke-QuickStart {
  if (-not (Test-Path $script:LogRoot)) { New-Item -ItemType Directory -Force -Path $script:LogRoot | Out-Null }
  Invoke-LogRotation -LogDir $script:LogRootBase
  $repoCount = @((Get-RepoList -BaseDir $BaseDir)).Count
  Show-LauncherHeader -RunId $script:RunId -BaseDir $BaseDir -Profile $BuildProfile -RepoCount $repoCount -GameExe $GameExe
  Write-Channel -Level INFO -Message "Run gestartet: $($script:RunId)"

  $curRepoName      = $RepoName
  $curBaseDir       = $BaseDir
  $curGameExe       = $GameExe
  $curBuildProfile  = $BuildProfile
  $curAction        = $Action
  $curBuildAll      = $BuildAll
  $curShaders       = $Shaders
  $curWarmAll       = $WarmAll
  $curWarm          = $Warm
  $curPlay          = $Play
  $curCopyArtifacts = $CopyArtifacts
  $curUltima        = [bool]$UltimaRefresh
  $curGui           = [bool]$LaunchGui
  $curClone         = [bool]$ForceClone
  $curNoBuild       = [bool]$NoBuild
  $curExtraArgs     = @($ExtraArgs)

  if ($RepeatLast) {
    $last = Get-LastInvocation
    if (-not $last) {
      Warn "Kein last-run.json gefunden unter $($script:LastRunFile) - starte normal."
    } else {
      Info "Wiederhole letzten Run: $($last.RunId) vom $($last.Timestamp)"
      $p = $last.Params
      if ($p.RepoName)     { $curRepoName = $p.RepoName }
      if ($null -ne $p.BaseDir) { $curBaseDir = $p.BaseDir }
      if ($null -ne $p.GameExe) { $curGameExe = $p.GameExe }
      if ($null -ne $p.BuildProfile) { $curBuildProfile = $p.BuildProfile }
      foreach ($k in 'Action','BuildAll','Shaders','WarmAll','Warm','Play','CopyArtifacts') {
        if ($p.PSObject.Properties.Name -contains $k) { Set-Variable -Name ("cur" + $k) -Value $p.$k }
      }
      foreach ($sw in 'UltimaRefresh','LaunchGui','ForceClone','NoBuild') {
        if ($p.PSObject.Properties.Name -contains $sw) {
          Set-Variable -Name ("cur" + ($sw -replace '^UltimaRefresh$','Ultima' -replace '^LaunchGui$','Gui' -replace '^ForceClone$','Clone')) -Value ([bool]$p.$sw)
        }
      }
      if ($p.PSObject.Properties.Name -contains "ExtraArgs") { $curExtraArgs = @($p.ExtraArgs) }
    }
  }

  Save-Invocation -Params @{
    RepoName = $curRepoName; BaseDir = $curBaseDir; GameExe = $curGameExe; BuildProfile = $curBuildProfile
    Action = $curAction; BuildAll = $curBuildAll; Shaders = $curShaders; WarmAll = $curWarmAll
    Warm = $curWarm; Play = $curPlay; CopyArtifacts = $curCopyArtifacts
    UltimaRefresh = $curUltima; LaunchGui = $curGui; ForceClone = $curClone; NoBuild = $curNoBuild
    ExtraArgs = @($curExtraArgs)
  }

  if ($curUltima) {
    Invoke-UltimaRefresh -BaseDir $curBaseDir -GameExe $curGameExe -BuildProfile $curBuildProfile `
      -EnvVars $EnvVars -ForceClone:$curClone -WhatIf:$WhatIf
    Finish-RunWithSummary -Title "QUICKSTART-SUMMARY" -ToastPrefix "Ultima Refresh"
    return
  }

  $isDoctorMode = [bool]$Doctor
  $isLintMode   = [bool]$Lint

  if ($Menu -or ([string]::IsNullOrWhiteSpace($curRepoName) -and -not $isDoctorMode -and -not $isLintMode)) {
    Invoke-InteractiveMenu -BaseDir $curBaseDir -GameExe $curGameExe -WhatIf:$WhatIf
    Flush-SessionLog
    return
  }

  $mode = Resolve-RunnerAction -Action $curAction -LaunchGui $curGui -Play $curPlay

  Invoke-RepoRunner -RepoName $curRepoName -BaseDir $curBaseDir -GameExe $curGameExe `
    -BuildAll $curBuildAll -Shaders $curShaders -WarmAll $curWarmAll -Warm $curWarm `
    -Play $mode.Play -CopyArtifacts $curCopyArtifacts -BuildProfile $curBuildProfile `
    -ForceClone:$curClone -LaunchGui:$mode.Gui -NoBuild:$curNoBuild `
    -EnvVars $EnvVars -ExtraArgs $curExtraArgs `
    -MandyNvidia:$MandyNvidia -MandyAdapter $MandyAdapter `
    -XclShaderPackage $XclShaderPackage -XclPrecompilePipelines:$XclPrecompilePipelines `
    -DarnerDirect:$DarnerDirect -DarnerAdapter $DarnerAdapter `
    -FoxhoundAdapter $FoxhoundAdapter -WhatIf:$WhatIf

  Show-SessionInterimStats -Label "XMAS-ZWISCHENSTAND" -CurrentRepo $curRepoName -RepoIndex 1 -RepoTotal 1
  Finish-RunWithSummary -Title "QUICKSTART-SUMMARY" -ToastPrefix "Run"
}

if ($MyInvocation.InvocationName -ne '.') {
  $script:RunId       = Get-Date -Format "yyyyMMdd_HHmm"
  $script:LogRootBase = Join-Path $script:DefaultBaseDir "_logs"
  $script:LogRoot     = Join-Path $script:LogRootBase $script:RunId
  $script:LastRunFile = Join-Path $script:LogRootBase "last-run.json"

  Write-DebugTrace -Area "BOOT" -Message ("Starte SchurikATATv2 | Params: show={0}, launch={1}, DebugMode={2}, Repair={3}, RepairFiles={4}" -f `
    [bool]$show, [bool]$launch, [bool]$DebugMode, [bool]$Repair, [bool]$RepairFiles)

  if ($Repair -or $RepairFiles) {
    $repRes = Invoke-FileDiagnosticsAndRepair -TargetFile $script:EntryScriptPath -BaseDir $BaseDir -GameExe $GameExe -ApplyRepair
    if (-not $show -and -not $launch -and -not $Doctor -and -not $Lint -and [string]::IsNullOrWhiteSpace($RepoName) -and -not $Menu -and -not $UltimaRefresh -and -not $RepeatLast) {
      exit $(if ($repRes.Issues.Count -gt 0) { 1 } else { 0 })
    }
  }

  if ($show -or $launch) {
    Invoke-ShowDashboard -BaseDir $BaseDir -GameExe $GameExe -LightMode:$LightMode -DebugMode:$script:DebugEnabled
    exit 0
  }

  $exitCode = 0
  if ($Lint -and -not (Invoke-ScriptLint -ScriptPath $script:EntryScriptPath)) { $exitCode = 1 }

  if ($Doctor) {
    $result = Invoke-Doctor -BaseDir $BaseDir -GameExe $GameExe -LogRoot $script:LogRootBase
    if (-not $result.Ok) { $exitCode = 1 }
    exit $exitCode
  }

  Invoke-QuickStart
  if (@($script:StepResults | Where-Object { $_.ExitCode -ne 0 }).Count -gt 0) { $exitCode = 1 }
  exit $exitCode
}
