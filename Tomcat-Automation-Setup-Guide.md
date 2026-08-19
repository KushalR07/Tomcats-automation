# Tomcat Sequential Startup Automation — Setup Guide for New VMs

This guide sets up automatic sequential startup of two Tomcat instances (Major → Receiver) triggered by RDP login, with visible console windows for live debugging.

---

## Before You Start: Gather This Information

| Item | Example | Your VM's Value |
|---|---|---|
| Major Tomcat `bin` folder path | `C:\tomcat-base\tomcat-major-8081\bin` | |
| Major Tomcat port | `8081` | |
| Receiver Tomcat `bin` folder path | `C:\tomcat-base\tomcat-file-receiver-8084\bin` | |
| Receiver Tomcat port | `8084` | |

---

## Step 1: Pre-flight checks (run these FIRST — they prevent most issues)

**1a. Check if JAVA_HOME is set at System level:**
```powershell
[System.Environment]::GetEnvironmentVariable("JAVA_HOME","Machine")
```
If this returns **empty**, you'll need to hardcode Java paths in the script (Step 3 covers this).

**1b. Find the actual Java install folder (needed regardless of 1a's result, since we hardcode it anyway for reliability):**
```powershell
Get-ChildItem "C:\Program Files\Java" -ErrorAction SilentlyContinue
```
Note the exact JDK and JRE folder names (e.g. `jdk1.8.0_202`, `jre1.8.0_202`).

**1c. Check for pre-existing Tomcat scheduled tasks (critical — old/conflicting tasks were the root cause of most issues last time):**
```powershell
Get-ScheduledTask | Where-Object { $_.TaskName -like "*tomcat*" -or $_.TaskName -like "*Tomcat*" }
```
If anything shows up, inspect it before proceeding:
```powershell
Get-ScheduledTask -TaskName "<name>" | Select-Object -ExpandProperty Actions
Get-ScheduledTask -TaskName "<name>" | Select-Object -ExpandProperty Triggers
Get-ScheduledTask -TaskName "<name>" | Select-Object -ExpandProperty Principal
```
Decide whether to remove it (`Unregister-ScheduledTask -TaskName "<name>" -Confirm:$false`) or coordinate — don't skip this, it causes silent conflicts (same port, competing startup) that are hard to diagnose later.

**1d. Confirm both startup.bat files exist at the paths you expect:**
```powershell
Get-ChildItem "C:\tomcat-base" -Recurse -Filter "startup.bat"
```

---

## Step 2: Create the folder structure

```powershell
New-Item -ItemType Directory -Path "C:\tomcat-base\automation" -Force
New-Item -ItemType Directory -Path "C:\tomcat-base\automation\logs" -Force
```

---

## Step 3: Create the script

Create `C:\tomcat-base\automation\Start-Tomcats.ps1` (via Notepad, or paste via RDP clipboard from a prepared copy). Use the template below, editing only the **CONFIGURATION** section at the top to match your VM's paths, ports, and Java install found in Step 1.

```powershell
<#
.SYNOPSIS
    Starts the major project Tomcat, waits for it to be healthy, then starts the receiver Tomcat.
.NOTES
    Runs via Task Scheduler, trigger = "At log on", LogonType = Interactive,
    so Tomcat console windows are visible for live debugging.
#>

# ============================================================
# CONFIGURATION - EDIT THESE VALUES FOR THIS VM
# ============================================================
$Tomcat1Name        = "Major Project (EDIT_PORT)"
$Tomcat1BinPath     = "EDIT: full path to major project's bin folder"
$Tomcat1StartupBat  = "startup.bat"
$Tomcat1CheckUrl    = "http://localhost:EDIT_PORT/"

$Tomcat2Name        = "Receiver Project (EDIT_PORT)"
$Tomcat2BinPath     = "EDIT: full path to receiver project's bin folder"
$Tomcat2StartupBat  = "startup.bat"
$Tomcat2CheckUrl    = "http://localhost:EDIT_PORT/"

$PollIntervalSeconds = 10
$MaxPollAttempts     = 30   # 30 x 10s = 5 minutes

$LogFolder         = Join-Path $PSScriptRoot "logs"
$LogRetentionHours = 24

# Hardcode Java paths - avoids environment-inheritance issues seen with Task Scheduler
$env:JAVA_HOME = "EDIT: e.g. C:\Program Files\Java\jdk1.8.0_202"
$env:JRE_HOME  = "EDIT: e.g. C:\Program Files\Java\jre1.8.0_202"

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
    # --- Tomcat #1 (major project) ---
    if (Test-TomcatAlreadyRunning -Url $Tomcat1CheckUrl) {
        Write-Log "$Tomcat1Name is already running and responding at $Tomcat1CheckUrl - skipping startup."
    }
    else {
        $started1 = Start-TomcatInstance -Name $Tomcat1Name -BinPath $Tomcat1BinPath -StartupBat $Tomcat1StartupBat
        if (-not $started1) { throw "Tomcat1 launch failed" }

        $ready1 = Wait-ForTomcatReady -Name $Tomcat1Name -Url $Tomcat1CheckUrl -IntervalSeconds $PollIntervalSeconds -MaxAttempts $MaxPollAttempts
        if (-not $ready1) { throw "Tomcat1 health check failed" }
    }

    # --- Tomcat #2 (receiver project) ---
    if (Test-TomcatAlreadyRunning -Url $Tomcat2CheckUrl) {
        Write-Log "$Tomcat2Name is already running and responding at $Tomcat2CheckUrl - skipping startup."
    }
    else {
        $started2 = Start-TomcatInstance -Name $Tomcat2Name -BinPath $Tomcat2BinPath -StartupBat $Tomcat2StartupBat
        if (-not $started2) { throw "Tomcat2 launch failed" }
    }

    Write-Log "Both $Tomcat1Name and $Tomcat2Name confirmed running."
    $overallResult = "SUCCESS"
}
catch { }
finally {
    Write-Log "RESULT: $overallResult"
    Write-Log "Script ended."
    Write-Log "=================================================="
}
```

---

## Step 4: Test the script manually

```powershell
powershell.exe -ExecutionPolicy Bypass -File "C:\tomcat-base\automation\Start-Tomcats.ps1"
```

Confirm:
- Both Tomcat console windows appear on screen
- Log ends in `RESULT: SUCCESS`:
```powershell
Get-ChildItem "C:\tomcat-base\automation\logs" | Sort-Object LastWriteTime -Descending | Select-Object -First 1 | Get-Content
```

**Do not proceed to Step 5 until this succeeds.** Fix any path/Java errors here first — it's much easier to debug manually than through Task Scheduler.

---

## Step 5: Register the Task Scheduler task

```powershell
$action = New-ScheduledTaskAction -Execute "powershell.exe" `
    -Argument '-ExecutionPolicy Bypass -File "C:\tomcat-base\automation\Start-Tomcats.ps1"'

$trigger = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"

$principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Highest

$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 15) -StartWhenAvailable

Register-ScheduledTask -TaskName "TomcatStartupSequence" -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description "Starts Major Tomcat first, then Receiver Tomcat, on user login"
```

**Important:** Use `-LogonType Interactive` (not `Password`). `Interactive` is what makes the console windows visible — `Password` logon type runs the task under your account but without desktop attachment, so no window appears even though the process works fine.

**Verify:**
```powershell
Get-ScheduledTask -TaskName "TomcatStartupSequence" | Select-Object -ExpandProperty Principal
```
Confirm `LogonType: Interactive`.

---

## Step 6: Full validation test

```powershell
Stop-Process -Name java -Force -ErrorAction SilentlyContinue
Get-Process -Name java -ErrorAction SilentlyContinue   # should return nothing
```

Then: **Start menu → your user icon → Sign out** (not just closing the RDP window — that only disconnects, it won't re-trigger the "At log on" task).

RDP back in. Watch for:
- Major Project window appears first
- Receiver Project window appears ~60-140 seconds later

Confirm:
```powershell
Get-Process -Name java -IncludeUserName -ErrorAction SilentlyContinue
Invoke-WebRequest http://localhost:<MAJOR_PORT>/ -UseBasicParsing | Select-Object StatusCode
Invoke-WebRequest http://localhost:<RECEIVER_PORT>/ -UseBasicParsing | Select-Object StatusCode
```

---

## Common Issues Reference (from real debugging)

| Symptom | Cause | Fix |
|---|---|---|
| `Neither JAVA_HOME nor JRE_HOME is defined` in Tomcat's own logs | Task Scheduler context doesn't inherit System env vars reliably | Hardcode `$env:JAVA_HOME` / `$env:JRE_HOME` in the script (already done in template above) |
| Script says SUCCESS, but no console window appears | Task registered with `LogonType Password` instead of `Interactive` | Re-register with `-LogonType Interactive` (Step 5) |
| Script works manually but fails/times out via Task Scheduler | A different pre-existing scheduled task is already occupying the same port | Run Step 1c to find and remove/reconcile old tasks |
| `Cannot find startup script at '...'` | Wrong/nested folder path (e.g. accidental duplicate folder from a copy-paste) | Run `Get-ChildItem -Recurse -Filter "startup.bat"` to find the real path |
| Task Scheduler shows "Running" for a long time | Normal if Tomcat is still starting — script polls up to 5 minutes before giving up | Just wait; check the log file for live progress instead of guessing from Task Scheduler's status alone |
| Task fires again on RDP reconnect while Tomcat is already running | "At log on" trigger can fire on reconnects, not just fresh logins, attempting a duplicate launch on an occupied port | Add an "already running" check at the start of the script: attempt the health-check URL first, and skip launching if it already responds (see note below) |
| Second Tomcat repeatedly attempts to relaunch even though it's already running | A `CheckUrl` variable was missing/undefined for one instance, causing its "already running" check to always fail | Ensure every Tomcat instance has its own defined `$TomcatXCheckUrl` variable used consistently in both the "already running" check and the post-launch health check |

**Note on the "already running" safeguard:** Since "At log on" can fire more than once per session (e.g. RDP disconnect/reconnect), it's worth adding a check before every launch attempt: try the health-check URL first, and only call `Start-Process` if it doesn't respond. This prevents a second Tomcat launch attempt from failing on a port conflict and cluttering logs/desktop with a failed window. This applies to both single- and multi-Tomcat setups — for multi-Tomcat scripts, add the same check before each `Start-TomcatInstance` call individually.

---

## Copilot / Amazon Q Prompts for Future Extensions

**Adding email alerts on failure:**
> "I have a working PowerShell script that starts two Tomcat instances sequentially with health-check polling and logging (paste script). Add functionality to send an email alert via SMTP if either Tomcat fails to start, without changing the existing logging or control flow."

**Converting to a Windows Service:**
> "Convert this PowerShell startup-sequencing script (paste script) into a design that could run as a proper Windows Service using NSSM, including how health-check polling and sequential startup would need to change for a service context instead of Task Scheduler."

**Auto-restart on crash:**
> "Extend this PowerShell script (paste script) to continuously monitor both Tomcat processes after startup, and automatically restart whichever one crashes, while logging each restart attempt with a timestamp and reason."

**General debugging pattern:**
> "Here is a PowerShell script and the exact error/log output I'm seeing (paste both). Walk me through possible root causes ranked by likelihood, and tell me exactly which one PowerShell command I should run next to confirm or rule out each one."