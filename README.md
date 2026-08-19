# Tomcat Startup Automation (Windows / Azure VM)

PowerShell automation to start one or more Apache Tomcat instances automatically when a Windows VM (e.g. an Azure VM) is logged into via RDP — with sequenced startup for dependent Tomcat instances, visible console windows for live debugging, safe handling of repeat logins, and automatic log rotation.

Built and tested for a real-world DevOps use case: reliably starting a "major" project's Tomcat first, followed by a dependent "receiver" project's Tomcat, without manual intervention — plus a simplified variant for VMs running a single Tomcat instance.

---

## Why this exists

Manually RDP-ing into a VM and double-clicking two separate `startup.bat` files every time it restarts is tedious and error-prone — especially when one Tomcat instance needs to be fully up before the next one starts. This project automates that sequence using native Windows Task Scheduler, with no third-party dependencies.

---

## Features

- ✅ Sequenced startup — Major Tomcat starts first, Receiver starts after a configurable delay (or after a health check, depending on version used)
- ✅ Visible Tomcat console windows on login, for live log-watching and debugging
- ✅ Triggered automatically on RDP login (`Interactive` logon type) — no manual scripts to run
- ✅ "Already running" safeguard — prevents duplicate launch attempts if the task fires again while Tomcat is already up (e.g. on repeat logins)
- ✅ Timestamped, leveled logging (INFO/WARN/ERROR) with a clear `RESULT: SUCCESS`/`FAILURE` line per run
- ✅ Automatic log rotation — keeps only the last 24 hours of logs
- ✅ Hardcoded Java environment variables — avoids a known issue where Task Scheduler doesn't reliably inherit `JAVA_HOME`/`JRE_HOME` set at the System level

---

## Repository contents

| File | Purpose |
|---|---|
| `Start-Tomcats.ps1` | Dual-Tomcat variant — starts a "Major" Tomcat, then a "Receiver" Tomcat after it |
| `Start-SingleTomcat.ps1` | Single-Tomcat variant — for VMs running just one instance |
| `Setup-Guide-Dual-Tomcat.md` | Full step-by-step setup, testing, and troubleshooting guide for the dual-Tomcat script |
| `Setup-Guide-Single-Tomcat.md` | Full step-by-step setup, testing, and troubleshooting guide for the single-Tomcat script |

---

## Quick start

1. Clone this repo (or copy the relevant script) onto your Windows VM.
2. Edit the `CONFIGURATION` section at the top of the script — Tomcat paths, ports, and your Java install location.
3. Run it manually once to confirm it works:
   ```powershell
   powershell.exe -ExecutionPolicy Bypass -File ".\Start-Tomcats.ps1"
   ```
4. Register it as a Task Scheduler task, triggered `At log on` with `LogonType Interactive`:
   ```powershell
   $action = New-ScheduledTaskAction -Execute "powershell.exe" `
       -Argument '-ExecutionPolicy Bypass -File "C:\path\to\Start-Tomcats.ps1"'
   $trigger = New-ScheduledTaskTrigger -AtLogOn -User "$env:USERDOMAIN\$env:USERNAME"
   $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Highest
   $settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit (New-TimeSpan -Minutes 15) -StartWhenAvailable
   Register-ScheduledTask -TaskName "TomcatStartupSequence" -Action $action -Trigger $trigger -Principal $principal -Settings $settings
   ```

Full details, including common pitfalls and how to debug them, are in the setup guides.

---

## Lessons learned (documented in the setup guides)

This automation went through real troubleshooting on live Azure VMs. A few non-obvious Windows/Task Scheduler behaviors worth knowing before you start:

- **`LogonType: Password` vs `Interactive`** — a task registered with a stored password runs successfully but *never* shows a console window, even though the process works fine. `Interactive` logon type is required for visible windows.
- **SYSTEM account processes are invisible by design** (Session 0 isolation) — if you need to *see* Tomcat running, SYSTEM/"At startup" triggers can't do it; use "At log on" with a real user account instead.
- **Task Scheduler doesn't reliably inherit System-level environment variables** like `JAVA_HOME` — hardcode them inside the script instead of relying on inheritance.
- **RDP disconnect vs. sign-out** — disconnecting (closing the RDP window) leaves your session and its processes running in the background; signing out kills everything in that session, including Tomcat.
- **"At log on" can fire on repeat logins**, not just the first one — always guard against relaunching an already-running instance.

---

## License

Personal / internal use.
