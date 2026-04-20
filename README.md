# 🖱️ FixMouse — Bluetooth Mouse Lag Fix

Fixes Bluetooth mouse lag/stutter that occurs when your GPU is under load (gaming, rendering, etc.) on Windows laptops.

Originally made for the **Attack Shark R5 Ultra** over Bluetooth, but works for **any Bluetooth mouse** experiencing lag during GPU-heavy tasks.

## The Problem

1. You boot up → mouse works perfectly
2. Launch a game → mouse becomes laggy/stuttery
3. Close the game → mouse immediately returns to normal
4. Trackpad works fine the entire time

This happens because your GPU and Bluetooth USB controller fight over the **same CPU core** for interrupt processing. When the GPU floods a core with thousands of interrupts per second, your mouse's Bluetooth updates get stuck in a queue.

```
Before (DEFAULT):
GPU interrupts ──┐
                  ├──→ Same CPU Core → BT waits → LAG
BT interrupts  ──┘

After (FIXED):
GPU interrupts ──→ Cores 1+
BT interrupts  ──→ Core 0 (dedicated) → NO LAG
```

## Quick Start

### 1. Apply the fix (one time, requires admin + reboot)

```powershell
# Right-click PowerShell → Run as Administrator
powershell -ExecutionPolicy Bypass -File .\fix_interrupts.ps1
```

The script will:
- Auto-detect your Bluetooth USB controller and NVIDIA GPU
- Pin BT interrupts to Core 0
- Pin GPU interrupts to all other cores
- Ask to reboot

**That's it.** The fix persists across reboots. You never need to run it again.

### 2. Verify it worked

After rebooting:

```powershell
powershell -ExecutionPolicy Bypass -File .\get_info3.ps1
```

You should see:
```
BT xHCI: ✅ Interrupt affinity is SET (fix applied)
GPU:     ✅ Interrupt affinity is SET (fix applied)
```

## Files

| File | What it does | Admin? | Reboot? |
|------|-------------|--------|---------|
| `fix_interrupts.ps1` | **Main fix.** Auto-detects devices, pins interrupts to separate cores | Yes | Yes |
| `bt_guardian.ps1` | Optional. Background process that also keeps game threads off Core 0 | No | No |
| `install.ps1` | Registers `bt_guardian` as a startup task | Yes | No |
| `uninstall.ps1` | Reverts ALL changes back to Windows defaults | Yes | Yes |
| `get_info3.ps1` | Diagnostics — shows current interrupt affinity settings | No | No |

## Do I Need bt_guardian.ps1?

**Probably not.** `fix_interrupts.ps1` alone fixes the problem for most people.

`bt_guardian.ps1` is an optional extra layer that also forces game *threads* (not just GPU interrupts) off Core 0. Only use it if you still have issues after the main fix.

## Uninstall

Reverts everything back to Windows defaults:

```powershell
# Run as Administrator
powershell -ExecutionPolicy Bypass -File .\uninstall.ps1
```

Then reboot.

## Requirements

- Windows 10/11
- Bluetooth mouse connected via USB Bluetooth adapter (not standalone BLE)
- NVIDIA GPU
- PowerShell 5.1+ (built into Windows)
- Administrator privileges

## How It Works

Every hardware device communicates with the CPU via **interrupts** — small signals that say "process my data." Windows assigns interrupts to CPU cores, but by default it doesn't isolate them. When a GPU sends thousands of interrupts per second during gaming, it can monopolize a CPU core, starving other devices (like your Bluetooth controller) on that same core.

This tool uses Windows' built-in **interrupt affinity policy** (via registry keys) to force the GPU and Bluetooth controller onto separate CPU cores. This is a standard Windows feature — no custom drivers, no kernel modifications.

The trackpad isn't affected because it uses a dedicated I²C/SPI bus wired directly to the CPU, bypassing USB entirely.

## Adding Games to bt_guardian.ps1

If you use the optional watchdog, edit the `$GPU_HEAVY_PROCESSES` array:

```powershell
$GPU_HEAVY_PROCESSES = @(
    "Paladins"
    "YourGameHere"    # ← process name from Task Manager
)
```

## Troubleshooting

**Fix didn't help?**
- The bottleneck may be in your WiFi/BT combo chip's firmware. Try using ethernet instead of WiFi while gaming (they share the same radio).
- Consider getting a 2.4GHz USB dongle for your mouse — they bypass Bluetooth entirely.

**Script errors out?**
- Make sure you're running as Administrator
- Make sure you have a USB-based Bluetooth adapter (not a standalone BLE chip)

**Anti-cheat blocks bt_guardian?**
- Some anti-cheat software (EAC, Vanguard) blocks process affinity changes. The registry-based interrupt fix (`fix_interrupts.ps1`) works independently and can't be blocked.

## License

MIT — do whatever you want with it.
