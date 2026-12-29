# LG UltraGear+ 27GM950B — Firmware Reverse Engineering Encyclopedia (`V3.6.0 (Res1.1)`)

> **Scope & Evidence Standard:** This document is a **100% static reverse-engineering analysis** of the LG UltraGear+ `27GM950B` firmware image (`27GM950B_MTK_MT9811_V3.6.0(Res1.1)_0x701E52AD_shac121951_260623.bin`). No live hardware probing or I2C/DDC transactions were executed during this analysis. Static observations (file offsets, virtual addresses, disassembled BA22 instructions, tables, and strings) are explicitly separated from runtime hypotheses and untested hardware assumptions.

---

## 1. Firmware Identity & Hardware Architecture

| Field | Value | Static Evidence |
| :--- | :--- | :--- |
| **Monitor Model** | **LG UltraGear+ `27GM950B`** | Filename; model string table `VA 0x006AE99E` |
| **Shared Platform Family** | `27GX790B`, `39GX950B`, **`27GM950B`**, `32GX870B`, `45GX950B`, `25G590B` | `VA 0x006AE98C..0x006AE9B9` |
| **Scaler SoC** | **MediaTek / MStar `MT9811` (`MST9U7`)** | Filename; bootloader `MDrv_DramcInit_MST9U7`, `MST9U7_SECU`, `BD_MSTxxxA_DxxA_S` (`FW 0x033444`) |
| **Main CPU Core (HK-R2)** | **32-bit BA22 (Beyond Architecture 22 / Aeon-R2)**, variable-length 16/24/32-bit big-endian instructions, little-endian data | Reset vector `VA 0x00200100`, `.text` `VA 0x0037E000..0x005FC527` |
| **Co-Processors** | **PM51** (8051 standby MCU) + **`MST9U7_SECU`** (HDCP 1.4/2.2) + **`DPRX`** | `FW 0x040000..0x07FFFF`, `FW 0x400000..0x43FFFF` |
| **DRAM** | LPDDR4 / DDR `4266` / `3733` MT/s | Bootloader `MDrv_DramcInit_MST9U7` (`FW 0x000000..0x03FFFF`) |
| **Firmware Version** | **`V3.6.0 (Res1.1)`** · Build **`V351.M104#01`** · Main SHA `c121951` · Sub SHA `c635cee` | `VA 0x006AE7F5`, `0x006AE802`, `0x006AE819` |
| **Build Date & Checksum** | `2026-06-23` · Checksum `0x701E52AD` · Trailing CRC32 `D2 1F 5F 8F` (`FW 0xEE1480..83`) | Filename; `FW 0xEE1480` |
| **File Size** | `15,602,820` bytes (`0xEE1484`) | Raw `.bin` |
| **Primary Panel Module** | **`ME270L70-M00`** (27.0" 5K `5120×2880 @ 165 Hz` / Dual-Mode QHD `2560×1440 @ 330 Hz` Mini-LED, `BoeTcon` TCON) | Panel struct `VA 0x00293C60`, `VA 0x006AE7D8`, `0x006AE2D6` |
| **2nd-Source / Shared Panel IDs** | `SG2701D01_1`, `LW270AHA-ESG3`, `LW315AQQ-ESG1`, `LW315PQ2-HUMB` | `VA 0x006AE848`, `0x006AF113..0x006AF12F` |
| **Mini-LED Backlight IC** | **Novatek `NT50510A`** (I2C/ISP + SPI Local Dimming; shared fallback `LP8860`) | `VA 0x0068EC3A`, `0x0068EC4E` (`NT50510A_ISP`), `0x006AF1A1` (`Write Duty by I2C.. NT50510A!!`) |
| **Audio Amplifier** | **NeoFidelity `NTP7515`** (+ `NTP7515_SUB`) | `VA 0x006AEA0F..0x006AEA17` |
| **USB 3.0 Hub** | **TI `TUSB8041`** | `VA 0x006B06FE` |
| **Orientation Sensor (Auto-Pivot)** | **ST `GYRO_ST_K2HHTR`** (3-axis accelerometer) | `VA 0x006AEB0B` |
| **Additional On-Board Peripherals** | USB-C PD Controller (`PD v%d.%d.%d`), Ambient Light Sensor (**ALS**), Active Cooling Fan (`On(%d*C, %d%%)`), **Hexagon RGB Lighting** (`HEXAGON_LIGHT`), Hardware **AISR** (AI Super Resolution) | `VA 0x006AFE05`, `0x006AFE89`, `0x006AFC46`, `0x006AF0FA`, `0x006B5DAD` |

---

## 2. Flash Container Layout & HK-R2 Memory Map

### 2.1 SPI Flash Partition Table (`15,602,820` B / `0xEE1484`)

| Flash Offset | Size | Contents |
| :--- | :--- | :--- |
| `0x000000 – 0x03FFFF` | `256 KiB` | 8051 boot stub (`0x000000`) + 2nd-stage BA22 bootloader (`MDrv_DramcInit_MST9U7 4266/3733`, Dual-Image CRC32 check, SPI boot, USB recovery) |
| `0x040000 – 0x04007F` | `128 B` | **HK-R2 Image Header:** payload start `0x00080080`, DRAM base `0x00200000`, raw DRAM end `0x004E19D0`, flash payload end `0x00361A50`, image size before CRC `0x00EE1480` |
| `0x040080 – 0x07FFFF` | `~256 KiB` | **PM51 (8051)** standby firmware (contains 4 copies of fallback `MStar_01` MCCS 2.1 capability string at `0x426BA..0x726BA`) |
| `0x080080 – 0x1FC5A7` | `1,557,800 B` (`0x17C528`) | **Uncompressed HK-R2 Segment:** BA22 reset vector (`+0x100`), `.data`, Panel Timing Struct (`ME270L70-M00`), EDIDs, Capabilities, VCP tables, Scaler RIU base tables, colorimetry matrices |
| `0x1FC5A8 – 0x361A4A` | `1,463,458 B` (raw DEFLATE) | **Compressed HK-R2 Segment:** decompresses via `zlib.decompressobj(-15)` to **`3,390,184 B` (`0x33BAE8`)** — full BA22 `.text` + `.rodata` jump tables & debug/OSD strings |
| `0x361A4B – 0x3FFFFF` | `~633 KiB` | Padding (`0xFF`) |
| `0x400000 – 0x43FFFF` | `256 KiB` | **`MST9U7_SECU`** (HDCP 1.4/2.2 secure engine) + **`DPRX`** firmware |
| `0x440000 – 0xE0286F` | `~10.0 MiB` | Compressed LG OSD UI Resource Package (**`Res1.1`** — fonts, icons, localized UI assets) |
| `0xE02870 – 0xE03B5F` | `4,848 B` | Uncompressed **`PQ_BIN`** (`GRULE_HEADER` @ `0xE028A0`, `XRULE_HEADER` @ `0xE028B4`, `SKIPRULE_HEADER` @ `0xE028D2`, `IP_COMM_HEADER` @ `0xE028E8`, 27 MMDS/SCMI/DNR/Film/DI IPs) |
| `0xE03B60 – 0xEE147F` | `907,552 B` | Uncompressed **`Odinson3_LUT`** (color / PQ LUT package) |
| `0xEE1480 – 0xEE1483` | `4 B` | Image CRC32 (`D2 1F 5F 8F`) |

### 2.2 Unified HK-R2 Virtual Address Map (Verified Byte-Exact)

Verified via the resolution string pointer table at `VA 0x0029A650` (`*(u32*)0x0029A668 == 0x006B0626 -> "2560x1440"`) and reset-vector `.bss` zero loop at `VA 0x00200198`:

| Virtual Address Range | Size | Section / Contents |
| :--- | :--- | :--- |
| `0x00200000 – 0x0037C527` | `0x17C528` (`1,557,800 B`) | Uncompressed segment (`FW 0x080080..0x1FC5A7`): reset vector (`0x00200100`), `.data`, EDIDs, Capabilities, `ME270L70-M00` timing struct, LG VCP table |
| `0x0037C528 – 0x005FC527` | `~2.5 MiB` | Decompressed BA22 `.text` (starts after `0x1AD8` zero pad at `0x0037E000`) |
| `0x005FC528 – 0x006B800F` | `~750 KiB` | Decompressed `.rodata` (jump tables, PQ/LD/AISR/OSD/Service Menu/UART strings) |
| `0x006B8010 – 0x007D454F` | `~1.11 MiB` | `.bss` (zeroed at boot by `VA 0x00200198..0x002001B4`, holds DDC2Bi RX/TX buffer at `0x006B9E75`, scaler state, pipe flags `Is2P`/`Is4P` at `0x0070C7E2..E3`) |

---

## 3. Panel Timing Table & Dual-Mode Hardware Architecture (`ME270L70-M00`)

Located in RAM at **`VA 0x00293C60`** (`FW 0x113CE0`), header `"ME270L70-M00"` followed by two `0x44`-byte (68-byte) panel timing records:

| Parameter | Mode 0: Native 5K (`VA 0x00293C94`) | Mode 1: Dual-Mode QHD (`VA 0x00293CD8`) |
| :--- | :--- | :--- |
| **Panel Active Resolution (`H × V`)** | **`5120 × 2880`** | **`5120 × 1440`** |
| **Pixel Clock Max** | **`2,710.000 MHz`** (`0x002959F0` kHz) | **`2,710.000 MHz`** (`0x002959F0` kHz) |
| **Pixel Clock Typical** | `1,892.160 MHz` (`0x001CDF40` kHz) | `479.520 MHz` (`0x00075120` kHz) |
| **Pixel Clock Min** | `760.000 MHz` (`0x000B98C0` kHz) | `380.000 MHz` (`0x0005CC60` kHz) |
| **Htotal (Min / Typ / Max)** | `5400 / 5400 / 5520` | `5400 / 5400 / 5520` |
| **Vtotal (Min / Typ / VRR Max)** | `2920 / 2920 / 10677` (`47.0 Hz` VRR floor) | `1480 / 1480 / 10674` (`47.0 Hz` VRR floor) |
| **Vfreq Range (Min / Typ / Spec / Hard Max)** | `47.0 / 120.0 / 165.0 / 166.0 Hz` | `47.0 / 60.0 / 330.0 / 332.0 Hz` |
| **Effective Pixel Clock at Max Refresh** | `5400 × 2920 × 165 = 2,601.7 MHz` | `5400 × 1480 × 330 = 2,637.4 MHz` |

### Key Architectural Takeaways
1. **Hybrid Hardware Line-Doubling + Horizontal Scaler Upscaling:** In Dual-Mode (`330 Hz`), the `ME270L70-M00` TCON switches its gate driver to **2-line simultaneous driving** (`Vactive = 1440`, `Vtotal = 1480`), halving vertical scan time to double the refresh rate from `165 Hz` to `330 Hz` under the exact same **`2,710.0 MHz`** TCON pixel-clock ceiling. Meanwhile, horizontal panel width remains **`5120`** (`Htotal = 5400`), so a standard `2560×1440` host signal is **horizontally upscaled 2.0× by `MT9811`**, while vertically doubled 2× in hardware with zero blur.
2. **4-Pipe Scaler Architecture (`MT9811` / `MST9U7`):** Unlike 2-pipe 4K scalers, `MT9811` drives 5K/`2.71 GHz` modes across **up to 4 parallel scaler pipes** (`SC0`..`SC3`):
   - **Scaler RIU Base Bank Table (`VA 0x00281188`):** `SC0 = 0x00102F00`, `SC1 = 0x00102B00`, `SC2 = 0x00103100`, `SC3 = 0x00102D00`.
   - **Pipe-Count Runtime Flags:** `Is2P()` (`VA 0x004563F7` → `*(u8*)0x0070C7E3`), `Is4P()` (`VA 0x0045640B` → `*(u8*)0x0070C7E2`).
   - **4-Pipe Scaling Control Blocks (`VA 0x00458EE4..0x00459075`):** Writes identical filter/control bitfields across all active pipes: Pipe 0 (`0x00101192/93`), Pipe 1 (`0x00101292/93`), Pipe 2 (`0x00110B92/93`), Pipe 3 (`0x00110C92/93`).
   - **`SC_BK23` Polyphase SRAM Coefficient Loader (`VA 0x00459F96..0x0045A7D3`):** Programs Y/C horizontal & vertical polyphase filter SRAMs via `SC0 + 0x2382..0x239C` (`0x00105282..0x0010529C`) with coefficient table lengths `0x0500` (1280 B), `0x0145` (325 B), `0x068D` (1677 B), `0x0882` (2178 B), `0x0140` (320 B) (`VA 0x00459713..0x0045972F`).
3. **`[HYOSD]Enter Dual Mode Solution1` vs `Solution2` (`VA 0x004DCFB0..0x004DD055`):** Controls LG's Hybrid OSD (`HYOSD` / GOP) scaling layout when entering Dual Mode (`VA 0x006AE249` / `0x006AE26A`, configuring GOP window slots `6/7` vs `4/5` at `0x0072A58A..8C`), not an integer pixel-scaling switch.
4. **Hardware AI Super Resolution (`AISR`):** `MT9811` includes a dedicated hardware/DSP `AISR` pipeline (`MDrv_AISR_Process` @ `VA 0x006B5DAD`, `Mdrv_aisr_Main`, `Mdrv_aisr_Isr`, Service Menu `AI DEMO` / `AISR` @ `VA 0x006AFF56..5E`, OSD `MENU_PQ_AI_SR` @ `VA 0x0069F7AA`).
5. **Hardware Overclock Ceiling:** Both modes share the `2,710.0 MHz` TCON pixel-clock limit and `Vfreq` hard ceiling of `166.0 Hz` (5K) / `332.0 Hz` (QHD Dual-Mode) in the panel struct; higher refresh rates without cropping/custom TCON modes exceed the `2,710 MHz` TCON spec.

> For a deep dive into fixing Dual-Mode `2560×1440 @ 330 Hz` horizontal blur, see [DUALMODE_QHD_330HZ_INTEGER_SCALING_GUIDE.md](DUALMODE_QHD_330HZ_INTEGER_SCALING_GUIDE.md).

---

## 4. Embedded EDID Inventory (All 29 Active LG EDIDs + SDK Stubs)

All active LG EDIDs reside in uncompressed `.rodata` (`FW 0x106314..0x108BC4`), plus legacy MediaTek/AMD demo stubs (`FW 0x097A38` `AMD0030`, `FW 0x0DEBC9` `OTSC008`, and multiple `MST0030 MStar Demo` placeholders).

### 4.1 HDR10 Static Metadata (Shared Across All HDR-Capable EDIDs)
- **Max Luminance (`Max=149`):** `50 × 2^(149/32) ≈ 1,264 nits`
- **Max Frame-Average Luminance (`FALL=125`):** `50 × 2^(125/32) ≈ 751 nits`
- **Min Luminance (`Min=16`):** `1264 × (16/255)^2 / 100 ≈ 0.0497 nits` (Mini-LED local dimming black floor)

### 4.2 HDMI 2.1 EDIDs (`FW 0x106314 – 0x107313`, FRL6 48 Gbps + DSC)

| Slot | FW Offset | PnP ID | Mode / Role | Native / DisplayID Max Timing | VRR / FreeSync |
| :---: | :--- | :--- | :--- | :--- | :--- |
| `[02]` | `0x106314` | `GSM5CF7` | **5K 165 Hz** (FRL6, FS Extended) | `5120×2880 @ 165.06 Hz` (`2640.66 MHz`, `HT=5280`, `VT=3030`) + `120 / 60 Hz` | VRR `48–165 Hz`, FS `48–165 Hz` |
| `[03]` | `0x106514` | `GSM5CF7` | **5K 165 Hz** (FRL6, FS Basic) | `5120×2880 @ 165.06 Hz` + `120 / 60 Hz` | VRR `48–165 Hz`, FS `60–165 Hz` |
| `[04]` | `0x106714` | `GSM5CF7` | **5K 165 Hz** (FRL6, VRR Off) | `5120×2880 @ 165.06 Hz` + `120 / 60 Hz` | Disabled |
| `[05–07]` | `0x106914..B14` | `GSM5CF7` | **HDMI 2.0 / 4K 120 Hz Fallback** (Ext/Basic/Off) | `3840×2160 @ 60 Hz`, `2560×1440 @ 120 Hz` (`PMax=600 MHz`) | VRR `48–120 Hz` / Off |
| `[08]` | `0x106C14` | `GSM5CF7` | **HDMI 1.4 Compatibility** | `3840×2160 @ 30 Hz`, `1920×1080 @ 60 Hz` (`PMax=300 MHz`) | Disabled |
| `[09]` | `0x106D14` | **`GSM5CFA`** | **Dual-Mode QHD 330 Hz** (27") | **`2560×1440 @ 330.12 Hz`** (`1435.77 MHz`, `HT=2720`, `VT=1599`) + `240 / 120 Hz` | HDMI VRR **`48–330 Hz`**, FS `48–240 Hz` |
| `[10]` | `0x106F14` | **`GSM5D0E`** | **Dual-Mode 24.5" Crop 330 Hz** | **`2368×1332 @ 330.12 Hz`** (`1311.05 MHz`, `HT=2528`, `VT=1571`) + `240 / 120 Hz` | HDMI VRR **`48–330 Hz`**, FS `48–240 Hz` |
| `[11]` | `0x107114` | **`GSM5D0B`** | **5K 24.5" Crop 165 Hz** | **`4656×2612 @ 165.06 Hz`** (`2185.23 MHz`, `HT=4816`, `VT=2749`) + `120 / 60 Hz` | VRR `48–165 Hz`, FS `48–165 Hz` |

### 4.3 DisplayPort EDIDs (`FW 0x10736C – 0x1081EB`, DP 1.4/2.1 + DSC)

| Slot | FW Offset | PnP ID | Mode / Role | Native / DisplayID Max Timing | FreeSync / Adaptive-Sync |
| :---: | :--- | :--- | :--- | :--- | :--- |
| `[12–17]` | `0x10736C..AEC` | `GSM5CF8` | **5K 165 Hz** (DP 1.4 / 2.1, FS Ext / Basic / Off ×2) | `5120×2880 @ 165.06 Hz` (`2641.53 MHz`, `HT=5280`, `VT=3031`) + `120 / 60 Hz` | `48–165 Hz` / `60–165 Hz` / Off |
| `[18]` | `0x107C6C` | `GSM5CF8` | **DP 1.2 Compatibility** | `3840×2160 @ 60 Hz` (`PMax=540 MHz`) | Disabled |
| `[19]` | `0x107D6C` | **`GSM5CFB`** | **Dual-Mode QHD 330 Hz** (27") | **`2560×1440 @ 330.12 Hz`** (`1435.8 MHz`, `HT=2720`, `VT=1599`) + `240 / 120 Hz` | FS `48–240 Hz` (+ DP Adaptive-Sync) |
| `[20]` | `0x107EEC` | **`GSM5D0F`** | **Dual-Mode 24.5" Crop 330 Hz** | **`2368×1332 @ 330.12 Hz`** (`1311.0 MHz`, `HT=2528`, `VT=1571`) + `240 / 120 Hz` | FS `48–240 Hz` |
| `[21]` | `0x10806C` | **`GSM5D0C`** | **5K 24.5" Crop 165 Hz** | **`4656×2612 @ 165.06 Hz`** (`2185.2 MHz`, `HT=4816`, `VT=2749`) + `120 / 60 Hz` | `48–165 Hz` |

### 4.4 USB-C (DP Alt-Mode) EDIDs (`FW 0x108244 – 0x108BC3`)

| Slot | FW Offset | PnP ID | Mode / Role | Native / DisplayID Max Timing | Notes |
| :---: | :--- | :--- | :--- | :--- | :--- |
| `[22–24]` | `0x108244..544` | `GSM5CF9` | **5K 144 Hz** (USB-C, FS Ext / Basic / Off) | `5120×2880 @ 144.05 Hz` (`2290.1 MHz`, `HT=5280`, `VT=3011`) | Capped at 144 Hz (2-lane DP + USB3 or DSC budget) |
| `[25]` | `0x1086C4` | `GSM5CF9` | **USB-C Compatibility** | `3840×2160 @ 60 Hz` (`PMax=540 MHz`) | Fallback |
| `[26]` | `0x1087C4` | **`GSM5CFC`** | **Dual-Mode QHD 288 Hz** (27") | **`2560×1440 @ 288.10 Hz`** (`1235.8 MHz`, `HT=2720`, `VT=1577`) + `240 / 120 Hz` | `2 × 144 Hz = 288 Hz` |
| `[27]` | `0x108944` | **`GSM5D10`** | **Dual-Mode 24.5" Crop 288 Hz** | **`2368×1332 @ 288.10 Hz`** (`1061.9 MHz`, `HT=2528`, `VT=1458`) + `240 / 120 Hz` | 24.5" crop on USB-C |
| `[28]` | `0x108AC4` | **`GSM5D0D`** | **5K 24.5" Crop 144 Hz** | **`4656×2612 @ 144.05 Hz`** (`1893.9 MHz`, `HT=4816`, `VT=2730`) | 24.5" crop on USB-C |

---

## 5. DDC/CI, LG Vendor VCPs & Live MStar `0xCC` Debug Protocol

### 5.1 Active Capabilities Strings
1. **Active LG OnScreen Control Capabilities (`VA 0x002990F4`, 377 B, MCCS 2.1, model `WK95U`):**
   ```text
   (prot(monitor)type(lcd)model(WK95U)cmds(01 02 03 0C E3 F3)vcp(02 04 05 08 10 12 14(05 08 0B ) 16 18 1A 52 60(03 11 12 0F 10 ) AC AE B2 B6 C0 C6 C8 C9 D6(01 04) DF 62 8D F4 F5(01 02 03 04) F6(00 01 02) 4D 4E 4F 15(01 06 11 13 14 15 18 19 20 22 23 24 28 29 32 48) F7(00 01 02 03) F8(00 01) F9 E4 E5 E6 E7 E8 E9 EA EB EF FA(00 01) FD(00 01) FE(00 01 02) FF)mccs_ver(2.1)mswhql(1))
   ```
   - Dynamic capability patching (`VA 0x004F8AF3..0x004F8B03`) conditionally strips/inserts `"E4 E5 E6 E7 E8 E9 EA EB "` (`VA 0x0068DF24`) depending on active feature/calibration state.
2. **Inactive MediaTek SDK Fallback (`VA 0x00236728`, 323 B, MCCS 2.2):** Referenced only by uncalled SDK function `0x00398E38` (`0x00398F98` has zero callers).

### 5.2 Active LG DDC/CI Command Dispatcher (`VA 0x004F4397`)

Called continuously by the main task (`VA 0x00524575` and `VA 0x0052458A`), `0x004F4397` parses incoming DDC2Bi packets:
- **Standard MCCS Commands:** `0x01` (Get VCP), `0x03` (Set VCP), `0x0C` (Save Current Settings), `0xE3` (Capabilities Reply), `0xF3` (Capabilities Request → `0x004F8833`).
- **LG Extended / Factory / Calibration Sub-Dispatchers:**
  - `0x004F62B5`: handles extended opcodes `0xA6, 0xAF, 0xB1, 0xC1, 0xDB, 0xE3, 0xEB, 0xF0, 0xFF` (LG OnScreen Control / Calibration / Service protocol).
  - `0x00503022`: handles `0xC6, 0xCD, 0xE6, 0xF8, 0xF9` (LG TrueColor Pro / Hardware LUT / Factory calibration commands).
  - `0x00505B2F` and `0x004F723F`: LG multi-byte command & VCP handlers.
- **LG VCP Handler Table (`VA 0x0029931C`, ~130 entries):** Maps internal LG VCP indices (`0x00..0x40+` and `0x80+`) to handler functions in `0x004FC45A..0x004FD7D3`.

### 5.3 LG Vendor VCP Map (From Capabilities `WK95U` + Dispatcher)

| VCP Code | Standard / LG Function | Advertised Values / Notes | Safety Tier |
| :---: | :--- | :--- | :--- |
| `0x02 / 0x04 / 0x05 / 0x08` | New Control Value / Restore Factory / Brightness-Contrast / Color Defaults | Standard MCCS (`0x04` resets user settings!) | Caution on write (`0x04..0x08`) |
| `0x10 / 0x12` | Brightness / Contrast | `0..100` | Safe R/W |
| `0x14` | Color Preset (`05`=6500K, `08`=9300K, `0B`=User) | `05, 08, 0B` | Safe R/W |
| `0x15` | **LG Picture Mode** | `01, 06, 11, 13, 14, 15, 18, 19, 20, 22, 23, 24, 28, 29, 32, 48` (Gamer 1/2, FPS, RTS, Vivid, Reader, HDR Effect, sRGB, DCI-P3, Calibration 1/2, etc.) | Safe R/W |
| `0x16 / 0x18 / 0x1A` | RGB Video Gain (R / G / B) | Standard MCCS | Safe R/W |
| `0x4D / 0x4E / 0x4F` | **LG Model / Serial / Firmware Info** | LG OnScreen Control identification | Safe Read-Only |
| `0x52` | Active Control | Standard MCCS | Safe Read-Only |
| `0x60` | Input Source Select | `03` (DVI/legacy), `0F` (DP1), `10` (USB-C / DP2), `11` (HDMI1), `12` (HDMI2) | Safe R/W |
| `0x62 / 0x8D` | Audio Speaker Volume / Audio Mute | Standard MCCS | Safe R/W |
| `0xAC / 0xAE` | Horizontal Freq / Vertical Freq | Live telemetry | Safe Read-Only |
| `0xB2 / 0xB6 / 0xC0 / 0xC6 / 0xC8 / 0xC9 / 0xDF` | Flat Panel Sub-pixel / Display Tech / **Usage Hours (`0xC0`)** / App Enable / Display Controller / FW Version / VCP Version | Read-only telemetry | Safe Read-Only |
| `0xD6` | Power Mode (`01`=On, `04`=Standby) | Standard MCCS | Safe R/W |
| `0xE4 – 0xEB` | **LG Extended Control / Calibration / Dual-Controller Block** | Dynamically shown/hidden via `VA 0x0068DF24` | Caution (vendor-specific) |
| `0xEF` | **LG Input / Extended Status** | LG OSC control | Caution |
| `0xF4` | **LG Custom Control (Input / Aspect / Mode)** | LG OSC | Safe Read / Caution Write |
| `0xF5` | **LG Picture / Response / Aspect Preset** (`01, 02, 03, 04`) | 4-state selector | Safe Read / Caution Write |
| `0xF6` | **LG Power LED / Standby / Mode** (`00, 01, 02`) | 3-state selector | Safe Read / Caution Write |
| `0xF7` | **LG Response Time / Overdrive or Dimming** (`00, 01, 02, 03`) | 4-state selector (Off / Normal / Fast / Faster) | Safe Read / Caution Write |
| `0xF8` | **LG Smart Energy Saving / Super Resolution / Toggle** (`00, 01`) | 2-state toggle | Safe Read / Caution Write |
| `0xF9` | **LG Extended Value / Black Stabilizer** | Continuous slider | Safe Read / Caution Write |
| `0xFA / 0xFD / 0xFE / 0xFF` | **LG Dual-Mode / OSC / Calibration / Hardware State** (`FA: 00/01`, `FD: 00/01`, `FE: 00/01/02`, `FF`) | LG OSC & hardware state registers | Caution on write |

---

### 5.4 LIVE & UNLOCKED MStar `0xCC` RIU Debug Engine (Critical Discovery!)

**Static Proof of Reachability:** Unlike monitors that strip or lock MStar's debug command, LG's active DDC/CI dispatcher explicitly routes **`DDC_CMD == 0xCC`** straight into MStar's full debug engine with **zero password or factory-mode gate**:

```text
Main Task (0x00524575 / 0x0052458A)
  └──▶ LG DDC/CI Dispatcher (0x004F4397)
        └──▶ 0x004F443A: bg.sfeqi r7, 0x00CC
              └──▶ 0x004F456B ──▶ 0x004F458F ──▶ 0x005B86F3
                    └──▶ 0x005B875C: CALL 0x00382651  (MStar 0xCC Master Dispatcher)
                          ├──▶ Group 1 (48 subcmds @ 0x005C71C0) ──▶ 0x0037FE43 (Jump Table 0x005C6A50)
                          ├──▶ Group 2 (47 subcmds @ 0x005C7184) ──▶ 0x00381A48 (Jump Table 0x005C6EB0)
                          └──▶ Group 3 (13 subcmds @ 0x005C71B3) ──▶ 0x003810AB (Jump Table 0x005C6E10)
```

#### Verified `0xCC` Subcommands (Group 1 — Jump Table `0x005C6A50`)

| Subcmd | Handler VA | Function & Wire Format | Risk / Safety |
| :---: | :--- | :--- | :--- |
| **`0xF1`** | `0x0038081A` | **MStar Handshake:** Returns 4-byte magic `EF CD AB 89` (`rx_buf[1..4]`). | **SAFE (Read-Only)** |
| **`0x36`** | `0x00380130` | **Panel Name Query:** Returns SDK string `"MST9Ux_PanelCMIM236HGJ_L21"` (`VA 0x0069F026`). | **SAFE (Read-Only)** |
| **`0xF0`** | `0x003806F7` | **Chip / Config ID Read:** Returns 4 bytes from `VA 0x00217906` (`0x80000000` flag word). | **SAFE (Read-Only)** |
| **`0xF8`** | `0x00380752` | **SDK Version / Flag Read:** Returns byte from `VA 0x0021792C` (`0x99`). | **SAFE (Read-Only)** |
| **`0xA8`** | `0x00380503` | **32-Bit Volatile RIU Byte Read:** `rx[3..6]` = 32-bit big-endian RIU address → `0x004BD71F` → `0x0044C9D6` (adds active bank offset via `0x003BC29F`/`0x003BA78F` → `msReadByte` `0x003BD168`). Replies `[0x01, val8]`. | **SAFE (Read-Only)** |
| **`0xA7`** | `0x003804D8` | **32-Bit Volatile RIU Byte Write:** `rx[3..6]` = 32-bit big-endian RIU address, `rx[7]` = `val8` → `0x004BD72F` → `0x0044CA0B` (loops over active pipes via `0x003BAF2E`/`0x003BA78F` → `msWriteByte` `0x003BDDB9`). **Volatile RAM/register write only (reverts on AC power cycle).** | **MODERATE (Volatile)** — wrong clock/power RIU addr can hang display until power cycle |
| `0x20, 0x21, 0x29, 0x2E..0x3F, 0x43, 0x81, 0x89..0x90, 0xA9, 0xAC, 0xF2..0xFF` | `0x0037FE89..0x003807FB` | MStar ISP/PQ/Color-Calibration/Gamma/NVRAM/SPI-Flash debug commands (42 active handlers in Group 1 + 47 in Group 2 + 13 in Group 3 = **108 whitelisted subcommands**). | **DANGEROUS (Do NOT probe blind!)** — includes NVRAM/Flash/LUT write handlers |

> **Warning:** Group 1/2/3 contain MStar factory calibration, 1D/3D LUT upload, and NVRAM/EEPROM write commands. **Never fuzz unknown `0xCC` subcommands** — only `0xF1`, `0x36`, `0xF0`, `0xF8`, and `0xA8` are verified read-only.

---

## 6. Mini-LED Local Dimming, HDR, Overdrive & PQ Pipeline

1. **Mini-LED Local Dimming Engine (`MDrv_LD_*` / `MApi_PQ_LDM_*`):**
   - **I2C/ISP Backlight Controller:** Novatek **`NT50510A`** (`VA 0x0068EC3A`, `NT50510A_ISP` @ `0x0068EC4E`, `Write Duty by I2C.. NT50510A!!` @ `0x006AF1A1`, `Write ISET by I2C..` @ `0x006AF1C5`).
   - **SPI Local Dimming Pipeline:** `MDrv_LD_Write_SPI` (`VA 0x005A1E02`), `MDrv_LD_Write_LDB`, `MDrv_LD_Write_LDB_VM`, `MDrv_LD_UptSpdGamma`, `MDrv_LD_InitSW`, `MDrv_LD_LoadEdge2DTable`, `MDrv_LD_LoadGammaTable`, `MDrv_LD_LoadSPIGammaTable`, `MDrv_LD_LoadBdacTable` (`VA 0x0069788A..0x006B5660`).
   - **VRR Interaction:** Firmware explicitly tracks **`FreeSync2(LD Disabled)`** (`VA 0x006AFC8A`) vs `FreeSync2(%d)` / `HDR(%d)` / `SDR(%d)` in Service Menu diagnostics.
2. **HDR & Color Pipeline:**
   - Supports **HDR10**, **HLG**, **HDR10+**, and **Dolby Vision** (`MENU_DS_HDR10`, `MENU_DS_HLG`, `MENU_DS_HDR10PLUS`, `MENU_DS_DOLBYVISION` @ `VA 0x0069FA90..0x0069FABD` — Note: standard MediaTek SDK menu strings; active modes on `27GM950B` are gated by `Tool Option`).
   - **Hardware Calibration & 6-Axis Color:** 6-axis Hue/Saturation/Brightness (`MENU_BC_6HUE_*`, `6SAT_*`, `6BRI_*`), **`Odinson3_LUT`** (`FW 0xE03B60`, 907 KB uncompressed LUT package), DICOM & sRGB modes (`VA 0x006AF2AA..B2`), IEEE-754 double-precision colorimetry matrices (`VA 0x00299800+`), and Service Menu `(HDR)Post Gain R/G/B` + `HDR Tonemap Tuning` (`MaxCLL`, `Dimming Step/Target/Compensation/Backlight`, `Adjust Peak Brightness`, `PPW Tune`).
3. **PQ_BIN (`FW 0xE02870..0xE03B5F`):**
   - Contains **27 `IP_COMM_HEADER` IPs** (`XRUL_MMDS_Xrule`): `dnr_HW_IP`, `scmi_format`, `scmi_bank` (35 groups), `scmi_access_ip/op`, `scmi_path`, `scmi_fld`, `scmi_dup`, `film_mem_sync`, `film_en`, `film_uc`, `di_size`, `di_field`, `di_path`, `di_ctrl`, `di_pq`.
4. **Overdrive & Gaming Features:**
   - OSD `MENU_DS_OVERDRIVE`, Service Menu **`OD Test`** (`VA 0x006AFF0D`), `MENU_DS_GAMEMODE`, `MENU_DS_CROSSHAIR_STYLE/COLOR`, `MENU_DS_AWD_*`, `ARC FixedRatio / Original / 1to1 / Cinema`, `MBR` (Motion Blur Reduction, Tool Option gated), `AdaptiveSync BL.`, `FreeSync Tier`.

---

## 7. Service Menu, Tool Options, UART Console & USB Update

### 7.1 LG Service Menu (`VA 0x006AFDC7`, `VA 0x00535D4E`)
- **Standard LG Joystick Entry (inferred from LG platform conventions; UART direct shortcut `s` confirmed statically at `VA 0x006AE735`):** Power off → Joystick `Left, Left, Left, Right` → Power on → open OSD menu (or hold joystick left while powering on; exact physical key sequence in UI task not dynamically tested).
- **Live Diagnostic Readouts (`VA 0x006AFBB1..0x006AFDFA`):**
  - Versions: `Scaler v`, `MICOM v`, `DSC v%lX`, `LedDrv v%d`, `PD v%d.%d.%d`, `AREA : %c%c`
  - Power & Thermal: `%dW(%dV, %d.%dA)` (USB-C PD live wattage), `On(%d*C, %d%%)` / `Off(%d*C, %d%%)` (board temperature & cooling fan PWM %), `Key Count : %d`
  - Video & Audio: `SDR(%d)` / `HDR(%d)` / `FreeSync2(%d)` / `FreeSync2(LD Disabled)`, `User(%ld) Fac(%ld)` (backlight hours), Audio sampling rate & channel layout (`FL/FR`..`7.1ch`)
  - Tuning Submenus (**DANGEROUS — do not alter without backup**): `HDR Tonemap Tuning`, `ALS` (`Current Lux`, `Brightness 64Nit/100Nit`, `ALS Compensate`), `Picture Tune`, `Adjust Peak Brightness`, `Red Hue`, `OD Test`, `Reader Offset`, `PPW Tune`, `Debug Print`, `Default Port`, `Update Panel Def`, `AI DEMO`, `AISR`, `(HDR)Post Gain R/G/B`, `Color Strength`.
- **Tool Option 1–9 (`VA 0x006AFFCC..0x006B03F1`, handler `VA 0x00538BE3`):**
  - Hardware feature bitmasks controlling: `Module`, `Inch`, `Output Type`, `Display Type`, `Buzzer`, `Audio IC SPK/HP/Mic`, `SPDIF`, `BT Audio`, `AI Sound`, `ARC FixedRatio/Original/1to1/Cinema`, `HDCP 2.2`, `Game Adjust`, `Multi Window` (`PBP`, `PBP/PIP`, `4 Win`), `MBR`, `HDMI Ultra HD`, `Panel Resolution`, `Calibration`, `Multi EDID`, `USB HUB` (`TUSB8041`), `FreeSync`, `Adaptive-Sync`, `Uniformity`, `Quick Charge`, `Cross Hair`, `DP Ver`, `PD device`, `LED device`, `Auto Brightness` (ALS), `DeepSleep Disable`, `Dual Controller`, `OverClock`, `Local Dimming`, `Backlight Dimming`, `AdaptiveSync BL.`, `Lighting` (`HEXAGON_LIGHT`), `Low Noise Fan`, `Thunderbolt OUT`, `Osd Pivot`, `UltraWide Switch`, `HDMI FRL`, `HDMI DID`, `USB Update(USB Stick)` / `USB Update(NXP Storage)`, `Seamless PIP`.
  - **Caution:** Changing `Tool Option` or `Update Panel Def` writes persistent NVRAM and can brick display output if mismatched with `ME270L70-M00`.

### 7.2 UART Debug Console (`VA 0x006AE3FC..0x006AE7D5`)
Accessible on the internal service UART header (`Debug/DRV/UART/`, handler `VA 0x004E3E6A`):
- **Interactive Keypad Emulation (`keypad` → `=== Key Pad Mode ON ===`):**
  - Navigation: `h` (left), `j` (down), `k` (up), `l` (right), `Enter` (ok), `H/J/K/L` (repeat)
  - Direct Shortcuts: **`d` (dual mode)**, `m` (menu), `i` (input), **`s` (service menu)**, **`f` (debug info)**, `q` (keypad OFF)
- **Debug Path Tree (`path [param]`, `help`):**
  - `/ADP`, `/DRV`, `/RS232`, `/UI/PICTURE`, `/UI/DRAW`, `/UI/TASK`, `/drv/pwm`, `/drv/audio`, `/drv/picture`, `/drv/uart`, `/drv/ambient`, `/mw/cali`, `/mw/panel`, `/mw/video`, `/mw/fan` (`RPMrange`, `RPMnow`, `RPMsim`), `/mw/edid`, `/mw/audio`, `/mw/picture`, `/mw/usb`, `/mw/data`, `/mw/swupdate`, `/check memory`, `systime`, `reboot`.

### 7.3 USB Firmware Update Mechanism (`VA 0x006AA1B5..0x006AA336`, `VA 0x006AE2C3`)
- Looks for firmware binary at **`LG_MNT\<model>.bin`** on USB stick (`USB Update(USB Stick)`) or via USB-C/NXP storage (`USB Update(NXP Storage)`), also supporting `FPGA` and `BoeTcon` (`VA 0x006AE2D1..D6`) update tags (`ADP_SYSTEM_GetCodeTag`).
- Verifies model header & Dual-Image CRC32 (`_MW_UsbDownload_Copy`) before flashing and triggering `==== Reboot System By Software Update !! ====`.

---

## 8. Open Unknowns (Require Live `27GM950B` Testing)
1. **Exact `MT9811` `HSP` Bypass Register Offset & Bitmask:** Static analysis confirmed the 4-pipe scaler bases (`0x00102F00/2B00/3100/2D00`), `SC_BK23` SRAM loader (`+0x2382..0x239C`), and 4-pipe filter control registers (`0x101192/93`, `0x101292/93`, `0x110B92/93`, `0x110C92/93`), plus a live unlocked `0xCC 0xA8/0xA7` RIU path — exact `HSP` filter-bypass bit value in `2560×1440 @ 330 Hz` requires read-only `0xCC 0xA8` verification on physical hardware.
2. **Active Mini-LED Zone Matrix (`H × V`):** `NT50510A` + `MDrv_LD_Write_SPI` are confirmed statically; exact active zone dimensions loaded from NVRAM/`Res1.1` for `27GM950B` require live `LDM` dump or UART `/mw/panel` output.
3. **Exact `0xCC 0xF1` / `0xA8` I2C Framing on DP/HDMI/USB-C:** Static code shows `0x004F4397` passes `0xCC` directly to `0x00382651` regardless of port; live test is needed to confirm whether Windows/GPU I2C passthrough (NVAPI / ADL2 / IGCL) completes the `0xCC 0xF1` handshake cleanly over DP 2.1 / HDMI 2.1 DSC.
