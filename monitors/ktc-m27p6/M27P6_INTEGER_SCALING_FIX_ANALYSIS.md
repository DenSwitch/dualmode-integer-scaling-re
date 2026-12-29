# KTC M27P6 (Non-S, `USA-1.0.8`) — Dual-Mode `1920×1080 @ 320 Hz` Integer Scaling Fix Analysis

> **Target:** KTC M27P6 (`MONITOR\SKG2774`, SoC `MT9801VWQTBG M12Y` / `MST9U6`, Open Cell `M270QAN07.6`).
> **Firmware Analyzed:** `M27P6 USA-1.0.8.bin` (`KSDA25050174`, `20250806`).
> **Status:** **Static Firmware Verified & Live Verified** (dual-pipe `SC0 + SC1` fix confirmed working on a physical KTC M27P6 unit).

---

## 1. Verdict: Does the Dual-Pipe Integer Scaling Fix Work on KTC M27P6 (`USA-1.0.8`)?

**YES — 100% register-for-register and protocol-for-protocol match.**

1. **KTC did NOT fix Dual-Mode 320 Hz horizontal blur in `USA-1.0.8`:**
   - Panel timing table `Entry 2` (`VA 0x002D348C`) outputs **`3840 × 1080 @ 240–326 Hz`** (`PClk max = 1424 MHz`) to `M270QAN07.6`.
   - Vertical scaling (`Y`) is true 1:1 bypass into hardware 2-line simultaneous T-Con driving (sharp horizontal 1 px lines).
   - Horizontal scaling (`X`, `1920 → 3840`) runs through dual parallel scaler pipes **`SC0` (`0x0014xxxx`, left half)** and **`SC1` (`0x0015xxxx`, right half)** (`0x00411180`, `0x00411BCC`).
   - `XRule_3` (`VA 0x004DF74F`) hardcodes `(1, 1)` = **`0x03` (2-tap Bilinear)** for **`IP[73]` (`HSP_Y`, `0x004A06FD`)** and **`IP[74]` (`HSP_C`, `0x004A0715`)** across all 22 scaled rows — identical to M27P6S.
2. **Exact same `DDC_CMD 0xCC` raw I2C protocol is compiled in and unlocked:**
   - **Handshake (`0xCC 0xF1` @ `0x00435A25`):** Replies **`[0x6E, 0x84, 0xEF, 0xCD, 0xAB, 0x89, <chk>]`** (byte-identical).
   - **Protocol Version (`0xCC 0x3A` @ `0x00434F24`):** Replies ASCII **`"1.1.9\0"`** (safe read-only sanity check).
   - **RIU Read (`0xCC 0xA8` @ `0x00435C21`):** 4-byte big-endian address (`b3..b6`) → calls `MDrv_ReadByte` (`0x003FF0AB`) → replies 1 byte `[0x6E, 0x81, <val>, <chk>]`.
   - **RIU Write (`0xCC 0xA7` @ `0x004359DC`):** 4-byte big-endian address (`b3..b6`) + 1-byte value (`b7`) → volatile RAM write (zero flash/NVRAM writes; resets automatically on mode change or power cycle).

---

## 2. Exact Registers to Read & Override (Both Pipes Required!)

| Pipe | Screen Half | Ratio Regs (Verify Before Write) | Filter Reg (`SC_BK23_16`) | Stock Value | Integer `2×2` Value |
|---|---|---|---|---|---|
| **`SC0`** | Left half (`x = 0..1919`) | `0x0014230E..11` (`= 0x01080000`, `HSP_EN=1`, `2.0×`)<br>`0x00142312..15` (`= 0x00000000`, `VSP_EN=0`) | **`0x00142316`** | `0x03` (Bilinear) | **`0x00`** (Nearest / Bypass) |
| **`SC1`** | Right half (`x = 1920..3839`) | `0x0015230E..11` (`= 0x01080000`, `HSP_EN=1`, `2.0×`) | **`0x00152316`** | `0x03` (Bilinear) | **`0x00`** (Nearest / Bypass) |

### What Must Change in Any Host Script / App Targeting M27P6
- **EDID Hardware Lock:** Change/add **`SKG2774`** (EDID bytes `8..11` = `4D 67 74 27`, Monitor Name `"M27P6"`).
- **Nothing else changes** — the NVAPI / ADL2 / IGCL raw I2C framing, `0xCC 0xF1` handshake verification, 4-byte `0xCC 0xA8` / `0xCC 0xA7` commands, `HSP_RATIO == 0x01080000` & `VSP_RATIO == 0x00000000` safety interlock, and dual-pipe `0x00142316` + `0x00152316` toggle are **100% identical**.

---

## 3. Safe First-Time Verification Procedure on a Real M27P6

Use the standalone diagnostic script **`m27p6_hsp_integer.ps1`** in this folder (supports NVIDIA NVAPI, AMD ADL2, and Intel IGCL; Intel requires running PowerShell as Administrator).

1. Switch the M27P6 into **Dual-Mode (`1920 × 1080 @ 320 Hz`)**.
2. **Read-only diagnostic check first (zero writes):**
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\m27p6_hsp_integer.ps1 -Mode status
   ```
   The script prints full diagnostics:
   - GPU backend + EDID lock (`SKG2774`, Monitor Name, Mfg Week/Year)
   - `0xCC 0xF1` raw handshake (`6E 84 EF CD AB 89 <chk>`)
   - `0xCC 0x3A` debug protocol string (**info-only**, e.g. `"1.1.9"` on `USA-1.0.8`; **not** a hard blocker so other M27P6 firmware versions work cleanly)
   - Full 10-byte `SC0` (`0x0014230E..17`) and `SC1` (`0x0015230E..17`) register dumps and 4-layer safety interlock status
3. **7-second auto-reverting live test (or permanent-until-mode-switch toggle):**
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\m27p6_hsp_integer.ps1 -Mode test
   powershell -ExecutionPolicy Bypass -File .\m27p6_hsp_integer.ps1 -Mode on
   powershell -ExecutionPolicy Bypass -File .\m27p6_hsp_integer.ps1 -Mode off
   ```
   `-Mode on` / `-Mode test` will **refuse to write** unless all 4 hardware interlocks pass (`EDID == SKG2774`, `0xCC 0xF1` valid, 96-bit `SC0/SC1` ratio match `0x01080000 / 0x00000000 / 0x01080000`, and both `SC_BK23_16` bytes are `0x03` or `0x00`).

> **⚠️ Safety Note:** `0xCC 0xA7` writes **only** to volatile scaler RAM — zero SPI flash or NVRAM writes. Even in the worst-case mismatch, switching modes or replugging AC power restores 100% stock state. Always send all **4 address bytes** (`b3..b6`) to `0xCC 0xA8` / `0xCC 0xA7` and never touch unverified RIU banks.

---

## 4. Alternative Zero-Register Host Workaround (`3840 × 1080`)

Just like on M27P6S, sending a native **`3840 × 1080`** signal (matching `Entry 2` @ `0x002D348C`: `Hactive=3840, Htotal=4000, Vactive=1080, Vtotal=1105`) in Dual-Mode triggers `MT9801` 1:1 horizontal bypass automatically without touching any RIU registers (works up to `240 Hz` over standard custom timings; `320 Hz` requires the `SC0/SC1` `SC_BK23_16 = 0x00` fix above for native `1920 × 1080`).
