# ASUS ROG Swift OLED PG27AQWP-W Complete Firmware Reverse Engineering Encyclopedia (`PG27AQWP-W.bin` — `FW: MCM107`)

> **Target:** ASUS ROG Swift OLED PG27AQWP-W 27" QHD 540Hz / HD 720Hz Dual-Mode Tandem WOLED Monitor (`EDID: AUS274F` / `AUS274D`, OEM ODM: Amtran, SoC: Realtek **`RTD2739`**, Panel: **`LG LW270PHV-HTM2`**, Proximity MCU: **`TOFMCU`**).
> **Firmware Build:** **`FW :MCM107`** · Build Date **`20260914`** · DFR EDID **`202510021925`** · QHD EDID **`202510071616`** · File size **`3,276,800` bytes (`0x320000`)**.
> **Audience:** Firmware researchers, reverse engineers, and display-pipeline engineers seeking a byte-accurate technical reference of the `PG27AQWP-W` firmware.
>
> **Safety Legend (used throughout every table):**
> - **`🟢 SAFE`** — Pure read-only (`GET`) or normal, reversible user setting (`SET`).
> - **`🟡 CAUTION`** — Triggers video/HPD re-train, EDID/DFR mode switch, OLED Anti-Flicker EDID swap, Pixel Cleaning, or volatile debug-port switching (`0x6E ↔ 0x6A`).
> - **`🔴 DANGER`** — Direct arbitrary hardware register writes (`ScalerDebug 0x3B` / `0x05`), I2C/EEPROM/SPI flash access (`0x41`/`0x44`/`0x45`), OGC/OCC online calibration overwrites (`0x0E0080`), Factory `0xC0`/`0xD0` writes, `OLED Care Track Reset`, or `Burning Flag`. **Never send blindly.**

---

## Table of Contents

1. [Evidence & Verification Boundary](#1-evidence--verification-boundary)
2. [Hardware Architecture, Realtek `RTD2739` (`TR9` MIPS16e) & Flash/Memory Map](#2-hardware-architecture-realtek-rtd2739-tr9-mips16e--flashmemory-map)
3. [Panel Timing Table (`LG LW270PHV-HTM2`), Dual-Mode `720p @ 720 Hz` (`DFR`) Scaling & Integer Fix](#3-panel-timing-table-lg-lw270phv-htm2-dual-mode-720p--720-hz-dfr-scaling--integer-fix)
4. [Standard & ASUS Vendor DDC/CI VCP Reference (Capabilities + 79 GET / 52 SET)](#4-standard--asus-vendor-ddcci-vcp-reference-capabilities--79-get--52-set)
5. [Hidden Protocol #1: Realtek `ScalerDebug` (`I2C 0x6A`) & Single-Packet Unlock (`0x71 ... 0xAA`)](#5-hidden-protocol-1-realtek-scalerdebug-i2c-0x6a--single-packet-unlock-0x71--0xaa)
6. [Hidden Protocol #2: ASUS Custom `0xC0`/`0xD0`, `VCP 0xFE [10 0F]` & Realtek OGC/OCC Calibration](#6-hidden-protocol-2-asus-custom-0xc00xd0-vcp-0xfe-10-0f--realtek-ogcocc-calibration)
7. [Complete Parse of All 180 Embedded EDIDs (`AUS274D` DFR & `AUS274F` QHD — 66 Unique Profiles)](#7-complete-parse-of-all-180-embedded-edids-aus274d-dfr--aus274f-qhd--66-unique-profiles)
8. [Decoded OSD Feature Inventory (OLED Care, Neo Proximity Sensor, ELMB/BFI, Aspect Control)](#8-decoded-osd-feature-inventory-oled-care-neo-proximity-sensor-elmbbfi-aspect-control)
9. [Complete Factory Service Menu Breakdown & OLED Care Warranty Trackers](#9-complete-factory-service-menu-breakdown--oled-care-warranty-trackers)
10. [Hardware Limits & Safety Boundaries](#10-hardware-limits--safety-boundaries)

---

## 1. Evidence & Verification Boundary

1. **Static Firmware Reverse Engineering (`PG27AQWP-W.bin`, `FW: MCM107`):** 100% of addresses, register offsets, coefficient tables, EDID structures, protocol handlers, and decoded OSD/Factory strings were extracted directly from the uncompressed `3,276,800`-byte firmware binary using byte-exact Little-Endian MIPS16e (`Realtek TR9` / `RLX` with custom `EXTEND + lui` encoding) disassembly and binary structure parsing.
2. **Live Hardware Verification Status:** **NOT performed** (no physical `PG27AQWP-W` unit was connected during this analysis). All DDC/CI commands, `ScalerDebug` (`0x6A`) unlock sequences, and `P0_35`/`P0_36`/`PC0_35`/`PC0_36` volatile register sequences are **statically verified only** and must be tested read-only (`0x3A`) first on live hardware before attempting any volatile write (`0x3B`).

---

## 2. Hardware Architecture, Realtek `RTD2739` (`TR9` MIPS16e) & Flash/Memory Map

### Hardware Identification

| Property | Observed Value | Evidence Offset (`PG27AQWP-W.bin`) |
|---|---|---|
| **Monitor Model** | `ROG Swift PG27AQWP-W` (`PG27AQWP-W`) | `0x0EFE54`, `0x0F5415`, `0x148560`, `0x148E90` |
| **EDID IDs** | **`AUS274F`** (Native QHD `540 Hz`) · **`AUS274D`** (Dual-Mode DFR `720 Hz`) · Serial template `R1LMAS000001` | `0x300200..0x319920` (180 EDIDs) |
| **OEM / ODM Manufacturer** | **Amtran** (`Amtran Production Flag` in Factory Menu) | `0x148385` |
| **Main Scaler SoC** | **Realtek `RTD2739`** (`ASUS   RTD2739`) | `0x148210` |
| **CPU Core / ISA** | **32-bit Realtek `TR9` / `RLX` MIPS16e** (Little-Endian, 16-bit/32-bit mixed + Realtek custom `EXTEND + op2=0x0D (bit5=1)` **`lui rx, imm16`**) | `0x000000..0x0F5000` |
| **OLED Open Cell Panel** | **`LG LW270PHV-HTM2`** (27" 4th-Gen Tandem WOLED, `2560×1440 @ 540 Hz` / `2560×720` line-doubled `@ 720 Hz`) | `0x148260`, `0x14C710..0x14C89F` |
| **Co-Processor (Proximity)** | **`TOFMCU`** (Dedicated Time-of-Flight Neo Proximity Sensor MCU, supports `TOFMCU BootMode` & `TOF Tailored Mode Sec`) | `0x148438` |
| **Firmware Build** | **`FW :MCM107`** · Date **`20260914`** · DFR EDID `202510021925` · QHD EDID `202510071616` | `0x00F800`, `0x14818C`, `0x300000`, `0x310000` |

### `PG27AQWP-W.bin` Flash Layout (`3,276,800` bytes / `0x320000`, Uncompressed XIP)

Unlike compressed MStar images, `PG27AQWP-W.bin` is a **flat, uncompressed Execute-In-Place (XIP) SPI flash image** directly mapped at KSEG0 VA **`0x86000000`**:

| File Offset | Size | XIP Virtual Address | Entropy / Type | Contents |
|---|---|---|---|---|
| `0x000000 – 0x00F7FF` | `62 KB` | `0x86000000 – 0x8600F7FF` | `6.66` Code | Exception/ISR vectors (`0x00006A`), core delay helpers (`0x0002A8`/`0x0002BC`), ASUS custom DDC (`0x002718..0x003EF0`), ASUS Vendor VCP GET/SET (`0x007E58..0x008A00`) |
| `0x00F800 – 0x00F807` | `8 B` | `0x8600F800` | Header | Firmware tag `"MCM107\xFF\xFF"` followed directly by MIPS16e code at `0x00F808` |
| `0x00F808 – 0x0F53F7` | `919 KB` | `0x8600F808 – 0x860F53F7` | `6.38–7.17` Code | Complete Realtek `RTD2739` firmware: VCP GET/SET (`0x033224..0x034600`), `ScalerColorSharpnessAdjust` (`0x03FBCC`), **`ScalerDebugMain` (`0x047510`)**, DDCCI/Debug ISR (`0x082400`, `0x09D0D0..0x09E860`), Scaling engine (`0x0A5000..0x0B3C00`), `VCP 0xFE` hook (`0x0D3CB0`), OGC/OCC (`0x0E0080`), **`UserCommonDdcciSwitchMode` (`0x0E41F4`)** |
| `0x0F53F8 – 0x0F5AC3` | `1.7 KB` | `0x860F53F8 – 0x860F5AC3` | ASCII | 2× MCCS 2.2 DDC/CI Capabilities strings (`868` bytes each, `0x0F53F8` & `0x0F5760`) |
| `0x0F5AC4 – 0x147FFF` | `329 KB` | `0x860F5AC4 – 0x86147FFF` | Mixed | Lookup tables, OLED compensation/gamma/HDR LUTs, DP/HDMI PHY tables, panel timing structs (**`0x14C710..0x14C89F`**) |
| `0x148000 – 0x154FFF` | `52 KB` | `0x86148000 – 0x86154FFF` | Data/Tables | **Factory Service Menu strings (`0x148070..0x148460`)**, Panel Timing Table (`0x14C710..0x14C89F`), **Scale-Up (`SU`) 22-entry filter table pointer array (`0x153CB0`)**, **`tSU_COEF_BYPASS` (`0x153DC8`)**, **`H[0..10]` (`0x153FB8..0x1544B8`)**, **`V[0..10]` (`0x154538..0x154A38`)** |
| `0x155000 – 0x176FFF` | `136 KB` | `0x86155000 – 0x86176FFF` | Fonts/GFX | Proportional OSD bitmap fonts & UI icons |
| `0x177000 – 0x190FFF` | `104 KB` | `0x86177000 – 0x86190FFF` | Strings | Multi-language OSD string database (custom font-index encoded, `0xFF`-terminated; 2,525 strings) |
| `0x191000 – 0x2FFFFF` | `1,468 KB` | `0x86191000 – 0x862FFFFF` | `0xFF` Pad | Unused erased SPI flash space |
| `0x300000 – 0x30FFFF` | `64 KB` | `0x86300000 – 0x8630FFFF` | EDID Bank A | **`DFR EDID 202510021925`** — All `AUS274D` (`720p @ 720 Hz` Dual-Mode) EDIDs (`0x300200..`) |
| `0x310000 – 0x31FFFF` | `64 KB` | `0x86310000 – 0x8631FFFF` | EDID Bank B | **`EDID 202510071616`** — All `AUS274F` (`1440p @ 540 Hz` Native QHD) EDIDs (`0x310200..0x319920`) + trailing checksum byte `0x8C` at `0x31FFFF` |

### `RTD2739` (`TR9`) Virtual Address Space & 4-Byte-Stride MMIO Rule

Proved statically via `lui` histogram (`7,610` hits `0xA010xxxx`, `5,873` hits `0xA000..0xA004xxxx`) and HAL helpers (`0x860B3AD8`, `0x86047820`):

- **`0x86000000 – 0x8631FFFF`**: SPI Flash XIP (`file_offset = VA - 0x86000000`).
- **`0xA0000000 – 0xA004FFFF`**: **Hardware Scaler & MCU MMIO Registers (4-Byte Stride!)**:
  - Every legacy 16-bit Realtek Page/Offset register `reg16 = (page << 8) | offset` maps to **`VA = 0xA0000000 + (reg16 * 4)`**:
    - `0xA000xxxx` = Pages `0x00..0x3F` (e.g., `P0_35` = `0xA00000D4`, `P0_36` = `0xA00000D8`)
    - `0xA001xxxx` = Pages `0x40..0x7F` (M2 pipe: `P40_27` = `0xA001009C`, etc.)
    - `0xA002xxxx` = Pages `0x80..0xBF` (S1 pipe: `P80_30` = `0xA00200C0`, etc.)
    - `0xA003xxxx` = Pages `0xC0..0xFF` (S2 pipe: **`PC0_35` = `0xA00300D4`**, **`PC0_36` = `0xA00300D8`**; MCU DDC/Debug: **`MCU_FF20..MCU_FF2E` = `0xA003FC80..0xA003FCB8`**)
    - `0xA004xxxx` = Extended Pages `0x100..0x13F`
- **`0xA0100000 – 0xA010FFFF`**: **Uncached System SRAM / Global Variables:**
  - `0xA01001F5` (`+501`): Realtek Debug active page register (`0x9F`)
  - `0xA010111C` (`+4380`): `g_pucDebugRxBuf[]` (`ScalerDebug` I2C RX buffer)
  - `0xA01015A0` (`+5536`): `g_pucDdcciRxBuf[128]` (DDC/CI RX buffer)
  - `0xA0101620` (`+5664`): `g_pucDdcciTxBuf[128]` (DDC/CI TX buffer)
  - `0xA0101C94` (`+7316`) & `0xA0101D24` (`+7460`): Main OSD / `UserPref` NVRAM-backed structs
  - `0xA01020DD` (`+8413`): `g_bDebugForce` (latched to `1` by `[0x71 ... 0xAA]` to keep `_DEBUG_MODE` active)
  - `0xA01020EF` (`+8431`): `g_bRunDdcciCommand` (`ScalerDebug` command-ready flag)
  - `0xA0102319` (`+8985`): `g_bDebugDisabled` (`0` = `ScalerDebugMain` active, `1` = bypassed)
- **`0xA510xxxx`, `0xB1A0xxxx`, `0xB580xxxx`**: CPU clock/timer/peripheral control blocks.

### Key Firmware Functions (`VA = 0x86000000 + offset`)

| Function / Symbol | VA | Role |
|---|---|---|
| `ScalerSetDataPortByte(port, sub, val)` | `0x860B3AD8` (`541` calls) | Writes `sub → port`, `val → port+1` (`0xA0000000 + reg*4`) |
| `ScalerSetDataPortBit(port, sub, and, or)` | `0x860B3A78` (`453` calls) | Read-modify-write on indexed scaler DataPort |
| `ScalerBurstWrite(ptr, len, bank, reg, type)` | `0x8603B694` (`86` calls) | Burst-loads LUT/filter tables (e.g. 128-byte `SU` coefs to `P0_36`/`PC0_36`) |
| `ScalerColorSharpnessAdjust()` | `0x8603FBCC` | Dispatches multi-pipe `SU` table upload to `0x860B2A30` |
| `ScalerScalingSetScalingUpCoef()` | `0x860B2A30` | Programs `P0_35`/`P0_36`/`P0_33[0x19]` and `PC0_35`/`PC0_36`/`PC0_33[0x19]` |
| `UserCommonColorSharpnessGetTable()` | `0x860E9D18` | Selects `H[0..10]` (`0x860DCA7C`) or `V[0..10]` (`0x860DCA9C`) |
| `UserInterfaceDdcciHandler()` | `0x86033A64` | Main DDC/CI dispatcher (`0x0D3CB0` → `0x003DF8` → MCCS `01/03/07/0C/F3`) |
| `UserCommonDdcciSwitchMode()` | `0x860E41F4` | Intercepts `RxBuf[0] == 0x71` (`0x77 0xAA` / `0xAA`) → unlocks `_DEBUG_MODE` |
| `ScalerMcuDdcciSwitchPort(mode)` | `0x8609E6EC` | `mode=1` → DDC/CI `0x6E`; `mode=0` → Realtek `_DEBUG_MODE` `0x6A` |
| `ScalerDebugMain()` | `0x86047510` | Full Realtek I2C Debug engine (`0x3A` Read, `0x3B` Write, `0x80`, `0xAA..0xCA`) |
| `DdcciHook_VcpFE()` | `0x860D3CB0` | Hidden `SET VCP 0xFE [0x10 0x0F ...]` calibration/brightness hook |
| `DdcciHook_AsusC0D0()` | `0x86003DF8` | ASUS top-level `DDC_CMD 0xC0` / `0xD0` factory & service tunnel |
| `AsusVendorVcpGet()` / `AsusVendorVcpSet()` | `0x86007E58` / `0x86008410` | ASUS DisplayWidget VCP `0xE0..0xFF` handlers |
| `DdcSendTxMessage()` | `0x860E3D08` | Finalizes checksum and triggers DDC/CI I2C TX |

---

## 3. Panel Timing Table (`LG LW270PHV-HTM2`), Dual-Mode `720p @ 720 Hz` (`DFR`) Scaling & Integer Fix

### 3.1 Complete 5-Entry `LG LW270PHV-HTM2` Panel Timing Table (`0x14C710 – 0x14C89F`, 80 bytes/entry)

| Entry | Flash Offset | Panel Mode | `Hactive` | `Htotal` | `Vactive` | `Vtotal` (min – max) | `Vfreq` (min – max / abs) | `PClk` (typ – max) |
|---|---|---|---|---|---|---|---|---|
| **0** | `0x14C710` | **QHD 540 Hz (Native)** | **`2560`** | `2784` | **`1440`** | `1596` (`1593 – 22099`) | **`48.0 – 540.0 Hz`** (`541.0`) | **`2399.4 – 2402.9 MHz`** |
| **1** | `0x14C760` | QHD 240 Hz (Power-save) | `2560` | `2784` | `1440` | `1740` (`1729 – 10579`) | `48.0 – 240.0 Hz` (`241.5`) | `1162.6 – 1163.3 MHz` |
| **2** | `0x14C7B0` | QHD 120 Hz | `2560` | `2784` | `1440` | `1740` (`1724 – 5290`) | `48.0 – 120.0 Hz` (`121.1`) | `581.3 – 581.6 MHz` |
| **3** | `0x14C800` | QHD 60 Hz | `2560` | `2784` | `1440` | `1740` (`1710 – 2645`) | `48.0 – 60.0 Hz` (`61.1`) | `290.6 – 290.8 MHz` |
| **4** | `0x14C850` | **DFR 720 Hz (Dual-Mode)** | **`2560`** | `2784` | **`720`** | `1201` (`1200 – 22173`) | **`48.0 – 720.0 Hz`** (`722.0`) | **`2407.4 – 2409.5 MHz`** |

**Internal Link Bandwidth Math:**
- **QHD 540 Hz:** $2784 \times 1596 \times 540 = 2{,}399.36\text{ MHz}$ (matches `2399.4 MHz`).
- **DFR 720 Hz:** $2784 \times 1201 \times 720 = 2{,}407.38\text{ MHz}$ (matches `2407.4 MHz`).
- Both modes operate at the exact same **`~2.41 GHz`** internal panel link ceiling. Vertical blanking in DFR is `481` lines (`1201 - 720`) to accommodate OLED emission/reset timing, which is why DFR caps at `720 Hz` rather than `2 × 540 = 1080 Hz`.

### 3.2 How `1280 × 720 @ 720 Hz` (`DFR`) Scaling Works Internally (Root Cause of Horizontal Blur)

Static analysis of `Entry 4` (`0x14C850`), `UserCommonColorSharpnessGetTable` (`0x860E9D18`), `ScalerColorSharpnessAdjust` (`0x8603FBCC`), and `ScalerScalingSetScalingUpCoef` (`0x860B2A30`) proves that **`PG27AQWP-W` outputs a hybrid `2560 × 720 @ 720 Hz` signal** to the `LG LW270PHV-HTM2` panel:

1. **Vertical Axis (Y) — Hardware 2× Line-Doubling (Zero Blur):**
   - For a `1280 × 720` input, `Vactive` is `720 → 720` (1:1 bypass in the scaler).
   - The `LG LW270PHV-HTM2` T-Con switches into **2-line simultaneous driving**, driving 2 adjacent physical OLED rows identically per transmitted line. **Horizontal 1 px lines are 100% razor-sharp.**
2. **Horizontal Axis (X) — Dual-Pipe 4-Tap `SU` Interpolation (`1280 → 2560`, Blurs & Rings):**
   - Because panel `Hactive = 2560` while input width is `1280`, `RTD2739` enables its Horizontal Scale-Up (`H-SU`) 4-tap polyphase filter across **two parallel pipes** — **`M1` (Page `0x00`, left half)** and **`S2` (Page `0xC0`, right half)** (`0x860B2A30..0x860B2BDE`).
   - At `0x860E9D44..0x860E9D80`, when scaling is active (`0x860E3584() == 0` and `0x860DD3CC() == 0`), firmware branches to `0x860E9D7C` and loads the **`V[0..10]`** 4-tap interpolation table (`0x153CDC → 0x154538..0x154A38`, 128 bytes = 4 taps × 16 phases × 16-bit 12-bit signed fixed-point, unity sum `1024 = 0x0400`) into **both** H-SU and V-SU coefficient RAMs!

### 3.3 Complete Audit of All 22 Embedded `SU` Filter Tables (`0x153CB0 – 0x154AB7`)

Every table is `128` bytes (`64` little-endian `uint16`, 12-bit two's-complement signed, `1024 = 1.000`). **Not a single OSD Sharpness level (`0..100`) provides Nearest-Neighbor (`[0, 1024, 0, 0]`)**:

| Table Set | Index / OSD Sharpness | Flash Offset | Phase 0 (`0.0 px`) | Phase 8 (`0.5 px`, 2× midpoint!) | Phase 15 (`0.94 px`) | Visual Result in `720p @ 720 Hz` |
|---|---|---|---|---|---|---|
| **`H[0]`** (1:1 Soft) | `0` | `0x153FB8` | `[0, 127, 770, 127]` | `[0, 127, 770, 127]` | `[0, 127, 770, 127]` | Used only in 1:1 mode |
| **`H[4]`** (1:1 Neutral-) | `40` | `0x154238` | `[0, 22, 980, 22]` | `[0, 22, 980, 22]` | `[0, 22, 980, 22]` | Used only in 1:1 mode |
| **`H[5]`** (1:1 Sharp+) | `50` | `0x1542B8` | `[0, -22, 1068, -22]` | `[0, -22, 1068, -22]` | `[0, -22, 1068, -22]` | Used only in 1:1 mode |
| **`H[10]`** (1:1 Max) | `100` | `0x1540B8` | `[0, -127, 1278, -127]` | `[0, -127, 1278, -127]` | `[0, -127, 1278, -127]` | Used only in 1:1 mode |
| **`V[0]`** (Scaled Soft) | **`0`** | `0x154538` | `[-6, 232, 580, 218]` | **`[12, 350, 541, 121]`** | `[51, 451, 464, 58]` | **Heavy horizontal blur** |
| **`V[5]`** (Scaled Default) | **`50`** | `0x154838` | `[-8, 33, 984, 15]` | **`[-27, 272, 847, -68]`** | `[-58, 553, 591, -62]` | **Bicubic blur + ringing** |
| **`V[10]`** (Scaled Max) | **`100`** | `0x154638` | `[11, -140, 1304, -151]` | **`[-6, 122, 1049, -141]`** | `[-56, 541, 605, -66]` | **Strong halo ringing + 50/50 blur** |
| **Bypass (`SD` Table)** | *(Internal)* | **`0x153DC8`** | **`[0, 1024, 0, 0]`** | **`[0, 1024, 0, 0]`** | **`[0, 1024, 0, 0]`** | **True Nearest-Neighbor (only used for Scale-Down bypass at `0x0B2194`, NEVER loaded into `SU`!)** |

### 3.4 Exact Hardware Registers & Integer Scaling Fixability

Disassembly of `ScalerScalingSetScalingUpCoef` (`0x860B2A30..0x860B2BDE`) reveals the exact volatile hardware registers on **both pipes (`M1` Page `0x00` and `S2` Page `0xC0`)**:

| Register (`reg16`) | MMIO VA (`0xA0000000 + reg*4`) | Pipe | Exact Bit / Function |
|---|---|---|---|
| **`P0_35`** (`0x0035`) | `0xA00000D4` | Left (`M1`) | Bit 7 (`0x80`): `SU_COEF_WRITE_EN` (enable 128-byte RAM write) · Bits `[6:5]`: Coef Bank Select (`0`=H0, `1`=V0, `2`=H1, `3`=V1) |
| **`P0_36`** (`0x0036`) | `0xA00000D8` | Left (`M1`) | Auto-incrementing **128-byte `SU` Filter Coefficient RAM Data Port** |
| **`P0_33`** (`0x0033`, sub `0x19`) | `0xA00000CC` / `0xD0` | Left (`M1`) | Indexed DataPort sub-reg `0x19`: Bits `[5:4]` = active H-SU bank (`0`/`2`), Bits `[3:2]` = active V-SU bank (`1`/`3`) |
| **`PC0_35`** (`0xC035`) | `0xA00300D4` | Right (`S2`) | Same layout as `P0_35` for Right half pipe (`S2`) |
| **`PC0_36`** (`0xC036`) | `0xA00300D8` | Right (`S2`) | Auto-incrementing **128-byte `SU` Filter Coefficient RAM Data Port** for Right half (`S2`) |
| **`PC0_33`** (`0xC033`, sub `0x19`) | `0xA00300CC` / `0xD0` | Right (`S2`) | Active H-SU / V-SU bank selector for Right half (`S2`) |

> **Full Step-by-Step Scaling Fix (both volatile `ScalerDebug` 128-byte Nearest-Neighbor upload AND zero-I2C host `2560×720` timing):** See companion guide [DFR_720P_720HZ_INTEGER_SCALING_GUIDE.md](DFR_720P_720HZ_INTEGER_SCALING_GUIDE.md).

---

## 4. Standard & ASUS Vendor DDC/CI VCP Reference (Capabilities + 79 GET / 52 SET)

### 4.1 Raw Embedded MCCS 2.2 Capabilities String (`0x0F53F8` & `0x0F5760`, `868` bytes)

```text
(prot(monitor)type(LCD)model(PG27AQWP-W)cmds(01 02 03 07 0C E3 F3)
vcp(02 04 05 08 10 12 14(03 04 05 06 07 08 09 0B) 16 18 1A 52 59 5A 5B 5C 5D 5E
5F(0001) 60(0F 11 12) 61(01 02 03) 62 72(5000 6400 7800 8C00 A000) 87 8A 8D(01 02)
AC AE B2 B6 C0 C6 C8 CC(01 02 03 04 05 06 07 08 09 0A 0C 0D 11 12 14 1A 1E 1F 23 24 25 26 27)
D6(01 05) DC(0000 0100 0200 01 02 04 05 06 07 08 09 0A) DF
E1(00 01) E2(0000 0100 01 02 03 08) E3(00 07 08 09 0A 0B 0C 0D 0E 0F)
E4(00 01 02 03 04 05) E5(00 01 02 03 04) E6(00 01 02 03 04) E7(00 01)
E8(01 02 03 04 05 06 07 08) E9 EA(00 01 02) EB(00 01 02 03 04 05 06 07)
EC(01 FF) ED(00 01 02 03 FF) EE(00 01) EF
F2(0000 0100 0200 0300 0400 0500 0600 00 01 02 03 04 05 06)
F8(00 02 04 08) F9 FA
FB(0100 0200 0300 0400 0500 0600 0700 0800 0900 0A00 0B00 01 02 03 04 05 06 07 08 09 0A 0B )
FC(089F) FD(69FD) FF)mswhql(1)asset_eep(40)mccs_ver(2.2))
```

### 4.2 Complete VCP Code Reference (Extracted from `0x033224`, `0x033B02`, `0x007E58`, `0x008410`)

#### Standard MCCS VCP Codes

| VCP | Access | Safety | Capabilities / Firmware Values | Function |
|---|---|---|---|---|
| `0x02` | R/W | 🟢 SAFE | `1/2` | New Control Value flag |
| `0x04` / `0x05` / `0x08` | -W | 🟡 CAUTION | Write `1` | Restore Factory Defaults (`0x04`) / Luminance (`0x05`) / Color (`0x08`) |
| `0x10` / `0x12` | R/W | 🟢 SAFE | `0..100` | Brightness (`0x10`) / Contrast (`0x12`) |
| `0x14` | R/W | 🟢 SAFE | `03, 04, 05, 06, 07, 08, 09, 0B` | Color Temperature Preset (`4000K..10000K` / `User`) |
| `0x16` / `0x18` / `0x1A` | R/W | 🟢 SAFE | `0..100` | Video Gain R / G / B |
| `0x52` | R/W | 🟢 SAFE | `0..255` | Active Control |
| `0x59`–`0x5E` | R/W | 🟢 SAFE | `0..100` | 6-Axis Saturation (`R/Y/G/C/B/M`, clamped `<= 100` at `0x033DE4`) |
| `0x60` | R/W | 🟡 CAUTION | **`0x0F`=DP, `0x11`=HDMI 1, `0x12`=HDMI 2** | Input Source Select (exact 3 physical inputs on PG27AQWP-W) |
| `0x62` / `0x8D` | R/W | 🟢 SAFE | `0..100` / `01=Mute, 02=Unmute` | Audio Volume (`0x62`) / Audio Mute (`0x8D`) |
| `0x6C` / `0x6E` / `0x70` | R/W | 🟢 SAFE | `0..100` | Video Black Level R / G / B (in GET/SET dispatchers, omitted from caps) |
| `0x72` | R/W | 🟢 SAFE | `5000, 6400, 7800, 8C00, A000` | Gamma (`1.8 / 2.0 / 2.2 / 2.4 / 2.6`) |
| `0x86` | R/W | 🟢 SAFE | Internal | Display Scaling (handled in GET `0x033224` & SET `0x033B02`) |
| `0x87` | R/W | 🟢 SAFE | `0..100` (step 10 → `0..10`) | Sharpness (`V[0..10]` or `H[0..10]` SU table index!) |
| `0x8A` | R/W | 🟢 SAFE | `0..100` | Color Saturation |
| `0xAC` / `0xAE` | R- | 🟢 SAFE | Live (`0x033A30`/`0x033A52`) | Horizontal Freq (`×100 Hz`) / Vertical Freq (`×10 Hz`) |
| `0xB2` / `0xB6` | R- | 🟢 SAFE | Static | Flat Panel Sub-Pixel Layout / Display Technology (`OLED`) |
| `0xC0` | R- | 🟢 SAFE | Hours | **Display Usage Time** (Panel Total Hours) |
| `0xC6` / `0xC8` / `0xC9` | R- | 🟢 SAFE | Static | Application Enable Key / Display Controller Type (Realtek) / Firmware Level |
| `0xCA` | R/W | 🟢 SAFE | `1/2` | OSD Lock (`0xCA` handled in both GET & SET) |
| `0xCC` | R/W | 🟢 SAFE | 23 languages (`01..27`) | OSD Language |
| `0xD6` | R/W | 🟡 CAUTION | `01=On, 05=Off` | DPMS Power Mode |
| `0xDC` | R/W | 🟢 SAFE | `0000, 0100, 0200, 01..0A` | **ASUS GameVisual Mode** (Scenery, Racing, Cinema, RTS/RPG, FPS, sRGB, MOBA, Night Vision, User, HDR modes) |
| `0xDD` | R/W | 🟡 CAUTION | `0/1` (`0x033F72`) | **Hidden / Undocumented in Caps:** writes `+111` bit 1 & `+68` bit 4 (`0xA0101D24`), triggers `0x860DB4A0(1)` (DFR / Dual-Mode or HDR/Display switch) |
| `0xDF` | R- | 🟢 SAFE | `0x0202` | VCP Version (`2.2`) |

#### ASUS DisplayWidget Vendor VCP Codes (`0x5F`, `0x61`, `0xE0 – 0xFF`)

Dispatched via `AsusVendorVcpGet` (`0x86007E58`) and `AsusVendorVcpSet` (`0x86008410` + `0x033FC6`):

| VCP | Access | Safety | Capabilities Values | Observed Role (Static + Caps + `UserPref` Cross-Ref) |
|---|---|---|---|---|
| `0x5F` | R/W | 🟢 SAFE | `0001` | ASUS Feature Flag / Status (`0x007E7E`) |
| `0x61` | R/W | 🟢 SAFE | `01, 02, 03` | ASUS Color Space (`01=Wide Gamut / Native, 02=sRGB, 03=DCI-P3` — `0x008490`) |
| `0xE0` | R/W | 🟢 SAFE | `01..05` (`0x00849A`) | Undocumented in caps: ASUS GamePlus / Sub-mode selector (`1..5`) |
| `0xE1` | R/W | 🟢 SAFE | `00, 01` | **ASUS Blue Light Filter / Uniform Brightness / Power Indicator toggle** (`0/1`) |
| `0xE2` | R/W | 🟢 SAFE | `0000, 0100, 01, 02, 03, 08` | **ASUS HDR Mode / OLED HDR Status** (`0x007E8E`: calls `0x860DC500` HDR-active check + `0x860DC514` HDR sub-mode `0..3` → Console / Gaming / Cinema / Adjustable HDR!) |
| `0xE3` | R/W | 🟢 SAFE | `00, 07..0F` | **ASUS VividPixel / Shadow Boost / Blue Light Filter level** |
| `0xE4` | R/W | 🟢 SAFE | `00..05` | **ASUS Shadow Boost / Dynamic Shadow Boost** (`0x007EDC`: reads `+10` bit 0 enable & `+12` bits `[2:0]` level `0..3`) |
| `0xE5` | R/W | 🟢 SAFE | `00..04` | **ASUS Blue Light Filter Level** (`0..4`) |
| `0xE6` | R/W | 🟢 SAFE | `00..04` | **ASUS VividPixel / ASCR / OLED Care sub-control** (`0..4`) |
| `0xE7` | R/W | 🟢 SAFE | `00, 01` | **ASUS Variable Refresh Rate (Adaptive-Sync) / ELMB Toggle** (`0/1`) |
| `0xE8` | R/W | 🟢 SAFE | `01..08` | **ASUS GamePlus Crosshair / Timer / FPS Counter Mode** (`1..8`) |
| `0xE9` | R/W | 🟢 SAFE | `0..100` | **ASUS Continuous Slider** (VividPixel / GamePlus Position / OLED Brightness) |
| `0xEA` | R/W | 🟢 SAFE | `00, 01, 02` | **ASUS Screen Move / OLED Anti-Flicker / Aspect Mode** (`0..2`) |
| `0xEB` | R/W | 🟢 SAFE | `00..07` | **ASUS Aura RGB Effect Mode** (`Off, Static, Breathing, Color Cycle, Rainbow, Strobing, ...`) |
| `0xEC` | R/W | 🟡 CAUTION | `01, FF` | **ASUS One-Shot Action Trigger** (`01` / `FF` — e.g. Pixel Cleaning trigger or GamePlus reset) |
| `0xED` | R/W | 🟢 SAFE | `00, 01, 02, 03, FF` | **ASUS OLED Care / Proximity Sensor Mode** (`0..3, FF`) |
| `0xEE` | R/W | 🟢 SAFE | `00, 01` | **ASUS Uniform Brightness / Aura Sync Toggle** (`0/1`) |
| `0xEF` | R/W | 🟢 SAFE | Value | **ASUS Extended Control / OLED Care Parameter** |
| `0xF2` | R/W | 🟢 SAFE | `0000..0600`, `00..06` | **ASUS Aura RGB / LED Controller** (`0x033FF0` → `0x86007A40` / `0x86007A88`: writes I2C lighting packets to rear Aura LED controller; high/low bytes select effect & color/mode `< 7`) |
| `0xF8` | R/W | 🟢 SAFE | `00, 02, 04, 08` | **ASUS Bitmask Feature Control** (OLED Care / DisplayWidget flags) |
| `0xF9` / `0xFA` | R/W | 🟢 SAFE | `01..03` / Value | **ASUS DisplayWidget Sync / Aux Control** (`0x007F88`, `0x00847A`) |
| `0xFB` | R/W | 🟢 SAFE | `0100..0B00`, `01..0B` (`max=0x0B0B`) | **ASUS Multi-Mode / Shortcut / Color Profile Selector** (`0x0339BE`) |
| **`0xFC`** | **R-** | 🟢 SAFE | **`max = 0x089F`** (`2207`) | **ASUS DisplayWidget Model / Feature Bitmask 1** (`0x0335B8`: reads packed live flags from `0xA0101D24` +9/+10/+23/+35/+39/+82) |
| **`0xFD`** | **R-** | 🟢 SAFE | **`max = 0x69FD`** (`27133`) | **ASUS DisplayWidget Model / Feature Bitmask 2** (`0x0339CC`) |
| **`0xFE`** | **-W** | **🔴 DANGER** | `[0x10, 0x0F, ...]` | **Hidden Factory / Calibration Hook** (`0x860D3CB0`, see Section 6) |
| `0xFF` | R/W | 🟢 SAFE | Dynamic | **ASUS Extended Status / Info Register** (`0x0339E6`) |

---

## 5. Hidden Protocol #1: Realtek `ScalerDebug` (`I2C 0x6A`) & Single-Packet Unlock (`0x71 ... 0xAA`)

**Major Static Discovery:** Realtek's full hardware register debugging engine (`ScalerDebugMain` @ **`0x86047510`**) is **compiled in and unlockable over standard DisplayPort / HDMI I2C** in retail `FW: MCM107` — with **zero hardware programmer and zero SPI flash modification**.

### 5.1 How the I2C Slave Switches Between Normal DDC/CI (`0x6E`) and Realtek Debug (`0x6A`)

1. **Normal Boot State (`ScalerMcuDdcciSwitchPort(1)` @ `0x8609E6EC`):**
   - Sets `MCU_FF23` (`0xA003FC8C`) = **`0x6E`** (standard DDC/CI slave address).
   - Sets `g_bDebugForce` (`0xA01020DD`) = `0`, `g_bDebugDisabled` (`0xA0102319`) = `1`.
2. **Single-Packet DDC/CI Unlock (`UserCommonDdcciSwitchMode` @ `0x860E41F4`):**
   - Called on every received DDC/CI packet (`0x860E41DC` ← `0x860E4114`, `0x860E41C8` ← `0x860D4EEA`).
   - Checks **`g_pucDdcciRxBuf[0] == 0x71`** (instead of normal DDC/CI source address `0x51`):
     - **`[0x71, 0x82, 0x77, 0xC9, <chk>]`** → Calls `0x860E3E4C` (replies with Realtek Debug ID packet).
     - **`[0x71, 0x82, 0x77, 0x31, <chk>]`** → Debug ping / ACK.
     - **`[0x71, 0x82, 0x77, 0xAA, <chk>]`** *(or short form **`[0x71, 0x81, 0xAA, <chk>]`**)* → **UNLOCKS REALTEK `_DEBUG_MODE`**:
       1. Calls `0x86047FC8()` → latches `g_bDebugForce = 1` (`0xA01020DD`) so the main loop does not auto-revert.
       2. Calls `0x8609E6EC(0)` → sets auxiliary DDC slaves to `0x3C`, sets **`MCU_FF23 = 0x6A`** (`0x09E7F0`), enables I2C Debug interrupts (`0x09E812`), and clears `g_bDebugDisabled = 0`.
3. **Clean Exit Back to Normal DDC/CI (`0x6E`):**
   - Send **`0xCA`** (or `0xBB` → `0x04787A`: `ScalerMcuDdcciSwitchPort(1)`) to I2C **`0x6A`**. Restores `MCU_FF23 = 0x6E` and normal DDC/CI operation immediately.

### 5.2 Complete `ScalerDebugMain` (`0x86047510`, I2C `0x6A`) Subcommand Table

| Cmd Byte (`Rx[0]`) | Handler VA | Type | Safety | Exact Behavior |
|---|---|---|---|---|
| **`0x3A`** | `0x860477F6` | **READ** | 🟢 SAFE | **Direct 16-bit Realtek Register READ:** `reg16 = (b2 << 8) \| b1` → blocks debug I2C regs `0x3F740..0x3F7AC` → reads `*(uint8_t*)(0xA0000000 + reg16 * 4)` → writes byte to `MCU_FF26` |
| **`0x3B`** | `0x86047832` | **WRITE** | **🔴 DANGER** | **Direct 16-bit Realtek Register WRITE:** `reg16 = (b2 << 8) \| b1`, `val = b3` → writes `*(uint8_t*)(0xA0000000 + reg16 * 4) = val` (volatile RAM/MMIO only; resets on mode change/power cycle) |
| **`0x01 / 0x02 / 0x03 / 0x05`** (`cmd & 0x0F`) | `0x86047892..0x86047912` | **R/W** | **🔴 DANGER** | **Classic Realtek RTD `0x9F` Page + Offset Register Access:** `b2 == 0x9F` sets active page (`0xA01001F5`); otherwise writes `*(uint8_t*)(0xA0000000 + ((page<<8)\|b2)*4) = b1` |
| **`0x80`** | `0x8604755C` | CTRL | 🟡 CAUTION | Enter/Exit Debug Halt Mode (`0xA01020E9`, pauses/resumes main firmware loop while debugging) |
| **`0x31`** | `0x86047586` | R/W | 🔴 DANGER | MCU / XDATA / SRAM address access |
| **`0x41` / `0x44` / `0x45` / `0x04`** | `0x8604756A..0x860477B2` | R/W | 🔴 DANGER | Direct I2C / EEPROM / Flash read/write bridge (`0x8609FC5C`) |
| **`0x71`** | `0x860475C6` | CTRL | 🟡 CAUTION | Virtual Key / OSD remote simulation |
| **`0xAA` / `0xAB` / `0xAC` / `0xAD`** | `0x86047644..0x86047878` | R/W | 🔴 DANGER | Extended 32-bit TR9 register/memory burst read/write (`0x86047E7C`, `0x860479C4`) |
| **`0xBA` / `0xBB` / `0xCA`** | `0x86047666..0x86047880` | CTRL | 🟡 CAUTION | Extended system debug (`0x86047FD4`) & **Exit `_DEBUG_MODE` → restore `0x6E` DDC/CI** (`0x04787A`) |

---

## 6. Hidden Protocol #2: ASUS Custom `0xC0`/`0xD0`, `VCP 0xFE [10 0F]` & Realtek OGC/OCC Calibration

Executed inside `UserInterfaceDdcciHandler` (`0x86033A64`) **before** standard MCCS `0x01`/`0x03`/`0x07`/`0x0C`/`0xF3`:

1. **Hook #1 — Hidden `SET VCP 0xFE [0x10 0x0F ...]` (`0x860D3CB0` — 🔴 DANGER):**
   - Matches `Rx[2] == 0x03`, `Rx[3] == 0xFE`, `Rx[4] == 0x10`, `Rx[5] == 0x0F`.
   - `Rx[6] == 0x00`: calls `0x860DCD6C(Rx[8])`.
   - `Rx[6] == 0x01`: dispatches on `Rx[7]`:
     - `0x01` / `0x11`: forces direct brightness/backlight calibration (`0x860EEB68`, `0x860EE9DC`, `100`% or live brightness).
     - `0x02` / `0x12`: writes `0xA0101860 = Rx[8]`, triggers color/LUT reload (`0x86038C2C`, `0x86036B0C`).
2. **Hook #2 — ASUS Top-Level `DDC_CMD 0xC0` & `0xD0` (`0x86003DF8` — 🔴 DANGER):**
   - `Rx[2] == 0xC0` with `Rx[3] == 0x63`: dispatches on `Rx[5]` (`0x01, 0x02, 0x03, 0x08, 0x0A, 0x11, 0x74`, calls `0x86002778` & `0x86007504`, replies with status `0xE0`/`0xE3`). Notice **`E3`** is advertised in `cmds(01 02 03 07 0C E3 F3)`!
   - `Rx[2] == 0xD0`: dispatches on `Rx[3]` (`0x23, 0x24, 0x30, 0x3A, 0x51`) — ASUS factory production / serial / calibration / Amtran line tunnel.
3. **Realtek OGC / OCC Online Color Calibration (`0x860E0080..0x860E0154` — 🔴 DANGER):**
   - Dispatches subcommands `0x09, 0x0A, 0x0B, 0x0D, 0x0E`, replying with Realtek OGC/OCC signatures (`0x93 0x25 0x07 ...`, `0x73 0x73 0x02`). Used at the Amtran factory to measure and flash 1D Gamma / 3D LUT / sRGB / DCI-P3 / HDR calibration tables.

---

## 7. Complete Parse of All 180 Embedded EDIDs (`AUS274D` DFR & `AUS274F` QHD — 66 Unique Profiles)

The firmware stores **180 full EDID blocks** (`66` unique profiles) across two 64 KB banks (`0x300000` and `0x310000`) to cover every permutation of **Input Interface (DP 2.1 UHBR20 / DP 1.4 / HDMI 2.1 FRL6)** × **Dual-Mode (`DFR` vs QHD)** × **Aspect Ratio Simulation (`Full` / `24.5"` / `4:3`)** × **OLED Anti-Flicker (`Off` / `Mid` / `High`)** × **HDR Peak Mode (`HDR1000` vs `TrueBlack 500`)** × **DSC (`On` vs `Off`)**:

### Key EDID Architectural Discoveries

1. **How ASUS OLED Anti-Flicker Works:**
   - **It literally swaps the active EDID** to raise the VRR floor from `48 Hz` up to **`210–240 Hz`** (`Mid`) or **`240–240 Hz`** (`High`) — see profiles `[09..14]` (`AUS274D`) and `[57..62]` (`AUS274F`). This prevents low-FPS VRR gamma shifts on Tandem WOLED at the hardware EDID level.
2. **Two Distinct HDR Static Metadata Tiers:**
   - **High-Peak HDR (`Max = 154` → ~1,420 nits, `FALL = 88` → ~335 nits, `Min = 1` → 0.0001 nits):** Used for Gaming / Cinema / Console HDR peak-brightness modes (`EOTF = 0x05`).
   - **TrueBlack 500 HDR (`Max = 116` → ~600 nits, `FALL = 88`, `Min = 1`):** Used for VESA DisplayHDR TrueBlack 500 mode (`[15..21]`, `[48..62]`).
3. **Summary of Unique Resolution & Refresh Families:**

| Bank / ID | Mode / Aspect Simulation | Primary Native & DisplayID Timings | VRR / Anti-Flicker Ranges |
|---|---|---|---|
| **`0x300200+` (`AUS274D`)** | **DFR Full (`16:9`)** | **`1280×720 @ 719.9 Hz`** (`1116 MHz`), `450 Hz`, `360 Hz`, `240 Hz`, `60 Hz` | `48–240 Hz` / `210–240 Hz` / `240–240 Hz` (V-range up to 720 Hz via DID) |
| **`0x301240+` (`AUS274D`)** | **DFR `24.5"` Simulation** | **`1184×664 @ 720.0 Hz`** (`904 MHz`), `120 Hz`, `60 Hz` | `48–240` / `210–240` / `240–240 Hz` |
| **`0x302280+` (`AUS274D`)** | **DFR `4:3` Esports** | **`800×600 @ 720.1 Hz`**, **`960×720 @ 720.0 Hz`** (`868 MHz`), **`1024×768 @ 720.0 Hz`** (`913 MHz`) | `48–240` / `210–240` / `240–240 Hz` |
| **`0x310200+` (`AUS274F`)** | **QHD Full (`16:9`)** | **`2560×1440 @ 540.0 Hz`** (`2291 MHz`), `500 Hz` (`[58]`), `270 Hz`, `240 Hz`, `120 Hz`, `60 Hz`, **`1920×1080 @ 540.0 Hz`** (`1614 MHz`) | `48–240` / `210–240` / `240–240 Hz` |
| **`0x315D00+` (`AUS274F`)** | **QHD `24.5"` Simulation** | **`2368×1332 @ 540.0 Hz`** (`2091 MHz`), `120 Hz`, `60 Hz` | `48–240` / `210–240` / `240–240 Hz` |
| **`0x316D40+` (`AUS274F`)** | **QHD `4:3` / `5:4` Esports** | **`1024×768 @ 540 Hz`**, **`1152×864 @ 540 Hz`**, **`1280×960 @ 540 Hz`**, **`1440×1080 @ 540 Hz`**, **`1728×1080 @ 540 Hz`**, **`1920×1440 @ 540 Hz`** | `48–240` / `210–240` / `240–240 Hz` |
| **`0x319100+` (`AUS274F`)** | **DSC-Off / Legacy DP 1.4** | `2560×1440 @ 144.0 Hz` (`595 MHz`), `1920×1080 @ 240.0 Hz`, `2368×1332 @ 120 Hz`, `1024×768 @ 540 Hz` | No HDR metadata |

---

## 8. Decoded OSD Feature Inventory (OLED Care, Neo Proximity Sensor, ELMB/BFI, Aspect Control)

Decoded directly from the custom font-index OSD table (`0x177644 – 0x1903EE`, encoding: `0x01=' '`, `0x0B..0x14='0'..'9'`, `0x19..0x32='A'..'Z'`, `0x35..0x4E='a'..'z'`, `0xFF`=terminator):

- **Display / Scaling / Motion:**
  - **Frame Rate Boost (`DFR`):** `2560×1440 @ 540 Hz ↔ 1280×720 @ 720 Hz`
  - **Aspect Control:** `Full`, `Fill Up`, `Equivalent`, `Pixel by Pixel` (1:1 unscaled), `Square`, `24.5" Simulation` (`2368×1332` / `1184×664`), `27" Simulation`
  - **ELMB / BFI (`BFI` @ `0x18C21B`, `Clarity Position` @ `0x1796EC`, `Strobing`):** OLED Black Frame Insertion with adjustable rolling-scan / phase `Clarity Position`
  - **Clear Pixel Edge (`0x179898`):** Sub-pixel fringe-reduction filter for Tandem WOLED text clarity
  - **Variable Refresh Rate (`VRR`)** + **OLED Anti-Flicker**
- **OLED Care Pro & Neo Proximity Sensor (`TOFMCU`):**
  - **Neo Proximity Sensor:** `Smart Detection`, `Auto Away Timer (min)`, `Distance Selection`, `TOF Tailored Mode Sec`, `Detection Sensitivity`
  - **OLED Protection Suite:** `Pixel Cleaning` (`Pixel Cleaning success` / `Pixel Cleaning fail` popups at `0x18CD88` / `0x18DDA4`), `Screen Move`, `Auto Logo Brightness`, `Boundary Detection`, `Taskbar Detection`, `Global Dimming Control`, `Outer Dimming Control`, `Screen Dimming Control`, `Uniform Brightness`
- **Color, HDR & Gaming:**
  - **HDR Modes:** `Gaming HDR`, `Cinema HDR`, `Console HDR`, `Adjustable HDR`
  - **Color & Picture:** `Wide Gamut`, `DCI-P3`, `sRGB`, `Six-axis Saturation`, `VividPixel`, `ASCR`, `Blue Light Filter`, `10000K`–`Warm` Color Temp, `Customized Setting-1` / `-2`
  - **Gaming & RGB:** `Sniper` (`1.2x`+ zoom, `Zoom By Hot Key` / `Zoom By Remote Control`), `Crosshair`, `Timer`, `Stopwatch`, `Bar Graph`, `Aura RGB` (`Static`, `Breathing`, `Color Cycle`, `Strobing`), `Aura Sync`
  - **Connectivity & System:** `Auto Input Detection`, `Sound Source`, `Volume (Earphone Out)`, `USB Hub`, `USB-C Charging` (SDK leftover string), `Shortcut 1` / `Shortcut 2`, `ASUS DisplayWidget Center`

---

## 9. Complete Factory Service Menu Breakdown & OLED Care Warranty Trackers

Decoded directly from `0x148070 – 0x148460` (Factory OSD font encoding: `0x08..0x11='0'..'9'`, `0x12..0x2B='A'..'Z'`, `0x2C..0x45='a'..'z'`, `0x46=' '`, `0x49=':'`):

| Factory Menu Item | Safety | Description |
|---|---|---|
| `FW :MCM107  20260914`, `ASUS   RTD2739`, `Panel : LG LW270PHV-HTM2`, `TOFMCU:`, `Flash Part2`, `SN` | 🟢 SAFE (View) | Exact firmware tag/date, SoC, LG Tandem WOLED open cell, Time-of-Flight MCU firmware version, SPI flash ID, and Serial Number |
| **`Panel Total Time`** | 🟢 View | Cumulative panel operating hours |
| **`Pixel Clean Times` / `Pixel Clean Interval` / `Final Pixel Clean Time` / `Pixel Cleaning Over 4HRs Times`** | 🟢 View | Complete OLED Pixel Cleaning history & compliance metrics |
| **`Global Dimming` / `Outer Dimming` / `Screen Dimming` / `Screen Move` / `Logo Detection` / `Taskbar Detection` / `Boundary Detection` / `Distance Selection` — `Off Time`** | 🟢 View | **8 dedicated NVRAM warranty timers** tracking exactly how long the user disabled each OLED Care feature |
| `Error Check` / `Error Code` / `Error Det Count` | 🟢 View | Internal hardware/panel error log |
| `All Key Press` (`Key 1` .. `Key 7`) | 🟢 SAFE | Physical input diagnostic (5-way joystick + 2 auxiliary buttons) |
| `Pattern` (`White/Red/Green/Blue/Black`) & `Dummy Pixel Pattern` (`Off/Black/White/C/M/Y/R/G/B`) | 🟡 CAUTION | Full-screen test patterns & OLED dummy-pixel diagnostic patterns |
| `Energy` / `CEL` / `CEC` / `ERP` / `DDCCI` / `User1` / `User2` | 🟡 CAUTION | Regional compliance & service toggles |
| `Burning Flag` (`ON/OFF`) | 🟡 CAUTION | Aging / Burn-In mode toggle |
| `Reset Call user OSD Reset` | 🟡 CAUTION | Resets user OSD settings |
| **`OLED Care Track Reset`** | **🔴 DANGER** | Zeroes OLED Care warranty tracking counters |
| **`Amtran Production Flag`** | **🔴 DANGER** | Factory production state flag (do not modify) |
| **`TOFMCU BootMode`** / `TOF Tailored Mode Sec` | **🔴 DANGER** | Places the Neo Proximity Sensor MCU into bootloader/flashing mode |

---

## 10. Hardware Limits & Safety Boundaries

- **Absolute Refresh-Rate Ceilings (`0x14C710` & `0x14C850`):**
  - **Native QHD (`2560 × 1440`):** Hardware-locked to **`540.0 Hz`** (`541.0 Hz` abs max, `2402.9 MHz` PClk). Color compression (`4:2:0` / `6-bit` / DSC) only reduces cable bandwidth and **cannot** exceed `540 Hz` on the internal panel link.
  - **Dual-Mode DFR (`2560 × 720` line-doubled):** Hardware-locked to **`720.0 Hz`** (`722.0 Hz` abs max, `2409.5 MHz` PClk) regardless of lower input resolutions (e.g., `800×600` still scans out `720` doubled lines at `720 Hz`).
- **Volatile vs Non-Volatile Safety:**
  - Reading registers via `ScalerDebug 0x3A` and modifying `SU` coefficient RAM (`P0_35`/`P0_36`/`PC0_35`/`PC0_36`) via `0x3B` is **100% volatile** (never touches SPI flash or NVRAM; resets automatically on mode change or AC power cycle).
  - **Never** send `ScalerDebug 0x41`/`0x44`/`0x45`/`0x04` (I2C/EEPROM/SPI), `VCP 0xFE [10 0F]`, `0xC0`/`0xD0`, `OGC/OCC`, or `TOFMCU BootMode` without a full SPI flash backup and hardware programmer.
