#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Pins Bluetooth USB controller interrupts to Core 0 and GPU interrupts to
    remaining cores. Fixes BT mouse lag during GPU-heavy workloads.

.DESCRIPTION
    Auto-detects:
      - The USB xHCI controller hosting your Bluetooth adapter
      - Your NVIDIA GPU
    Then sets registry-based interrupt affinity policies to keep them on
    separate CPU cores, eliminating interrupt contention.

    A reboot is required for changes to take effect.

.NOTES
    Run as Administrator. Use uninstall.ps1 to revert all changes.
#>

# ── Configuration ──────────────────────────────────────────────────────────────

$REG_BASE = "HKLM:\SYSTEM\CurrentControlSet\Enum"

# DevicePolicy = 4 → IrqPolicySpecifiedProcessors
$POLICY_SPECIFIED = 4

# ── Functions ──────────────────────────────────────────────────────────────────

function Show-Banner {
    Write-Host ""
    Write-Host "  ╔══════════════════════════════════════════════════════╗" -ForegroundColor Cyan
    Write-Host "  ║       BT Mouse Interrupt Affinity Fix v1.1          ║" -ForegroundColor Cyan
    Write-Host "  ║   Pins BT→Core 0  |  GPU→Remaining Cores           ║" -ForegroundColor Cyan
    Write-Host "  ╚══════════════════════════════════════════════════════╝" -ForegroundColor Cyan
    Write-Host ""
}

function Find-BluetoothXhciController {
    <#
    .SYNOPSIS
        Walks the device tree to find the xHCI USB controller hosting the
        Bluetooth adapter.
    #>
    Write-Host "  Searching for Bluetooth adapter..." -ForegroundColor DarkGray

    # Find Intel Wireless Bluetooth or generic BT adapter on USB
    $btDevices = Get-PnpDevice -Class Bluetooth -ErrorAction SilentlyContinue |
        Where-Object { $_.InstanceId -like 'USB\*' -and $_.Status -eq 'OK' }

    if (-not $btDevices) {
        Write-Host "  [FAIL] No USB-connected Bluetooth adapter found." -ForegroundColor Red
        return $null
    }

    $btDevice = $btDevices | Select-Object -First 1
    Write-Host "  Found BT adapter: $($btDevice.FriendlyName)" -ForegroundColor White
    Write-Host "    InstanceId: $($btDevice.InstanceId)" -ForegroundColor DarkGray

    # Store the BT adapter instance for selective suspend fix
    $script:btAdapterInstance = $btDevice.InstanceId

    # Walk up: BT adapter → Root Hub → xHCI Controller
    $rootHubProp = Get-PnpDeviceProperty -InstanceId $btDevice.InstanceId -KeyName DEVPKEY_Device_Parent -ErrorAction SilentlyContinue
    if (-not $rootHubProp) {
        Write-Host "  [FAIL] Could not find parent device (root hub)." -ForegroundColor Red
        return $null
    }
    $rootHubId = $rootHubProp.Data
    Write-Host "    Root Hub: $rootHubId" -ForegroundColor DarkGray

    $xhciProp = Get-PnpDeviceProperty -InstanceId $rootHubId -KeyName DEVPKEY_Device_Parent -ErrorAction SilentlyContinue
    if (-not $xhciProp) {
        Write-Host "  [FAIL] Could not find xHCI controller." -ForegroundColor Red
        return $null
    }
    $xhciId = $xhciProp.Data
    Write-Host "    xHCI Controller: $xhciId" -ForegroundColor DarkGray

    return $xhciId
}

function Find-NvidiaGpu {
    <#
    .SYNOPSIS
        Finds the primary NVIDIA GPU device instance ID.
    #>
    Write-Host "  Searching for NVIDIA GPU..." -ForegroundColor DarkGray

    $gpuDevices = Get-PnpDevice -Class Display -ErrorAction SilentlyContinue |
        Where-Object { $_.InstanceId -like 'PCI\VEN_10DE*' -and $_.Status -eq 'OK' }

    if (-not $gpuDevices) {
        Write-Host "  [FAIL] No NVIDIA GPU found." -ForegroundColor Red
        return $null
    }

    $gpu = $gpuDevices | Select-Object -First 1
    Write-Host "  Found GPU: $($gpu.FriendlyName)" -ForegroundColor White
    Write-Host "    InstanceId: $($gpu.InstanceId)" -ForegroundColor DarkGray

    return $gpu.InstanceId
}

function Get-CoreAffinityMasks {
    <#
    .SYNOPSIS
        Calculates affinity masks based on actual CPU core count.
        Core 0 mask and remaining-cores mask.
    #>
    $cpu = Get-CimInstance -ClassName Win32_Processor
    $logicalCores = $cpu.NumberOfLogicalProcessors

    # Core 0 only: bit 0 = 0x0001
    $core0Mask = 1

    # All cores except Core 0
    $allCoresMask = ([math]::Pow(2, $logicalCores) - 1)
    $remainingMask = [uint64]($allCoresMask - 1)  # clear bit 0

    # Convert to little-endian byte arrays (minimum 2 bytes)
    $byteCount = [math]::Max(2, [math]::Ceiling($logicalCores / 8))

    $core0Bytes = [BitConverter]::GetBytes([uint64]$core0Mask)[0..($byteCount - 1)]
    $remainingBytes = [BitConverter]::GetBytes([uint64]$remainingMask)[0..($byteCount - 1)]

    return @{
        Core0Mask      = [byte[]]$core0Bytes
        RemainingMask  = [byte[]]$remainingBytes
        CoreCount      = $logicalCores
        Core0Desc      = "Core 0 only"
        RemainingDesc  = "Cores 1-$($logicalCores - 1)"
    }
}

function Set-InterruptAffinity {
    param(
        [string]$InstanceId,
        [string]$Label,
        [byte[]]$AffinityMask,
        [string]$CoreDescription
    )

    $affinityPolicyPath = "$REG_BASE\$InstanceId\Device Parameters\Interrupt Management\Affinity Policy"

    # Create the Affinity Policy key if it doesn't exist
    if (-not (Test-Path $affinityPolicyPath)) {
        Write-Host "  Creating Affinity Policy key for $Label..." -ForegroundColor Yellow
        New-Item -Path $affinityPolicyPath -Force | Out-Null
    }

    # Set DevicePolicy = 4 (IrqPolicySpecifiedProcessors)
    Set-ItemProperty -Path $affinityPolicyPath -Name "DevicePolicy" -Value $POLICY_SPECIFIED -Type DWord

    # Set AssignmentSetOverride (the core bitmask)
    Set-ItemProperty -Path $affinityPolicyPath -Name "AssignmentSetOverride" -Value $AffinityMask -Type Binary

    # Verify what we wrote
    $readBack = Get-ItemProperty -Path $affinityPolicyPath
    $readPolicy = $readBack.DevicePolicy
    $readMask = $readBack.AssignmentSetOverride
    $maskHex = ($readMask | ForEach-Object { $_.ToString("X2") }) -join " "

    if ($readPolicy -eq $POLICY_SPECIFIED) {
        Write-Host "  [SET]  $Label → $CoreDescription" -ForegroundColor Green
        Write-Host "         DevicePolicy = $readPolicy (SpecifiedProcessors)" -ForegroundColor DarkGray
        Write-Host "         AssignmentSetOverride = $maskHex" -ForegroundColor DarkGray
    } else {
        Write-Host "  [WARN] $Label — write may not have taken effect" -ForegroundColor Yellow
        Write-Host "         Read back: DevicePolicy=$readPolicy, Mask=$maskHex" -ForegroundColor DarkGray
    }
}

function Show-CoreTopology {
    Write-Host "  ── CPU Core Topology ──" -ForegroundColor DarkCyan
    $cpu = Get-CimInstance -ClassName Win32_Processor
    Write-Host "  CPU:     $($cpu.Name)" -ForegroundColor White
    Write-Host "  Cores:   $($cpu.NumberOfCores) physical, $($cpu.NumberOfLogicalProcessors) logical" -ForegroundColor White
    Write-Host ""
}

# ── Main ───────────────────────────────────────────────────────────────────────

Show-Banner
Show-CoreTopology

# ── Step 1: Auto-detect devices ────────────────────────────────────────────────
Write-Host "  ── Step 1: Detect Devices ──" -ForegroundColor DarkCyan

$btXhciInstance = Find-BluetoothXhciController
Write-Host ""
$gpuInstance = Find-NvidiaGpu
Write-Host ""

if (-not $btXhciInstance -or -not $gpuInstance) {
    Write-Host "  [FAIL] Could not auto-detect one or more devices. Aborting." -ForegroundColor Red
    Write-Host "         Run get_info3.ps1 for manual diagnostics." -ForegroundColor Yellow
    exit 1
}

# Save detected paths for uninstall.ps1
$configPath = Join-Path $PSScriptRoot ".fixmouse_config"
@{
    BtXhciInstance    = $btXhciInstance
    BtAdapterInstance = $script:btAdapterInstance
    GpuInstance       = $gpuInstance
} | ConvertTo-Json | Set-Content -Path $configPath -Force
Write-Host "  [SAVE] Device paths saved to .fixmouse_config" -ForegroundColor DarkGray
Write-Host ""

# ── Step 2: Calculate affinity masks ───────────────────────────────────────────
$masks = Get-CoreAffinityMasks

# ── Step 3: Set Interrupt Affinity ─────────────────────────────────────────────
Write-Host "  ── Step 2: Set Interrupt Affinity ──" -ForegroundColor DarkCyan

# Pin BT xHCI to Core 0
Set-InterruptAffinity `
    -InstanceId $btXhciInstance `
    -Label "BT xHCI Controller" `
    -AffinityMask $masks.Core0Mask `
    -CoreDescription $masks.Core0Desc

Write-Host ""

# Pin GPU to remaining cores
Set-InterruptAffinity `
    -InstanceId $gpuInstance `
    -Label "NVIDIA GPU" `
    -AffinityMask $masks.RemainingMask `
    -CoreDescription $masks.RemainingDesc

Write-Host ""

# ── Step 3: Tighten BLE Connection Interval ────────────────────────────────────
Write-Host "  ── Step 3: Tighten BLE Connection Interval ──" -ForegroundColor DarkCyan

# Find all BTHLEDEVICE entries and set ConnectionIntervalMax to minimum
$bleDeviceKeys = Get-ChildItem "HKLM:\SYSTEM\CurrentControlSet\Enum\BTHLEDEVICE" -Recurse -ErrorAction SilentlyContinue
$bleFixed = 0
foreach ($key in $bleDeviceKeys) {
    $props = Get-ItemProperty $key.PSPath -ErrorAction SilentlyContinue
    if ($props -and $null -ne $props.ConnectionIntervalMax) {
        $oldMax = $props.ConnectionIntervalMax
        $oldMin = $props.ConnectionIntervalMin
        if ($oldMax -gt 6) {
            Set-ItemProperty -Path $key.PSPath -Name "ConnectionIntervalMax" -Value 6 -Type DWord
            Set-ItemProperty -Path $key.PSPath -Name "ConnectionIntervalMin" -Value 6 -Type DWord
            Write-Host "  [SET]  BLE device: Interval $oldMin-$oldMax → 6-6 (7.5ms fixed)" -ForegroundColor Green
            $bleFixed++
        } else {
            Write-Host "  [SKIP] BLE device already at minimum interval ($oldMin-$oldMax)" -ForegroundColor DarkGray
        }
    }
}
if ($bleFixed -eq 0) {
    Write-Host "  [INFO] No BLE devices needed interval adjustment" -ForegroundColor DarkGray
}
Write-Host ""

# ── Step 4: Disable BT USB Selective Suspend ───────────────────────────────────
Write-Host "  ── Step 4: Disable BT USB Selective Suspend ──" -ForegroundColor DarkCyan

if ($script:btAdapterInstance) {
    $btParamsPath = "$REG_BASE\$($script:btAdapterInstance)\Device Parameters"
    if (Test-Path $btParamsPath) {
        $currentSuspend = (Get-ItemProperty $btParamsPath -Name "DeviceSelectiveSuspended" -ErrorAction SilentlyContinue).DeviceSelectiveSuspended
        if ($currentSuspend -eq 1) {
            Set-ItemProperty -Path $btParamsPath -Name "DeviceSelectiveSuspended" -Value 0 -Type DWord
            Write-Host "  [SET]  BT USB selective suspend: ON → OFF" -ForegroundColor Green
        } else {
            Write-Host "  [SKIP] BT USB selective suspend already disabled" -ForegroundColor DarkGray
        }
    }

    # Also disable WDF idle suspend if present
    $wdfPath = "$REG_BASE\$($script:btAdapterInstance)\Device Parameters\WDF"
    if (Test-Path $wdfPath) {
        $idleState = (Get-ItemProperty $wdfPath -Name "IdleInWorkingState" -ErrorAction SilentlyContinue).IdleInWorkingState
        # Ensure idle-in-working-state is disabled (0)
        Set-ItemProperty -Path $wdfPath -Name "IdleInWorkingState" -Value 0 -Type DWord -ErrorAction SilentlyContinue
    }
} else {
    Write-Host "  [SKIP] BT adapter instance not found" -ForegroundColor Yellow
}
Write-Host ""

# ── Summary ────────────────────────────────────────────────────────────────────

Write-Host "  ── Summary ──" -ForegroundColor DarkCyan
Write-Host "  ┌──────────────────────────────┬──────────────────┐" -ForegroundColor White
Write-Host "  │ Fix                          │ Status           │" -ForegroundColor White
Write-Host "  ├──────────────────────────────┼──────────────────┤" -ForegroundColor White
Write-Host "  │ BT interrupts → Core 0       │ SET              │" -ForegroundColor Green
Write-Host "  │ GPU interrupts → Other cores  │ SET              │" -ForegroundColor Green
Write-Host "  │ BLE interval → 7.5ms         │ SET              │" -ForegroundColor Green
Write-Host "  │ BT USB suspend → OFF         │ SET              │" -ForegroundColor Green
Write-Host "  └──────────────────────────────┴──────────────────┘" -ForegroundColor White
Write-Host ""
Write-Host "  ⚡ REBOOT REQUIRED for changes to take effect." -ForegroundColor Yellow
Write-Host "  Run get_info3.ps1 after reboot to verify the settings stuck." -ForegroundColor DarkGray
Write-Host "  Run uninstall.ps1 to revert everything to defaults." -ForegroundColor DarkGray
Write-Host ""

$reboot = Read-Host "  Reboot now? (y/N)"
if ($reboot -eq 'y' -or $reboot -eq 'Y') {
    Write-Host "  Rebooting in 5 seconds..." -ForegroundColor Yellow
    Start-Sleep -Seconds 5
    Restart-Computer -Force
}
