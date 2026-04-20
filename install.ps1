#Requires -RunAsAdministrator
<#
.SYNOPSIS
    Registers bt_guardian.ps1 as a Windows Scheduled Task that auto-starts at login.

.DESCRIPTION
    Creates a scheduled task named "BT_Guardian" that launches bt_guardian.ps1
    in a hidden PowerShell window at user logon. The task runs with highest 
    privileges and works on battery power.

.NOTES
    Run as Administrator. Use uninstall.ps1 to remove the task.
#>

# ── Configuration ──────────────────────────────────────────────────────────────

$TASK_NAME        = "BT_Guardian"
$TASK_DESCRIPTION = "Monitors GPU-heavy processes and pins them to Cores 1-15, keeping Core 0 free for Bluetooth interrupt handling."
$GUARDIAN_SCRIPT  = Join-Path $PSScriptRoot "bt_guardian.ps1"

# ── Main ───────────────────────────────────────────────────────────────────────

Write-Host ""
Write-Host "  ╔══════════════════════════════════════════════════════╗" -ForegroundColor Cyan
Write-Host "  ║       BT Guardian — Scheduled Task Installer        ║" -ForegroundColor Cyan
Write-Host "  ╚══════════════════════════════════════════════════════╝" -ForegroundColor Cyan
Write-Host ""

# Verify the guardian script exists
if (-not (Test-Path $GUARDIAN_SCRIPT)) {
    Write-Host "  [FAIL] bt_guardian.ps1 not found at:" -ForegroundColor Red
    Write-Host "         $GUARDIAN_SCRIPT" -ForegroundColor DarkGray
    Write-Host "         Make sure install.ps1 and bt_guardian.ps1 are in the same folder." -ForegroundColor Yellow
    exit 1
}

Write-Host "  Guardian script: $GUARDIAN_SCRIPT" -ForegroundColor DarkGray

# Remove existing task if present (clean reinstall)
$existingTask = Get-ScheduledTask -TaskName $TASK_NAME -ErrorAction SilentlyContinue
if ($existingTask) {
    Write-Host "  [INFO] Removing existing '$TASK_NAME' task..." -ForegroundColor Yellow
    Unregister-ScheduledTask -TaskName $TASK_NAME -Confirm:$false
}

# Build the scheduled task
$action = New-ScheduledTaskAction `
    -Execute "powershell.exe" `
    -Argument "-WindowStyle Hidden -ExecutionPolicy Bypass -NonInteractive -File `"$GUARDIAN_SCRIPT`""

$trigger = New-ScheduledTaskTrigger -AtLogOn -User $env:USERNAME

$settings = New-ScheduledTaskSettingsSet `
    -AllowStartIfOnBatteries `
    -DontStopIfGoingOnBatteries `
    -DontStopOnIdleEnd `
    -ExecutionTimeLimit ([TimeSpan]::Zero) `
    -RestartCount 3 `
    -RestartInterval (New-TimeSpan -Minutes 1)

$principal = New-ScheduledTaskPrincipal `
    -UserId $env:USERNAME `
    -LogonType Interactive `
    -RunLevel Highest

# Register the task
Register-ScheduledTask `
    -TaskName $TASK_NAME `
    -Description $TASK_DESCRIPTION `
    -Action $action `
    -Trigger $trigger `
    -Settings $settings `
    -Principal $principal | Out-Null

# Verify registration
$task = Get-ScheduledTask -TaskName $TASK_NAME -ErrorAction SilentlyContinue
if ($task) {
    Write-Host ""
    Write-Host "  [OK]   Scheduled task '$TASK_NAME' registered successfully!" -ForegroundColor Green
    Write-Host "         Trigger:  At logon ($env:USERNAME)" -ForegroundColor DarkGray
    Write-Host "         Action:   powershell.exe → bt_guardian.ps1" -ForegroundColor DarkGray
    Write-Host "         Run as:   Highest privileges" -ForegroundColor DarkGray
    Write-Host ""
    
    $startNow = Read-Host "  Start the guardian now? (y/N)"
    if ($startNow -eq 'y' -or $startNow -eq 'Y') {
        Start-ScheduledTask -TaskName $TASK_NAME
        Write-Host "  [OK]   Guardian started!" -ForegroundColor Green
    }
} else {
    Write-Host "  [FAIL] Task registration failed." -ForegroundColor Red
    exit 1
}

Write-Host ""
Write-Host "  The guardian will now auto-start at every login." -ForegroundColor White
Write-Host "  Run uninstall.ps1 to remove it." -ForegroundColor DarkGray
Write-Host ""
