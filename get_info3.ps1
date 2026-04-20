<#
.SYNOPSIS
    Diagnostic script — shows current interrupt affinity settings
    for your Bluetooth USB controller and NVIDIA GPU.

.DESCRIPTION
    Auto-detects devices and displays their current interrupt management
    configuration. Run after fix_interrupts.ps1 + reboot to verify settings.

.EXAMPLE
    .\get_info3.ps1
#>

function Show-InterruptInfo {
    param([string]$InstanceId, [string]$Label)

    Write-Host "=== $Label ===" -ForegroundColor Cyan
    Write-Host "  Device: $InstanceId" -ForegroundColor DarkGray

    $regBase = "HKLM:\SYSTEM\CurrentControlSet\Enum"
    $intPath = "$regBase\$InstanceId\Device Parameters\Interrupt Management"

    if (-not (Test-Path $intPath)) {
        Write-Host "  No Interrupt Management key found" -ForegroundColor Yellow
        return
    }

    Get-ChildItem $intPath -Recurse -ErrorAction SilentlyContinue | ForEach-Object {
        Write-Host "  Key: $($_.PSChildName)" -ForegroundColor White
        $props = Get-ItemProperty $_.PSPath
        $props.PSObject.Properties | ForEach-Object {
            if ($_.Name -notlike 'PS*') {
                $val = $_.Value
                if ($val -is [byte[]]) {
                    $hex = ($val | ForEach-Object { $_.ToString("X2") }) -join " "
                    Write-Host "    $($_.Name) = [BINARY] $hex" -ForegroundColor Gray
                } else {
                    Write-Host "    $($_.Name) = $val" -ForegroundColor Gray
                }
            }
        }
    }
    Write-Host ""
}

# ── Auto-detect devices ──

Write-Host ""
Write-Host "  ╔══════════════════════════════════════════════════════╗" -ForegroundColor Cyan
Write-Host "  ║       BT Mouse Fix — Diagnostics                   ║" -ForegroundColor Cyan
Write-Host "  ╚══════════════════════════════════════════════════════╝" -ForegroundColor Cyan
Write-Host ""

# CPU info
$cpu = Get-CimInstance -ClassName Win32_Processor
Write-Host "CPU: $($cpu.Name)" -ForegroundColor White
Write-Host "Cores: $($cpu.NumberOfCores) physical, $($cpu.NumberOfLogicalProcessors) logical" -ForegroundColor White
Write-Host ""

# Find BT xHCI controller
$btXhci = $null
$btDevices = Get-PnpDevice -Class Bluetooth -ErrorAction SilentlyContinue |
    Where-Object { $_.InstanceId -like 'USB\*' -and $_.Status -eq 'OK' }
if ($btDevices) {
    $btDevice = $btDevices | Select-Object -First 1
    Write-Host "BT Adapter: $($btDevice.FriendlyName)" -ForegroundColor White
    $rootHubProp = Get-PnpDeviceProperty -InstanceId $btDevice.InstanceId -KeyName DEVPKEY_Device_Parent -ErrorAction SilentlyContinue
    if ($rootHubProp) {
        $xhciProp = Get-PnpDeviceProperty -InstanceId $rootHubProp.Data -KeyName DEVPKEY_Device_Parent -ErrorAction SilentlyContinue
        if ($xhciProp) { $btXhci = $xhciProp.Data }
    }
} else {
    Write-Host "BT Adapter: NOT FOUND" -ForegroundColor Red
}
Write-Host ""

# Find NVIDIA GPU
$gpuInstance = $null
$gpuDevices = Get-PnpDevice -Class Display -ErrorAction SilentlyContinue |
    Where-Object { $_.InstanceId -like 'PCI\VEN_10DE*' -and $_.Status -eq 'OK' }
if ($gpuDevices) {
    $gpu = $gpuDevices | Select-Object -First 1
    $gpuInstance = $gpu.InstanceId
    Write-Host "GPU: $($gpu.FriendlyName)" -ForegroundColor White
} else {
    Write-Host "GPU: No NVIDIA GPU found" -ForegroundColor Yellow
}
Write-Host ""

# Show interrupt info
if ($btXhci)     { Show-InterruptInfo -InstanceId $btXhci -Label "BT xHCI Controller" }
if ($gpuInstance) { Show-InterruptInfo -InstanceId $gpuInstance -Label "NVIDIA GPU" }

# Verdict
Write-Host "── Status ──" -ForegroundColor DarkCyan
if ($btXhci) {
    $btAffinityPath = "HKLM:\SYSTEM\CurrentControlSet\Enum\$btXhci\Device Parameters\Interrupt Management\Affinity Policy"
    if (Test-Path $btAffinityPath) {
        $props = Get-ItemProperty $btAffinityPath -ErrorAction SilentlyContinue
        if ($props.DevicePolicy -eq 4) {
            Write-Host "  BT xHCI: ✅ Interrupt affinity is SET (fix applied)" -ForegroundColor Green
        } else {
            Write-Host "  BT xHCI: ⚠️  Affinity policy key exists but DevicePolicy != 4" -ForegroundColor Yellow
        }
    } else {
        Write-Host "  BT xHCI: ❌ No affinity policy (fix NOT applied)" -ForegroundColor Red
    }
}
if ($gpuInstance) {
    $gpuAffinityPath = "HKLM:\SYSTEM\CurrentControlSet\Enum\$gpuInstance\Device Parameters\Interrupt Management\Affinity Policy"
    if (Test-Path $gpuAffinityPath) {
        $props = Get-ItemProperty $gpuAffinityPath -ErrorAction SilentlyContinue
        if ($props.DevicePolicy -eq 4) {
            Write-Host "  GPU:     ✅ Interrupt affinity is SET (fix applied)" -ForegroundColor Green
        } else {
            Write-Host "  GPU:     ⚠️  Affinity policy key exists but DevicePolicy != 4" -ForegroundColor Yellow
        }
    } else {
        Write-Host "  GPU:     ❌ No affinity policy (fix NOT applied)" -ForegroundColor Red
    }
}
Write-Host ""
