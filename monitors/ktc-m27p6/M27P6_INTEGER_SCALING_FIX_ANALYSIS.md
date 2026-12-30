# KTC M27P6 (`USA-1.0.8`) — Dual-Mode `1920×1080 @ 320 Hz` Integer Scaling Fix

> **Target:** KTC M27P6 (`MONITOR\SKG2774`, SoC `MT9801VWQTBG M12Y` / `MST9U6`, Open Cell `M270QAN07.6`).
> **Firmware Analyzed:** `M27P6 USA-1.0.8.bin` (`KSDA25050174`, `20250806`).
> **Status:** **✅ Live Hardware & Macro-Photo Verified** on a physical KTC M27P6 (`SKG2774`, AMD ADL2; verified by [u/Tobek96](https://www.reddit.com/user/Tobek96/)).

## Subpixel Macro Comparison (Native 4K Reference vs FHD `320 Hz`, `SC0 = 0x00`)

Test pattern: [tanalin.com/_x/dual-mode-monitor-test/](https://tanalin.com/_x/dual-mode-monitor-test/)

| Native 4K Reference (`2×2` blocks) | FHD 320Hz `2×2` Integer Scaling (`SC0 = 0x00`) |
| :---: | :---: |
| ![M27P6 Native 4K Reference 2x2](images/fhd_integer_4k_ref.jpg) | ![M27P6 FHD 320Hz 2x2 Integer Scaling](images/fhd_integer_1080p_scaling.jpg) |

---

## 1. Summary & Key Hardware Finding (`MT9801` Single-Pipe `SC0`)

1. **KTC did NOT fix Dual-Mode 320 Hz horizontal blur in `USA-1.0.8`:**
   - Panel timing table `Entry 2` (`VA 0x002D348C`) outputs **`3840 × 1080 @ 240–326 Hz`** (`PClk max = 1424 MHz`) to `M270QAN07.6`.
   - Vertical scaling (`Y`) is 1:1 bypass into hardware 2-line simultaneous T-Con driving (sharp horizontal 1 px lines).
   - `XRule_3` (`VA 0x004DF74F`) hardcodes `(1, 1)` = **`0x03` (2-tap Bilinear)** for `IP[73]` (`HSP_Y`, `0x004A06FD`) and `IP[74]` (`HSP_C`, `0x004A0715`) across all 22 scaled rows.
2. **Important `MT9801` vs `MT9802` Pipe Difference (Confirmed Live):**
   - Unlike M27P6S (`MT9802`, which splits `3840×1080` across dual pipes `SC0` + `SC1`), live readback on a physical M27P6 (`MT9801`) proved it drives the **entire `3840×1080` screen via single-pipe `SC0` (`0x0014230E..17`)**:
     - `SC0` (`0x0014230E..17`): **`[00 00 08 01 00 00 00 00 03 00]`** → `HSP=0x01080000`, `VSP=0x00000000`, **`BK23_16=0x03`** (Active `2.0×`)
     - `SC1` (`0x0015230E..17`): `[00 00 00 00 00 00 00 80 00 00]` (Idle)
     - `SC2` (`0x0024230E..17`): `[00 00 00 00 00 00 00 80 00 00]` (Idle)
   - Setting **`0x00142316 = 0x00`** via `0xCC 0xA7` makes **every 1 px vertical line and RGB dot across the entire screen a razor-sharp `2×2` physical pixel square**, visually indistinguishable from native 4K 2×2 (see [images/fhd_integer_1080p_scaling.jpg](images/fhd_integer_1080p_scaling.jpg) vs [images/fhd_integer_4k_ref.jpg](images/fhd_integer_4k_ref.jpg)).
   - Both scripts in this folder still **auto-detect** any active pipe among `SC0` (`0x0014`), `SC1` (`0x0015`), and `SC2` (`0x0024`) with `HSP=0x01080000 & VSP=0x00000000`, so they handle both single-pipe and multi-pipe modes automatically.

---

## 2. Exact Registers & `0xCC` Wire Protocol

- **EDID Hardware Lock:** `SKG2774` (`4D 67 74 27`, Monitor Name `"M27P6"`).
- **Handshake (`0xCC 0xF1` @ `0x00435A25`):** Replies `[0x6E, 0x84, 0xEF, 0xCD, 0xAB, 0x89, <chk>]`.
- **Debug Protocol Version (`0xCC 0x3A` @ `0x00434F24`):** Replies `"1.1.9\0"` on `USA-1.0.8` (logged info-only in diagnostic mode; **not** a hard blocker so other M27P6 firmware versions work cleanly).
- **RIU Read / Write (`0xCC 0xA8` / `0xCC 0xA7`):** 4-byte big-endian address (`b3..b6`).

| Pipe | Ratio Regs (Interlock) | Filter Reg (`SC_BK23_16`) | Stock | Integer `2×2` | Live Status (`SKG2774`) |
|---|---|---|---|---|---|
| **`SC0`** | `0x0014230E..11` (`= 0x01080000`)<br>`0x00142312..15` (`= 0x00000000`) | **`0x00142316`** | `0x03` (Bilinear) | **`0x00`** (Nearest / Bypass) | **Active (Full Width)** |
| `SC1` | `0x0015230E..15` | `0x00152316` | `0x00` | Auto-toggled only if active | Idle on `MT9801` |
| `SC2` | `0x0024230E..15` | `0x00242316` | `0x00` | Auto-toggled only if active | Idle on `MT9801` |

---

## 3. Ready-to-Use Scripts in This Folder

Both scripts support **NVIDIA NVAPI**, **AMD ADL2**, and **Intel IGCL** (Intel requires running PowerShell as Administrator) and enforce all 4 hardware safety interlocks (`EDID == SKG2774`, `0xCC 0xF1` checksummed handshake, `SC0` 64-bit ratio match, and `SC_BK23_16 ∈ {0x03, 0x00}`):

1. **`m27p6_hsp_integer.ps1`** — **Clean daily-use script** (concise output):
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\m27p6_hsp_integer.ps1 -Mode status
   powershell -ExecutionPolicy Bypass -File .\m27p6_hsp_integer.ps1 -Mode on
   powershell -ExecutionPolicy Bypass -File .\m27p6_hsp_integer.ps1 -Mode off
   powershell -ExecutionPolicy Bypass -File .\m27p6_hsp_integer.ps1 -Mode test
   ```
2. **`m27p6_hsp_integer_diag.ps1`** — **Full diagnostic script** (prints all connected EDIDs, raw `0xCC 0xF1` & `0xCC 0x3A` replies, and full 10-byte `SC0`/`SC1`/`SC2` register dumps — useful if testing on another M27P6 regional firmware or revision).

> **Safety Note:** `0xCC 0xA7` writes **only** to volatile scaler RAM — zero SPI flash or NVRAM writes. Switching Dual-Mode, changing resolution, or replugging AC power restores stock `0x03` immediately.

---

## 4. Alternative Zero-Register Host Workaround (`3840 × 1080`)

Sending a native **`3840 × 1080`** custom timing (matching `Entry 2` @ `0x002D348C`: `Hactive=3840, Htotal=4000, Vactive=1080, Vtotal=1105`) in Dual-Mode triggers `MT9801` 1:1 horizontal bypass automatically without touching any RIU registers (up to `240 Hz`; full `320 Hz` native `1920×1080` requires the `SC0` `0x00142316 = 0x00` override above).
