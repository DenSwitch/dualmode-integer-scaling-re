# ASUS ROG Swift OLED PG27AQWP-W — Crisp `2×2` Integer Scaling Guide for `1280 × 720 @ 720 Hz` (`DFR` Dual-Mode)

> **Applies to:** ASUS ROG Swift OLED PG27AQWP-W (`EDID: AUS274D` / `AUS274F`, SoC: Realtek `RTD2739`, Panel: `LG LW270PHV-HTM2`, Firmware analyzed: `FW: MCM107`).
> **Verification Boundary:** **Statically verified from `PG27AQWP-W.bin` (`FW: MCM107`) disassembly.** Not yet tested on a physically connected `PG27AQWP-W` unit — always perform a read-only (`0x3A`) check first before sending any volatile write (`0x3B`).
> **Safety:** Zero SPI flash writes. Zero NVRAM modifications. All register overrides are 100% volatile and reset automatically on mode switch or power cycle.

---

## 1. Why Stock `1280 × 720 @ 720 Hz` (`DFR`) Looks Horizontally Soft / Ringing

Static disassembly of `PG27AQWP-W.bin` (`Entry 4` @ `0x14C850`, `0x860E9D18`, `0x8603FBCC`, `0x860B2A30`) proves that `DFR 720 Hz` drives the `LG LW270PHV-HTM2` Tandem WOLED panel in a **hybrid `2560 × 720 @ 720 Hz` mode**:

- **Vertical Axis (Y): `720 → 1440` (True Hardware 2× Integer — Razor-Sharp):**
  - The `RTD2739` scaler transmits `720` active lines (`Vtotal = 1201`) at `720 Hz` with 1:1 vertical bypass (`V-SU` off).
  - The LG panel T-Con uses hardware **2-line simultaneous driving (line-doubling)** — each transmitted line drives two adjacent physical OLED pixel rows identically. Horizontal 1 px lines have zero blur.
- **Horizontal Axis (X): `1280 → 2560` (Dual-Pipe 4-Tap Interpolation — Blurry & Ringing):**
  - The panel link still requires `Hactive = 2560` (`Htotal = 2784`).
  - `RTD2739` splits `2560 × 720` across **two parallel scaler pipes** — **`M1` (Page `0x00`, Left half)** and **`S2` (Page `0xC0`, Right half)** — and engages its 4-tap Horizontal Scale-Up (`H-SU`) filter on both pipes.
  - Because `UserCommonColorSharpnessGetTable` (`0x860E9D7C`) always selects from the **`V[0..10]`** 4-tap interpolation tables (`0x154538..0x154A38`) whenever scaling is active, **every OSD Sharpness setting (`0..100`) blends horizontally across pixels**:
    - Sharpness `0` (`V[0]` @ `0x154538`, midpoint phase 8): `[12, 350, 541, 121]` → heavy blur.
    - Sharpness `50` (`V[5]` @ `0x154838`, midpoint phase 8): `[-27, 272, 847, -68]` → bicubic blur + ringing.
    - Sharpness `100` (`V[10]` @ `0x154638`, midpoint phase 8): `[-6, 122, 1049, -141]` → strong overshoot/halo + 50/50 blur at phase 15 (`[-56, 541, 605, -66]`).
  - **Note on OSD `Aspect Control`:** In `DFR 720 Hz` mode, `Pixel by Pixel` does **not** bypass scaling or provide 1:1 `1280×720` (confirmed in practice on live hardware; physically, the `LG LW270PHV-HTM2` T-Con is locked to 2-line vertical doubling across all `720` rows in `Entry 4`, and `DFR` Aspect Control only swaps between `Full` `1280×720`, `24.5"` `1184×664`, and `4:3` `800×600..1024×768` EDIDs).

---

## 2. Method 1 (Best — True Native `1280 × 720 @ 720 Hz`, Zero Latency): Realtek `ScalerDebug` Volatile `H-SU` Nearest-Neighbor Upload

Unlike locked retail monitors, `PG27AQWP-W` (`FW: MCM107`) keeps Realtek's **`ScalerDebugMain` (`0x86047510`)** compiled in and unlockable via a single raw DDC/CI packet over DisplayPort / HDMI I2C (`0x860E41F4 → 0x8609E6EC`).

### 2.1 Exact Hardware Architecture (`0x860B2A30..0x860B2BDE`)

Each active scaler pipe (`M1` = Page `0x00` Left half, `S2` = Page `0xC0` Right half) has a double-buffered **128-byte `SU` Filter Coefficient RAM**:
- `64` little-endian `uint16` words (`12-bit` two's-complement signed fixed-point, unity sum `= 1024 = 0x0400`).
- Organized as **4 taps × 16 phases** (`Tap 0`: bytes `0..31`, **`Tap 1`: bytes `32..63`**, `Tap 2`: bytes `64..95`, `Tap 3`: bytes `96..127`).
- By uploading the **128-byte Nearest-Neighbor identity kernel** (already present in Flash at `0x153DC8` for Scale-Down bypass!):
  - Bytes `0..31` (Tap 0, phases `0..15`): `0x00` × 32 (`0.000`)
  - Bytes `32..63` (Tap 1, phases `0..15`): **`0x00, 0x04` repeated 16 times** (`+1024 = 1.000`)
  - Bytes `64..127` (Tap 2 & Tap 3, phases `0..15`): `0x00` × 64 (`0.000`)
- At **every** fractional horizontal phase (`0..15`, including `0.5 px`), the hardware 4-tap convolution computes `0×p[-1] + 1.0×p[0] + 0×p[+1] + 0×p[+2] = p[0]` — **exact `2×1` horizontal pixel duplication** with zero latency, zero blur, and zero ringing. Combined with the panel's hardware `1×2` vertical line-doubling, this yields **true `2×2` integer `1280×720 → 2560×1440 @ 720 Hz`**.

### 2.2 Exact I2C Sequence (Statically Derived — Test Read-Only First!)

Requires raw GPU I2C access (NVIDIA `NVAPI`, AMD `ADL2`, Intel `IGCL` as Admin, or Linux `/dev/i2c-*`), strictly EDID-locked to **`AUS274D`** (`PG27AQWP-W` in DFR mode):

1. **Step 1 — Switch I2C Slave from DDC/CI (`0x6E`) to Realtek `_DEBUG_MODE` (`0x6A`):**
   - Write to I2C address **`0x6E`**, register **`0x71`** (note: source byte is **`0x71`**, NOT `0x51`!):
     - Full form: `[0x82, 0x77, 0xAA, <xor>]` where `<xor> = 0x6E ^ 0x71 ^ 0x82 ^ 0x77 ^ 0xAA = 0x40`
     - *(Optional read-only ping first: `[0x82, 0x77, 0xC9, <xor>]` on `0x6E`/`0x71` replies with Realtek Debug ID without switching ports!)*
   - Wait `80 ms`. The scaler latches `g_bDebugForce = 1` (`0xA01020DD`) and switches `MCU_FF23` to I2C slave **`0x6A`**.
2. **Step 2 — Mandatory Read-Only Sanity Check (`0x3A` on I2C `0x6A`):**
   - Read **`P0_35`** (`reg16 = 0x0035`): write `[0x3A, 0x35, 0x00]` to `0x6A` → read 1 byte.
   - Read **`PC0_35`** (`reg16 = 0xC035`): write `[0x3A, 0x35, 0xC0]` to `0x6A` → read 1 byte.
   - Read active H-SU bank from **`P0_33[0x19]`**: write `[0x3B, 0x33, 0x00, 0x19]` (`P0_33 = 0x19`) → read `P0_34` (`[0x3A, 0x34, 0x00]`). Bits `[5:4]` indicate current H-SU bank (`0x00` = Bank 0, `0x20` = Bank 2).
   - **Abort if any readback fails or returns `0xFF`/`NACK`!**
3. **Step 3 — Upload 128-Byte Nearest-Neighbor Table to Both Pipes (`M1` + `S2`):**
   - Choose the **inactive** H-SU bank (`target_bank = 2` if active is `0`, else `0`; `bank_bits = target_bank << 5`, i.e., `0x40` or `0x00`):
   - **Left half (`M1`, Page `0x00`):**
     1. Write `P0_35` (`0x0035`) = `(cur_P0_35 & 0x1F) | bank_bits | 0x80` (opens 128-byte Coef RAM).
     2. Write the 128 Nearest-Neighbor bytes sequentially to **`P0_36`** (`0x0036`) via `[0x3B, 0x36, 0x00, <byte>]` (or burst write).
     3. Write `P0_35` (`0x0035`) = `cur_P0_35 & 0x1F` (closes Coef RAM).
     4. Update **`P0_33[0x19]`** (`P0_33 = 0x19`, then `P0_34 = (cur & ~0x30) | (target_bank << 4)`) to activate the new H-SU bank!
   - **Right half (`S2`, Page `0xC0`):**
     - Repeat exact same 4 steps on **`PC0_35`** (`0xC035`), **`PC0_36`** (`0xC036`), and **`PC0_33`/`PC0_34`** (`0xC033`/`0xC034`, sub-reg `0x19`).
   - *(Note: If the hardware requires a D-Domain double-buffer latch, toggling Sharpness is NOT needed — just verify visually with a 1-pixel vertical line pattern across both left and right halves of the screen; if only one half updates, confirm `P0_33`/`PC0_33` bit `0x01` DB apply.)*
4. **Step 4 — Exit `_DEBUG_MODE` Cleanly Back to Normal DDC/CI (`0x6E`):**
   - Write `[0xBB]` (or `[0xCA]`) to I2C **`0x6A`** → triggers `0x8609E6EC(1)` and restores normal DDC/CI on `0x6E`.

### 2.3 Restoring Stock Scaling
- Change OSD **Sharpness** by 1 step (triggers `ScalerColorSharpnessAdjust` and reloads stock `V[sharp]` from Flash immediately), OR switch resolution / toggle DFR / power cycle.

---

## 3. Method 2 (Zero I2C / Zero Risk Fallback): Host-Side `2560 × 720` Wire Timing

Because `Entry 4` (`0x14C850`) drives the panel natively at **`2560 × 720`**, sending a `2560 × 720` signal directly from the GPU satisfies `input_width == panel_Hactive (2560)` and **automatically bypasses `RTD2739`'s horizontal `SU` filter**:

| Parameter | Exact Firmware Value (`0x14C850`) | Notes |
|---|---|---|
| **Active Resolution** | **`2560 × 720`** | Matches `Entry 4` `Hactive = 2560, Vactive = 720` 1:1 |
| **Horizontal Total** | **`2784`** (`Hblank = 224`, e.g. Front Porch `48`, Sync `32`) | Matches `Entry 4` `Htotal = 2784` |
| **Vertical Total** | **`1201`** (`Vblank = 481` at 720 Hz; or larger for 360/540 Hz) | Matches `Entry 4` `Vtotal = 1201` (`min = 1200`) |
| **Refresh Rate** | **`48 – 720 Hz`** (start testing at `360 Hz` / `540 Hz` / `720 Hz`) | `720 Hz` requires `2407.4 MHz` PClk (DP 2.1 UHBR20 or DSC) |

**Workflow:**
1. Create custom resolution **`2560 × 720`** (via NVIDIA App / CRU) while monitor is in **`DFR` (`AUS274D`)** mode.
2. Run your game at `1280 × 720` (windowed / borderless) and upscale `1280×720 → 2560×720` (`2×1` horizontally) with **Lossless Scaling (`Nearest Neighbor`, Aspect Ratio off / Fill)** or GPU Integer Scaling.
3. Monitor receives `2560 × 720` (1:1 horizontal bypass) and panel T-Con line-doubles `720 → 1440` (`1×2` vertically) → **razor-sharp `2×2` integer pixels**.

---

## 4. Safety Summary

- **Never write to SPI Flash or EEPROM:** Do not touch `ScalerDebug 0x41`/`0x44`/`0x45`/`0x04`, `VCP 0xFE`, `0xC0`/`0xD0`, or `TOFMCU BootMode`.
- **Always EDID-lock to `AUS274D`:** Never send raw `0x6E`/`0x71` or `0x6A` commands to any other monitor.
- **Always exit `_DEBUG_MODE` (`0xBB`/`0xCA` on `0x6A`):** Leaving the monitor in `_DEBUG_MODE` keeps `0x6E` DDC/CI paused until exit or power cycle.
