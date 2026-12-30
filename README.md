# dualmode-integer-scaling-re

Hardware-level Dual-Mode integer scaling fixes & firmware reverse-engineering notes for various gaming monitors.

Many Dual-Mode monitors (`4K 160 / FHD 320`, `5K 165 / QHD 330`, `QHD 540 / HD 720`) are **already pixel-exact vertically** (via T-Con hardware 2-line simultaneous driving), while the scaler blurs the **horizontal axis** with a 2-tap bilinear or 4-tap polyphase filter. This repository collects:

1. **Volatile, zero-latency hardware fixes** over raw GPU I2C / DDC/CI (`NVAPI`, `ADL2`, `IGCL`, or Linux `/dev/i2c-*`) — **no firmware flashing, no SPI/EEPROM writes**; changes reset automatically on mode switch or power cycle.
2. **Zero-I2C host-side custom wire-timing fallbacks** (`3840×1080`, `5120×1440`, `2560×720`) where applicable.
3. **Full static firmware reverse-engineering notes** supporting each monitor (VCP tables, hidden protocols, EDIDs, panel timing tables, scaler pipes).

> [!WARNING]
> **Evidence & Safety Notice:** **KTC M27P6S**, **KTC M27P6**, and **Titan Army P275MV Plus** have been **verified live on physical hardware** so far. The remaining models are currently **100% static firmware analysis** awaiting first read-only confirmation from owners. **Always run a read-only check (`-Mode status` / ping) before sending any volatile write**, and never send unverified register writes or factory/ISP/OTA commands (`0xDD`, `0x82` SET, `0x7B` SET, arbitrary `0xCC` / `0x3B`). Proprietary firmware `.bin` dumps are **not** included in this repository.
>
> **Disclaimer:** Use everything in this repository **strictly at your own risk**. The author takes **no responsibility or liability** for any damage, malfunction, data loss, or warranty issues resulting from running these scripts or following these notes.

> <sub>**Author's Note:** This research and these scripts were developed primarily with AI (Google Antigravity) through static firmware reverse engineering and live probing on the author's **KTC M27P6S** (`EUR-1.0.1` / `SKG27AE`), the only monitor physically owned by the author. Other models are tested and verified by other owners — see the **Status** column in the table below.</sub>

---

## Supported & Analyzed Monitors

| Monitor | Dual-Mode | SoC / Pipes | EDID | Status | Fix Guide & Script | Firmware RE |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| **KTC M27P6S** | `4K 160` / `FHD 320` | `MT9802` (`MST9U6`, 2-pipe) | `SKG27AE` | **Live Verified** | [Guide](monitors/ktc-m27p6s/DUALMODE_INTEGER_SCALING_GUIDE.md) · [Script](monitors/ktc-m27p6s/ktc_hsp_integer.ps1) | [EUR-1.0.2](monitors/ktc-m27p6s/FIRMWARE_RE_EUR_1.0.2.md) |
| **KTC M27P6** | `4K 160` / `FHD 320` | `MT9801` (`MST9U6`, 1-pipe) | `SKG2774` | **Live Verified** | [Guide](monitors/ktc-m27p6/M27P6_INTEGER_SCALING_FIX_ANALYSIS.md) · [Daily](monitors/ktc-m27p6/m27p6_hsp_integer.ps1) · [Diag](monitors/ktc-m27p6/m27p6_hsp_integer_diag.ps1) | [USA-1.0.8](monitors/ktc-m27p6/FIRMWARE_RE_M27P6_USA_1.0.8.md) |
| **Titan Army P275MV Plus** | `4K 160` / `FHD 320` | `MT9802` (`MST9U6`, 1-pipe) | `LHC907D` | **Live Verified** | [Guide](monitors/titan-army-p275mv-plus/DUALMODE_INTEGER_SCALING_GUIDE.md) · [Daily](monitors/titan-army-p275mv-plus/titan_p275mv_plus_hsp_integer.ps1) · [Diag](monitors/titan-army-p275mv-plus/titan_p275mv_plus_hsp_integer_diag.ps1) | [M001](monitors/titan-army-p275mv-plus/FIRMWARE_RE_M001.md) |
| **Unlisted MediaTek `MST9U6`** | Hybrid `2×` Dual-Mode | `MT9801` / `MT9802` (`SC0..SC3`) | *Any* | Experimental | [Universal Script & Scanner](tools/mst9u6-universal/README.md) | [MStar `0xCC`](platforms/mediatek-mstar-cc.md) |
| **LG UltraGear+ 27GM950B** | `5K 165` / `QHD 330` | `MT9811` (`MST9U7`, 4-pipe) | `GSM5CFA`/`B` | Static RE | [Guide](monitors/lg-27gm950b/DUALMODE_QHD_330HZ_INTEGER_SCALING_GUIDE.md) | [V3.6.0](monitors/lg-27gm950b/FIRMWARE_RE_V3.6.0.md) |
| **ASUS ROG PG27AQWP-W** | `QHD 540` / `720p 720` | `RTD2739` (2-pipe `M1+S2`) | `AUS274D`/`F` | Static RE | [Guide](monitors/asus-pg27aqwp-w/DFR_720P_720HZ_INTEGER_SCALING_GUIDE.md) | [MCM107](monitors/asus-pg27aqwp-w/FIRMWARE_RE_MCM107.md) |

## Visual Proof (Native Reference vs Dual-Mode Fix)

Test pattern: [tanalin.com/_x/dual-mode-monitor-test/](https://tanalin.com/_x/dual-mode-monitor-test/)

<details>
<summary><b>KTC M27P6S</b> — Native 4K Reference vs FHD 320Hz 2×2 Integer Scaling</summary>

| Native 4K Reference (`2×2` blocks) | FHD 320Hz `2×2` Integer Scaling |
| :---: | :---: |
| ![M27P6S Native 4K Reference 2x2](monitors/ktc-m27p6s/images/fhd_integer_4k_ref_middle2.jpg) | ![M27P6S FHD 320Hz 2x2 Integer Scaling](monitors/ktc-m27p6s/images/fhd_integer_1080p_scaling_middle2.jpg) |

</details>

<details>
<summary><b>KTC M27P6</b> — Native 4K Reference vs FHD 320Hz 2×2 Integer Scaling (verified by <a href="https://www.reddit.com/user/Tobek96/">u/Tobek96</a>)</summary>

| Native 4K Reference (`2×2` blocks) | FHD 320Hz `2×2` Integer Scaling |
| :---: | :---: |
| ![M27P6 Native 4K Reference 2x2](monitors/ktc-m27p6/images/fhd_integer_4k_ref.jpg) | ![M27P6 FHD 320Hz 2x2 Integer Scaling](monitors/ktc-m27p6/images/fhd_integer_1080p_scaling.jpg) |

</details>

---

## Windows GUI & CLI App (Integer Scaling Fix)

Don't want to run PowerShell scripts manually? Download **`DualModeScaler-win-x64.zip`** from [**GitHub Releases**](https://github.com/DenSwitch/dualmode-integer-scaling-re/releases/latest) (source & docs in [**`app/`**](app/README.md), ~350 KB single-file `.NET 6.0` WPF + CLI) — supports all **Live Verified** monitors above plus universal read-only scans:

- **One-click controls:** **Enable Crisp 2×2**, **Preview (7s)** with auto-restore, **Restore Stock**, and multi-monitor **Enable on All Dual-Mode**.
- **Event-driven Auto-Apply & System Tray:** Re-applies automatically on Dual-Mode switch (`WM_DISPLAYCHANGE`), monitor wake (`GUID_CONSOLE_DISPLAY_STATE`), and PC resume — with zero background I2C polling, tray minimize options, and auto-updating Windows startup.
- **Universal Scans:** Read-only scanner for unlisted monitors with one-click **Copy GitHub Report** and optional Experimental mode.
- **Easy PR Architecture:** Adding a new verified monitor or scaler family takes one driver file + one line in the registry — see [`app/ADDING_A_MONITOR.md`](app/ADDING_A_MONITOR.md).

<details>
<summary>App Screenshots (Scaling Control, Universal Scans &amp; App Settings)</summary>

**Scaling Control &amp; Automation:**
![Integer Scaling Fix — Scaling Control](app/images/preview_control.png)

**Universal Scans:**
![Integer Scaling Fix — Universal Scans](app/images/preview_universal_scans.png)

**App Settings:**
![Integer Scaling Fix — App Settings](app/images/preview_app_settings.png)

</details>

---

## Quick Start (Windows PowerShell Scripts)

For any monitor marked **Live Verified** in the table above:

1. Switch the monitor into **Dual-Mode**.
2. Run a **strictly read-only diagnostic check** first (zero writes):
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\monitors\<model>\<script>.ps1 -Mode status
   ```
   *(Intel iGPU/Arc users: run PowerShell as Administrator; NVIDIA NVAPI and AMD ADL2 work without elevation.)*
3. If the safety interlock passes, preview (`-Mode test` — automatically reverts after 7 seconds), enable, or restore volatile `2×2` integer scaling:
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\monitors\<model>\<script>.ps1 -Mode test
   powershell -ExecutionPolicy Bypass -File .\monitors\<model>\<script>.ps1 -Mode on
   powershell -ExecutionPolicy Bypass -File .\monitors\<model>\<script>.ps1 -Mode off
   ```

### Multi-Monitor / Identical Monitors Support
All scripts support multi-monitor setups (including multiple identical units sharing the same EDID):
- `-Output <output_key>` — target one specific physical GPU output (shown alongside EDID `SN=...` when duplicates are found, e.g. `nvapi:gpu0/outX`, `adl2:adp0/dispX`, or `igcl:dev0/outX`).
- `-All` — check/apply across every matching monitor currently in Dual-Mode (safely skips monitors in native mode).

### Universal MediaTek `MST9U6` (`MT9801` / `MT9802`) Script
If you own multiple MediaTek `MST9U6` Dual-Mode monitors (or want to safely test an unlisted `MT9801`/`MT9802` Dual-Mode monitor), see [**`tools/mst9u6-universal/`**](tools/mst9u6-universal/README.md):
- Built-in whitelist for all verified `MST9U6` monitors above, with automatic single/dual-pipe detection (`SC0..SC3`).
- Read-only `-Mode scan` discovery + 5-layer safety interlock (`-EdidId <ID> -Experimental` required for unlisted monitors).

### Script Convention (Daily vs Diagnostic)
To keep everyday toggling clean while still making troubleshooting easy, verified monitors follow a **two-script convention** (where applicable):
- **`<model>_hsp_integer.ps1`** — **Daily-use script** (concise output, fast toggle for shortcuts / scripts).
- **`<model>_hsp_integer_diag.ps1`** — **Diagnostic script** (verbose output: all connected EDIDs, raw handshake / protocol version replies, and full register dumps — use this for first-time verification on a new firmware/revision or bug reports).

For a full Windows GUI + CLI app specifically for **KTC M27P6S** (with auto-apply on mode switch and presets), see [**KTC-M27P6S-Control-Center**](https://github.com/DenSwitch/KTC-M27P6S-Control-Center).

---

## Repository Structure

```text
dualmode-integer-scaling-re/
├── README.md                                  # Monitor matrix, quick start & safety notice
├── CONTRIBUTING.md                            # How to share read-only test results or new research
├── .github/ISSUE_TEMPLATE/
│   └── verification-report.md                 # Template for hardware verification reports
├── app/                                       # Windows GUI + CLI utility (Integer Scaling Fix / DualModeScaler.exe)
│   ├── README.md                              # App user guide, CLI flags & build instructions
│   ├── ADDING_A_MONITOR.md                    # 1-file Pull Request guide for new monitors/scalers
│   ├── Core/                                  # Multi-GPU raw I2C transport, driver interface & registry
│   ├── Drivers/                               # Verified monitor drivers + universal scaler scanners
│   └── Services/                              # Settings, tray, Windows startup & CLI runner
├── platforms/                                 # Shared scaler transport & protocol references
│   ├── mediatek-mstar-cc.md                   # MStar DDC_CMD 0xCC (0xF1 / 0xA8 / 0xA7) across MT9801/02/11
│   └── realtek-debug-mode.md                  # Realtek _DEBUG_MODE (0x6E/0x71 → 0x6A, 0x3A/0x3B) on RTD2739
├── monitors/
│   ├── ktc-m27p6s/                            # Live Verified (SC0 + SC1 SC_BK23_16 + macro photos)
│   ├── ktc-m27p6/                             # Live Verified (1-pipe active, daily + diag scripts + macro photos)
│   ├── titan-army-p275mv-plus/                # Live Verified (1-pipe active, daily + diag scripts)
│   ├── lg-27gm950b/                           # Static RE (4-pipe MT9811, 5K/QHD 330Hz)
│   └── asus-pg27aqwp-w/                       # Static RE (RTD2739 128B H-SU Nearest-Neighbor RAM upload)
└── tools/
    ├── mst9u6-universal/                      # Universal MST9U6 (MT9801/MT9802) script + scanner
    ├── test_1080p_integer.png                 # Local 1080p line/checkerboard test pattern
    └── show_1080p_test.ps1                    # Borderless 1:1 pattern viewer helper
```

---

## Shared Platform Notes

- [**MediaTek / MStar `DDC_CMD 0xCC`**](platforms/mediatek-mstar-cc.md) — covers **KTC M27P6S**, **KTC M27P6**, **Titan Army P275MV Plus**, and **LG 27GM950B**.
- [**Realtek `_DEBUG_MODE` (`ScalerDebug`)**](platforms/realtek-debug-mode.md) — covers **ASUS ROG PG27AQWP-W**.

---

## Contributing & Testing

Own an **LG 27GM950B** or **ASUS PG27AQWP-W**? You can help confirm whether these static-RE fixes work on real hardware by starting with a **read-only** check and opening a [Verification Report](CONTRIBUTING.md).

## Acknowledgements

- **KTC M27P6** live hardware verification & macro photos: [u/Tobek96](https://www.reddit.com/user/Tobek96/)

---

## License

[MIT](LICENSE) — provided as-is for research and personal hardware use. Macro photo test pattern by [tanalin.com](https://tanalin.com/_x/dual-mode-monitor-test/).
