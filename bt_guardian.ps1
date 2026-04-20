<#
.SYNOPSIS
    Background watchdog that pins GPU-heavy processes to Cores 1-15,
    keeping Core 0 free for Bluetooth interrupt handling.

.DESCRIPTION
    Monitors running processes every few seconds. When it detects a known
    GPU-heavy process (games, renderers, etc.), it sets that process's CPU
    affinity to Cores 1-15 (skipping Core 0).
    
    This is an OPTIONAL extra layer on top of fix_interrupts.ps1.
    The registry-based interrupt pinning is the primary fix.

.PARAMETER PollInterval
    Seconds between each scan. Default: 5

.PARAMETER Verbose
    If specified, prints activity to the console in addition to the log file.

.EXAMPLE
    .\bt_guardian.ps1
    .\bt_guardian.ps1 -PollInterval 3
#>

param(
    [int]$PollInterval = 5
)

# ── Configuration ──────────────────────────────────────────────────────────────

# Affinity mask: Cores 1-15 (all except Core 0)
# Binary: 1111111111111110 = 0xFFFE = 65534
$AFFINITY_MASK = [IntPtr]0xFFFE

# Known GPU-heavy process names (without .exe)
# Add/remove entries as needed
$GPU_HEAVY_PROCESSES = @(
    # ── Games ──
    "Paladins"
    "PaladinsEAC"           # Paladins EAC launcher
    "FortniteClient-Win64-Shipping"
    "VALORANT-Win64-Shipping"
    "VALORANT"
    "cs2"
    "csgo"
    "Overwatch"
    "r5apex"                # Apex Legends
    "GTA5"
    "RDR2"
    "eldenring"
    "Cyberpunk2077"
    "HogwartsLegacy"
    "bg3"                   # Baldur's Gate 3
    "Destiny2"
    "RocketLeague"
    "PUBG"
    "dota2"
    "LeagueClient"
    "League of Legends"
    "Minecraft.Windows"
    
    # ── Rendering / Creative ──
    "Resolve"               # DaVinci Resolve
    "Adobe Premiere Pro"
    "AfterFX"               # After Effects
    "blender"
    "obs64"                 # OBS Studio
    "HandBrake"
    "ffmpeg"
    
    # ── Benchmarks ──  
    "FurMark"
    "Heaven"                # Unigine Heaven
    "superposition"         # Unigine Superposition
    "3DMark"
)

# Patterns to catch unlisted games/engines
$GPU_HEAVY_PATTERNS = @(
    "*Unreal*"
    "*Unity*"
    "*UE4*"
    "*UE5*"
    "*-Win64-Shipping*"     # Common Unreal Engine pattern
    "*-Win64-Test*"
)

# ── State ──────────────────────────────────────────────────────────────────────

$logFile = Join-Path $PSScriptRoot "bt_guardian.log"
$pinnedPids = @{}  # Track PIDs we've already pinned to avoid redundant work

# ── Functions ──────────────────────────────────────────────────────────────────

function Write-Log {
    param([string]$Message, [string]$Level = "INFO")
    
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $logLine = "[$timestamp] [$Level] $Message"
    
    # Append to log file
    Add-Content -Path $logFile -Value $logLine -ErrorAction SilentlyContinue
    
    # Console output
    $color = switch ($Level) {
        "INFO"  { "White" }
        "PIN"   { "Green" }
        "WARN"  { "Yellow" }
        "ERROR" { "Red" }
        default { "Gray" }
    }
    Write-Host $logLine -ForegroundColor $color
}

function Test-IsGpuHeavy {
    param([System.Diagnostics.Process]$Process)
    
    $name = $Process.ProcessName
    
    # Exact match against known list
    if ($name -in $GPU_HEAVY_PROCESSES) { return $true }
    
    # Pattern match
    foreach ($pattern in $GPU_HEAVY_PATTERNS) {
        if ($name -like $pattern) { return $true }
    }
    
    return $false
}

function Set-ProcessAffinityCore1to15 {
    param([System.Diagnostics.Process]$Process)
    
    try {
        $oldAffinity = $Process.ProcessorAffinity.ToInt64()
        
        # Only pin if it's currently using Core 0 (bit 0 set)
        if (($oldAffinity -band 1) -eq 0) {
            # Already off Core 0, skip
            return $false
        }
        
        $Process.ProcessorAffinity = $AFFINITY_MASK
        $newAffinity = $Process.ProcessorAffinity.ToInt64()
        
        Write-Log "Pinned [$($Process.ProcessName)] PID=$($Process.Id) → Cores 1-15 (0x$($newAffinity.ToString('X4')))" -Level "PIN"
        return $true
    }
    catch [System.ComponentModel.Win32Exception] {
        # Access denied — process may be protected (anti-cheat, etc.)
        Write-Log "Access denied pinning [$($Process.ProcessName)] PID=$($Process.Id) — may need higher privileges or anti-cheat is blocking" -Level "WARN"
        return $false
    }
    catch {
        Write-Log "Error pinning [$($Process.ProcessName)] PID=$($Process.Id): $_" -Level "ERROR"
        return $false
    }
}

# ── Main Loop ──────────────────────────────────────────────────────────────────

Write-Host ""
Write-Host "  ╔══════════════════════════════════════════════════════╗" -ForegroundColor Cyan
Write-Host "  ║           BT Guardian — Process Watchdog            ║" -ForegroundColor Cyan
Write-Host "  ║   Keeping Core 0 free for Bluetooth interrupts      ║" -ForegroundColor Cyan
Write-Host "  ╚══════════════════════════════════════════════════════╝" -ForegroundColor Cyan
Write-Host ""

Write-Log "BT Guardian started. Poll interval: ${PollInterval}s. Log: $logFile"
Write-Log "Monitoring for GPU-heavy processes ($($GPU_HEAVY_PROCESSES.Count) known + $($GPU_HEAVY_PATTERNS.Count) patterns)"
Write-Log "Press Ctrl+C to stop."
Write-Host ""

try {
    while ($true) {
        # Clean up stale PIDs from our tracking table
        $stalePids = @()
        foreach ($procId in $pinnedPids.Keys) {
            try {
                $proc = Get-Process -Id $procId -ErrorAction Stop
            } catch {
                $stalePids += $procId
            }
        }
        foreach ($procId in $stalePids) {
            $pinnedPids.Remove($procId)
        }
        
        # Scan all processes
        $processes = Get-Process -ErrorAction SilentlyContinue
        foreach ($proc in $processes) {
            # Skip if we already pinned this PID
            if ($pinnedPids.ContainsKey($proc.Id)) { continue }
            
            # Check if it's a GPU-heavy process
            if (Test-IsGpuHeavy -Process $proc) {
                $pinned = Set-ProcessAffinityCore1to15 -Process $proc
                # Track it regardless of success (to avoid spamming retries)
                $pinnedPids[$proc.Id] = $true
            }
        }
        
        Start-Sleep -Seconds $PollInterval
    }
}
finally {
    Write-Log "BT Guardian stopped."
}
