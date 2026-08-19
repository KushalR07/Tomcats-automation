<#
.SYNOPSIS
    Starts the major project Tomcat, waits for it to be healthy, then starts the receiver Tomcat.

.NOTES
    Place this script at: C:\tomcat-base\automation\Start-Tomcats.ps1
    Logs are written to:  C:\tomcat-base\automation\logs\tomcat-startup_<timestamp>.log
    Runs via Task Scheduler, trigger = "At log on" (your user account), LogonType = Interactive,
    so Tomcat console windows are visible for live debugging.
#>

# ============================================================
# CONFIGURATION - edit these values if paths/ports ever change
# ============================================================
$Tomcat1Name        = "Major Project (8081)"
$Tomcat1BinPath     = "C:\tomcat-base\tomcat-major-8081\bin"
$Tomcat1StartupBat  = "startup.bat"
$Tomcat1CheckUrl    = "http://localhost:8081/"

$Tomcat2Name        = "Receiver Project (8084)"
$Tomcat2BinPath     = "C:\tomcat-base\tomcat-file-receiver-8084\bin"
$Tomcat2StartupBat  = "startup.bat"
$Tomcat2CheckUrl    = "http://localhost:8084/"

$DelayBetweenStartsSeconds = 10   # fixed wait after starting Major before starting Receiver

$LogFolder         = Join-Path $PSScriptRoot "logs"
$LogRetentionHours = 24

# Hardcode Java paths - this VM does NOT have JAVA_HOME set at System level,
# and even where it is set, Task Scheduler contexts can fail to inherit it reliably.
$env:JAVA_HOME = "C:\Program Files\Java\jdk1.8.0_202"
$env:JRE_HOME  = "C:\Program Files\Java\jre1.8.0_202"

# ============================================================
# SETUP LOGGING
# ============================================================
if (-not (Test-Path $LogFolder)) {
    New-Item -ItemType Directory -Path $LogFolder -Force | Out-Null
}

$LogFile = Join-Path $LogFolder ("tomcat-startup_{0}.log" -f (Get-Date -Format "yyyy-MM-dd_HH-mm-ss"))

function Write-Log {
    param(
        [Parameter(Mandatory=$true)][string]$Message,
        [ValidateSet("INFO","WARN","ERROR")][string]$Level = "INFO"
    )
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    $line = "$timestamp [$Level] $Message"
    Add-Content -Path $LogFile -Value $line
}

function Remove-OldLogs {
    $cutoff = (Get-Date).AddHours(-$LogRetentionHours)
    Get-ChildItem -Path $LogFolder -Filter "tomcat-startup_*.log" -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -lt $cutoff } |
        ForEach-Object {
            Remove-Item $_.FullName -Force -ErrorAction SilentlyContinue
        }
}

# ============================================================
# HELPER: Start a Tomcat instance in the correct working directory
# ============================================================
function Test-TomcatAlreadyRunning {
    param([string]$Url)
    try {
        $response = Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec 5
        return ($response.StatusCode -ge 200 -and $response.StatusCode -lt 400)
    }
    catch {
        return $false
    }
}

function Start-TomcatInstance {
    param(
        [string]$Name,
        [string]$BinPath,
        [string]$StartupBat
    )

    $fullBatPath = Join-Path $BinPath $StartupBat

    if (-not (Test-Path $fullBatPath)) {
        Write-Log "Cannot find startup script for $Name at '$fullBatPath'" "ERROR"
        return $false
    }

    Write-Log "Starting $Name using '$fullBatPath' (working directory: '$BinPath')"

    try {
        # No -WindowStyle Hidden: window stays visible for live log viewing/debugging.
        Start-Process -FilePath $fullBatPath -WorkingDirectory $BinPath
        return $true
    }
    catch {
        Write-Log "Failed to launch $Name. Exception: $($_.Exception.Message)" "ERROR"
        return $false
    }
}

# ============================================================
# MAIN EXECUTION
# ============================================================
Write-Log "=================================================="
Write-Log "Script started. Trigger context: Task Scheduler (At log on, Interactive)."

Remove-OldLogs

$overallResult = "FAILURE"

try {
    # --- Tomcat #1 (major project) ---
    if (Test-TomcatAlreadyRunning -Url $Tomcat1CheckUrl) {
        Write-Log "$Tomcat1Name is already running and responding at $Tomcat1CheckUrl - skipping startup."
    }
    else {
        $started1 = Start-TomcatInstance -Name $Tomcat1Name -BinPath $Tomcat1BinPath -StartupBat $Tomcat1StartupBat
        if (-not $started1) {
            Write-Log "Aborting: could not launch $Tomcat1Name." "ERROR"
            throw "Tomcat1 launch failed"
        }

        Write-Log "Waiting $DelayBetweenStartsSeconds sec before starting $Tomcat2Name..."
        Start-Sleep -Seconds $DelayBetweenStartsSeconds
    }

    # --- Tomcat #2 (receiver project) ---
    if (Test-TomcatAlreadyRunning -Url $Tomcat2CheckUrl) {
        Write-Log "$Tomcat2Name is already running and responding at $Tomcat2CheckUrl - skipping startup."
    }
    else {
        $started2 = Start-TomcatInstance -Name $Tomcat2Name -BinPath $Tomcat2BinPath -StartupBat $Tomcat2StartupBat
        if (-not $started2) {
            Write-Log "$Tomcat1Name started fine, but $Tomcat2Name failed to launch." "ERROR"
            throw "Tomcat2 launch failed"
        }
    }

    Write-Log "Both $Tomcat1Name and $Tomcat2Name confirmed running."
    $overallResult = "SUCCESS"
}
catch {
    # Errors already logged above at the point of failure.
}
finally {
    Write-Log "RESULT: $overallResult"
    Write-Log "Script ended."
    Write-Log "=================================================="
}