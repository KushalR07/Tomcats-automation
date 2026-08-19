<#
.SYNOPSIS
    Starts a single Tomcat instance and confirms it's healthy via HTTP check.
.NOTES
    Runs via Task Scheduler, trigger = "At log on", LogonType = Interactive,
    so the Tomcat console window is visible for live debugging.
#>

# ============================================================
# CONFIGURATION
# ============================================================
$TomcatName        = "Conversion Service Tomcat (8080)"
$TomcatBinPath      = "C:\Apache Software Foundation\Tomcat 9.0\bin"
$TomcatStartupBat  = "startup.bat"
$TomcatCheckUrl    = "http://localhost:8080/"

$PollIntervalSeconds = 10
$MaxPollAttempts     = 30   # 30 x 10s = 5 minutes

$LogFolder         = Join-Path $PSScriptRoot "logs"
$LogRetentionHours = 24

# Hardcode Java paths - avoids environment-inheritance issues with Task Scheduler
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
    Add-Content -Path $LogFile -Value "$timestamp [$Level] $Message"
}

function Remove-OldLogs {
    $cutoff = (Get-Date).AddHours(-$LogRetentionHours)
    Get-ChildItem -Path $LogFolder -Filter "tomcat-startup_*.log" -ErrorAction SilentlyContinue |
        Where-Object { $_.LastWriteTime -lt $cutoff } |
        ForEach-Object { Remove-Item $_.FullName -Force -ErrorAction SilentlyContinue }
}

function Start-TomcatInstance {
    param([string]$Name, [string]$BinPath, [string]$StartupBat)
    $fullBatPath = Join-Path $BinPath $StartupBat
    if (-not (Test-Path $fullBatPath)) {
        Write-Log "Cannot find startup script for $Name at '$fullBatPath'" "ERROR"
        return $false
    }
    Write-Log "Starting $Name using '$fullBatPath' (working directory: '$BinPath')"
    try {
        Start-Process -FilePath $fullBatPath -WorkingDirectory $BinPath
        return $true
    }
    catch {
        Write-Log "Failed to launch $Name. Exception: $($_.Exception.Message)" "ERROR"
        return $false
    }
}

function Wait-ForTomcatReady {
    param([string]$Name, [string]$Url, [int]$IntervalSeconds, [int]$MaxAttempts)
    Write-Log "Waiting for $Name to respond at $Url (polling every $IntervalSeconds sec, timeout $($IntervalSeconds * $MaxAttempts) sec)..."
    $attempt = 0
    $failedAttempts = 0
    while ($attempt -lt $MaxAttempts) {
        $attempt++
        try {
            $response = Invoke-WebRequest -Uri $Url -UseBasicParsing -TimeoutSec 5
            if ($response.StatusCode -ge 200 -and $response.StatusCode -lt 400) {
                Write-Log "$Name responded successfully after ~$($attempt * $IntervalSeconds) sec ($attempt attempt(s))."
                return $true
            }
        }
        catch { $failedAttempts++ }
        Start-Sleep -Seconds $IntervalSeconds
    }
    Write-Log "$Name did not respond after $($MaxAttempts * $IntervalSeconds) sec ($failedAttempts failed attempt(s))." "WARN"
    return $false
}

# ============================================================
# MAIN EXECUTION
# ============================================================
Write-Log "=================================================="
Write-Log "Script started. Trigger context: Task Scheduler (At log on, Interactive)."
Remove-OldLogs
$overallResult = "FAILURE"

try {
    # Check if Tomcat is already running before attempting to start it again
    # (prevents duplicate launch attempts / port conflicts on repeat logins)
    $alreadyRunning = $false
    try {
        $existingResponse = Invoke-WebRequest -Uri $TomcatCheckUrl -UseBasicParsing -TimeoutSec 5
        if ($existingResponse.StatusCode -ge 200 -and $existingResponse.StatusCode -lt 400) {
            $alreadyRunning = $true
        }
    }
    catch { }

    if ($alreadyRunning) {
        Write-Log "$TomcatName is already running and responding at $TomcatCheckUrl - skipping startup."
        $overallResult = "SUCCESS"
    }
    else {
        $started = Start-TomcatInstance -Name $TomcatName -BinPath $TomcatBinPath -StartupBat $TomcatStartupBat
        if (-not $started) { throw "Tomcat launch failed" }

        $ready = Wait-ForTomcatReady -Name $TomcatName -Url $TomcatCheckUrl -IntervalSeconds $PollIntervalSeconds -MaxAttempts $MaxPollAttempts
        if (-not $ready) { throw "Tomcat health check failed" }

        Write-Log "$TomcatName started successfully."
        $overallResult = "SUCCESS"
    }
}
catch { }
finally {
    Write-Log "RESULT: $overallResult"
    Write-Log "Script ended."
    Write-Log "=================================================="
}
