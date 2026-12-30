# Titan Army P275MV Plus — Dual-Mode `1920×1080 @ 320 Hz` Integer Scaling Fix Guide

> [!IMPORTANT]
> **Live Hardware Telemetry Confirmed (`LHC907D` / `"P275MV PLUS"`, NVIDIA NVAPI):**
> - **`0xCC 0xF1` Handshake:** **PASS** (`6E 84 EF CD AB 89 BA`)
> - **`0xCC 0x3A` / `0xCC 0x36`:** `"1.2.3"` / `"MST9U6_PanelCMIM236HGJ_L21"`
> - **Single-Pipe `SC0` Confirmed Live:**
>   - **`SC0` (`0x0014230E..17`):** `[00 00 08 01 00 00 00 00 03 00]` → `HSP=0x01080000`, `VSP=0x00000000`, `BK23_16=0x03` (Active `2×`), `BK23_17=0x00`
>   - **`SC1` (`0x0015`), `SC2` (`0x0024`), `SC3` (`0x0025`):** `[00 00 00 00 00 00 00 80 00 00]` (Idle)
> - **Volatile Write & Visual Confirmation:** `SC0` `0x00142316`: `0x03 → 0x00 → 0x03` **PASS**; tester confirmed visibly sharper output on live hardware.

---

## 1. Verdict & Root Cause

**Yes — native, zero-latency `2×` integer scaling in `1920×1080 @ 320 Hz` Dual-Mode is statically verified as fixable on the Titan Army P275MV Plus** via volatile scaler register writes (no firmware flashing, no hardware programmer, no EEPROM writes).

### Why Stock `1080p @ 320 Hz` Dual-Mode Looks Blurry Horizontally
Static analysis of `FW/ M001` proves the monitor uses a **hybrid `3840×1080 @ 320 Hz`** panel driving mode:

1. **Panel Timing Table (`VA 0x00351360`, File `0x1913E0`, Entry 2):**
   - Drives the AUO `M270QAN07.6` panel at **`Hactive = 3840`**, **`Vactive = 1080`**, `Vfreq = 240.0–325.0 Hz`, `PClk = 470–1424 MHz`.
2. **Vertical Axis (`1080 → 2160`) is Already Razor-Sharp:**
   - The scaler runs `VSP` at `1:1` (`SC_BK23_17 = 0x00` Bypass), and the AUO panel's gate driver fires pairs of physical rows simultaneously (hardware `2×` line doubling). Horizontal lines are already sharp out of the box.
3. **Horizontal Axis (`1920 → 3840`) is Forced to Bilinear Blur by `XRule_HSP` (`VA 0x005F5867`):**
   - Because the panel still expects `3840` pixels per line, the `MT9802` scaler upscales `1920 → 3840` horizontally across **two parallel pipes**:
     - **Left Pipe (`SC0`, x = `0..1919`):** RIU address **`0x00142316`** (`SC_BK23_16`)
     - **Right Pipe (`SC1`, x = `1920..3839`):** RIU address **`0x00152316`** (`SC_BK23_16`)
   - In `PQ_Main_XRule_HSP` (`VA 0x005F5867`, `IP[73]` `HSP_Y` + `IP[74]` `HSP_C`), **all 22 scaled rows (`Rows 0..21`)** hardcode **`[0x01, 0x01]` → `SC_BK23_16 = 0x03` (Bilinear interpolation)**.
   - Only `1:1` rows (`Rows 22..23`) write **`SC_BK23_16 = 0x00` (Bypass / Nearest-Neighbor)**.
4. **MStar `DDC_CMD 0xCC` RIU Access is Left Open:**
   - `AlignControl` (`VA 0x0054D159..0x0054D170`) routes `0xCC` directly to `MStarFactoryDDC` (`VA 0x00538188`) with **no factory lock**.
   - The 54-byte whitelist (`VA 0x0063F744`) and 215-entry jump table (`VA 0x0063F3E8`) expose:
     - **`0xCC 0xF1`** (`0x005388BC`) — Handshake (returns `04 EF CD AB 89`)
     - **`0xCC 0xA8`** (`0x00538DE4`) — Read 1 RIU byte via `MDrv_ReadByte` (`0x004E7A09`)
     - **`0xCC 0xA7`** (`0x00538DA6`) — Write 1 RIU byte via `MDrv_WriteByte` (`0x004E815A`)

---

## 2. Method 1: Volatile Dual-Pipe Scaler Fix (`0xCC 0xA7/0xA8`) — Recommended

Switching **`SC_BK23_16`** from `0x03` (Bilinear) to **`0x00` (Bypass / Nearest-Neighbor)** on **both** `SC0` and `SC1` turns the `MT9802` horizontal `2×` scaler into exact pixel-duplication (`1920×1080` → sharp `2×2` physical pixel blocks across the entire `3840×2160` panel) with **0 ms added latency** and native Windows `1920×1080 @ 320 Hz` desktop + full-screen game support.

### 2.1 Safety & Volatility Guarantees
- **100% Volatile:** `0x00142316` and `0x00152316` are live hardware scaler pipeline registers in `MT9802` RIU space — **never written to SPI flash or EEPROM**.
- **Instant Revert:** Writing `0x03` back, switching Dual-Mode / resolution / input, or power-cycling the monitor restores factory Bilinear `0x03` automatically.
- **EDID Lock Requirement:** Always lock any tool/script to the retail Titan Army P275MV Plus EDID ID (**`LHC907D`**, Name `"P275MV PLUS"`) before sending raw I²C `0x6E` frames so commands can never bind to a second monitor. *(Do not default-match `LHCFFFF`, which is INNOCN/JRY's generic placeholder PID shared across multiple models.)*
- **Never Call Other `0xCC` Subcommands:** Only ever use `0xCC 0xF1`, `0xCC 0xA8`, and `0xCC 0xA7` on the two exact addresses below.

### 2.2 Exact Wire Protocol (Raw DDC/CI over GPU I²C, Slave `0x6E` / 7-bit `0x37`)

Standard DDC/CI framing on I²C address `0x6E` (write) / `0x6F` (read), source byte `0x51`, length byte `0x80 | N`, trailing XOR checksum `0x6E ^ 0x51 ^ ...`:

| Operation | Payload After `0x51` | Expected Reply (from `0x6F`) |
| :--- | :--- | :--- |
| **1. Handshake (`0xCC 0xF1`)** | `82 CC F1` | `... 04 EF CD AB 89 ...` |
| **2. Read Left Pipe `SC0`** | `86 CC A8 00 14 23 16` | `... 01 [val] ...` (`0x03` stock in 1080p@320Hz; `0x00` in 4K) |
| **3. Read Right Pipe `SC1`** | `86 CC A8 00 15 23 16` | `... 01 [val] ...` (`0x03` stock in 1080p@320Hz; `0x00` in 4K) |
| **4. Enable Integer (`SC0`)** | `87 CC A7 00 14 23 16 00` | *(none — verify with Read `SC0` == `0x00`)* |
| **5. Enable Integer (`SC1`)** | `87 CC A7 00 15 23 16 00` | *(none — verify with Read `SC1` == `0x00`)* |
| **6. Restore Bilinear (`SC0`)** | `87 CC A7 00 14 23 16 03` | *(none — verify with Read `SC0` == `0x03`)* |
| **7. Restore Bilinear (`SC1`)** | `87 CC A7 00 15 23 16 03` | *(none — verify with Read `SC1` == `0x03`)* |

> [!TIP]
> **Wait 30–50 ms** between every I²C write and read transaction, and **read back** both `0x00142316` and `0x00152316` after writing to confirm both halves latched.

### 2.3 Ready-to-Run Scripts (`titan_p275mv_plus_hsp_integer.ps1` & `_diag.ps1`)
Both standalone Windows PowerShell scripts support NVIDIA NVAPI, AMD ADL2, and Intel IGCL (Intel requires an Administrator terminal) and lock strictly to **`LHC907D`** (`"P275MV PLUS"`):

1. **Daily-Use Script (concise output):** [`titan_p275mv_plus_hsp_integer.ps1`](./titan_p275mv_plus_hsp_integer.ps1)
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\titan_p275mv_plus_hsp_integer.ps1 -Mode status
   powershell -ExecutionPolicy Bypass -File .\titan_p275mv_plus_hsp_integer.ps1 -Mode on
   powershell -ExecutionPolicy Bypass -File .\titan_p275mv_plus_hsp_integer.ps1 -Mode off
   powershell -ExecutionPolicy Bypass -File .\titan_p275mv_plus_hsp_integer.ps1 -Mode test
   ```
2. **Diagnostic Script (full EDID scan, raw `0xCC` hex, all 4 pipes + `BK23_4E..58` / `BK81` read-only dump):** [`titan_p275mv_plus_hsp_integer_diag.ps1`](./titan_p275mv_plus_hsp_integer_diag.ps1)
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\titan_p275mv_plus_hsp_integer_diag.ps1 -Mode status
   powershell -ExecutionPolicy Bypass -File .\titan_p275mv_plus_hsp_integer_diag.ps1 -Mode test
   ```

If another regional revision reports a different EDID ID, pass `-EdidId <ID>` (e.g. `-Mode status -EdidId "LHC907D"`).

### 2.4 Mandatory Step 0 — Read-Only Verification Checklist (Before Any Write!)
On a physical Titan Army P275MV Plus connected over DisplayPort or HDMI:
1. Verify the monitor's EDID reports Manufacturer/Product ID **`LHCFFFF`** (Name `'P27H2V'`).
2. Send **only** `0xCC 0xF1` and confirm the reply contains **`EF CD AB 89`**.
3. While in **4K `3840×2160 @ 160 Hz`**, send `0xCC 0xA8` for `0x00142316` and `0x00152316` → expected readback: **`0x00` / `0x00`** (unscaled bypass).
4. Switch the monitor to **Dual-Mode `1920×1080 @ 320 Hz`** and repeat `0xCC 0xA8` for `0x00142316` and `0x00152316` → expected readback: **`0x03` / `0x03`** (Bilinear).
5. **Only after Step 4 confirms `0x03` / `0x03`**, write `0x00` to `0x00142316` and `0x00152316` via `0xCC 0xA7` and confirm readback `0x00` / `0x00`.

### 2.5 GPU I²C Backends (Windows / Linux)
Windows `dxva2.dll` (`SetVCPFeature`) **cannot** send raw `0xCC` frames — you must use raw GPU I²C:
- **NVIDIA (Windows):** `nvapi64.dll` (`NvAPI_I2CWriteEx` / `NvAPI_I2CReadEx` — works without Administrator rights).
- **AMD (Windows):** `atiadlxx.dll` (`ADL2_Display_WriteAndReadI2C` — works without Administrator rights on both dGPU and iGPU).
- **Intel (Windows):** `ControlLib.dll` / IGCL (`ctlI2CAccess` — **requires Administrator privileges**).
- **Linux:** Standard `/dev/i2c-*` (`i2c-dev` ioctl on slave `0x37`, matching `LHCFFFF` EDID).

### 2.6 Mode-Change Re-Application Behavior
Whenever `MT9802` re-runs `PQ_LoadScalingTable` (changing resolution, switching Dual-Mode off/on, waking from standby, or switching inputs), `XRule_HSP` re-writes `0x03` to `SC_BK23_16`. Simply re-run the two `0xCC 0xA7` writes whenever entering `1920×1080 @ 320 Hz` Dual-Mode.

---

## 3. Method 2: Host-Side `3840×1080` Custom Resolution Workaround (Zero I²C Fallback)

If raw I²C access is unavailable (or if a future firmware revision locks `0xCC`), you can bypass the `MT9802` horizontal Bilinear scaler entirely by sending **`3840×1080`** directly from the GPU so the scaler runs `1:1` horizontally (`Row 22/23` → `SC_BK23_16 = 0x00`) while the panel still doubles vertically (`1080 → 2160`):

### Exact Firmware Timing Parameters (`Entry 2 @ 0x00351360`)
Create a custom resolution (NVIDIA App / AMD Adrenalin / CRU) while the monitor is in **Dual-Mode (`FHD 320 Hz`)**:

| Parameter | Horizontal | Vertical | Firmware Bound (`0x00351360`) |
| :--- | :---: | :---: | :--- |
| **Active Pixels** | **`3840`** | **`1080`** | Exact native Dual-Mode timing |
| **Front Porch** | `48` | `5` | `VFP = 5` |
| **Sync Width** | `32` | `20` | `VSW = 20` |
| **Total Pixels** | **`4000`** | **`1105`** | `Htotal: 4000..5440`, `Vtotal: 1105..7574` |
| **Refresh Rate** | — | **`240 Hz` – `320 Hz`** | `240.0–325.0 Hz`, `PClk ≤ 1424 MHz` |

- **Pixel Clock Check:**
  - `3840×1080 @ 240 Hz` (`4000 × 1105 × 240`) = **`1060.8 MHz`** (well within `1424 MHz` limit and HDMI 2.1 / DP 1.4+DSC bandwidth).
  - `3840×1080 @ 320 Hz` (`4000 × 1105 × 320`) = **`1414.4 MHz`** (just under `1424 MHz`; some GPU drivers cap custom resolutions above the EDID's `749 MHz` Dual-Mode clock unless patched via CRU DisplayID / DSC, in which case `240 Hz` or `280–300 Hz` works cleanly).
- **Usage:** Because `3840×1080` is `2×` horizontally stretched (`32:9` logical inside `16:9` physical), either render games at `1920×1080` with **GPU Nearest-Neighbor / Integer Scaling** (or `Lossless Scaling` set to *Nearest Neighbor*, Aspect Ratio) stretched onto the `3840×1080` output.
- **Trade-off vs. Method 1:** Adds GPU composition/scaling overhead (slight latency penalty) and makes the Windows desktop stretched unless toggled per-game; **Method 1** is strictly superior whenever raw I²C is available.

---

## 4. Visual Verification (Both Screen Halves!)

Because the `MT9802` splits the `3840`-wide frame across `SC0` (left half) and `SC1` (right half), always verify **both sides of the screen**:

1. Display a `1:1` unscaled `1920×1080` test pattern containing **1-pixel alternating black/white vertical lines** and a **1×1 checkerboard** spanning both the left (`x < 960`) and right (`x > 960`) halves of the screen.
2. Inspect closely (or take a macro photo):
   - **Stock (`SC_BK23_16 = 0x03`):** Horizontal lines are sharp, while 1-pixel vertical lines smear into muddy gray/colored fringes.
   - **Half-Fixed (`SC0 = 0x00`, `SC1 = 0x03`):** Left half of the screen is razor-sharp, while the right half past the exact center line remains smeared.
   - **Fully Fixed (`SC0 = 0x00`, `SC1 = 0x00`):** Every 1-pixel logical column renders as an exact **2-physical-pixel-wide** crisp bar across the entire display with zero intermediate gray pixels.
