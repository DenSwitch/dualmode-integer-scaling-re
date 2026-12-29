# KTC M27P6 Complete Firmware Reverse Engineering Encyclopedia (`M27P6 USA-1.0.8.bin`)

> **Target:** KTC M27P6 27" 4K 160Hz / FHD 320Hz 1152-Zone Mini-LED Monitor (`MONITOR\SKG2774`, PCB `K270WD-UZ1400S7`, Main Scaler SoC `MT9801VWQTBG M12Y` / `MST9U6`, External Mini-LED LD Controller `XP7208` / `XC7000L`, Open Cell `M270QAN07.6`).
> **Firmware Build:** `USA-1.0.8` · Build ID `KSDA25050174` · Date `20250806` (`Aug 8 2025`) · File size `3,843,996` bytes (`0x3AA79C`).
> **Audience:** Firmware researchers, reverse engineers, and developers seeking a complete, byte-accurate technical reference of the KTC M27P6 firmware.
>
> **Safety Legend (used throughout every table):**
> - **`🟢 SAFE`** — Pure read-only (`GET`) or normal, reversible user setting (`SET`).
> - **`🟡 CAUTION`** — Triggers video/HPD re-train, EDID/Dual-Mode switch, input switch, power state change, Burn-In arming, unvalidated raw RIU read, or user settings reset.
> - **`🔴 DANGER`** — Can overwrite factory color calibration / White Balance in SPI flash, corrupt EDID, write arbitrary MMIO registers, trigger USB OTA firmware flashing (`0xDD`), reboot the scaler (`0xCC 0xFB`), unlock Factory/Burn-In modes, or zero panel usage hours. **Never send automatically or blindly.**

---

## Table of Contents

1. [Evidence & Verification Boundary](#1-evidence--verification-boundary)
2. [Hardware Architecture, Multi-Core SoC, `M27P6 USA-1.0.8.bin` & SPI Flash Layout](#2-hardware-architecture-multi-core-soc-m27p6-usa-108bin--spi-flash-layout)
3. [Co-Processors: PM51 (8051), `DPRX`, `MST9U6_SECU` (HDCP/Crypto) & `XP7208` Mini-LED Controller](#3-co-processors-pm51-8051-dprx-mst9u6_secu-hdcpcrypto--xp7208-mini-led-controller)
4. [`UserPref` RAM Struct Map & NVRAM Storage](#4-userpref-ram-struct-map--nvram-storage)
5. [Standard & Vendor DDC/CI VCP Reference — All 94 Codes (`AlignControl`)](#5-standard--vendor-ddcci-vcp-reference--all-94-codes-aligncontrol)
6. [Hidden Protocol #1: `VCP 0x7B` KTC Factory Line Command Tunnel](#6-hidden-protocol-1-vcp-0x7b-ktc-factory-line-command-tunnel)
7. [Hidden Protocol #2: Top-Level `DDC_CMD 0xCC` / `0xF0` / `0xF1` (MStar Factory / ISP)](#7-hidden-protocol-2-top-level-ddc_cmd-0xcc--0xf0--0xf1-mstar-factory--isp)
8. [Display Pipeline: Dual-Mode `FHD @ 320 Hz` Scaling, `SC_BK23_16` Integer Fix, Overdrive, Mini-LED & HDR](#8-display-pipeline-dual-mode-fhd--320-hz-scaling-sc_bk23_16-integer-fix-overdrive-mini-led--hdr)
9. [Complete Parse of All 13 Active `SKG2774` (`M27P6`) EDIDs](#9-complete-parse-of-all-13-active-skg2774-m27p6-edids)
10. [OSD Engine, 5-Way Joystick Hardware, Hotkeys & Factory Service Menu](#10-osd-engine-5-way-joystick-hardware-hotkeys--factory-service-menu)
11. [Hardware GPIO Pinout & SAR ADC Voltage Sensors](#11-hardware-gpio-pinout--sar-adc-voltage-sensors)
12. [Architectural Delta Summary: M27P6 (`USA-1.0.8`) vs M27P6S (`EUR-1.0.2`)](#12-architectural-delta-summary-m27p6-usa-108-vs-m27p6s-eur-102)

---

## 1. Evidence & Verification Boundary

1. **Static Firmware Reverse Engineering (`M27P6 USA-1.0.8.bin`):** Every offset, Virtual Address (`0x00200000..0x0052C3CF`), BA22 (Beyond Architecture 2 / MStar Aeon-R2) instruction decode, jump table, `PQ_MAIN` / `XRule` table, EDID parse, and `XP7208` firmware inspection in this document was derived statically from `M27P6 USA-1.0.8.bin` (`3,843,996` bytes).
2. **Live Hardware Verification (Minimal Scope — Dual-Mode Integer Scaling Path):**
   - Verified on a physical **KTC M27P6 (`MONITOR\SKG2774`, `Mfg=2025w32`, `60×34 cm`)** via **AMD ADL2 (`atiadlxx.dll`)**:
     - `0xCC 0xF1` handshake returned `[6E 84 EF CD AB 89 BA]`.
     - `0xCC 0x3A` returned `"1.1.9\0"` (`[6E 86 31 2E 31 2E 39 00 81]`).
     - Read-only `0xCC 0xA8` proved **`MT9801` runs Dual-Mode `1920×1080 → 3840×1080` single-pipe on `SC0` (`0x0014230E..17 = [00 00 08 01 00 00 00 00 03 00]`)** while `SC1` (`0x0015`) and `SC2` (`0x0024`) stay idle (`HSP=0x00000000, VSP=0x80000000, BK23_16=0x00`).
     - Volatile `0xCC 0xA7` override `0x00142316 = 0x00` read back `0x00` and produced macro-photo-verified crisp `2×2` integer scaling across the entire screen ([images/fhd_integer_1080p_scaling.jpg](images/fhd_integer_1080p_scaling.jpg) vs [images/fhd_integer_4k_ref.jpg](images/fhd_integer_4k_ref.jpg)).
3. **Untested Write Paths:** All other `🟡 CAUTION` and `🔴 DANGER` write paths (`VCP 0x7B`, `0xCC` flash/ISP/PQ/PWM writes outside volatile `SC_BK23_16`, `VCP 0xDD`, Factory Menu edits) remain **statically verified only**.

---

## 2. Hardware Architecture, Multi-Core SoC, `M27P6 USA-1.0.8.bin` & SPI Flash Layout

### Hardware Identification

| Property | Observed Value | Evidence Offset (`M27P6 USA-1.0.8.bin` / RAM VA) |
|---|---|---|
| **Monitor Model / EDID ID** | `M27P6` / `SKG2774` (`0x2774`) | `0x03A324..0x03D824`, `VA 0x00527626` |
| **Mainboard PCB** | `K270WD-UZ1400S7` | `VA 0x002F4F2F`, `VA 0x00527FF9` |
| **Open Cell LCD Panel** | AUO `M270QAN07.6` (`27.0"`, `60×34 cm`, 1152-zone Mini-LED) | `0x3A91C4..0x3A91D8` (`1152` zones, `M270QAN07.6`) |
| **Main Scaler SoC** | MediaTek / MStar **`MT9801VWQTBG M12Y`** (`MST9U6` / BA22 Aeon-R2) | `0x00FF00`, `VA 0x002F4F1D`, `VA 0x00528196` |
| **External Mini-LED LD ASIC** | **`XP7208`** (`\XC7000L` / 1152-zone dimming controller, `Apr 12 2025 11:55:08`) | `0x2544DC..0x3AA797` (`0x3A9242`) |
| **Board SDK Template** | `BD_MSTxxxA_DxxA_S` · Bootloader `Sep 7 2023` (`D42666e`) | `0x007D24..0x00FF1F` |
| **DRAM (KGD Integrated)** | DDR Known-Good-Die (`-Nanya`, `u8DDRSel`), verified by bootloader MIU BIST | `0x007xxx` |
| **Firmware Build** | **`USA-1.0.8`** (`1.0.8`) · Build ID **`KSDA25050174`** · Date **`20250806`** (`Aug 8 2025`) | `0x030xxx`, `VA 0x002F4EF5..0x002F4F1C` |
| **Video Ports** | `HDMI1`, `HDMI2`, `DP1`, `DP2` (Type-C Alt-Mode / DPRx port flag present) | `VA 0x0052762C`, `VA 0x00523C39`, `VA 0x00527F0D` |

### Exact `M27P6 USA-1.0.8.bin` Container Map (`3,843,996` bytes / `0x3AA79C`)

Image header at file offset **`0x010000`** (little-endian `u32` array):
`00030080  00200000  0041455B  002445DB  00000000  BD30EBE7  00000000  00000000  003AA798  00010000`
- Flash payload start: **`0x00030080`**
- Target HK-R2 DRAM load VA: **`0x00200000`**
- Compressed payload end in file: **`0x002445DB`** (`0x2445DB - 0x030080 = 0x21455B` → `0x00200000 + 0x21455B = 0x0041455B`)
- Image total size before trailing 4-byte trailer: **`0x003AA798`** (`0x3AA798..0x3AA79B` = `7B A9 7C 8C`, magic `55 AA AB CD` at `0x3AA78C`)

| File Offset | Size | Target RAM / Device | Contents |
|---|---|---|---|
| `0x000000 – 0x00FFFF` | `64 KB` | Boot SRAM / ROM | Early 8051 PM stub (`0x000000`: `C2 AF E4 F5 A0 90 03 8A...`) + BA22 bootloader (`Sep 7 2023`, `MST9U6`, `D42666e`): MIU/DDR KGD init & BIST, zlib raw-DEFLATE inflate, Dual-Image A/B CRC32 check, USB Port0/Port1 recovery |
| `0x010000 – 0x03007F` | `128 KB` | PM51 / DPRX SRAM | Container header (`0x010000`) + **PM51** 8051 standby MCU (`0x010080..0x01BFFF`) + **DPRX / AUX co-processor** (`0x020000..0x023FFF`, timestamp `Dec 18 2024 16:36:12`) |
| `0x030080 – 0x17D00F` | `1,363,856 B` | `0x00200000 – 0x0034CF8F` | Uncompressed HK-R2 `.rodata`: 13 active `SKG2774` (`M27P6`) EDIDs (`0x03A324..0x03D824`) + ~115 SDK/leftover EDIDs (`0x039FA4..0x045B1D`), Dual-Mode panel timing table (`VA 0x002D341C`), OSD menus & proportional fonts, Factory Menu strings (`VA 0x002F4E00`), DDC capabilities (`VA 0x0032B084`) |
| `0x17D010 – 0x2445D4` | `816,581 B` (deflated) | `0x0034CF90 – 0x0052C3CF` | **Raw DEFLATE** (`zlib.decompressobj(-15)`) → **`1,963,072` bytes (`0x1DF440`)** HK-R2 `.text` + jump tables + `PQ_MAIN` (`VA 0x004C2914`) + `XRule_3` (`VA 0x004DF74F`) + debug strings (`6 B` trailer up to `0x2445DB`) |
| `0x2445DB – 0x252FDB` | `59,904 B` | SECU R2 SRAM | **`MST9U6_SECU`** security co-processor firmware (`Jan 19 2024`, HDCP 1.4/2.2 Rx/Tx, AES / SHA-1 / SHA-256) |
| `0x2544DC – 0x3AA797` | `1,401,532 B` | External **`XP7208`** SPI Flash | **External 1152-Zone Mini-LED Local Dimming Controller Firmware + 2D Optical PSF LUTs** (`\XC7000L`, `dec 10 2024`, `Block is 1152`, `Panel is M270QAN07.6`, `Date is Apr 12 2025 11:55:08`, `Chip_Model is XP7208`) |
| `0x3AA798 – 0x3AA79B` | `4 B` | — | Whole-image trailer (`7B A9 7C 8C`, preceded by `55 AA AB CD` signature at `0x3AA78C`) |

### Reproducing the Unified HK-R2 RAM Image (Python)

```python
import zlib

with open("M27P6 USA-1.0.8.bin", "rb") as f:
    raw = f.read()

rodata = raw[0x030080:0x17D010]  # VA 0x00200000 .. 0x0034CF8F
text   = zlib.decompressobj(-15).decompress(raw[0x17D010:0x2445D5])  # VA 0x0034CF90 .. 0x0052C3CF
ram    = rodata + text           # Base VA = 0x00200000 (len = 3,326,928 bytes)
```

### USB OTA & Dual-Image Architecture
- Bootloader verifies dual-image CRC32 (`CRC32 of original merge.bin PASS/FAIL`, `CRC32 of dual image merge.bin PASS/FAIL`, automatic fallback on `1st Newer Image CRC Error`).
- USB OTA (`VCP 0xDD = 1` → `0x004423DD`) toggles USB power GPIOs (`0x0426` bit 5, `0x0428`), searches FAT root for **`Merge.bin`** or **`AP.bin`** (`VA 0x00528784`, `0x005288D7`, `0x005288F6`), enforces 4K alignment, and updates SPI flash.

### Key HK-R2 RAM Globals & Functions

| Symbol / Role | Virtual Address (VA) | Notes |
|---|---|---|
| `AlignControl()` (Main DDC/CI Dispatcher) | `0x0043E2D0 – 0x00442D00` | Dispatches standard MCCS, all 94 VCPs, `VCP 0x7B`, and top-level `0xCC`/`0xF0`/`0xF1` |
| `MStarFactoryDDC()` (`0xCC`/`0xF0`/`0xF1`) | `0x004360B0 → 0x00434DBD` | **50 active subcommands** (`0x29..0xFF`), jump table **`0x00520024`** |
| `KtcFactory7B()` (`VCP 0x7B`) | `0x0043CE00 – 0x0043E2CF` | Factory line tunnel (`0x35`/`0x39`/`0x32`, subcommands `0x13..0x48`, `'O'`/`'X'` replies) |
| `MDrv_ReadByte(u32Reg)` | `0x003FF0AB` | Hardware RIU bank reader (`0x10`, `0x14`, `0x15`, `0x24`, `0x25` etc.), called via `0xCC 0xA8` (`0x00434AF8`) |
| `UserPref_ptr` | `[0x002D489A]` | Active `UserPref` struct pointer in RAM (497 references in `0x436000..0x446000`) |
| `DDC_CMD` / `VCP_CODE` / `VCP_PAGE` | `0x0053C20E` / `0x0053C200` / `0x0053C201` | Active DDC/CI header registers |
| `ValH` / `ValL` / `CurH` / `CurL` | `0x0053C20D` / `0x0053C20C` / `0x0053C206` / `0x0053C202` | VCP reply/argument globals |
| `DDCBuffer` | `0x0060BE90` | Raw DDC/CI I2C Rx/Tx packet buffer |
| `PQ_MAIN` IP Table / `XRule_3` | `0x004C2914` / `0x004DF74F` | `IP[64..65]`=`VSP_Y/C` (`SC_BK23_17`), `IP[73..74]`=`HSP_Y/C` (`SC_BK23_16`) |
| `Key_ScanKeypad()` / `CheckFactoryKeyStatus()` | `0x004365A0` / `0x004361B0` | Reads PM51 5-way joystick mailbox **`0x5F80`** |

---

## 3. Co-Processors: PM51 (8051), `DPRX`, `MST9U6_SECU` (HDCP/Crypto) & `XP7208` Mini-LED Controller

1. **PM51 Standby MCU (`0x010080 – 0x01BFFF`):** 8051 standby core managing low-power states, DDC/CI `VCP 0xD6` wakeup, DP/HDMI hot-plug wakeup, and 5-way joystick polling into shared mailbox **`0x5F80`**.
2. **DPRX / AUX Co-Processor (`0x020000 – 0x023FFF`, `Dec 18 2024 16:36:12`):** Dedicated DisplayPort AUX/DPCD handler (`[DPRXAUX%d] MCU READ/WRITE NPM DPCD`, `[DPRx] bIsTypeCPort`).
3. **`MST9U6_SECU` Security Co-Processor (`0x2445DB – 0x252FDB`, `Jan 19 2024`):** Isolated BA22 R2 running `HDCP_Handler` (`AKE_Init`, `HDCPCompute_Hdcp2DecryptKey`, `EN_HDCPMBX_CC_LOAD_HDCP2X_RX/TX_KEY_WITH_CUSTOMIZE_KEY`, `DramSecuRange`, hardware AES / SHA-1 / SHA-256).
4. **External `XP7208` / `XC7000L` Mini-LED Local Dimming Controller (`0x2544DC – 0x3AA797`, `1,401,532 B`):**
   - Major hardware difference from M27P6S (`MT9802` integrated LD): M27P6 (`MT9801VWQTBG`) offloads 1152-zone Mini-LED dimming to an **external `XP7208` ASIC/FPGA** (`\XC7000L`, compiled `dec 10 2024`, panel LUT build `Apr 12 2025 11:55:08`).
   - The 1.40 MB payload contains the `XP7208` firmware plus dense 2D optical **Point-Spread Function (PSF)** light-spread compensation tables calibrated specifically for AUO `M270QAN07.6` (`Block is 1152`).
   - Controlled from HK-R2 via `UserPref+0x025F` (`0x00439780` / `0x00442388`) over SPI (`MDrv_SPI_Init` @ `0x0049D313`).

---

## 4. `UserPref` RAM Struct Map & NVRAM Storage

`UserPref` is accessed indirectly through pointer `[0x002D489A]`. Key decoded field offsets:

| Offset | Field | VCP / Accessor | Notes |
|---|---|---|---|
| `+0x005A` | `MonitorFlags` | `0x4361F0`, `0x4365C0` | Bit 0 / Factory & Burn-In flags |
| `+0x006E` | Active Input / Port Slot Index | `0x14`, `0x72`, `0xDC`, `0xF1`, `0xFB`, `0xFD` | Indexes per-port/per-mode 67-byte (`0x43`) blocks |
| `+0x0073` | OSD Language (`0..8`) | `VCP 0xCB` | — |
| `+0x0074` | Game/OSD Setting (`0..5`) | `VCP 0xA7` | — |
| `+0x0076` | OSD Rotation | `VCP 0xAA` (R-), `0x4361D0` | Rotates joystick directions at `90°`/`180°`/`270°` |
| `+0x0078` | OSD V-Pos / Audio (`0..100`) | `VCP 0xAD` | — |
| `+0x0079` | OSD Timeout (`5..60 s`) | `VCP 0x3F` | Max `0x3C` (`60`) |
| `+0x007B` | OSD Transparency (`0..100`) | `VCP 0x63` | Max `0x64` (`100`) |
| `+0x007E` | HDR Mode (`0..4`) | `VCP 0xE9` | Also checked by Brightness/Contrast getters |
| `+0x0091..+0x0093` | Panel Operating Hours | `VCP 0xC0` (`0x00441C1F`) | 24-bit hour/minute counter |
| `+0x025F` | **Local Dimming (`0..4`)** | `VCP 0xF4` (`0x00442861` / `0x00442388`) | Direct mapping to `XP7208` (**NO `2↔4` swap!**) |
| `+0x0263` | Volume / Audio or Quick Setting (`0..5`) | `VCP 0xAF` | — |
| `+0x026C` | **MPRT / Dynamic Clarity (`0..1`)** | `VCP 0xE1` | `0=Off, 1=On` |
| `+0x026D` | **Low Input Lag (`0..1`)** | `VCP 0xE2` | `0=Off, 1=On` (`FBL` control) |
| **`+0x026E`** | **Dual Mode (`0..1`)** | `VCP 0xE5` (`0x00442A0F` / `0x00442550`) | `0=4K 160Hz, 1=FHD 320Hz` (**no `24.5"` mode `2`!**) |
| `+0x026F` | **Aspect Ratio (`0..5`)** | `VCP 0xBE` | Full / 16:9 / 4:3 / Native / etc. |
| **`+0x0273`** | **Overdrive (`0..4` internal / `1..5` VCP)** | `VCP 0xE0` (`0x004421CA` / `0x0043F106`) | `4` (VCP `5`) = Dynamic Overdrive (`0x00433BC0`) |
| `+0x0281` | **FPS Counter (`0..1`)** | `VCP 0xE4` | `0=Off, 1=On` |
| `+0x0286` | **Power / Ambient LED (`0..2`)** | `VCP 0xEA` | `0..2` |

---

## 5. Standard & Vendor DDC/CI VCP Reference — All 94 Codes (`AlignControl`)

Capabilities string (`VA 0x0032B084`):
`(prot(monitor)type(lcd)MStarcmds(01 02 03 07 0C E3 F3)vcp(02 04 05 08 10 12 14(05 08 0B 0C) 16 18 1A 52 60( 11 12 0F 10) AA(01 02) AC AE B2 B6 C6 C8 C9 D6(01 04 05) DC(00 02 03 05 ) DF FD)mccs_ver(2.1)mswhql(1))`

Full static extraction of `AlignControl()` GET chain (`0x0043E660..0x0043E8A5`, **88 GET codes**) and SET chain (`0x0043E9E8..0x0043EC20`, **70 SET codes**) yields **94 unique VCP codes** (plus `VCP 0x7B` intercepted at `0x0043E382`):

| VCP Hex | Dec | R/W | Safety | `UserPref` / Handler VA | Notes & Verified Behavior |
|---|---|---|---|---|---|
| `0x01` | 1 | R- | 🟢 SAFE | `GET@0x442D4F` | Degauss / Status Stub |
| `0x02` | 2 | R/W | 🟢 SAFE | `0x4467C8 / 0x4448B7` | New Control Value |
| `0x04` | 4 | R/W | 🟡 CAUTION | `GET@0x43F1B5 / SET@0x4423C5` | Restore Factory Defaults |
| `0x05` | 5 | R/W | 🟡 CAUTION | `0x446788 / 0x4459E7` | Restore Brightness & Contrast |
| `0x06` | 6 | R/W | 🟡 CAUTION | `0x43FCEA / 0x44596B` | Restore Geometry |
| `0x08` | 8 | R/W | 🟡 CAUTION | `0x43FCCE / 0x444C3B` | Restore Color Defaults |
| `0x0A` | 10 | -W | 🟢 SAFE | `SET@0x4414DA` | **1-Shot Reset Color / RGB Gains** |
| `0x0B` | 11 | R- | 🟢 SAFE | `GET@0x446742` | Color Temp Increment |
| `0x0C` | 12 | R/W | 🟢 SAFE | `0x4466A2 / 0x4458A7` | Color Temp Request |
| `0x0E` | 14 | R/W | 🟢 SAFE | `0x444C1A / 0x44591F` | Clock (legacy VGA/MCCS) |
| `0x10` | 16 | R/W | 🟢 SAFE | `0x43F0BF / 0x43EDD5` | **Brightness (`0..100`)** |
| `0x12` | 18 | R/W | 🟢 SAFE | `0x43F13C / 0x43EE47` | **Contrast (`0..100`)** |
| `0x14` | 20 | R/W | 🟢 SAFE | `0x442C76 / 0x4404BC` | **Color Temp Preset** (`0..4`, caps: `05/08/0B/0C`) |
| `0x16/18/1A` | 22/24/26 | R/W | 🟢 SAFE | Per-port `+0x6E` | **Video Gain R / G / B** |
| `0x1E/20/30/3E` | 30/32/48/62 | R/W | 🟢 SAFE | Legacy MCCS | Auto Setup / H-Pos / V-Pos / Clock Phase |
| `0x22 / 0x32` | 34 / 50 | R- | 🟢 SAFE | `0x43F719 / 0x43F7D3` | Scaler Active H / V Size |
| `0x2E` | 46 | R/W | 🟢 SAFE | `0x43FC85 / 0x43F3EC` | Black Equalizer / Brightness sub-control |
| `0x37` | 55 | -W | 🟡 CAUTION | `SET@0x43ED97` | Special MCCS/Control write (`max=0x40DF`) |
| `0x3F` | 63 | R/W | 🟢 SAFE | `+0x79` (`max=60`) | **OSD Timeout (`5..60 s`)** |
| `0x52` | 82 | R- | 🟢 SAFE | `GET@0x446643` | Active Control |
| `0x59..0x5E` | 89..94 | R/W | 🟢 SAFE | Per-port `+0x6E` | **6-Axis Saturation** (`R / Y / G / C / B / M`) |
| **`0x60`** | **96** | **R/W** | **🟡 CAUTION** | `SET@0x44158D` | **Input Source:** `15 (0x0F)`=DP1 (port `0`), `16 (0x10)`=DP2/Type-C (port `1`), `17 (0x11)`=HDMI1 (port `2`), `18 (0x12)`=HDMI2 (port `3`). **Cleaner than M27P6S** (maps all 4 ports `0..3` distinctly without the HDMI2 port-index bug), though still executes an unconditional pre-call (`e7 f7 9c 7c`) before validating the value! |
| `0x62` | 98 | -W | 🟢 SAFE | `SET@0x44024F` | Audio Speaker Volume (`0..100`) |
| `0x63` | 99 | R/W | 🟢 SAFE | `+0x7B` (`max=100`) | **OSD Transparency (`0..100`)** |
| `0x68/6C/6E/70` | 104..112 | R/W or R- | 🟢 SAFE | Legacy MCCS | Language / RGB Black Levels |
| `0x72` | 114 | R/W | 🟢 SAFE | `0x44213D / 0x440596` | **Gamma** (`0..4`) |
| **`0x7B`** | **123** | **-W** | **🔴 DANGER** | `0x0043E382 → 0x0043CE00` | **KTC Factory Line Command Tunnel** (see Section 6) |
| `0x7C` | 124 | R- | 🟢 SAFE | `GET@0x43EF70` | Live Refresh Rate / Timing Telemetry |
| `0x87` | 135 | R/W | 🟢 SAFE | `0x43F415 / 0x43F058` | **Sharpness** (`0..10`) |
| `0x8D / 0x90` | 141 / 144 | R/W | 🟢 SAFE | Audio / Hue | Audio Mute / Global Hue |
| `0x9B..0xA0` | 155..160 | R/W | 🟢 SAFE | Per-port `+0x6E` | **6-Axis Hue** (`R / Y / G / C / B / M`) |
| `0xA7` | 167 | R/W | 🟢 SAFE | `+0x74` (`max=5`) | OSD/Game Preset Slot (`0..5`) |
| `0xA8 / 0xAA` | 168 / 170 | R- | 🟢 SAFE | `+0x76` (`0xAA`) | Status / Screen Orientation (`0xAA` read-only) |
| `0xAC / 0xAE` | 172 / 174 | R- | 🟢 SAFE | `0x4446D2 / 0x4444F1` | **Horizontal Frequency / Vertical Refresh Rate** |
| `0xAD` | 173 | R/W | 🟢 SAFE | `+0x78` (`max=100`) | OSD V-Pos / Audio level (`0..100`) |
| `0xAF` | 175 | R/W | 🟢 SAFE | `+0x0263` (`max=5`) | Game Assist / Crosshair / Quick Control (`0..5`) |
| `0xB2/B4/B6/BD` | 178..189 | R- | 🟢 SAFE | MCCS Info | Subpixel Layout / Timing / Display Tech / Status |
| `0xBE` | 190 | R/W | 🟢 SAFE | `+0x026F` (`max=5`) | **Aspect Ratio (`0..5`)** |
| **`0xC0`** | **192** | **R-** | **🟢 SAFE** | `+0x0091..+0x0093` | **Display Usage Time (Hours)** |
| `0xC6/C8/C9/CA` | 198..202 | R- | 🟢 SAFE | MCCS Info | Application Enable / Controller ID / Firmware Level / OSD Control |
| `0xCB` | 203 | R/W | 🟢 SAFE | `+0x73` (`max=8`) | **OSD Language (`0..8`)** |
| `0xCE` | 206 | -W | 🟢 SAFE | `SET@0x440618` | **1-Shot Reset 6-Axis Saturation** |
| `0xCF` | 207 | R/W | 🟢 SAFE | `0x4420DE / 0x4438B7` | Adaptive-Sync / FreeSync (`0..1`) |
| `0xD1` | 209 | R/W | 🟢 SAFE | `0x446E14 / 0x443127` | **RGB Ambient Light Mode** |
| `0xD6` | 214 | R/W | 🟡 CAUTION | `0x4452B3 / 0x444096` | **Power Mode** (`1=On, 4=Standby, 5=Off`) |
| `0xD8 / 0xD9 / 0xDB` | 216/217/219 | R/W | 🟢 SAFE | Game / Mode Controls | Crosshair / Timer / Game Mode sub-controls |
| `0xDC` | 220 | R/W | 🟢 SAFE | `0x442C31 / 0x43ECD6` | **Picture Preset Mode** (`0..7`) |
| **`0xDD`** | **221** | **-W** | **🔴 DANGER** | `SET@0x4423DD` | **Trigger USB OTA Firmware Upgrade** (`val == 1` → powers USB GPIO `0x0426`/`0x0428`, flashes `Merge.bin`/`AP.bin`) |
| `0xDF` | 223 | R- | 🟢 SAFE | `GET@0x441C6A` | VCP Version (`2.1`) |
| **`0xE0`** | **224** | **R/W** | **🟢 SAFE** | `+0x0273` (`max=5`) | **Overdrive (`1..5` VCP = `0..4` internal; `5` = Dynamic OD)** |
| `0xE1` | 225 | R/W | 🟢 SAFE | `+0x026C` (`max=1`) | **MPRT / Dynamic Clarity (`0..1`)** |
| `0xE2` | 226 | R/W | 🟢 SAFE | `+0x026D` (`max=1`) | **Low Input Lag (`0..1`)** |
| `0xE3` | 227 | R- | 🟢 SAFE | `GET@0x44187C` | Port / Timing Status Flag (`0..1`) |
| `0xE4` | 228 | R/W | 🟢 SAFE | `+0x0281` (`max=1`) | **FPS Counter (`0..1`)** |
| **`0xE5`** | **229** | **R/W** | **🟡 CAUTION** | `+0x026E` (`max=1`) | **Dual Mode (`0=4K 160Hz, 1=FHD 320Hz`)** — Switches EDID + HPD. **Max is `1`** (no `24.5"` crop mode `2` on M27P6). |
| `0xE9` | 233 | R/W | 🟢 SAFE | `+0x007E` (`max=4`) | **HDR Mode (`0..4`)** |
| `0xEA` | 234 | R/W | 🟢 SAFE | `+0x0286` (`max=2`) | **Power LED Indicator (`0..2`)** |
| `0xEC` | 236 | -W | 🟢 SAFE | `SET@0x43FCEB` | **1-Shot Reset 6-Axis Hue** |
| `0xF1` | 241 | R/W | 🟢 SAFE | Per-port `+0x6E` (`max=5`) | **Professional Color Space (`0..5`)** |
| **`0xF4`** | **244** | **R/W** | **🟢 SAFE** | `+0x025F` (`max=4`) | **Local Dimming (`0..4`)** → drives external `XP7208` directly (**NO `2↔4` swap!**) |
| `0xF5` | 245 | R/W | 🟢 SAFE | `0x441FF7 / 0x441353` | Vendor Picture/Backlight Parameter (`max=0xC0`) |
| `0xFA` | 250 | R- | 🟢 SAFE | `GET@0x44189E` | Vendor Status Flag (`max=5`) |
| `0xFB` | 251 | R/W | 🟢 SAFE | Per-port `+0x6E` (`max=100`) | **Low Blue Light (`0..100`)** |
| `0xFD` | 253 | R/W | 🟢 SAFE | `0x441FA9 / 0x441281` | Vendor Per-Port Parameter (R/W on M27P6, unlike constant `116` on M27P6S!) |
| `0xFF` | 255 | R- | 🟢 SAFE | `GET@0x44188F` | Vendor Status / Constant |

### Notable Absent Protocols / VCPs (Compared to M27P6S `EUR-1.0.2`)
- **No `zycolor` (`VCP 0x81 / 0x82`):** Completely absent from `M27P6 USA-1.0.8` (no `"zycolor"` strings, no `0x81/0x82` checks in `AlignControl`).
- **No `VCP 0xDA` (DSC), `0xEF` (`0x55CC` ping), `0xF0` (USB Sleep), `0xF2` (Color Range), `0xF3` (DCR), `0xF8` (AI Crosshair), `0xCC` (OSD Lang Std), `0xED`.**

---

## 6. Hidden Protocol #1: `VCP 0x7B` KTC Factory Line Command Tunnel

Intercepted in `AlignControl` at **`0x0043E382`** (`VCP_CODE == 0x7B`) and implemented across **`0x0043CE00 – 0x0043E2CF`**.

- **Protocol Structure:** Identical KTC factory-line command family as M27P6S (`b3 = 0x35 / 0x39 / 0x32`, `b4 = 0x13..0x48`), returning ASCII **`'O'` (`0x4F`)** on success and **`'X'` (`0x58`)** on error/locked state.
- **Confirmed Subcommand IDs (`0x0043CE00..0x0043E2CF`):** `0x13–0x1D`, `0x1F` (unlock gate), `0x21`, `0x23–0x24`, `0x32`, `0x35`, `0x37–0x3B`, `0x3D–0x43`, `0x45`, `0x47–0x48`.
- **Confirmed String Readbacks Inside `0x7B`:**
  - `0x0043DBA0` → **`"K270WD-UZ1400S7"`** (`0x00527FF9`, PCB ID)
  - `0x0043DB1E` → **`"MT9801VWQTBG M12Y"`** (`0x00528196`, SoC ID)
  - `0x0043DCB0` → **`"1.0.8"`** (`0x00527620`, FW version)
  - `0x0043E20E` → **`"M27P6"`** (`0x00527626`, model name)
- **Risk (`🔴 DANGER`):** Unlocking sets `FactoryModeFlag` (`+0x005A`), and write subcommands can overwrite Serial Number, zero Panel Hours (`0x40`), enter Burn-In (`0x43`), or modify factory calibration. Never send blindly.

---

## 7. Hidden Protocol #2: Top-Level `DDC_CMD 0xCC` / `0xF0` / `0xF1` (MStar Factory / ISP)

`AlignControl()` (`0x0043E320..0x0043E335`) routes top-level commands **`0xCC`**, **`0xF1`**, and **`0xF0`** directly to `MStarFactoryDDC()` (`0x004360B0 → 0x00434DBD`), backed by a 215-slot jump table at **`0x00520024`** (`base = 0x29`, **50 active subcommands**, default no-op `0x00434DF6`).

> **Transport:** Requires raw GPU I2C (`0x6E` write / `0x6F` read; cannot use Win32 `dxva2.dll`).

### Key Verified `DDC_CMD 0xCC` Subcommands (Selected Highlights from All 50 Active Slots)

| Subcmd | Handler VA | Type | Safety | Exact Decoded Behavior |
|---|---|---|---|---|
| **`0xF1`** | **`0x00435A25`** | **READ** | **🟢 SAFE** | **Handshake Ping** — Replies **`[0x6E, 0x84, 0xEF, 0xCD, 0xAB, 0x89, <chk>]`** (**100% identical to M27P6S!**) |
| **`0x3A`** | **`0x00434F24`** | **READ** | **🟢 SAFE** | **MStar Debug Protocol Version** — Replies hardcoded ASCII **`"1.1.9\0"`** (`31 2E 31 2E 39 00`) |
| `0x36` | `0x00435276` | READ | 🟡 CAUTION | SDK leftover panel string **`"MST9U6_PanelCMIM236HGJ_L21"`** (`0x00527FDE`) |
| **`0xA8`** | **`0x00435C21`** | **READ** | **🟡 CAUTION** | **Arbitrary 32-bit RIU 1-Byte Read** (`b3..b6` = big-endian 32-bit addr → `0x00434AF8` → `MDrv_ReadByte` `0x003FF0AB`). Always pass all **4 address bytes** and restrict to verified Non-PM scaler banks (`0x0014xxxx` / `0x0015xxxx`) — reading an unmapped address stalls the HK-R2 RIU bus until AC power cycle. |
| **`0xA7`** | **`0x004359DC`** | **WRITE** | **🔴 DANGER** | **Arbitrary 32-bit RIU 1-Byte Write** (`b3..b6` = big-endian 32-bit addr, `b7` = byte value → `0x00434B42`). Used for the volatile `SC_BK23_16` integer scaling override (see Section 8). |
| `0x3D` | `0x00435026` | READ | 🟢 SAFE | Returns 2-byte status (`0x00, 0x00` / flag) — extra slot not in M27P6S |
| `0x89 / 0x8D / 0x8F / 0xA9 / 0xAC` | `0x4353E4..0x435C6C` | READ | 🟢 SAFE | Internal status & timing RAM block readbacks |
| `0xDC / 0xDD / 0xDE / 0xDF` | `0x43540E..0x435B4B` | READ | 🟢 SAFE | Returns version/model/PCB strings (`0x00527620` `"1.0.8"`, `0x00527FF9` `"K270WD-UZ1400S7"`, status) — extra slots vs M27P6S |
| `0x29, 0x2E–0x31, 0x34–0x35, 0x37–0x38, 0x3B–0x3C, 0x3E–0x3F, 0x43, 0x81, 0x8E, 0x90, 0xD0–0xD2, 0xDB, 0xF0, 0xF2–0xFB, 0xFD–0xFF` | `0x434DBD..0x435BC0` | WRITE / ISP | 🔴 DANGER | Direct PQ/LUT/PWM/ISP/flash/reboot commands (`0xFB` = reboot). **Never invoke blindly.** |

---

## 8. Display Pipeline: Dual-Mode `FHD @ 320 Hz` Scaling, `SC_BK23_16` Integer Fix, Overdrive, Mini-LED & HDR

### 8.1 Dual-Mode `FHD @ 320 Hz` Scaling & Proof That `USA-1.0.8` Still Hardcodes Bilinear Blur

Static disassembly of the panel timing table (`VA 0x002D341C`), `PQ_MAIN` (`VA 0x004C2914`), `XRule_3` (`VA 0x004DF74F`), and scaler register writers (`0x00411180..0x004131C1`) proves that **KTC M27P6 (`MT9801VWQTBG`, `USA-1.0.8`) uses the EXACT same Dual-Mode scaling pipeline and has the EXACT same horizontal bilinear blur bug as M27P6S:**

1. **Panel Timing Table (`VA 0x002D341C`, 3 active 56-byte entries):**
   - **Entries 0–1 (`4K 160 Hz`, `0x002D341C` & `0x002D3454`):** `Hactive=3840`, `Htotal=4000..5440` (typ `4200`), **`Vactive=2160`**, `Vtotal=2185..2195`, **`Vfreq=60.0–167.0 Hz`**, **`PClk=460..1108..1424 MHz`**.
   - **Entry 2 (`FHD 320 Hz`, `0x002D348C`):** `Hactive=3840`, `Htotal=4000..5440` (typ `4200`), **`Vactive=1080`**, `Vtotal=1105..1115`, **`Vfreq=240.0–326.0 Hz`**, **`PClk=480..1129..1424 MHz`**.
   - Notice: Even though `Vfreq_max` is `167.0 Hz` (4K) / `326.0 Hz` (FHD) — slightly higher than M27P6S (`160.0` / `322.0 Hz`) — the **V-by-One pixel clock is still hard-capped at `1424 MHz`**, limiting physical refresh to `~160–162 Hz` (4K) / `~320–322 Hz` (FHD).
2. **Vertical Axis (Y):** True 1:1 bypass (`VSP` off) into `1080` transmitted lines; AUO `M270QAN07.6` T-Con performs hardware **2-line simultaneous driving** (perfect razor-sharp 2× vertical doubling).
3. **Horizontal Axis (X) — Single-Pipe `SC0` Bilinear Blur (`1920 → 3840`, Live-Verified!):**
   - Although the `MT9801` firmware contains register-writer code for all 4 pipes (`SC0` `0x0014`, `SC1` `0x0015`, `SC2` `0x0024`, `SC3` `0x0025` at `0x00411180..0x00413196`), live hardware readback on a physical M27P6 (`SKG2774`) in Dual-Mode proves **`MT9801` drives the entire `3840 × 1080` width via single-pipe `SC0` (`0x0014230E..17 = [00 00 08 01 00 00 00 00 03 00]`)**, while `SC1` (`0x0015`) and `SC2` (`0x0024`) remain idle (`HSP=0x00000000, VSP=0x80000000, BK23_16=0x00`).
   - `PQ_MAIN` (`0x004C2914`) assigns the exact same IP indices and register masks as M27P6S:
     - **`IP[73]` (`HSP_Y` @ `0x004A06FD`):** `23 16 C1 | 00 01 40 C0 40 C0 C0` (`0x00`=Bypass, `0x01`=Bilinear, `0x40`/`0xC0`=SRAM1/2)
     - **`IP[74]` (`HSP_C` @ `0x004A0715`):** `23 16 3E | 00 02 04 06 08 0A 10 30` (`0x00`=Bypass, `0x02`=Bilinear)
     - **`IP[64]` (`VSP_Y` @ `0x004A052F`) / `IP[65]` (`VSP_C` @ `0x004A0549`):** `SC_BK23_17`
   - **`XRule_3` (`VA 0x004DF74F`):** `49 4A 50 | 01 01 FF | 01 01 FF | ...` — **all 22 scaled rows hardcode `(1, 1)` = `0x03` (2-tap Bilinear)**! Only 1:1 bypass rows (`22..23`) write `(0, 0)` = `0x00`.
4. **Integer Scaling Fix Compatibility (Live Hardware & Macro-Photo Verified!):**
   - Overriding volatile **`SC0` `0x00142316`** from **`0x03 → 0x00`** via `0xCC 0xA7` (plus any other pipe dynamically reporting `HSP=0x01080000`) immediately disables horizontal bilinear filtering across the **entire screen** and produces crisp `2×2` integer scaling (verified live on AMD ADL2 and by macro photography in [images/fhd_integer_1080p_scaling.jpg](images/fhd_integer_1080p_scaling.jpg)). See [M27P6_INTEGER_SCALING_FIX_ANALYSIS.md](M27P6_INTEGER_SCALING_FIX_ANALYSIS.md) for full details.

### 8.2 Overdrive, Dynamic Overdrive, HDR/TMO, Local Dimming & Interfaces
- **Overdrive & Dynamic Overdrive (`0x00433BC0`, `UserPref+0x0273`):** Supports 5 states (`Off / Standard / Advanced / Ultra Fast / Dynamic`, VCP `0xE0 = 1..5`). Mode `4` (`VCP 0xE0 = 5`) dynamically tracks live VRR refresh rate using table pointer `0x0033AE58`.
- **1152-Zone Mini-LED Local Dimming (`XP7208`, `UserPref+0x025F`):** 5 states (`0..4`), driven directly via `VCP 0xF4` without any wire-value swap quirk, offloading zone PSF calculation to `XP7208` (`0x2544DC..0x3AA797`).
- **HDR / TMO / PQ Engine (`VA 0x0052A01F..0x0052A414`):** Full MStar CFD/TMO pipeline (`TMOClipByMaxCLL`, `Default MaxCLL`, `Hard Clip Mode`, `Dark Enhance`, `msSetHDREnable`, `msAPI_HSY_Inital`, `FBL` / `RFBL` Frame-Buffer-Less low-latency path `0x00526B03..0x00526CFE`).
- **HDMI 2.1 FRL + DisplayPort 1.4 + DSC 1.2a + Audio:** Full FRL link-change handler (`Port[%d] FRL CHG`), dual DSC clock synthesizers (`SynthCLK_DSC0`, `SynthCLK_DSC1`), Type-C DPRx port detection (`[DPRx] bIsTypeCPort`), USB Hub detection (`Find USB Hub!`), and 4-input audio routing (`msAPI_AudioSourceSel(INPUT_HDMI / INPUT_HDMI2 / INPUT_DISPLAYPORT / ...)`).

---

## 9. Complete Parse of All 13 Active `SKG2774` (`M27P6`) EDIDs

`M27P6 USA-1.0.8.bin` embeds **13 active 384-byte EDIDs** (`Base 128 B + CEA-861 128 B + DisplayID 128 B`) for **`SKG2774`** (`Monitor Name = "M27P6"`, Manufactured **`2025 week 32`**, physical size **`60 × 34 cm`**, Gamma `2.20`) alongside ~115 unused SDK/demo EDIDs (`0x039FA4..0x045B1D`).

- **CIE 1931 Panel Chromaticity Primaries (`M270QAN07.6`):**
  - **Red:** `(0.6748, 0.3096)` · **Green:** `(0.2627, 0.6855)` · **Blue:** `(0.1533, 0.0439)` · **White (D65):** `(0.3135, 0.3291)`.
- **HDR Static Metadata (Clean Across ALL 13 EDIDs!):**
  - Unlike M27P6S (which had `Max=0` in FHD 320Hz EDIDs), **all 13 `SKG2774` EDIDs** properly advertise **`EOTF=0x07`** (SDR + PQ + HLG), **`Max=154` (~1405 nits)**, **`FALL=138` (FHD) / `137` (4K)**, `Min=0`.

| Flash Offsets | Profile Group | Range Limits | Base & CEA DTDs | DisplayID Timings | VSDBs |
|---|---|---|---|---|---|
| `0x03A324`, `0x03A4A4` | **FHD 320Hz HDMI (VRR Off)** | `48–320 Hz` · `MaxPClk 1100 MHz` | `1920×1080 @ 60 / 120` | **`1920×1080 @ 240 / 320 Hz`** (`594 / 792 MHz`) | `HDMI 1.4`, `HDMI 2.1 (FRL=7)` |
| `0x03A624`, `0x03A7A4` | **FHD 320Hz DP (FreeSync On)** | `48–320 Hz` · `MaxPClk 1100 MHz` | `1920×1080 @ 60 / 120` | **`1920×1080 @ 240 / 320 Hz`** | `FreeSync (48–240 Hz)` |
| `0x03ABA4`, `0x03AD24` | **FHD 320Hz HDMI (FreeSync On)** | `48–320 Hz` · `MaxPClk 1100 MHz` | `1920×1080 @ 60 / 120` | **`1920×1080 @ 240 / 320 Hz`** | `HDMI 1.4`, `HDMI 2.1 (FRL=7)`, `FreeSync (48–240 Hz)` |
| `0x03B1A4`, `0x03B924` | **4K 160Hz HDMI (VRR Off)** | `48–160 Hz` · `MaxPClk 1490 MHz` | `3840×2160 @ 60`, `2560×1440 @ 60 / 120` | **`3840×2160 @ 144 / 160 Hz`** (`1275.8 / 1478.7 MHz`) | `HDMI 1.4`, `HDMI 2.1 (FRL=15)` |
| `0x03B324`, `0x03BAA4` | **4K 160Hz HDMI (FreeSync On)** | `48–160 Hz` · `MaxPClk 1490 MHz` | `3840×2160 @ 60`, `2560×1440 @ 60 / 120` | **`3840×2160 @ 144 / 160 Hz`** | `HDMI 1.4`, `HDMI 2.1 (FRL=15)`, `FreeSync (48–160 Hz)` |
| `0x03C224`, `0x03D6A4`, `0x03D824` | **4K 160Hz DP / Type-C (FreeSync On)** | `48–160 Hz` · `MaxPClk 1490 MHz` | `3840×2160 @ 60`, **`2560×1440 @ 144 / 60`** | **`3840×2160 @ 144 / 160 Hz`** (`1273.5 / 1422.1 MHz`) | `FreeSync (48–160 Hz)` |

> **Note:** No `24.5"` (`3520×1960`) crop EDID exists in `M27P6 USA-1.0.8.bin`.

---

## 10. OSD Engine, 5-Way Joystick Hardware, Hotkeys & Factory Service Menu

### 10.1 5-Way Joystick Hardware (`PM51 Mailbox 0x5F80`)
`Key_ScanKeypad()` (`0x004365A0`) and `CheckFactoryKeyStatus()` (`0x004361B0`) poll the exact same PM51 mailbox **`0x5F80`** with the same 5-way bitmask (`0x01=CENTER`, `0x02=LEFT`, `0x04=UP`, `0x08=DOWN`, `0x10=RIGHT`), rotated according to `UserPref+0x0076` (OSD Rotation).
- **Power-On Factory Mode Entry (`0x004361B0`):** Plugging AC / powering on while holding **DOWN (`0x08`)** sets `FactoryModeFlag` + `BurnInFlag` (`UserPref+0x005A`), exposing `EnterFactoryMenu` (`0x00527FC0`). Always set `BrunIn = Off` before exiting!

### 10.2 Complete Factory Service Menu Items (`VA 0x002F4DC0 – 0x002F5200`)

| Item | Safety | Description |
|---|---|---|
| `20250806`, `SDA/ KSDA25050174`, `McuReadVersion/ 1.0.8`, `MT9801VWQTBG M12Y`, `K270WD-UZ1400S7`, `Size/ 27.0`, `Panel/`, `SN/` | 🟢 SAFE (View) | Build date, build ID, FW version, SoC, PCB, panel size, Serial Number |
| `Panel Time/ Hour Min` + `Reset` | 🟢 View / 🟡 Reset | Panel usage counter (`+0x0091..+0x0093`) |
| `Key Test` | 🟢 SAFE | 5-way joystick diagnostic |
| `LOGO` | 🟢 SAFE | Boot logo toggle |
| `BrunIn` *(sic)* (`On / Off`) | 🟡 CAUTION | Aging test (100% backlight + RGBW patterns on no-signal) |
| `FactoryReset` / `Factroy Reset` *(sic)* | 🟡 CAUTION | Resets NVRAM & clears Factory/Burn-In flags |
| `Auto Color` (`Pass / Fail`) | 🔴 DANGER | Overwrites factory ADC/WB calibration |
| `ColorTemp` (`6500K / SRGB / USER / 9300K / 7500K` — `Gain` & `Offset`) | 🔴 DANGER | Direct editor for factory RGB gains/offsets |
| `Panel SSC Freq / Perm` & `DDR SSC Freq / Perm` | 🔴 DANGER | Spread-Spectrum Clocking — wrong values cause instability or no-boot |
| `Bank / Scaler / ADC / Tcon / Addr / Value` | 🔴 DANGER | Live raw hardware register hex editor |
| `EDIDWP` | 🔴 DANGER | EDID write-protect toggle |

> **Confirmed Absent:** `BlakLightTemp` does **not** exist in the M27P6 `USA-1.0.8` Factory Menu.

---

## 11. Hardware GPIO Pinout & SAR ADC Voltage Sensors

### Top GPIO / MMIO Registers (`0x04xx` Domain)
Static frequency audit of `0x04xx` MMIO writes across HK-R2 `.text`:
- **`0x042C / 0x042E` (`62 / 61` writes):** LED / status / port mux / `XP7208` control GPIOs.
- **`0x0434 / 0x0436` (`28 / 57` writes):** Audio amp / earphone mute & auxiliary power GPIOs.
- **`0x0426 / 0x0428` (`36 / 31` writes):** Panel / Backlight / USB OTA power rail GPIOs (`VCP 0xDD` toggles `0x0426` bit 5 and `0x0428`).
- **`0x0420 / 0x0422` (`7 / 9` writes):** USB Hub downstream power (`bit 7 = 0x80`).
- **`0x0484 / 0x0485 / 0x0488 / 0x0489` (`8 / 15 / 5 / 14` writes):** DDC / EDID / I2C switch & power-off sequence.
- **`0x044F / 0x0490 / 0x0491 / 0x0492` (`13 / 9 / 10 / 6` writes):** HDMI / DP / Type-C HPD & reset pulses.

### SAR ADC Voltage Sensors
- Contains identical UART-only 4-channel SAR ADC debug strings at `VA 0x005263F0..0x00526462` (`[SAR] V-Sensor 0 (0x%03x): %d.%03d v` through `V-Sensor 3`). Not exposed via DDC/CI; reading hardware SAR channels requires writing conversion trigger bits, so they are **not** safely readable via read-only `0xCC 0xA8`.

---

## 12. Architectural Delta Summary: M27P6 (`USA-1.0.8`) vs M27P6S (`EUR-1.0.2`)

| Dimension | KTC M27P6 (`USA-1.0.8`) | KTC M27P6S (`EUR-1.0.2`) |
|---|---|---|
| **Scaler SoC / PCB** | `MT9801VWQTBG M12Y` / `K270WD-UZ1400S7` | `MT9802QDQT/BG KM4E` / `K270WD-U41400S9` |
| **Open Cell Panel** | AUO `M270QAN07.6` (1152 zones) | `M270QAN07.SXO` (integrated LD) |
| **Mini-LED LD Controller** | **External `XP7208` / `XC7000L`** (`1.40 MB` blob in FW) | Integrated in `MT9802` (`SKG_LD_2304_64_32`) |
| **EDID Hardware ID** | **`SKG2774`** (`M27P6`, 13 active EDIDs) | `SKG27AE` (`U27LGSUQ`, 5 active EDIDs) |
| **FHD 320Hz HDR EDID Peak** | **Clean (`Max=154`, ~1405 nits)** | Buggy (`Max=0` in FHD 320Hz EDIDs) |
| **Dual-Mode 320Hz Blur (`XRule`)** | **Identical bug (`0x03` Bilinear @ `0x004DF74F`)** | Identical bug (`0x03` Bilinear @ `0x00541A0E`) |
| **Integer Fix (`SC_BK23_16`)** | **Live-Verified (`SC0` `0x00142316` single-pipe, `0xCC` v`1.1.9`)** | Live-verified (`SC0` `0x00142316` + `SC1` `0x00152316` dual-pipe, `0xCC` v`1.2.3`) |
| **Panel Timing Ceiling** | `60–167 Hz` (4K) / `240–326 Hz` (FHD), `PClk max 1424 MHz` | `120–160 Hz` (4K) / `240–322 Hz` (FHD), `PClk max 1424 MHz` |
| **Hidden `24.5"` Crop (`VCP 0xE5=2`)** | **Not present (`max = 1`)** | Present (`3520×1960` EDID `0x053760`) |
| **`VCP 0xF4` Local Dimming** | **Direct `0..4` (no `2↔4` swap)** | Swaps `2 ↔ 4` |
| **`VCP 0x60` Input Source** | Clean 4-port map (`15→0, 16→1, 17→2, 18→3`) | Buggy HDMI2 port index (`3` vs `4`) + 16-port reset |
| **`zycolor` (`VCP 0x81/0x82`)** | **Not present** | Present (`V5.0.1`) |
| **`VCP 0x7B` Factory Tunnel** | **Present** (`0x0043CE00..0x0043E2CF`) | Present (`0x0048BC80..0x0048C6E8`) |
| **`VCP 0xDA` / `0xF0` / `0xF8` / `0xEF`** | **Not present** | Present in `EUR-1.0.2` |
