# Single Tomcat Startup Automation — Setup Guide

This guide sets up automatic startup of a single Tomcat instance, triggered by RDP login, with a visible console window for live debugging, and safe handling of repeat logins.

---

## Before You Start: Gather This Information

| Item | Example | Your VM's Value |
|---|---|---|
| Tomcat `bin` folder path | `C:\Apache Software Foundation\Tomcat 9.0\bin` | |
| Tomcat port | `8080` | |

---

## Step 1: Pre-flight checks (run these FIRST)

**1a. Confirm the startup.bat path is correct:**
```powershell
Test-Path "C:\Apache Software Foundation\Tomcat 9.0\bin\startup.bat"
```
Should return `True`. If `False`, search for it:
```powershell
Get-ChildItem "C:\" -Recurse -Filter "startup.bat" -ErrorAction SilentlyContinue -Depth 4
```

**1b. Check if JAVA_HOME is set at System level:**
```powershell
[System.Environment]::GetEnvironmentVariable("JAVA_HOME","Machine")
```
Even if this returns a value, we'll hardcode it in the script anyway (see Step 1c) — Task Scheduler contexts don't always inherit System env vars reliably.

**1c. Find the actual Java install folder:**
```powershell
Get-ChildItem "C:\Program Files\Java" -ErrorAction SilentlyContinue
```
Note the exact JDK and JRE folder names (e.g. `jdk1.8.0_202`, `jre1.8.0_202`).

**1d. Check for pre-existing Tomcat scheduled tasks (avoids silent conflicts):**
```powershell
Get-ScheduledTask | Where-Object { $_.TaskName -like "*tomcat*" -or $_.TaskName -like "*Tomcat*" }
```
If anything shows up, inspect before proceeding — a leftover task could compete for the same port:
```powershell
Get-ScheduledTask -TaskName "<name>" | Select-Object -ExpandProperty Actions
Get-ScheduledTask -TaskName "<name>" | Select-Object -ExpandProperty Triggers
Get-ScheduledTask -TaskName "<name>" | Select-Object -ExpandProperty Principal
```

---

## Step 2: Create the folder structure

```powershell
New-Item -ItemType Directory -Path "C:\Apache Software Foundation\automation" -Force
New-Item -ItemType Directory -Path "C:\Apache Software Foundation\automation\logs" -Force
```
(Adjust the base path to match your Tomcat's location if different.)

---

## Step 3: Create the script

Create `Start-SingleTomcat.ps1` in your automation folder, editing the **CONFIGURATION** section to match your VM.

```powershell
<#
.SYNOPSIS
    Starts a single Tomcat instance and confirms it's healthy via HTTP check.
.NOTES
    Runs via Task Scheduler, trigger = "At log on", LogonType = Interactive,
    so the Tomcat console window is visible for live debugging.
    Includes an "already running" check to avoid duplicate launch attempts
    if the task fires again while Tomcat is still up.
#>

# ============================================================
# CONFIGURATION - EDIT THESE VALUES FOR THIS VM
# ============================================================
$TomcatName        = "EDIT: descriptive name, e.g. Conversion Service Tomcat (8080)"
$TomcatBinPath     = "EDIT: full path to Tomcat's bin folder"
$TomcatStartupBat  = "startup.bat"
$TomcatCheckUrl    = "http://localhost:8080/"

$PollIntervalSeconds = 10
$MaxPollAttempts     = 30   # 30 x 10s = 5 minutes

$LogFolder         = Join-Path $PSScriptRoot "logs"
$LogRetentionHours = 24

# Hardcode Java paths - avoids environment-inheritance issues with Task Scheduler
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
```

---

## Step 4: Test the script manually

```powershell
powershell.exe -ExecutionPolicy Bypass -File "C:\Apache Software Foundation\automation\Start-SingleTomcat.ps1"
```

Confirm:
- The Tomcat console window appears
- Log ends in `RESULT: SUCCESS`:
```powershell
Get-ChildItem "C:\Apache Software Foundation\automation\logs" | Sort-Object LastWriteTime -Descending | Select-Object -First 1 | Get-Content
```

**Do not proceed until this succeeds.**

---

## Step 5: Register the Task Scheduler task

```powershell
$action = New-ScheduledTaskAction -Execute "powershell.exe" `
    -Argument '-ExecutionPolicy Bypass -File "C:\Apache Software Foundation\automation\Start-SingleTomcat.ps1"'

$trigger = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"

$principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Highest

$settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 15) -StartWhenAvailable

Register-ScheduledTask -TaskName "TomcatStartup" -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Description "Starts Tomcat on user login"
```

**Important:** Use `-LogonType Interactive` (not `Password`) — this is what makes the console window visible. `Password` logon type runs the task under your account but without desktop attachment, so no window appears even though the process works fine.

**Verify:**
```powershell
Get-ScheduledTask -TaskName "TomcatStartup" | Select-Object -ExpandProperty Principal
```
Confirm `LogonType: Interactive`.

---

## Step 6: Full validation test

```powershell
Stop-Process -Name java -Force -ErrorAction SilentlyContinue
Get-Process -Name java -ErrorAction SilentlyContinue   # should return nothing
```

Then: **Start menu → your user icon → Sign out** (not just closing the RDP window — see the Session Behavior section below for why this distinction matters).

RDP back in. Watch for the Tomcat window to appear.

Confirm:
```powershell
Get-Process -Name java -IncludeUserName -ErrorAction SilentlyContinue
Invoke-WebRequest http://localhost:<PORT>/ -UseBasicParsing | Select-Object StatusCode
```

---

## Step 7: Validate the "already running" safeguard

This confirms repeat logins won't spawn duplicate Tomcat instances.

```powershell
# With Tomcat already running, force the task to fire again without closing the window:
Start-ScheduledTask -TaskName "TomcatStartup"
Start-Sleep -Seconds 15
Get-ChildItem "C:\Apache Software Foundation\automation\logs" | Sort-Object LastWriteTime -Descending | Select-Object -First 1 | Get-Content
```

Expected: log shows `is already running and responding... skipping startup`, ending in `RESULT: SUCCESS`, no new window, no new process.

```powershell
Get-Process -Name java -ErrorAction SilentlyContinue
```
Should show exactly **1** java process — not 2.

---

## Session Behavior — Important to Understand

| Action | Effect on Tomcat | Does the task re-fire? |
|---|---|---|
| **RDP disconnect** (closing the RDP window, network drop) | Session stays alive in the background; Tomcat keeps running uninterrupted, even mid-startup/polling | No — this is not a new "log on" event |
| **RDP reconnect** to the same disconnected session | Nothing changes; you're just reattaching to what was already running | No |
| **Sign out** (Start menu → Sign out) | Kills the entire session, including the Tomcat console window and its process | N/A (session ends) |
| **Sign in** after a sign-out, or after VM reboot | Genuine new session | Yes — task fires, launches Tomcat fresh |

**Practical implication:** for day-to-day log-checking, use **disconnect**, not **sign out** — this guarantees Tomcat keeps running undisturbed. Reserve sign-out for when you deliberately want a fresh restart (e.g. after a deployment).

---

## Common Issues Reference (from real debugging)

| Symptom | Cause | Fix |
|---|---|---|
| `Neither JAVA_HOME nor JRE_HOME is defined` in Tomcat's own logs | Task Scheduler context doesn't inherit System env vars reliably | Hardcode `$env:JAVA_HOME` / `$env:JRE_HOME` in the script (already done in template above) |
| Script says SUCCESS, but no console window appears | Task registered with `LogonType Password` instead of `Interactive` | Re-register with `-LogonType Interactive` (Step 5) |
| Script works manually but fails/times out via Task Scheduler | A different pre-existing scheduled task is already occupying the same port | Run Step 1d to find and remove/reconcile old tasks |
| `Cannot find startup script at '...'` | Wrong/nested folder path | Run `Get-ChildItem -Recurse -Filter "startup.bat"` to find the real path |
| Tomcat window disappeared / process gone after reconnecting | You signed out (not just disconnected) — this kills the console window and Tomcat with it | Use disconnect instead of sign-out for routine access; see Session Behavior table above |
| "Already running" check always fails and relaunches every time | `$TomcatCheckUrl` typo, wrong port, or app doesn't return HTTP 200 at `/` | Manually verify the URL in a browser first; adjust to a path that reliably returns 200 |

---

## Copilot / Amazon Q Prompts for Future Extensions

**Adding email alerts on failure:**
> "I have a working PowerShell script that starts a Tomcat instance with an already-running check and health-check polling (paste script). Add functionality to send an email alert via SMTP if Tomcat fails to start, without changing the existing logging or control flow."

**Auto-restart on crash:**
> "Extend this PowerShell script (paste script) to continuously monitor the Tomcat process after startup, and automatically restart it if it crashes, logging each restart attempt with a timestamp and reason."

**General debugging pattern:**
> "Here is a PowerShell script and the exact error/log output I'm seeing (paste both). Walk me through possible root causes ranked by likelihood, and tell me exactly which one PowerShell command I should run next to confirm or rule out each one."
