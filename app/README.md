# Integer Scaling Fix (`DualModeScaler.exe`)

A lightweight, single-file **.NET 6.0 (WPF + CLI)** Windows utility to toggle volatile `2×2` nearest-neighbor integer scaling on Dual-Mode monitors — built for everyday use without running PowerShell scripts.

> **Safety:** Volatile RAM register writes only — **zero firmware flashing, zero SPI/EEPROM writes**. Changes reset automatically when switching modes or power-cycling the monitor. Use strictly at your own risk.

![Integer Scaling Fix — Scaling Control](images/preview_control.png)

<details>
<summary>More Screenshots (Universal Scans &amp; App Settings)</summary>

**Universal Scans (Read-Only Scanner &amp; Experimental Mode):**
![Universal Scans](images/preview_universal_scans.png)

**App Settings (Adaptive Themes, Borders &amp; Window Chrome):**
![App Settings](images/preview_app_settings.png)

</details>

---

## Release Archive (`DualModeScaler-win-x64.zip`)

Download the precompiled release from [**GitHub Releases**](https://github.com/DenSwitch/dualmode-integer-scaling-re/releases/latest):

| File | Purpose |
| :--- | :--- |
| `DualModeScaler.exe` | Single-file GUI + CLI + Tray app (`.NET 6.0-windows`, framework-dependent) |
| `LICENSE` | MIT License |

---

## Features

- **One-Click Dual-Mode Control:** Switch between **Crisp 2×2**, **Preview (7s)** (auto-restores after 7 seconds), and **Restore Stock** over raw GPU I2C (`NVIDIA NVAPI`, `AMD ADL2`, `Intel IGCL`).
- **Multi-Monitor Ready:** Lists every connected display across all GPUs with EDID name/ID, output key, and verification badge (`Verified` / `Experimental` / `Unsupported`). Supports duplicate identical monitors and batch **Enable on All Dual-Mode**.
- **Event-Driven Auto-Apply (Zero Background Polling):** Automatically re-applies Crisp `2×2` on:
  - Display mode changes (`WM_DISPLAYCHANGE`, e.g. switching into Dual-Mode)
  - Monitor wake from standby (`GUID_CONSOLE_DISPLAY_STATE`: Off → On)
  - PC resume from sleep/hibernation (`PowerModes.Resume`)
  - Uses 0% CPU and zero I2C traffic while idle, with debounced multi-pass retries for slow-waking scalers.
- **System Tray & Windows Startup:** Independent toggles for *Minimize to tray on minimize*, *Minimize to tray on close*, *Start minimized to tray*, and *Start with Windows* (automatically keeps the `HKCU\...\Run` path in sync if you move the `.exe`). Single-instance — launching again restores the tray window.
- **Universal Scans (Read-Only + Optional Experimental Mode):** Dynamic selector of universal scaler-family drivers (currently **MediaTek MST9U6 (`MT9801 / MT9802`)**) to safely run read-only scans on unlisted monitors, copy a formatted **GitHub Verification Report**, and optionally unlock experimental writes with full safety interlocks.
- **Adaptive Theme Engine:** Dark/Light modes, Neutral / Tinted-by-Accent / Custom surfaces, inline HSL color picker, Saved Themes, independent border/chrome toggles, and tablet-safe ComboBox popups.
- **Single-File GUI + CLI + On-Demand Intel UAC:** One ~350 KB executable handles GUI, tray, CLI automation, and on-demand hidden UAC elevation on Intel GPUs (no separate helper executable needed). Shares `Local\KtcMonitorDdcciMutex` with KTC Control Center so both tools never collide on DDC/CI.

---

## Supported Monitors

| Monitor | EDID | Dual-Mode | SoC / Verified Pipes | Status |
| :--- | :---: | :--- | :--- | :---: |
| **KTC M27P6S** | `SKG27AE` | `4K 160 Hz / FHD 320 Hz` | `MT9802` (`SC0 + SC1`) | **Verified** |
| **KTC M27P6** | `SKG2774` | `4K 160 Hz / FHD 320 Hz` | `MT9801` (`SC0`) | **Verified** |
| **Titan Army P275MV Plus** | `LHC907D` | `4K 160 Hz / FHD 320 Hz` | `MT9802` (`SC0`) | **Verified** |
| *Unlisted MST9U6 monitors* | *Any* | *Hybrid 2× Dual-Mode* | `MT9801 / MT9802` (`SC0..SC3`) | **Universal Scan / Experimental** |

> **LG 27GM950B** and **ASUS PG27AQWP-W** are currently `Unsupported` until live-verified scripts are confirmed on hardware.

---

## Quick Start

**Prerequisites:**
1. Windows 10 / 11 (x64).
2. **.NET 6.0 Desktop Runtime** *(not needed if using a self-contained build)*.
3. **DDC/CI = On** in the monitor's OSD.

**Steps:**
1. Run **`DualModeScaler.exe`**.
2. Switch your monitor into **Dual-Mode** via the monitor OSD or hotkey.
3. Select your monitor in the left sidebar and click **Preview (7s)** or **Enable Crisp 2×2**.
4. *(Optional)* Enable **Auto-apply when switching to Dual-Mode** + tray/startup toggles for hands-free operation.

### Intel GPU Note (`Intel IGCL`)
- **NVIDIA** and **AMD** (both iGPU and dGPU) work without Administrator rights.
- **Intel iGPU / Arc (`ControlLib.dll`)** requires Administrator elevation for raw I2C writes:
  - When running the GUI normally (non-elevated), clicking **Enable / Preview / Restore** prompts UAC on demand using a hidden copy of `DualModeScaler.exe` (keeping the GUI non-elevated).
  - For silent background **Auto-apply** on Intel GPUs without UAC prompts, run `DualModeScaler.exe` as Administrator (or via Task Scheduler).

---

## CLI Reference (`DualModeScaler.exe`)

Passing any CLI flag runs headless without opening the GUI window:

```powershell
# List all connected displays, GPU backends, EDIDs, and support tier
.\DualModeScaler.exe --list
.\DualModeScaler.exe --list --json

# Read-only status check
.\DualModeScaler.exe --status
.\DualModeScaler.exe --status --verbose

# Toggle volatile 2x2 integer scaling
.\DualModeScaler.exe --on
.\DualModeScaler.exe --off
.\DualModeScaler.exe --test                  # 7-second volatile preview with auto-restore

# Multi-monitor targeting
.\DualModeScaler.exe --on --output nvapi:gpu0/out11
.\DualModeScaler.exe --on --edid SKG2774
.\DualModeScaler.exe --on --all              # Apply to all active Dual-Mode verified displays

# Read-only universal scan across all displays (optional --driver <id>)
.\DualModeScaler.exe --scan
.\DualModeScaler.exe --scan --driver mst9u6-universal-experimental --json

# Experimental write on an unlisted compatible monitor
.\DualModeScaler.exe --test --edid <ID> --driver mst9u6-universal-experimental --experimental

# Start GUI minimized to system tray
.\DualModeScaler.exe --tray
```

---

## Build from Source

Requires **.NET 6.0 SDK** (`win-x64`):

```powershell
# Compact single-file build (~350 KB, requires .NET 6 Desktop Runtime)
powershell -ExecutionPolicy Bypass -File .\app\build.ps1

# Self-contained build (no .NET Runtime required)
powershell -ExecutionPolicy Bypass -File .\app\build.ps1 -SelfContained
```

Output is published to `app/dist/DualModeScaler.exe` (or pass `-OutDir <path>`).

---

## Contributing a New Monitor

Adding a new verified monitor or universal scaler-family driver requires **one driver class + one registration line**. See [**`ADDING_A_MONITOR.md`**](ADDING_A_MONITOR.md) for the full Pull Request guide.
