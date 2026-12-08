# ============================================================
#  PC Controller - Auto-Start Setup & Diagnostic Tool
# ============================================================
$ErrorActionPreference = "Stop"

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
if ([string]::IsNullOrEmpty($scriptDir)) {
    $scriptDir = "C:\PC_Controller"
}

Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "       PC CONTROLLER - AUTO-START CONFIGURATION" -ForegroundColor Cyan
Write-Host "============================================================" -ForegroundColor Cyan
Write-Host "Target Directory: $scriptDir" -ForegroundColor Gray

# 1. Verify required files exist
$vbsPath = Join-Path $scriptDir "silent_start.vbs"
$pythonwPath = Join-Path $scriptDir "venv\Scripts\pythonw.exe"
$controllerPath = Join-Path $scriptDir "Controller.pyw"

if (-not (Test-Path $vbsPath)) {
    Write-Host "[ERROR] silent_start.vbs not found at: $vbsPath" -ForegroundColor Red
    exit 1
}
if (-not (Test-Path $controllerPath)) {
    Write-Host "[ERROR] Controller.pyw not found at: $controllerPath" -ForegroundColor Red
    exit 1
}
if (-not (Test-Path $pythonwPath)) {
    Write-Host "[WARN] Virtual environment pythonw.exe not found. Will use system pythonw." -ForegroundColor Yellow
}

# 2. Setup Startup folder shortcut
$startupDir = [Environment]::GetFolderPath("Startup")
$shortcutPath = Join-Path $startupDir "PC Controller.lnk"
$oldShortcutPath = Join-Path $startupDir "Controller.pyw.lnk"

# Remove old/confusing shortcut if exists
if (Test-Path $oldShortcutPath) {
    Remove-Item -Path $oldShortcutPath -Force -ErrorAction SilentlyContinue
    Write-Host "[OK] Removed obsolete shortcut: Controller.pyw.lnk" -ForegroundColor Green
}

# Create fresh clean shortcut
$WshShell = New-Object -ComObject WScript.Shell
$Shortcut = $WshShell.CreateShortcut($shortcutPath)
$Shortcut.TargetPath = "wscript.exe"
$Shortcut.Arguments = '"' + $vbsPath + '"'
$Shortcut.WorkingDirectory = $scriptDir
$Shortcut.WindowStyle = 7
$Shortcut.Description = "PC Controller Background Service"
$Shortcut.Save()
Write-Host "[OK] Created Startup shortcut: $shortcutPath" -ForegroundColor Green

# 3. Fix Windows Task Manager StartupApproved registry entries
$saKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder"
if (Test-Path $saKey) {
    $enabledBytes = [byte[]](2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    Set-ItemProperty -Path $saKey -Name "PC Controller.lnk" -Value $enabledBytes -Type Binary -Force -ErrorAction SilentlyContinue
    Remove-ItemProperty -Path $saKey -Name "Controller.pyw.lnk" -ErrorAction SilentlyContinue
    Write-Host "[OK] Windows StartupApproved registry set to ENABLED" -ForegroundColor Green
}

# 4. Verify startup status in Windows
Write-Host ""
Write-Host "--- Verification Summary ---" -ForegroundColor Cyan
Write-Host "Startup Folder : $startupDir" -ForegroundColor Gray
Write-Host ('Shortcut       : PC Controller.lnk -> wscript.exe "' + $vbsPath + '"') -ForegroundColor Gray
$regVal = (Get-ItemProperty -Path $saKey -ErrorAction SilentlyContinue)."PC Controller.lnk"
if ($regVal -and $regVal[0] -eq 2) {
    Write-Host "Status in Windows: ENABLED (Will auto-start on logon)" -ForegroundColor Green
} else {
    Write-Host "Status in Windows: Registered in Startup folder" -ForegroundColor Green
}

Write-Host ""
Write-Host "[SUCCESS] PC Controller is configured to auto-start when you log into Windows." -ForegroundColor Green
Write-Host "Note: If your PC has a Windows password/PIN, it starts immediately upon login." -ForegroundColor Yellow
