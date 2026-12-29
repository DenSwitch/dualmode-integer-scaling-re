# Titan Army P275MV Plus — Firmware Reverse-Engineering Encyclopedia (`FW/ M001` / `20250920` / `XGN3.0.4`)

> [!IMPORTANT]
> **Evidence Scope & Safety Notice:** Every finding in this document is derived from **100% static reverse engineering** of the shipped retail/after-sales firmware binary (`3,702,948` bytes / `0x3880A4`). No live Titan Army P275MV Plus hardware was probed during this analysis. All runtime register writes, DDC/CI commands, and factory sequences below must be **verified read-only first** before sending any write command to a physical monitor.

---

## 1. Executive Summary & Hardware Identity

| Property | Static Firmware Evidence | Exact Location / Reference |
| :--- | :--- | :--- |
| **Product / Model** | Titan Army **P275MV Plus** (`TITAN_2751V_PLUS`) | Filename + `INNOCN2751_1152_XC7000L_V3.0.4` |
| **ODM / Platform** | **INNOCN / JRY** (`DESIGN BY JRY`, board `W9RQUHD_QA2_2H1DP1C`) | Factory menu `@ 0x003FEA10` |
| **Firmware Version** | `FW/ M001` (`M0.01`), build date `20250920`, Mini-LED `XGN3.0.4` | Factory menu `@ 0x003FE9xx` |
| **Main Scaler SoC** | MediaTek / MStar **`MT9802`** (`MST9U6` BGA `D32133e`, `MSVC0000S3`) | Boot header `@ 0x00FF00` (`Feb 18 2025 19:34:43`) |
| **Main CPU Architecture** | Beyond Architecture 2 (**BA22 / Aeon-R2**, 16/24/32-bit variable-width BE insns, LE data) | Unpacked RAM Base VA `0x00200000` (`4,531,200` B) |
| **Open-Cell LCD Panel** | AUO **`M270QAN07.6`** (`27.0"`, Fast IPS, Dual-Mode `4K@160Hz` / `FHD@320Hz`) | Factory menu `@ 0x003FE9xx` + `PanelTimingTable` |
| **Mini-LED Controller** | **`XC7000L`** (`1152`-zone Local Dimming MCU, `V3.0.4`, `Jul 28 2025 14:01:14`) | Appended binary `0x37EC88..0x3880A0` (`37,912` B) |
| **Video Ports (`2H1DP1C`)** | 2× HDMI 2.1 (`0x11`, `0x12`), 1× DisplayPort 1.4 (`0x0F`), 1× USB-C DP Alt-Mode (`0x10`) | `VCP 0x60` `@ 0x0054F382` + Capabilities |
| **EDID Identity (Active)** | **`LHCFFFF` / `'P27H2V'`** (reused INNOCN/JRY monitor ID across 4K160 & FHD320) | EDID table `@ 0x002213F0` |
| **Dual-Mode 1080p@320Hz Scaling** | **Hybrid `3840×1080 @ 320 Hz`**; `XRule_HSP` hardcodes **`SC_BK23_16 = 0x03` (Bilinear)** | `PanelTimingTable @ 0x00351360`, `XRule_HSP @ 0x005F5867` |
| **MStar `0xCC` RIU Protocol** | **OPEN & UNLOCKED** (`0xCC 0xF1` → `EF CD AB 89`, `0xA8` Read RIU, `0xA7` Write RIU) | `AlignControl @ 0x0054D159`, `0x0063F3E8`, `0x0063F744` |

### Key Takeaway on Dual-Mode `1920×1080 @ 320 Hz` Integer Scaling
Static disassembly proves the Titan Army P275MV Plus uses the exact `MT9802` hybrid `3840×1080 @ 320 Hz` driving pipeline with `XRule_HSP` hardcoding `SC_BK23_16 = 0x03` (Bilinear) across all 22 scaled rows (`0..21`), and leaves the MStar `DDC_CMD 0xCC` (`0xF1` / `0xA8` / `0xA7`) RIU access protocol **compiled-in and unlocked** with zero factory-mode gate. See [DUALMODE_INTEGER_SCALING_GUIDE.md](DUALMODE_INTEGER_SCALING_GUIDE.md) for the complete dual-pipe (`SC0` `0x00142316` + `SC1` `0x00152316`) fix procedure and host-side fallback.

---

## 2. Firmware Container & SPI Flash Layout (`MERGE.bin`)

Target file: `105.001.38151_TITAN_2751V_PLUS_TKJT2023_W9RQUHD_QA2_2H1DP1C_M270QAN07_6_UHD160_0x98_M001_20250920_XGN3.0.4_BCE8_售后.bin` (`3,702,948` bytes / `0x3880A4`).

### 2.1 Section Map

| File Offset Range | Size (Bytes) | Region / Subsystem | Architecture / Format & Notes |
| :--- | :---: | :--- | :--- |
| `0x000000..0x0000FF` | `256` | Boot Header Pad (**Quirk**) | Contains a **Git-LFS pointer text** (`version https://git-lfs.github.com/spec/v1\noid sha256:302b8e6d...\nsize 256`) left in the unused 256-byte boot header pad! |
| `0x000100..0x000EFF` | `3,584` | Primary Reset Vector & Early Init | BA22 boot entry (`50 60 01 c0 ...`) |
| `0x002000..0x00C3FF` | `41,984` | Stage-2 Bootloader + Inflate Engine | BA22 bootloader with raw-DEFLATE decompressor (`oversubscribed literal/length tree`, `incomplete literal/length tree`) |
| `0x00FF00..0x00FFFF` | `256` | SoC Build Identification Block | `MST9U6 `, `BGA`, `D32133e`, `Feb 18 2025 19:34:43`, `MSVC0000S3` |
| `0x010000..0x01003F` | `64` | **MStar `MERGE.bin` Descriptor (LE)** | `payload_start=0x00040080`, `dram_va=0x00200000`, `dram_comp_end=0x0051254B`, `file_comp_end=0x003525CB`, `img_total=0x003880A0` |
| `0x010040..0x01B7FF` | `47,040` | **PM51 Standby Co-processor** | 8051 MCU firmware (standby power, wake-on-sync, LED/button polling) |
| `0x020000..0x021EFF` | `7,936` | **Aux 8051 Bank A (DPRX / USB-C PD)** | 8051 image (`Apr 10 2025 18:27:20` @ `0x020060`, vectors `LJMP 0x11DA` / `0x1DA2`) |
| `0x030000..0x031EFF` | `7,936` | **Aux 8051 Bank B (Redundant Copy)** | Identical 8051 body (`0x030200..0x031EFF == 0x020200..0x021EFF`), header timestamp omitted |
| `0x040080..0x26EE47` | `2,289,096` | **HK-R2 `.rodata` (Uncompressed)** | Maps 1:1 to RAM VA **`0x00200000..0x0042EDC7`** (EDIDs, OSD fonts/strings, PQ tables, panel timings, DDC capabilities) |
| `0x26EE48..0x3525CB` | `931,716` | **HK-R2 `.text` + `.rodata2` (Raw DEFLATE)** | Decompresses via `zlib.decompressobj(-15)` to **`2,242,104` B (`0x223638`)** → RAM VA **`0x0042EDC8..0x006523FF`** |
| `0x3525CC..0x3610FF` | `60,212` | **`MST9U6_SECU` (SecuR2)** | Security/HDCP2.2 co-processor image (`MST9U6_SECU` @ `0x35FBD1`, `imi_sram_SecuR2` @ `0x360002`) |
| `0x3625D8..0x376D5F` | `83,848` | **Boot Logo JPEG #1** | Standard JPEG (`SOI 0xFFD8FF`, `SOF0` **`1200×616`**) |
| `0x376D68..0x37EC7E` | `32,535` | **Boot Logo / Banner JPEG #2** | Standard JPEG (`SOI 0xFFD8FF`, `SOF0` **`768×216`**) |
| `0x37EC88..0x38809F` | `37,912` | **`XC7000L` Mini-LED MCU Firmware** | 128-byte header (`XC7000L\0Jul 28 2025 14:01:14`) + `INNOCN2751_1152_XC7000L_V3.0.4` binary (`0x37ED08..0x388097`) + magic **`55 AA AB CD`** @ `0x388098` |
| `0x3880A0..0x3880A3` | `4` | File Trailer / Checksum | `E4 62 E6 02` (follows `00 00 BB B7` at `0x38809C..0x38809F`) |

### 2.2 Unified HK-R2 Memory Map (Unpacked RAM Image)
Concatenating `.rodata` (`0x040080..0x26EE47`) + raw-DEFLATE-inflated `.text` (`0x26EE48..0x3525CB`) produces a contiguous **`4,531,200`-byte (`0x452400`)** RAM image loaded at **`VA 0x00200000`**:
- **`.rodata` (static assets, EDIDs, timings, OSD glyphs, factory strings):** `0x00200000 .. 0x0042EDC7` (File offset = `VA - 0x001BFF80`)
- **`.text` (executable BA22 code):** `0x0042EDC8 .. 0x005B0C27`
- **`.rodata2` (PQ tables, XRule tables, switch jump tables, debug strings):** `0x005B0C28 .. 0x006523FF`
- **`.bss` / Runtime Globals (in DRAM/SRAM):**
  - `0x0065xxxx .. 0x0066xxxx` — DDC/CI state flags (`0x00652204..0x0065220D`), PQ runtime state (`0x0065BAE0`), `0xCC` state (`0x00669258`, `0x0066DEB0`)
  - `0x00725300` — Active DDC/CI RX/TX packet buffer
  - `0x00728BE0` / `0x00730C0C` — RIU pipe bank base table (`SC0`/`SC1`)
  - `0x00730FD0` — Dynamic 4-byte `VCP 0xF7` readback buffer
  - `0x007413BC` / `0x007413BE` — OSD & Factory Mode runtime flags (`bFactoryMode`)
  - `*(u32*)0x003527D6` — Pointer to active **`UserPref`** NVRAM shadow struct in RAM

---

## 3. Dual-Mode `1920×1080 @ 320 Hz` Timing & Scaling Pipeline

### 3.1 Panel Timing Table (`VA 0x003512EC`, File `0x19136C`)
Referenced from **65 code sites** across mode-set, VRR, and OSD logic (`0x0043A719` .. `0x005546D0`), the panel timing descriptor array contains three 56-byte entries (`0x003512F0`, `0x00351328`, `0x00351360`):

| Parameter | Entry 0 & Entry 1 (`4K 160 Hz` Native) | Entry 2 (`FHD 320 Hz` Dual-Mode) |
| :--- | :---: | :---: |
| **Struct VA / File Offset** | `0x003512F0` (`0x191370`) / `0x00351328` (`0x1913A8`) | **`0x00351360`** (`0x1913E0`) |
| **H Active** | **`3840`** | **`3840`** *(Full 4K width!)* |
| **H Total (Min / Typ / Max)** | `4000` / `4200` / `5440` | `4000` / `4200` / `5440` |
| **H Sync Width** | `112` | `112` |
| **V Active** | **`2160`** | **`1080`** *(Half height!)* |
| **V Total (Min / Typ / Max)** | `2185` / `2195` / `7574` | **`1105` / `1115` / `7574`** |
| **V Porch / Sync (FP / SW / BP)** | `8` / `10` / `18` | **`5` / `20` / `25`** |
| **V Frequency Range** | **`60.0 – 162.0 Hz`** (`600..1620`) | **`240.0 – 325.0 Hz`** (`2400..3250`) |
| **Pixel Clock (Min / Typ / Max)** | `460` / `1108` / `1424 MHz` | **`470` / `1129` / `1424 MHz`** |

### 3.2 Hybrid `3840×1080 @ 320 Hz` Architecture & Root Cause of Blur
1. **Vertical Axis (`1080 → 2160`) — Already Hardware Integer Sharp:**
   - The `MT9802` outputs `Vactive = 1080` lines to the AUO `M270QAN07.6` TCON.
   - `VSP` (Vertical Scaling Post) runs at `1:1` (`Row 22/23` of `XRule_VSP @ 0x005F58B2` → `SC_BK23_17 = 0x00` Bypass).
   - The AUO panel's gate driver fires two adjacent physical rows simultaneously (2-line hardware doubling), achieving `320 Hz` scan-out with zero vertical interpolation blur.
2. **Horizontal Axis (`1920 → 3840`) — Hardcoded Bilinear Blur:**
   - Because the panel still receives `Hactive = 3840` columns over eDP/V-by-One, the `MT9802` scaler must upscale incoming `1920`-wide frames `2×` horizontally via its dual-pipe **`HSP`** (Horizontal Scaling Post) engine (`SC0` = Left half `x=0..1919`, `SC1` = Right half `x=1920..3839`).
   - **`PQ_IPTAB_INFO_Main` (`VA 0x005D8A30`, `197` IPs, 12-byte entries):**
     - **`IP[73]` (`HSP_Y`)** → `VA 0x005B6801`, register `SC_BK23_16`, mask **`0xC1`** (`7` groups: `0=0x00 Bypass`, `1=0x01 Bilinear`, `2..6=0x40/0xC0 SRAM 4/6-tap`).
     - **`IP[74]` (`HSP_C`)** → `VA 0x005B682D`, register `SC_BK23_16`, mask **`0x3E`** (`8` groups: `0=0x00 Bypass`, `1=0x02 Bilinear`, `2=0x04`, `3=0x06`, `4=0x08`, `5=0x0A`, `6=0x10`, `7=0x30`).
   - **`PQ_Main_XRule_HSP` (`VA 0x005F5867`, IP list `[73, 74, 80]`):**
     - **Rows `0..21` (ALL 22 non-1:1 scaling ratios, including `1920 → 3840`):** `[0x01, 0x01, 0xFF]` → `HSP_Y = 0x01` (Bilinear) | `HSP_C = 0x02` (Bilinear) → **`SC_BK23_16 = 0x03`**.
     - **Rows `22..23` (`1:1` unscaled):** `[0x00, 0x00, 0xFF]` → `HSP_Y = 0x00` (Bypass) | `HSP_C = 0x00` (Bypass) → **`SC_BK23_16 = 0x00`**.
   - **Dual-Pipe RIU Addresses (`MT9802`):**
     - **Left Pipe (`SC0`, columns `0..1919`):** `0x00142316`
     - **Right Pipe (`SC1`, columns `1920..3839`):** `0x00152316`
     - Modifying only `SC0` leaves the right half of the display blurry; both pipes must be set to `0x00` to obtain crisp `2×` nearest-neighbor horizontal scaling across the full `3840`-pixel width.

---

## 4. DDC/CI & Hidden / Factory Protocols

### 4.1 Advertised DDC/CI Capabilities (`VA 0x0040D268`, File `0x24D2E8`)
```text
(prot(monitor)type(lcd)MStarcmds(01 02 03 07 0C E3 F3)vcp(02 04 05 08 10 12 14(05 06 08 0B 0C 0D)16 18 1A 60( 11 12 0F 10) 62 AC AE B2 B6 C6 C8 C9 CC(01 02 03 04 05 06 07 08 09 0A 0C 0D 0E 0F 14 16 17 19 1E 23 24 25)D6(01 04 05) DF FD E0 E1 E2 F0 F3 F7 FE FF)mccs_ver(2.1)mswhql(1))
```

### 4.2 Top-Level DDC/CI Packet Router (`AlignControl @ 0x0054D100`)
`AlignControl` reads the DDC/CI command opcode from the RX buffer (`0x00725300`) and branches into **four** distinct protocol handlers:
1. **`0xCC`, `0xF0`, `0xF1` (`0x0054D159..0x0054D170` → `0x0054D263` → `0x0053944C`):** Routes directly to **`MStarFactoryDDC` (`0x00538188`)** with **no factory-mode check**.
2. **Standard & Vendor VCP GET / SET (`0x01` / `0x03`, `0x0054D7E7..0x0054DBEA`):** Dispatches **68 GET** and **50 SET** VCP codes (full matrix below).
3. **JRY Unlock / Magic Sequence (`0x0054D22F..0x0054D25B`, `0x0054D2A4`, `0x0054D2F3..0x0054D333`):** Checks `0x99 0x99 0x99` (writes state `2` or `3` to `0x0066DEF4`), `0x7B`, `0xFE`/`0xFF`/`0x22` — JRY/INNOCN production/calibration handshake.
4. **JRY Factory Calibration Command Block (`0x005518E2..0x005525A0`):** Handles `0xC6` / `0xC8` factory commands and extended `0x03` subcodes (`0xF2`, `0x77`, `0xCC`, `0x53`, `0xEE`), gated by `UserPref[0x815] & 0x02` (factory calibration flag).

### 4.3 Complete Implemented VCP Matrix (`AlignControl @ 0x0054D7E7..0x0054DBEA`)

#### Standard MCCS VCPs
| VCP | R/W | Function | Firmware Notes / Values |
| :---: | :---: | :--- | :--- |
| `0x02` | R/W | New Control Value | Standard MCCS status flag |
| `0x04` | R/W | Restore Factory Defaults | **Caution:** resets user settings |
| `0x05` | R/W | Restore Brightness/Contrast | Resets luminance/contrast |
| `0x06` | R/W | Restore Geometry | Legacy MCCS stub |
| `0x08` | R/W | Restore Color Defaults | Resets RGB gain / color temp |
| `0x0B` / `0x0C` | R / R/W | Color Temp Increment / Request | Kelvin request (`UserPref`) |
| `0x0E` / `0x1E` / `0x20` / `0x30` / `0x3E` | R/W | Clock / Auto-Setup / H-Pos / V-Pos / Phase | Legacy analog/MCCS stubs |
| `0x10` | R/W | **Brightness (Luminance)** | `0..100` (controls PWM / `LD_Set_Globaldimming_Brightness`) |
| `0x12` | R/W | **Contrast** | `0..100` |
| `0x13` | R | Backlight Control | Read-only status |
| `0x14` | R/W | **Select Color Preset** | Capabilities: `05` (6500K), `06` (7500K), `08` (9300K), `0B` (User), `0C`, `0D` |
| `0x16` / `0x18` / `0x1A` | R/W | **RGB Video Gain (R / G / B)** | `0..100` |
| `0x52` | R | Active Control | Standard MCCS |
| `0x60` | R/W | **Input Source** | **`0x11` = HDMI 1 (Port 0)**, **`0x12` = HDMI 2 (Port 1)**, **`0x0F` = DisplayPort (Port 2)**, **`0x10` = USB-C (Port 3)** (`@ 0x0054F382..0x0054F4D0`) |
| `0x62` | R/W | **Audio Speaker / Headphone Volume** | `0..100` |
| `0x68` | R/W | Language (Alternate) | OSD language selector |
| `0x6C` / `0x6E` / `0x70` | R / R/W | RGB Black Level (R / G / B) | Video black level offsets |
| `0x8D` | R/W | **Audio Mute** | `1` = Mute, `2` = Unmute |
| `0xA8` / `0xB2` / `0xB4` / `0xB6` | R | Sync Type / Flat Panel Sub-Pixel / Source Timing / Display Tech | Read-only MCCS info |
| `0xAC` / `0xAE` | R | **Horizontal Freq / Vertical Freq** | Live telemetry (Hz / 0.01 Hz) |
| `0xC0` | R | **Display Usage Time** | Hours counter |
| `0xC6` / `0xC8` / `0xC9` | R | App Enable Key / Controller Type / Firmware Level | Read-only MCCS IDs |
| `0xCA` | R/W | OSD Lock / Control | Enables/disables OSD |
| `0xCC` *(VCP)* | *(Cap)* | OSD Language | 23 languages advertised (`01..25`) |
| `0xD6` | R/W | **Power Mode (DPMS)** | `0x01` (On), `0x04` (Standby), `0x05` (Off) |
| `0xDC` | R/W | **Display Mode / Scene Preset** | Standard MCCS Display Application |
| `0xDF` | R | VCP Version | `2.1` (`0x0201`) |

#### Vendor & JRY Extended VCPs (Static Disassembly Verified)
| VCP | R/W | Handler VA (GET) | Static Behavior & Safety |
| :---: | :---: | :---: | :--- |
| **`0xE0`** | R/W | `0x005513B2` | **`max = 14` (`0..14`)** — Reads/sets `UserPref[0x8C0]` via 15-entry jump table `@ 0x006404F8` (**Picture / Scene Mode**). Safe. |
| **`0xE1`** | R/W | `0x00551358` | **`max = 4` (`0..4`)** — Reads/sets per-scene parameter table `UserPref[0x8D2 + ...]` indexed by Scene Mode (`0x8C0`) & Input/Submode (`0x87B`). Safe. |
| **`0xE2`** | R/W | `0x005513E2` | **`max = 1` (`0..1`)** — Reads/sets boolean bitfield inside `UserPref[0x816]` (feature toggle). Safe. |
| **`0xF0`** | R/W | `0x00551251` | **`max = 1` (`0..1`)** — Reads/sets `UserPref[0x815] & 0x01`. Read-only safe; verify meaning before writing. |
| **`0xF3`** | R | `0x0055130A` | **Read-Only Telemetry:** Returns 32-bit `UserPref[0x35..0x38] * 60` (**Backlight / Power-on time in minutes**). Safe. |
| **`0xF4`** | W | *(SET only)* | JRY vendor write command. Do not write blindly. |
| **`0xF7`** | R/W | `0x005512C4` | **4-Byte Dynamic Buffer Readback** from RAM `0x00730FD0 + idx` (`idx = *(0x0066DEEC)`). Used for multi-byte model/SN/calibration readout. Read-only safe. |
| **`0xFA`** | R | `0x00550AA4` | Read-only vendor status register. Safe. |
| **`0xFD`** | R | `0x005515A0` | Read-only vendor identifier / capability value. Safe. |
| **`0xFE`** | R | `0x005512A6` | **Static JRY Protocol ID:** Always returns `max = 0x0051` (`81`), `cur = 0x0001`. Safe. |
| **`0xFF`** | R | `0x0055127E` | **Static Vendor Probe:** Always returns `max = 0x0002`, `cur = 0x0000`. Safe. |
| **`0x22, 0x24, 0x25, 0x26, 0x27, 0x29, 0x31, 0x33, 0x35, 0x36, 0x37, 0x38, 0x39`** | R/W | `0x00550DDC..0x00551100` | **JRY Custom OSD / Gaming / PIP-PBP / Mini-LED / Overdrive VCP Block** (13 extended VCPs not listed in the Capabilities string). Read-only safe to probe with VCP GET (`0x01`) to map live min/max ranges! |
| **`0x50, 0x51, 0x53, 0x55, 0x69`** | R/W | `0x0055012B` / `0x0054ED0E` | Additional JRY extended VCPs (`0x50` & `0x53` are SET-only; `0x69` is GET-only). |
| **`0x7B`** | W | `0x0055039D` *(SET)* | **JRY Service / Key-Injection / Command VCP** (also checked at `AlignControl @ 0x0054D2C8` & `0x0054D59B`). Do not write without verifying payload. |

---

## 5. MStar `DDC_CMD 0xCC` Factory & Direct RIU Protocol

### 5.1 Dispatch Chain & Zero-Lock Proof
- **Entry (`AlignControl @ 0x0054D159..0x0054D170`):** Checks `cmd == 0xCC || cmd == 0xF1 || cmd == 0xF0` → jumps to `0x0054D263` → calls `0x0053944C`.
- **Subcommand Whitelist (`0x00537EE7`, 54-byte table `@ 0x0063F744..0x0063F77A`):**
  ```text
  81 30 31 34 35 43 3B 2E 2F 29 3C 3E 36 3F 37 38 8E 89 90 A7 A8 A9 8D AC 3A FA
  DB DC DD DE DF F0 8F D0 D1 D2 F1 F2 F3 F4 F5 F6 F7 FB F8 F9 FA FB FC FD FE D3 FF 3D
  ```
- **Switch Jump Table (`MStarFactoryDDC @ 0x00538188`, 215-entry table for `0x29..0xFF` `@ 0x0063F3E8`):**
  50 active subcommands (`0x29, 0x2E, 0x2F, 0x30, 0x31, 0x34, 0x35, 0x36, 0x37, 0x38, 0x3A, 0x3B, 0x3C, 0x3D, 0x3E, 0x3F, 0x43, 0x81, 0x89, 0x8D, 0x8E, 0x8F, 0x90, 0xA7, 0xA8, 0xA9, 0xAC, 0xD0, 0xD1, 0xD2, 0xDB, 0xDC, 0xDD, 0xDE, 0xDF, 0xF0, 0xF1, 0xF2, 0xF3, 0xF4, 0xF5, 0xF6, 0xF7, 0xF8, 0xF9, 0xFA, 0xFB, 0xFD, 0xFE, 0xFF`).
- **No Lock Gate:** Neither `0x0053944C`, `0x00538188`, `ReadRIUByte (0x00537F0E)`, nor `WriteRIUByte (0x00537F58)` checks any factory-mode flag or password.

### 5.2 Key `0xCC` Subcommands & Safety Classification

| Subcmd | Handler VA | Wire Format (DDC/CI I²C `0x6E` Payload) | Reply | Safety Tier |
| :---: | :---: | :--- | :--- | :--- |
| **`0xCC 0xF1`** | `0x005388BC` | `[len] 0xCC 0xF1` (Handshake) | `04 EF CD AB 89` | **SAFE (Read-Only)** |
| **`0xCC 0xA8`** | `0x00538DE4` | `[len] 0xCC 0xA8 [A3 A2 A1 A0]` (32-bit BE RIU addr → `MDrv_ReadByte @ 0x004E7A09`) | `01 [val]` | **SAFE (Read-Only)** *(avoid SAR/ADC regs that may hang bus)* |
| **`0xCC 0xA7`** | `0x00538DA6` | `[len] 0xCC 0xA7 [A3 A2 A1 A0] [val]` (32-bit BE RIU addr → `MDrv_WriteByte @ 0x004E815A`) | None (`0` B) | **VOLATILE RAM** *(safe for `SC_BK23_16` `0x00142316`/`0x00152316`; **DANGEROUS** if writing power/clock/flash RIU regs)* |
| **`0xCC 0xA9`** | `0x00538E24` | `[len] 0xCC 0xA9` (Read `0x00669258` status flag) | `01 [flag]` | **SAFE (Read-Only)** |
| **`0xCC 0x3A`** | `0x00538353` | `[len] 0xCC 0x3A` (MStar DDC Tool Version) | `"1.2.3"` | **SAFE (Read-Only)** |
| **`0xCC 0x36`** | `0x0053848B` | `[len] 0xCC 0x36` (Panel/SDK ID String) | `"MST9U6_Panel..."` | **SAFE (Read-Only)** |
| **`0xCC 0xDB` / `0xDC`** | `0x00538E44` / `0x00538E5C` | Status / 8-byte info readout (`0x0065C6BD`) | `01 01` / 8 B | **SAFE (Read-Only)** |
| **`0xCC 0xFB`** | `0x00538C47` | Calls `0x00538002` (writes RIU `0x2C08`) | None | **CAUTION** — internal debug/reset trigger |
| **`0xCC 0xF2..0xFA`, `0xD0..0xD2`, `0x29..0x43`** | `0x00538249..0x005390AF` | SPI Flash ISP / EEPROM / Calibration / Color LUT / Bank Programming | Varies | **DANGEROUS** — can erase/corrupt SPI flash or factory calibration; **DO NOT CALL** |

---

## 6. Mini-LED 1152-Zone Local Dimming (`XC7000L`) & HDR Pipeline

- **Dedicated Co-processor:** The Titan Army P275MV Plus offloads its 1152-zone Mini-LED local dimming algorithm to an external **`XC7000L`** controller whose firmware is embedded directly at the end of `MERGE.bin`:
  - **Offset:** `0x37EC88..0x38809F` (`37,912` bytes)
  - **Header (`0x37EC88`, 128 B):** `XC7000L\0Jul 28 2025 14:01:14\0`
  - **Build String (`0x3835D4`):** **`INNOCN2751_1152_XC7000L_V3.0.4`** (with code pointers in `0x8000xxxx` flash/ROM space)
  - **End Magic (`0x388098`):** `55 AA AB CD`
- **Scaler ↔ `XC7000L` Bus:** Driven over **`MT9802` Master SPI (`drvMSPI`)** — evidenced by strings `@ 0x0064A762..0x0064A8EA`:
  - `[MSPI]Wait done timeout!`, `Init drvMSPI failed!`, `LED error :`
  - `LD_Set_Globaldimming_Brightness = %d` (`@ 0x0064A8A2`, implemented at `0x004E261F`), `Clr_Backlight` (`@ 0x004E25D3`), `msAPI_SetRealBrightness`, `Set_Backlight = %d`
- **HDR / Tone Mapping (`CFD` Color Format Driver):**
  - Supports HDR10 (`ST.2084` / `MaxCLL` clipping: `Set HDR TMOClipByMaxCLL`, `Set HDR Default MaxCLL`, `Set HDR SDR Bypass Control Function`), HLG (`Set HDR HLG System Gamma`), and custom panel gamma/degamma/RGB-gain tables (`HDR : Panel Gamma table`, `HDR : Panel Color Temp RGB Gain`, `E_CFD_CFIO_TR_GAMMA2P2/2P6/2P8`).

---

## 7. Active EDID Architecture

Although `.rodata` contains **269 total EDID blocks** (`155` indexed in the shared JRY/INNOCN multi-model pointer table `@ 0x002213F0`, including legacy SDK entries like `MStar Demo`, `AS27UC-PRO`, `27A4V`, `P27A2S`, `P40UG`), `msAPI_GetInputEDIDLoadTakgetID` (`@ 0x00441A6E..0x00441D14`, string `@ 0x0064777D`) selects **`ucTargetID`** dynamically based on port (`HDMI 1/2`, `DP`, `USB-C`), Dual-Mode state, and FreeSync/HDR settings.

### Active Titan Army P275MV Plus EDIDs (`LHCFFFF 'P27H2V'`)
| Mode | Representative File Offsets (RAM VA = `+0x1BFF80`) | Key Timings Advertised | VRR / HDR Metadata |
| :--- | :--- | :--- | :--- |
| **4K 160 Hz (Native)** | `0x04CD58`, `0x04CED8`, `0x04E7D8` | `3840×2160 @ 60/144/160 Hz`, `2560×1440 @ 60/120 Hz`, `1568×1080 @ 160 Hz`, `1296×886 @ 160 Hz` | FreeSync `48–160 Hz`; HDR `Max=143 / FALL=137 / Min=8` (~1080 nits peak) |
| **FHD 320 Hz (Dual-Mode)** | `0x05A8D8`, `0x05ABD8`, `0x05B258`, `0x05BCD8`, `0x05BE58` (indices `162..186` in `@ 0x002213F0`) | **`1920×1080 @ 60/120/240/320 Hz (749 MHz)`**, `1568×1080 @ 320 Hz`, `1296×886 @ 320 Hz` | FreeSync `48–240 Hz`; HDR variants (`Max=143/FALL=137` and `Max=98/FALL=92`) |

- **Notable Quirks:**
  - **Shared Monitor ID:** The monitor advertises `LHCFFFF` / `P27H2V` (INNOCN/JRY's shared 27" 4K Dual-Mode ID) rather than a dedicated `TITAN` PNP ID.
  - **PS5 1440p Handling:** Explicit firmware branch string `1440P PS5 NG` (`@ 0x0064ADDB`) manages PS5 1440p timing compatibility.
  - **Dynamic EDID Patching:** Includes `MT9802` runtime EDID modifier (`EDID MODIFY FAIL: DISPLAY ID BLOCKINVALID` `@ 0x00650864..0x00650976`) and external EEPROM EDID support (`msAPI_combo_ReadExternEepromEDID`).

---

## 8. OSD Features, Factory Service Menu & Hardware Peripherals

### 8.1 Factory Service Menu (`DESIGN BY JRY`)
- **Entry Function:** `EnterFactoryMenu` (`VA 0x0053553D`, string `@ 0x0064C4BF`) sets flag `4` in `0x007413BC` and opens the factory overlay. It is bound as a hidden OSD menu item descriptor at `0x003549B8..0x003549D4` (label getter `@ 0x0051CF71`), unlocked when factory mode flag `0x007413BE` is active at boot.
- **Factory Menu Items (Plaintext ASCII `@ 0x003FE95F..0x003FEA90`):**
  - **Identity Banner:** `DESIGN BY JRY`, `FW/ M001`, `20250920`, `MT9802`, `M270QAN07.6`, `Size/ Panel/ 27.0`, `SN-`
  - **Safe Read/Diagnostic Items:** `BlightTime/ Hour Min` (backlight hours/minutes), `LOGO` (toggle boot logo), `DC AC Select Language`
  - **Hardware Register Inspector:** `Bank / Scaler / ADC / Tcon / Addr / Value` (built-in interactive RIU register editor!)
  - **Caution / Dangerous Items:** `BurnIn` (color-cycle aging pattern), `Reset BackLight` (clears usage hours), `Panel SSC Freq/Perm`, `DDR SSC Freq/Perm`, **`EDIDWP`** (EDID write-protect toggle — keep ON), **`EEPROM INIT`** & **`FactoryReset`** (**DANGEROUS** — can wipe calibration/NVRAM).

### 8.2 OSD Subsystems & Gaming / Utility Features
- **Sniper / Magnifier OSD:** Hardware-assisted screen magnifier window (`rsMagnifierOSDFrameHPixel`, `rsMagnifierOSDFrameVPixel` `@ 0x0065035E`).
- **Ambient Light Sensor:** Auto-brightness loop with stabilization hysteresis (`LightSensorTargetValue`, `LS_BRI_INSTABILIZE_COUNTER`, `LightSensorBacklight1` `@ 0x0064C38E..0x0064C404`).
- **USB-C PD & KVM Auto-Switch:**
  - USB-C Power Delivery PDO negotiation over hardware I²C (`hwi2c.c`, `GET_PD_PDO`, `SET_PD_PDO` `@ 0x0064AAE5..0x0064ABA6`).
  - Integrated KVM USB upstream switching (`set USB port auto switch to %d`, `Force to set USB port switch to %d` `@ 0x006495BD`).
- **PIP / PBP:** Dual-window source management (`Win1_Temp_SRC`, `Win2_Temp_SRC` `@ 0x0064C4D0`).
- **Status LED PWM Control:** `Set_AmberLed_Type_To_PWM`, `Set_GreenLed_Type_To_PWM`, `Set_Led_Type_To_GPIO` (`@ 0x0064A9F6..0x0064AA68`).
- **SAR ADC Telemetry & Keypad:**
  - 4 internal voltage sensors (`[SAR] V-Sensor 0..3 (0x%03x): %d.%03d v` `@ 0x0064ACD6..0x0064AD48`) and SAR keypad scanner (`reg_sar_key_data_4` `@ 0x0064ACA6`, `u16KeypadStatus` `@ 0x0064C6D2`).
  - **Warning:** Do **not** blindly read arbitrary SAR/ADC RIU registers over `0xCC 0xA8` on a live `MT9802` without confirming the exact bank, as probing unclocked/PM-domain RIU banks can hang the scaler until AC power cycle.

---

## 9. Unverified Items (Require Live P275MV Plus Hardware)

1. **Live `0xCC 0xF1` / `0xCC 0xA8` Probe:** Confirm that `0xCC 0xF1` returns `EF CD AB 89` and `0xCC 0xA8` on `0x00142316` & `0x00152316` returns `0x03` in `1920×1080 @ 320 Hz` Dual-Mode and `0x00` in native `3840×2160 @ 160 Hz`.
2. **Exact Physical Factory-Menu Boot Hotkey:** The factory menu action (`0x0053553D`) and `bFactoryMode` flag (`0x007413BC`/`0x007413BE`) are statically located, but the exact physical joystick/button pin mask on the JRY board (`u16KeypadStatus`) requires a live board test to confirm which button is held during AC/power-on (typically Power + Joystick Left/Down or Menu on JRY boards).
3. **Exact Semantic Mapping of JRY Extended VCPs (`0x22..0x39`, `0x50..0x55`, `0x69`):** Safe to map via read-only `VCP GET` (`0x01`) while toggling OSD items (Local Dimming, Dual-Mode, Overdrive, PIP/PBP, KVM, Crosshair) one at a time on a live monitor.
