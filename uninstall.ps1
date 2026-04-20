#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Reverts all changes made by fix_interrupts.ps1 and install.ps1.

.DESCRIPTION
    - Removes interrupt affinity registry keys for BT xHCI and GPU
    - Unregisters the BT_Guardian scheduled task
    - Kills any running bt_guardian.ps1 processes
    - Restores Windows default interrupt routing (any core)

.NOTES
    Run as Administrator. Reboot required for interrupt affinity revert.
#>

# ── Configuration ──────────────────────────────────────────────────────────────

$REG_BASE  = "HKLM:\SYSTEM\CurrentControlSet\Enum"
$TASK_NAME = "BT_Guardian"

# Try to load saved device paths from fix_interrupts.ps1
$configPath = Join-Path $PSScriptRoot ".fixmouse_config"

if (Test-Path $configPath) {
    $config = Get-Content $configPath -Raw | ConvertFrom-Json
    $BT_XHCI_INSTANCE    = $config.BtXhciInstance
    $BT_ADAPTER_INSTANCE = $config.BtAdapterInstance
    $GPU_INSTANCE        = $config.GpuInstance
    Write-Host "  Loaded device paths from .fixmouse_config" -ForegroundColor DarkGray
} else {
    # Auto-detect if no config file
    Write-Host "  No .fixmouse_config found — auto-detecting devices..." -ForegroundColor Yellow

    # Find BT adapter and xHCI controller
    $btDevices = Get-PnpDevice -Class Bluetooth -ErrorAction SilentlyContinue |
        Where-Object { $_.InstanceId -like 'USB\*' -and $_.Status -eq 'OK' }
    if ($btDevices) {
        $btDevice = $btDevices | Select-Object -First 1
        $BT_ADAPTER_INSTANCE = $btDevice.InstanceId
        $rootHubProp = Get-PnpDeviceProperty -InstanceId $btDevice.InstanceId -KeyName DEVPKEY_Device_Parent -ErrorAction SilentlyContinue
        if ($rootHubProp) {
            $xhciProp = Get-PnpDeviceProperty -InstanceId $rootHubProp.Data -KeyName DEVPKEY_Device_Parent -ErrorAction SilentlyContinue
            if ($xhciProp) { $BT_XHCI_INSTANCE = $xhciProp.Data }
        }
    }

    # Find NVIDIA GPU
    $gpuDevices = Get-PnpDevice -Class Display -ErrorAction SilentlyContinue |
        Where-Object { $_.InstanceId -like 'PCI\VEN_10DE*' -and $_.Status -eq 'OK' }
    if ($gpuDevices) {
        $GPU_INSTANCE = ($gpuDevices | Select-Object -First 1).InstanceId
    }
}

# ── Functions ──────────────────────────────────────────────────────────────────

function Remove-AffinityPolicy {
    param([string]$InstanceId, [string]$Label)

    if (-not $InstanceId) {
        Write-Host "  [SKIP]     $Label — device not found" -ForegroundColor DarkGray
        return
    }

    $affinityPolicyPath = "$REG_BASE\$InstanceId\Device Parameters\Interrupt Management\Affinity Policy"

    if (Test-Path $affinityPolicyPath) {
        # Read current values before removing
        $props = Get-ItemProperty $affinityPolicyPath -ErrorAction SilentlyContinue
        $policy = $props.DevicePolicy
        $mask = $props.AssignmentSetOverride
        if ($mask) {
            $maskHex = ($mask | ForEach-Object { $_.ToString("X2") }) -join " "
        } else {
            $maskHex = "(none)"
        }

        # Remove the custom affinity values (keep the key itself)
        Remove-ItemProperty -Path $affinityPolicyPath -Name "DevicePolicy" -ErrorAction SilentlyContinue
        Remove-ItemProperty -Path $affinityPolicyPath -Name "AssignmentSetOverride" -ErrorAction SilentlyContinue

        Write-Host "  [REVERTED] $Label" -ForegroundColor Green
        Write-Host "             Was: DevicePolicy=$policy, Mask=$maskHex" -ForegroundColor DarkGray
        Write-Host "             Now: Default (Windows chooses any core)" -ForegroundColor DarkGray
    } else {
        Write-Host "  [SKIP]     $Label — no affinity policy found (already default)" -ForegroundColor DarkGray
    }
}

# ── Main ───────────────────────────────────────────────────────────────────────

Write-Host ""
Write-Host "  ╔══════════════════════════════════════════════════════╗" -ForegroundColor Cyan
Write-Host "  ║       BT Mouse Fix — Uninstaller                    ║" -ForegroundColor Cyan
Write-Host "  ║   Reverts all changes to Windows defaults           ║" -ForegroundColor Cyan
Write-Host "  ╚══════════════════════════════════════════════════════╝" -ForegroundColor Cyan
Write-Host ""

# ── Step 1: Kill running guardian processes ────────────────────────────────────

Write-Host "  ── Step 1: Stop BT Guardian ──" -ForegroundColor DarkCyan

$guardianProcs = Get-Process -Name "powershell", "pwsh" -ErrorAction SilentlyContinue | Where-Object {
    try {
        $cmdLine = (Get-CimInstance Win32_Process -Filter "ProcessId = $($_.Id)" -ErrorAction SilentlyContinue).CommandLine
        $cmdLine -like "*bt_guardian*"
    } catch { $false }
}

if ($guardianProcs) {
    foreach ($proc in $guardianProcs) {
        Write-Host "  [KILL]  Stopping bt_guardian.ps1 (PID $($proc.Id))" -ForegroundColor Yellow
        Stop-Process -Id $proc.Id -Force -ErrorAction SilentlyContinue
    }
} else {
    Write-Host "  [SKIP]  No running bt_guardian.ps1 found" -ForegroundColor DarkGray
}
Write-Host ""

# ── Step 2: Remove scheduled task ─────────────────────────────────────────────

Write-Host "  ── Step 2: Remove Scheduled Task ──" -ForegroundColor DarkCyan

$task = Get-ScheduledTask -TaskName $TASK_NAME -ErrorAction SilentlyContinue
if ($task) {
    Unregister-ScheduledTask -TaskName $TASK_NAME -Confirm:$false
    Write-Host "  [REMOVED] Scheduled task '$TASK_NAME'" -ForegroundColor Green
} else {
    Write-Host "  [SKIP]    No '$TASK_NAME' scheduled task found" -ForegroundColor DarkGray
}
Write-Host ""

# ── Step 3: Revert interrupt affinity ──────────────────────────────────────────

Write-Host "  ── Step 3: Revert Interrupt Affinity ──" -ForegroundColor DarkCyan

Remove-AffinityPolicy -InstanceId $BT_XHCI_INSTANCE -Label "BT xHCI Controller"
Remove-AffinityPolicy -InstanceId $GPU_INSTANCE      -Label "NVIDIA GPU"
Write-Host ""

# ── Step 4: Revert BLE Connection Intervals ───────────────────────────────────

Write-Host "  ── Step 4: Revert BLE Connection Intervals ──" -ForegroundColor DarkCyan

$bleDeviceKeys = Get-ChildItem "HKLM:\SYSTEM\CurrentControlSet\Enum\BTHLEDEVICE" -Recurse -ErrorAction SilentlyContinue
$bleReverted = 0
foreach ($key in $bleDeviceKeys) {
    $props = Get-ItemProperty $key.PSPath -ErrorAction SilentlyContinue
    if ($props -and $null -ne $props.ConnectionIntervalMax -and $props.ConnectionIntervalMax -eq 6) {
        # Restore default: min=6, max=12
        Set-ItemProperty -Path $key.PSPath -Name "ConnectionIntervalMax" -Value 12 -Type DWord
        Set-ItemProperty -Path $key.PSPath -Name "ConnectionIntervalMin" -Value 6 -Type DWord
        Write-Host "  [REVERTED] BLE device interval: 6-6 → 6-12 (default)" -ForegroundColor Green
        $bleReverted++
    }
}
if ($bleReverted -eq 0) {
    Write-Host "  [SKIP]     BLE intervals already at default" -ForegroundColor DarkGray
}
Write-Host ""

# ── Step 5: Re-enable BT USB Selective Suspend ─────────────────────────────────

Write-Host "  ── Step 5: Re-enable BT USB Selective Suspend ──" -ForegroundColor DarkCyan

if ($BT_ADAPTER_INSTANCE) {
    $btParamsPath = "$REG_BASE\$BT_ADAPTER_INSTANCE\Device Parameters"
    if (Test-Path $btParamsPath) {
        $currentSuspend = (Get-ItemProperty $btParamsPath -Name "DeviceSelectiveSuspended" -ErrorAction SilentlyContinue).DeviceSelectiveSuspended
        if ($currentSuspend -eq 0) {
            Set-ItemProperty -Path $btParamsPath -Name "DeviceSelectiveSuspended" -Value 1 -Type DWord
            Write-Host "  [REVERTED] BT USB selective suspend: OFF → ON (default)" -ForegroundColor Green
        } else {
            Write-Host "  [SKIP]     BT USB selective suspend already at default" -ForegroundColor DarkGray
        }
    }
} else {
    Write-Host "  [SKIP]     BT adapter instance not found" -ForegroundColor DarkGray
}
Write-Host ""

# Clean up config file
if (Test-Path $configPath) {
    Remove-Item $configPath -Force
    Write-Host "  [CLEAN]   Removed .fixmouse_config" -ForegroundColor DarkGray
}

# ── Summary ────────────────────────────────────────────────────────────────────

Write-Host ""
Write-Host "  ── Summary ──" -ForegroundColor DarkCyan
Write-Host "  ┌───────────────────────────────┬──────────────────┐" -ForegroundColor White
Write-Host "  │ Component                      │ Status           │" -ForegroundColor White
Write-Host "  ├───────────────────────────────┼──────────────────┤" -ForegroundColor White
Write-Host "  │ BT xHCI interrupt affinity     │ Reverted         │" -ForegroundColor Green
Write-Host "  │ GPU interrupt affinity          │ Reverted         │" -ForegroundColor Green
Write-Host "  │ BLE connection interval         │ Reverted         │" -ForegroundColor Green
Write-Host "  │ BT USB selective suspend        │ Reverted         │" -ForegroundColor Green
Write-Host "  │ BT Guardian process             │ Stopped          │" -ForegroundColor Green
Write-Host "  │ BT Guardian scheduled task      │ Removed          │" -ForegroundColor Green
Write-Host "  └───────────────────────────────┴──────────────────┘" -ForegroundColor White
Write-Host ""
Write-Host "  ⚡ REBOOT REQUIRED for interrupt affinity changes to take effect." -ForegroundColor Yellow
Write-Host "  After reboot, Windows will route interrupts to any core (default)." -ForegroundColor DarkGray
Write-Host ""

$reboot = Read-Host "  Reboot now? (y/N)"
if ($reboot -eq 'y' -or $reboot -eq 'Y') {
    Write-Host "  Rebooting in 5 seconds..." -ForegroundColor Yellow
    Start-Sleep -Seconds 5
    Restart-Computer -Force
}
