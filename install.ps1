# ============================================================
#  One-Line Setup Installer
# ============================================================

$ErrorActionPreference = "Stop"
$ProgressPreference = "SilentlyContinue"

try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
}
catch {}

# --- Configuration ---
$REPO_URL = "https://github.com/Romjan2000/PC_Controller_2.0"
$INSTALL_DIR = "$env:USERPROFILE\AppServer"
$LEGACY_DIRS = @(
    "$env:USERPROFILE\PC_Controller"
)
$SHORTCUT_NAME = "App Launcher.lnk"
$LEGACY_SHORTCUTS = @(
    "PC Controller.lnk",
    "Controller.pyw.lnk",
    "App Launcher.lnk"
)
$CLOUDFLARED_URL = "https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-windows-amd64.exe"
$ORIGINAL_DIR = (Get-Location).Path

# --- UI Helpers (Pure ASCII source for universal PowerShell encoding safety) ---
$BOX_TL = [char]0x2554
$BOX_TR = [char]0x2557
$BOX_BL = [char]0x255A
$BOX_BR = [char]0x255D
$BOX_H  = ([string][char]0x2550) * 59
$BOX_V  = [char]0x2551

$SBOX_TL = [char]0x250C
$SBOX_TR = [char]0x2510
$SBOX_BL = [char]0x2514
$SBOX_BR = [char]0x2518
$SBOX_H  = ([string][char]0x2500) * 61
$SBOX_V  = [char]0x2502

$SYM_OK  = [char]0x2713
$SYM_ERR = [char]0x2717

function Write-Color($text, $color = "White") {
    Write-Host $text -ForegroundColor $color
}

function Write-Banner {
    try { Clear-Host } catch {}
    Write-Color ""
    Write-Color "  $BOX_TL$BOX_H$BOX_TR" "Cyan"
    Write-Color "  $BOX_V                                                           $BOX_V" "Cyan"
    Write-Color "  $BOX_V                      SETUP INSTALLER                      $BOX_V" "Cyan"
    Write-Color "  $BOX_V                                                           $BOX_V" "Cyan"
    Write-Color "  $BOX_BL$BOX_H$BOX_BR" "Cyan"
    Write-Color ""
}

function Write-Step($step, $text) {
    Write-Color "  [$step] $text" "Yellow"
}

function Write-Success($text) {
    Write-Color "  [$SYM_OK] $text" "Green"
}

function Write-Failure($text) {
    Write-Color "  [$SYM_ERR] $text" "Red"
}

function Write-Info($text) {
    Write-Color "  [i] $text" "Gray"
}

# --- Cleanup & Process Helpers ---
function Get-ConfiguredPorts($dirs) {
    $ports = @(1010)
    foreach ($dir in $dirs) {
        $envFile = Join-Path $dir ".env"
        if (Test-Path -LiteralPath $envFile) {
            try {
                foreach ($line in (Get-Content -LiteralPath $envFile -ErrorAction SilentlyContinue)) {
                    if ($line -match "^\s*PORT\s*=\s*(\d+)\s*$") {
                        $p = [int]$Matches[1]
                        if ($ports -notcontains $p) { $ports += $p }
                    }
                }
            }
            catch {}
        }
    }
    return $ports
}

function Stop-ExistingProcesses($dirs) {
    $targetDirs = @($dirs | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    $ports = Get-ConfiguredPorts $targetDirs
    $pidsToStop = New-Object System.Collections.Generic.HashSet[int]

    # 1. Match processes whose binary path lives inside any install directory
    $allProcs = Get-Process -ErrorAction SilentlyContinue
    foreach ($proc in $allProcs) {
        if ($proc.Id -eq $PID) { continue }
        $pPath = $null
        try { $pPath = $proc.Path } catch {}
        if ($pPath) {
            foreach ($dir in $targetDirs) {
                if ($pPath.StartsWith($dir, [System.StringComparison]::OrdinalIgnoreCase)) {
                    [void]$pidsToStop.Add($proc.Id)
                }
            }
        }
    }

    # 2. Match command lines via CIM/WMI when available (catches system pythonw/wscript/cloudflared)
    try {
        $cimProcs = Get-CimInstance Win32_Process -ErrorAction Stop | Where-Object {
            $_.Name -in @("python.exe", "pythonw.exe", "cloudflared.exe", "ngrok.exe", "wscript.exe", "cscript.exe", "cmd.exe")
        }
        foreach ($cp in $cimProcs) {
            if ([int]$cp.ProcessId -eq $PID) { continue }
            $cmd = [string]$cp.CommandLine
            if ([string]::IsNullOrEmpty($cmd)) { continue }

            foreach ($dir in $targetDirs) {
                if ($cmd.IndexOf($dir, [System.StringComparison]::OrdinalIgnoreCase) -ge 0) {
                    [void]$pidsToStop.Add([int]$cp.ProcessId)
                }
            }

            if ($cmd -match "Controller\.pyw|silent_start\.vbs|input_blocker\.py") {
                [void]$pidsToStop.Add([int]$cp.ProcessId)
            }

            if ($cp.Name -in @("cloudflared.exe", "ngrok.exe")) {
                foreach ($port in $ports) {
                    if ($cmd -match "localhost:$port\b|127\.0\.0\.1:$port\b|\bhttp\s+$port\b") {
                        [void]$pidsToStop.Add([int]$cp.ProcessId)
                    }
                }
            }
        }
    }
    catch {}

    # 3. Match any python/pythonw process listening on the service port via netstat
    try {
        $oldEAP = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        $netstatLines = netstat -ano 2>$null
        $ErrorActionPreference = $oldEAP

        foreach ($port in $ports) {
            foreach ($line in $netstatLines) {
                if ($line -match "[:\.]$port\s+.*LISTENING\s+(\d+)\s*$") {
                    $listenPid = [int]$Matches[1]
                    if ($listenPid -gt 0 -and $listenPid -ne $PID) {
                        $owner = Get-Process -Id $listenPid -ErrorAction SilentlyContinue
                        if ($owner -and $owner.ProcessName -in @("python", "pythonw")) {
                            [void]$pidsToStop.Add($listenPid)
                        }
                    }
                }
            }
        }
    }
    catch {}

    if ($pidsToStop.Count -gt 0) {
        $oldEAP = $ErrorActionPreference
        $ErrorActionPreference = "Continue"
        foreach ($targetPid in $pidsToStop) {
            try { taskkill.exe /F /T /PID $targetPid 2>$null | Out-Null } catch {}
            try { Stop-Process -Id $targetPid -Force -ErrorAction SilentlyContinue } catch {}
        }
        $ErrorActionPreference = $oldEAP
        Start-Sleep -Milliseconds 1000
    }
}

function Remove-FolderSafe($targetPath) {
    if (-not (Test-Path -LiteralPath $targetPath)) { return }

    for ($attempt = 1; $attempt -le 6; $attempt++) {
        try {
            Get-ChildItem -LiteralPath $targetPath -Recurse -Force -ErrorAction SilentlyContinue | ForEach-Object {
                try { $_.Attributes = [System.IO.FileAttributes]::Normal } catch {}
            }

            $oldEAP = $ErrorActionPreference
            $ErrorActionPreference = "Continue"
            cmd.exe /c "rmdir /s /q `"$targetPath`"" 2>$null | Out-Null
            $ErrorActionPreference = $oldEAP

            if (Test-Path -LiteralPath $targetPath) {
                Remove-Item -LiteralPath $targetPath -Recurse -Force -ErrorAction Stop
            }
        }
        catch {}

        if (-not (Test-Path -LiteralPath $targetPath)) { return }

        # Re-stop any respawned process on retry
        Stop-ExistingProcesses @($targetPath)
        Start-Sleep -Milliseconds (500 * $attempt)
    }

    if (Test-Path -LiteralPath $targetPath) {
        throw "Unable to clean directory '$targetPath'. Close any open programs using this folder and retry."
    }
}

function Remove-OldShortcuts {
    $desktopDir = [Environment]::GetFolderPath("Desktop")
    $startupDir = [Environment]::GetFolderPath("Startup")
    $saKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder"

    foreach ($name in $LEGACY_SHORTCUTS) {
        foreach ($folder in @($desktopDir, $startupDir)) {
            if ($folder) {
                $lnk = Join-Path $folder $name
                if (Test-Path -LiteralPath $lnk) {
                    Remove-Item -LiteralPath $lnk -Force -ErrorAction SilentlyContinue
                }
            }
        }
        if (Test-Path $saKey) {
            Remove-ItemProperty -Path $saKey -Name $name -ErrorAction SilentlyContinue
        }
    }
}

function Resolve-PythonExecutable {
    $candidates = @("python")
    $localPyDir = Join-Path $env:LOCALAPPDATA "Programs\Python"
    if (Test-Path -LiteralPath $localPyDir) {
        $found = Get-ChildItem -Path (Join-Path $localPyDir "Python*\python.exe") -ErrorAction SilentlyContinue |
            Sort-Object FullName -Descending |
            Select-Object -ExpandProperty FullName
        if ($found) { $candidates += $found }
    }

    $oldEAP = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    try {
        foreach ($cmd in $candidates) {
            try {
                $verOut = & $cmd --version 2>&1 | Out-String
                if ($LASTEXITCODE -eq 0 -and $verOut -match "Python\s+(\d+)\.(\d+)") {
                    $major = [int]$Matches[1]
                    $minor = [int]$Matches[2]
                    if (($major -gt 3) -or ($major -eq 3 -and $minor -ge 8)) {
                        return @{
                            Exe     = $cmd
                            Version = "$major.$minor"
                        }
                    }
                }
            }
            catch {}
        }
    }
    finally {
        $ErrorActionPreference = $oldEAP
    }
    return $null
}

function Invoke-DownloadWithRetry($uri, $outFile, $maxRetries = 3) {
    for ($i = 1; $i -le $maxRetries; $i++) {
        try {
            if (Test-Path -LiteralPath $outFile) {
                Remove-Item -LiteralPath $outFile -Force -ErrorAction SilentlyContinue
            }
            Invoke-WebRequest -Uri $uri -OutFile $outFile -UseBasicParsing -TimeoutSec 120
            if (Test-Path -LiteralPath $outFile) { return }
        }
        catch {
            if ($i -eq $maxRetries) { throw }
            Start-Sleep -Seconds (2 * $i)
        }
    }
}

# --- Main Installation ---
Write-Banner

# Ensure current shell does not hold a directory lock on any target folder
Set-Location $env:USERPROFILE
$env:VIRTUAL_ENV = $null

# Step 1: Check Python
Write-Step "1/7" "Checking Python installation..."
$pyInfo = Resolve-PythonExecutable
if (-not $pyInfo) {
    Write-Failure "Python 3.8+ is required but not found!"
    Write-Color ""
    Write-Color "  Please install Python from: https://python.org/downloads" "Cyan"
    Write-Color "  Make sure to check 'Add Python to PATH' during installation!" "Yellow"
    Write-Color ""
    Read-Host "  Press Enter to exit"
    exit 1
}
$PYTHON_EXE = $pyInfo.Exe
Write-Success "Python $($pyInfo.Version) found"

# Step 2: Check / Clean Existing Installation
Write-Step "2/7" "Preparing installation directory..."
$allInstallDirs = @($INSTALL_DIR) + $LEGACY_DIRS
$existingDirs = @($allInstallDirs | Where-Object { Test-Path -LiteralPath $_ })

if ($existingDirs.Count -gt 0) {
    Write-Info "Existing installation detected on this computer."
    $response = (Read-Host "  Reinstall and replace old files? (Y/n)").Trim()
    if ($response -match "^(n|no)$") {
        Write-Color "  Installation cancelled." "Yellow"
        exit 0
    }

    Write-Info "Stopping active background processes and removing old files..."
    Stop-ExistingProcesses $allInstallDirs
    Remove-OldShortcuts

    foreach ($dir in $existingDirs) {
        Remove-FolderSafe $dir
    }
    Write-Success "Previous installation cleaned up"
}
else {
    # Still stop any orphaned background processes and stale shortcuts before fresh setup
    Stop-ExistingProcesses $allInstallDirs
}

New-Item -ItemType Directory -Path $INSTALL_DIR -Force | Out-Null
Write-Success "Directory ready: $INSTALL_DIR"

# Step 3: Download Application Package
Write-Step "3/7" "Downloading application files..."
$zipUrl = "$REPO_URL/archive/refs/heads/main.zip"
$zipPath = Join-Path $env:TEMP "app_setup_pkg.zip"
$extractPath = Join-Path $env:TEMP "app_setup_extract"

# Also clean up any legacy temp artifacts from older installers
foreach ($oldTmp in @("$env:TEMP\PC_Controller.zip", "$env:TEMP\PC_Controller_extract", $zipPath, $extractPath)) {
    if (Test-Path -LiteralPath $oldTmp) {
        if ((Get-Item -LiteralPath $oldTmp).PSIsContainer) {
            Remove-FolderSafe $oldTmp
        }
        else {
            Remove-Item -LiteralPath $oldTmp -Force -ErrorAction SilentlyContinue
        }
    }
}

try {
    Invoke-DownloadWithRetry -uri $zipUrl -outFile $zipPath -maxRetries 3
    Expand-Archive -LiteralPath $zipPath -DestinationPath $extractPath -Force

    $innerFolder = Get-ChildItem -LiteralPath $extractPath | Where-Object { $_.PSIsContainer } | Select-Object -First 1
    if (-not $innerFolder) {
        throw "Downloaded archive structure was invalid."
    }

    Get-ChildItem -LiteralPath $innerFolder.FullName -Force | ForEach-Object {
        Copy-Item -LiteralPath $_.FullName -Destination $INSTALL_DIR -Recurse -Force
    }

    Write-Success "Downloaded successfully"
}
catch {
    Write-Failure "Failed to download files: $_"
    exit 1
}
finally {
    if (Test-Path -LiteralPath $zipPath) {
        Remove-Item -LiteralPath $zipPath -Force -ErrorAction SilentlyContinue
    }
    if (Test-Path -LiteralPath $extractPath) {
        Remove-FolderSafe $extractPath
    }
}

# Step 4: Create Virtual Environment
Write-Step "4/7" "Creating Python virtual environment..."
$venvPath = Join-Path $INSTALL_DIR "venv"
$venvPython = Join-Path $venvPath "Scripts\python.exe"

$oldEAP = $ErrorActionPreference
$ErrorActionPreference = "Continue"
& $PYTHON_EXE -m venv $venvPath 2>&1 | Out-Null
$venvExit = $LASTEXITCODE
$ErrorActionPreference = $oldEAP

if ($venvExit -ne 0 -or -not (Test-Path -LiteralPath $venvPython)) {
    Write-Failure "Failed to create Python virtual environment."
    exit 1
}
Write-Success "Virtual environment created"

# Step 5: Install Dependencies
Write-Step "5/7" "Installing Python dependencies..."
$reqFile = Join-Path $INSTALL_DIR "requirements.txt"
$pipInstalled = $false

for ($attempt = 1; $attempt -le 2; $attempt++) {
    $oldEAP = $ErrorActionPreference
    $ErrorActionPreference = "Continue"
    & $venvPython -m pip install -r $reqFile --quiet --disable-pip-version-check --no-warn-script-location 2>&1 | Out-Null
    $pipExit = $LASTEXITCODE
    $ErrorActionPreference = $oldEAP

    if ($pipExit -eq 0) {
        $pipInstalled = $true
        break
    }
    Start-Sleep -Seconds 2
}

if (-not $pipInstalled) {
    Write-Failure "Failed to install Python dependencies. Check your internet connection and retry."
    exit 1
}
Write-Success "Dependencies installed"

# Step 6: Download Cloudflared
Write-Step "6/7" "Downloading Cloudflare Tunnel..."
try {
    $cfPath = Join-Path $INSTALL_DIR "cloudflared.exe"
    Invoke-DownloadWithRetry -uri $CLOUDFLARED_URL -outFile $cfPath -maxRetries 2
    Write-Success "Cloudflared downloaded"
}
catch {
    Write-Info "Could not download cloudflared right now (will auto-retry on first run)"
}

# Step 7: Configuration Wizard
Write-Step "7/7" "Configuration Setup..."
Write-Color ""
Write-Color "  $SBOX_TL$SBOX_H$SBOX_TR" "Magenta"
Write-Color "  $SBOX_V                   CONFIGURATION WIZARD                      $SBOX_V" "Magenta"
Write-Color "  $SBOX_BL$SBOX_H$SBOX_BR" "Magenta"
Write-Color ""

# UI Password
Write-Color "  Enter a password for the Web UI login:" "Cyan"
$uiPassword = Read-Host "  UI Password"
if ([string]::IsNullOrEmpty($uiPassword)) { $uiPassword = "admin123" }

# Admin Password
Write-Color ""
Write-Color "  Enter a password for Admin actions (shutdown/restart):" "Cyan"
$adminPassword = Read-Host "  Admin Password"
if ([string]::IsNullOrEmpty($adminPassword)) { $adminPassword = "admin123" }

# Hash the admin password safely using .NET SHA-256 (immune to quote/special-char crashes)
$sha256 = [System.Security.Cryptography.SHA256]::Create()
$hashBytes = $sha256.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($adminPassword))
$adminHash = ([System.BitConverter]::ToString($hashBytes)).Replace("-", "").ToLowerInvariant()
$sha256.Dispose()

# Telegram Setup
Write-Color ""
Write-Color "  $SBOX_TL$SBOX_H$SBOX_TR" "Blue"
Write-Color "  $SBOX_V                 TELEGRAM SETUP (Optional)                   $SBOX_V" "Blue"
Write-Color "  $SBOX_BL$SBOX_H$SBOX_BR" "Blue"
Write-Color ""
Write-Color "  To receive notifications on startup:" "Gray"
Write-Color "  1. Open Telegram and search for @BotFather" "Gray"
Write-Color "  2. Send /newbot and follow the instructions" "Gray"
Write-Color "  3. Copy the API token you receive" "Gray"
Write-Color ""

$botToken = (Read-Host "  Telegram Bot Token (or press Enter to skip)").Trim()
$chatId = ""

if (-not [string]::IsNullOrEmpty($botToken)) {
    Write-Color ""
    Write-Color "  To get your Chat ID:" "Gray"
    Write-Color "  1. Open Telegram and search for @userinfobot" "Gray"
    Write-Color "  2. Start the bot and it will show your ID" "Gray"
    Write-Color ""
    $chatId = (Read-Host "  Telegram Chat ID").Trim()
}

if ([string]::IsNullOrEmpty($botToken)) { $botToken = "REPLACE_ME" }
if ([string]::IsNullOrEmpty($chatId)) { $chatId = "REPLACE_ME" }

# Create .env file (UTF-8 without BOM)
$envContent = @"
# ========================
# SERVICE CONFIG
# ========================

# --- SECURITY ---
APP_PASSWORD_PLAIN=$uiPassword
APP_PASSWORD_HASH=$adminHash

# --- TELEGRAM NOTIFICATIONS ---
TELEGRAM_BOT_TOKEN=$botToken
TELEGRAM_CHAT_ID=$chatId

# --- SERVER SETTINGS ---
PORT=1010
MAX_UPLOAD_SIZE_MB=1024

# --- AUTO UPDATE ---
AUTO_UPDATE=true
UPDATE_CHECK_INTERVAL=300
GITHUB_REPO=Romjan2000/PC_Controller_2.0
"@

$utf8NoBom = New-Object System.Text.UTF8Encoding($false)
[System.IO.File]::WriteAllText((Join-Path $INSTALL_DIR ".env"), $envContent, $utf8NoBom)
Write-Success "Configuration saved"

# Create Desktop Shortcut
Write-Color ""
$createShortcut = (Read-Host "  Create desktop shortcut? (y/n)").Trim()
if ($createShortcut -match "^(y|yes)$") {
    $desktopDir = [Environment]::GetFolderPath("Desktop")
    $WshShell = New-Object -ComObject WScript.Shell
    $Shortcut = $WshShell.CreateShortcut((Join-Path $desktopDir $SHORTCUT_NAME))
    $Shortcut.TargetPath = "wscript.exe"
    $Shortcut.Arguments = "`"$INSTALL_DIR\silent_start.vbs`""
    $Shortcut.WorkingDirectory = $INSTALL_DIR
    $Shortcut.IconLocation = "shell32.dll,12"
    $Shortcut.Save()
    Write-Success "Desktop shortcut created (Silent background launcher)"
}

# Add to Startup (100% Silent - Zero Popups or Flashing Console Windows)
$addStartup = (Read-Host "  Start automatically on Windows startup? (y/n)").Trim()
if ($addStartup -match "^(y|yes)$") {
    $startupPath = [Environment]::GetFolderPath("Startup")
    $WshShell = New-Object -ComObject WScript.Shell
    $Shortcut = $WshShell.CreateShortcut((Join-Path $startupPath $SHORTCUT_NAME))
    $Shortcut.TargetPath = "wscript.exe"
    $Shortcut.Arguments = "`"$INSTALL_DIR\silent_start.vbs`""
    $Shortcut.WorkingDirectory = $INSTALL_DIR
    $Shortcut.WindowStyle = 7  # Minimized / Hidden
    $Shortcut.Save()

    # Explicitly mark startup entry as ENABLED in Windows Task Manager registry
    $saKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder"
    if (Test-Path $saKey) {
        $enabledBytes = [byte[]](2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        Set-ItemProperty -Path $saKey -Name $SHORTCUT_NAME -Value $enabledBytes -Type Binary -Force -ErrorAction SilentlyContinue
    }
    Write-Success "Added to Windows startup (Completely silent with zero popups)"
}

# Restore original directory if it still exists and is outside install dir, else stay in USERPROFILE
if ((Test-Path -LiteralPath $ORIGINAL_DIR) -and (-not $ORIGINAL_DIR.StartsWith($INSTALL_DIR, [System.StringComparison]::OrdinalIgnoreCase))) {
    Set-Location -LiteralPath $ORIGINAL_DIR
}
else {
    Set-Location $env:USERPROFILE
}

# --- Complete! ---
Write-Color ""
Write-Color "  $BOX_TL$BOX_H$BOX_TR" "Green"
Write-Color "  $BOX_V                                                           $BOX_V" "Green"
Write-Color "  $BOX_V                 INSTALLATION COMPLETE!                    $BOX_V" "Green"
Write-Color "  $BOX_V                                                           $BOX_V" "Green"
Write-Color "  $BOX_BL$BOX_H$BOX_BR" "Green"
Write-Color ""
Write-Color "  Installation Location: $INSTALL_DIR" "Cyan"
Write-Color ""
Write-Color "  To start manually:" "Yellow"
Write-Color "    1. Open the folder: $INSTALL_DIR" "Gray"
Write-Color "    2. Double-click 'run.bat'" "Gray"
Write-Color "    3. Check Telegram for the access link!" "Gray"
Write-Color ""

$startNow = (Read-Host "  Start background service now? (y/n)").Trim()
if ($startNow -match "^(y|yes)$") {
    Start-Process "wscript.exe" -ArgumentList "`"$INSTALL_DIR\silent_start.vbs`"" -WorkingDirectory $INSTALL_DIR
    Write-Success "Service is starting silently in the background..."
    Write-Color "  Check your Telegram for the access URL!" "Cyan"
}

Write-Color ""
Write-Color "  Press Enter to close this window..." "Gray"
Read-Host
