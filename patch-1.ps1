<#
.SYNOPSIS
    SchurikATAT Hotfix 1 (v3) — Idempotenter Fallback + Logging-Fix.
.NOTES
    Einbinden NACH core.ps1 (Launcher/Show tun das bereits).
    Haertet Normalize-LogLevel, Write-Channel, Flush-SessionLog und Append-Log.
#>

# --- 0. Invoke-Step nur definieren, wenn es fehlt --------------------------
if (-not (Get-Command Invoke-Step -ErrorAction SilentlyContinue)) {
    function global:Invoke-Step {
        [CmdletBinding()]
        param(
            [Parameter(Mandatory)][string]$Name,
            [Parameter(Mandatory)][string]$Cmd,
            [string]$WorkingDir = (Get-Location).Path,
            [hashtable]$EnvVars = @{},
            [int]$TimeoutSec = 0
        )
        $sw = [System.Diagnostics.Stopwatch]::StartNew()
        $logDir = if ($script:LogRoot) { $script:LogRoot } elseif ($script:LogRootBase) { Join-Path $script:LogRootBase $script:RunId } else { $env:TEMP }
        if (-not (Test-Path -LiteralPath $logDir)) { New-Item -ItemType Directory -Force -Path $logDir | Out-Null }
        $logPath = Join-Path $logDir ("step_{0}_{1}.log" -f ($Name -replace '[^\w\-\.]', '_'), $script:RunId)
        try { Write-Channel -Level STEP -Message ("[{0}] {1}" -f $Name, $Cmd) } catch { }
        $prevEnv = @{}; $applied = @(); $exit = 1
        try {
            foreach ($k in $EnvVars.Keys) {
                $prevEnv[$k] = [Environment]::GetEnvironmentVariable($k)
                [Environment]::SetEnvironmentVariable($k, [string]$EnvVars[$k])
                $applied += $k
            }
            Push-Location -LiteralPath $WorkingDir
            try {
                $global:LASTEXITCODE = 0
                & ([scriptblock]::Create($Cmd)) 2>&1 | ForEach-Object {
                    $line = "$_"
                    try { Add-Content -LiteralPath $logPath -Value $line -Encoding utf8 -ErrorAction SilentlyContinue } catch { }
                    try { Write-Channel -Level HOST -Message $line } catch { }
                }
                $exit = if ($null -ne $global:LASTEXITCODE) { [int]$global:LASTEXITCODE } else { 0 }
            } finally { Pop-Location }
        } catch {
            try { Write-Channel -Level ERR -Message ("[{0}] Exception: {1}" -f $Name, $_.Exception.Message) } catch { }
            $exit = 1
        } finally {
            foreach ($k in $applied) { try { [Environment]::SetEnvironmentVariable($k, $prevEnv[$k]) } catch { } }
            $sw.Stop()
        }
        try { Add-StepResult -Repo $script:CurrentRepo -Step $Name -ExitCode $exit -Duration $sw.Elapsed -LogPath $logPath } catch { }
        return $exit
    }
    try { Write-Channel -Level OK -Message "patch-1.ps1: Fallback-Invoke-Step definiert (core.ps1 hatte keins)." } catch { }
}

# --- 1. Defensive DefaultTargetDir-Absicherung -----------------------------
if (-not $script:DefaultTargetDir) {
    $candidate = if ($script:DefaultGameExe) { Split-Path -Parent $script:DefaultGameExe } else { $null }
    if ($candidate -and (Test-Path -LiteralPath $candidate)) { $script:DefaultTargetDir = $candidate }
    elseif (Test-Path -LiteralPath "C:\gamemode\CTA6xboxV1021") { $script:DefaultTargetDir = "C:\gamemode\CTA6xboxV1021" }
    else { $script:DefaultTargetDir = $null }
}

# --- 2. Logging-Fix (Level-Normalisierung, Kanal, Queue & Datei-Flush) -----
if (-not $script:SessionLogBuffer) {
    $script:SessionLogBuffer = New-Object System.Collections.Generic.List[string]
}

function script:Resolve-EffectiveLogRoot {
    if ($script:LogRoot -and -not [string]::IsNullOrWhiteSpace([string]$script:LogRoot)) {
        return [string]$script:LogRoot
    }
    $base = if ($script:LogRootBase -and -not [string]::IsNullOrWhiteSpace([string]$script:LogRootBase)) {
        [string]$script:LogRootBase
    } elseif ($script:DefaultBaseDir) {
        Join-Path $script:DefaultBaseDir "_logs"
    } else {
        Join-Path ([System.IO.Path]::GetTempPath()) "SchurikATAT\_logs"
    }
    $rid = if ($script:RunId -and -not [string]::IsNullOrWhiteSpace([string]$script:RunId)) {
        [string]$script:RunId
    } else {
        Get-Date -Format "yyyyMMdd_HHmm"
    }
    return (Join-Path $base $rid)
}

function global:Normalize-LogLevel {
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

function global:Write-Channel {
    param(
        [string]$Level = "INFO",
        [string]$Message = ""
    )
    $rawLevel  = if ([string]::IsNullOrWhiteSpace($Level)) { "INFO" } else { $Level.Trim().ToUpperInvariant() }
    $normLevel = Normalize-LogLevel -Level $rawLevel
    $ts        = Get-Date -Format "HH:mm:ss"
    $msgText   = [string]$Message
    $line      = "[$ts][$rawLevel] $msgText"

    try {
        if (-not $script:SessionLogBuffer) {
            $script:SessionLogBuffer = New-Object System.Collections.Generic.List[string]
        }
        $script:SessionLogBuffer.Add($line) | Out-Null
    } catch { }

    if ($script:OnLog) {
        try { & $script:OnLog $rawLevel $msgText } catch { }
    }

    switch ($normLevel) {
        "INFO"     { Write-Host "INFO: $msgText" -ForegroundColor Cyan }
        "WARN"     { Write-Host "WARN: $msgText" -ForegroundColor DarkYellow }
        "HOST"     { Write-Host $msgText }
        "ERR"      { Write-Host "ERR:  $msgText" -ForegroundColor Red }
        "PROGRESS" { }
        "CHECK"    { Write-Host $msgText }
        default    { Write-Host "$normLevel`: $msgText" }
    }
}

function global:Info($m) { Write-Channel -Level "INFO" -Message $m }
function global:Warn($m) { Write-Channel -Level "WARN" -Message $m }
function global:Step($m) { Write-Channel -Level "STEP" -Message $m }

function global:Flush-SessionLog {
    try {
        $dir = Resolve-EffectiveLogRoot
        if (-not (Test-Path -LiteralPath $dir)) {
            New-Item -ItemType Directory -Force -Path $dir | Out-Null
        }
        $path = Join-Path $dir "session.log"
        if ($script:SessionLogBuffer -and $script:SessionLogBuffer.Count -gt 0) {
            @($script:SessionLogBuffer) | Out-File -FilePath $path -Encoding utf8 -Append -Force
            $script:SessionLogBuffer.Clear()
        }
    } catch { }
}

if (Get-Command Append-Log -ErrorAction SilentlyContinue) {
    $script:_OrigAppendLog = (Get-Command Append-Log).ScriptBlock
    function global:Append-Log {
        param([string]$Level, [string]$Message)
        $lvl = if ([string]::IsNullOrWhiteSpace($Level)) { "INFO" } else { $Level.Trim().ToUpperInvariant() }
        $msg = [string]$Message
        if ($script:LogQueue) {
            $script:LogQueue.Enqueue(("{0}|{1}|{2}" -f (Get-Date -Format 'HH:mm:ss.fff'), $lvl, $msg))
        } elseif ($script:_OrigAppendLog) {
            & $script:_OrigAppendLog $lvl $msg
        }
        try {
            if (-not $script:SessionLogBuffer) {
                $script:SessionLogBuffer = New-Object System.Collections.Generic.List[string]
            }
            $script:SessionLogBuffer.Add(("[{0}][{1}] {2}" -f (Get-Date -Format 'HH:mm:ss'), $lvl, $msg)) | Out-Null
        } catch { }
    }
}

try { Write-Channel -Level "OK" -Message "patch-1.ps1: Logging-Fix aktiv." } catch { }