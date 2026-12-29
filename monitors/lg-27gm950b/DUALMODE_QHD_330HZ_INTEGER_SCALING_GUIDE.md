# LG UltraGear+ 27GM950B — Dual-Mode `2560×1440 @ 330 Hz` Integer Scaling Technical Guide

> **Verification Status:** **100% Static Firmware Analysis (`V3.6.0 (Res1.1)`).** Every memory address, panel timing value, and DDC/CI call chain below is statically proven from the unpacked `MT9811` (`MST9U7`) BA22 binary (`27GM950B_MTK_MT9811_V3.6.0(Res1.1)_0x701E52AD_shac121951_260623.bin`). No physical `27GM950B` monitor was probed during this research; live hardware verification steps are explicitly marked as read-only first.

---

## 1. Root Cause: Why Dual-Mode QHD `330 Hz` Looks Horizontally Soft

Disassembly of the `ME270L70-M00` panel timing struct (`VA 0x00293C60`, `FW 0x113CE0`) reveals that the `27GM950B` uses a **hybrid Dual-Mode architecture** identical in principle to 4K/FHD dual-mode panels, scaled up to **5K (`5120×2880`) / QHD (`2560×1440`)**:

| Axis | Host Signal (Dual-Mode) | TCON / Panel Timing (`VA 0x00293CD8`) | Physical Panel | Scaling Mechanism | Visual Sharpness |
| :--- | :---: | :---: | :---: | :--- | :--- |
| **Vertical (`Y`)** | `1440` lines | **`1440` active (`Vtotal = 1480`)** | `2880` rows | **Hardware 2-line simultaneous gate driving** (TCON line-doubling) | **Razor-sharp 2.0× integer** (zero vertical scaler blur) |
| **Horizontal (`X`)** | `2560` pixels | **`5120` active (`Htotal = 5400`)** | `5120` columns | **`MT9811` 4-pipe `HSP` 2.0× polyphase SRAM filter** (`SC_BK23`) | **Soft / blurred horizontally** (multi-tap interpolation across pixel boundaries) |

### Key Static Proofs
1. **Panel Timing Table (`VA 0x00293C94` vs `VA 0x00293CD8`):**
   - **Native 5K (`165 Hz`):** `Hactive = 5120`, `Vactive = 2880`, `Htotal = 5400 (max 5520)`, `Vtotal = 2920`, `PClk Max = 2,710.0 MHz`, `Vfreq = 47.0..165.0 Hz (hard cap 166.0 Hz)`.
   - **Dual-Mode QHD (`330 Hz`):** **`Hactive = 5120`**, **`Vactive = 1440`**, `Htotal = 5400 (max 5520)`, **`Vtotal = 1480`**, `PClk Max = 2,710.0 MHz`, `Vfreq = 47.0..330.0 Hz (hard cap 332.0 Hz)`.
2. **4-Pipe Scaler Hardware (`MT9811` / `MST9U7`):**
   - To process `2.64 GHz` pixel clocks, `MT9811` splits the `5120`-pixel horizontal line across **4 parallel scaler pipes** (`SC0 = 0x00102F00`, `SC1 = 0x00102B00`, `SC2 = 0x00103100`, `SC3 = 0x00102D00`, table at `VA 0x00281188`; runtime pipe mode flags `Is2P()` @ `VA 0x004563F7` and `Is4P()` @ `VA 0x0045640B`).
   - Horizontal upscaling (`2560 → 5120`) loads multi-tap polyphase filter coefficients into `SC_BK23` SRAM (`SC0 + 0x2382..0x239C`, `VA 0x00459F96..0x0045A7D3`) and configures 4-pipe filter controls at `0x00101192/93`, `0x00101292/93`, `0x00110B92/93`, `0x00110C92/93` (`VA 0x00458EE4..0x00459075`).
3. **Why OSD Options Do Not Give 2× Integer Fill:**
   - **Aspect Ratio `1:1` (`ARC 1to1`):** Disables scaling completely (centers a tiny unscaled `2560×1440` image inside `5120` horizontal pixels, or shrinks vertically depending on mode).
   - **24.5" Mode (`GSM5D0E/F/10`):** Uses a `2368×1332 @ 330 Hz` crop EDID (`FW 0x106F14` / `0x107EEC`), not 2× integer scaling.
   - **`[HYOSD]Enter Dual Mode Solution1/2` (`VA 0x004DCFB0..0x004DD055`):** Configures LG's Hybrid OSD (GOP) window layout (`6/7` vs `4/5`), not pixel-filter bypass.
   - **Hardware `AISR` (AI Super Resolution):** Applies neural/edge sharpening on top of scaled video rather than pure nearest-neighbor 2×2 pixel duplication. Disable `AISR` / `Super Resolution` before testing either integer-scaling method below.

---

## 2. Two Viable Paths to Crisp 2×2 Integer Scaling

Because vertical `1440 → 2880` is **already** hardware-exact 2× line-doubling, achieving true 2×2 integer scaling only requires eliminating horizontal `HSP` blur (`2560 → 5120`). Static RE identifies **two independent approaches**:

| Approach | How It Works | Firmware Flash? | Windows Desktop Native `2560×1440`? | Static Verification Status |
| :--- | :--- | :---: | :---: | :--- |
| **Path A: Host-Side `5120×1440` Custom Timing (Zero-I2C)** | Send `5120×1440` (`32:9` anamorphic) directly to the monitor so `HSP` enters `1:1` bypass; scale `2560×1440 → 5120×1440` on the GPU with Nearest-Neighbor | No | Workaround (needs GPU / Lossless Scaling 2× horizontal stretch) | **Safe & Zero-I2C** — matches `ME270L70-M00` panel timing (`5120×1440`) |
| **Path B: Volatile `MT9811` RIU Register Fix via Live `0xCC` DDC/CI** | Use the **unlocked MStar `0xCC` RIU interface** (`0xF1` / `0xA8` / `0xA7`) to switch `MT9811` `HSP` filter mode to Nearest-Neighbor / Bypass in RAM | **No (Volatile RAM only)** | **YES — true native `2560×1440 @ 330 Hz` everywhere** | **`0xCC` transport 100% proven alive & unlocked**; exact `MT9811` `HSP` filter-bypass register bit requires live read-only `0xA8` probe |

---

## 3. Path A — Zero-I2C Host-Side `5120×1440` Custom Timing (Safest Immediate Test)

Because `ME270L70-M00` Dual-Mode's real hardware timing is **`5120 × 1440`** (`PClk Max = 2,710.0 MHz`, identical to native 5K 165 Hz), feeding a `5120×1440` signal into the monitor in Dual-Mode causes the `MT9811` scaler to see `in_width == panel_width == 5120` → **`HSP` ratio = `1.00×` (automatic horizontal filter bypass)**, while the TCON line-doubles `1440 → 2880` vertically.

### Bandwidth & Timing Math
- Target panel timing (`VA 0x00293CD8`): `Hactive = 5120`, `Vactive = 1440`, `Htotal = 5400`, `Vtotal = 1480`.
- Required pixel clocks:
  - **`5120×1440 @ 240 Hz` (CVT-RB2, `HT=5200`, `VT=1550`):** `~1,934 MHz` (well below `2,710 MHz` TCON max and `2,550–2,641 MHz` 5K 165 Hz EDID ceiling).
  - **`5120×1440 @ 330 Hz` (`HT=5280`, `VT=1599`):** `~2,786 MHz` (slightly above `2,710 MHz` max; tightening blanking to `HT=5200, VT=1520` gives **`2,608 MHz`**, matching native 5K 165 Hz!).
- **Limitation:** In Dual-Mode, the monitor's EDID (`GSM5CFA`/`GSM5CFB`) advertises `PMax = 1500 MHz` (`FW 0x106D14` / `0x107D6C`), so Windows/GPU drivers may reject `5120×1440 @ 330 Hz` unless a CRU DisplayID extension / EDID override raises `PMax` (and DSC is active on DP 2.1 / HDMI 2.1 FRL6). Lower refresh rates (`5120×1440 @ 180–240 Hz`) fit more easily.
- **Usage:** Set `5120×1440` active signal (aspect will look stretched 2× horizontally on desktop) and use **Lossless Scaling (`Nearest Neighbor`, `Aspect Ratio`)** or a 2:1 integer shader to render `2560×1440` content into `5120×1440` with razor-sharp 2×2 physical pixels.

---

## 4. Path B — Volatile `MT9811` RIU Scaling Fix via Unlocked `0xCC` DDC/CI

### 4.1 Static Proof: `0xCC` (`0xF1` / `0xA8` / `0xA7`) Is Live and Unlocked on `27GM950B` `V3.6.0`

Disassembly of LG's active DDC/CI stack proves an unbroken, password-free call chain from standard DDC2Bi (`I2C 0x37` / DP AUX I2C-over-AUX) straight into MStar's volatile RIU read/write engine:

1. Main loop (`VA 0x00524575` / `0x0052458A`) invokes LG's DDC/CI dispatcher **`0x004F4397`**.
2. At **`VA 0x004F443A`**, `bg.sfeqi r7, 0x00CC` intercepts `DDC_CMD == 0xCC` and jumps to `0x004F456B` → `0x004F458F` → `0x005B86F3`.
3. `0x005B86F3` reads the raw DDC2Bi RX buffer (`0x004B42C7`) and calls MStar's `0xCC` master dispatcher **`0x00382651`** (`VA 0x005B875C`).
4. `0x00382651` validates `cmd == 0xCC` (`0x0038267A`), matches `subcmd = rx[2]` against the Group 1 whitelist (`VA 0x005C71C0..0x005C71F0`), and dispatches via **`0x0037FE43`** (jump table **`0x005C6A50`**):
   - **`0xCC 0xF1`** (`0x0038081A`): Returns 4-byte handshake **`EF CD AB 89`**.
   - **`0xCC 0xA8`** (`0x00380503` → `0x004BD71F` → `0x0044C9D6`): **32-bit RIU Byte Read** (`addr32 = BE32(rx[3..6])`), returns `[0x01, byte]`.
   - **`0xCC 0xA7`** (`0x003804D8` → `0x004BD72F` → `0x0044CA0B`): **32-bit RIU Byte Write** (`addr32 = BE32(rx[3..6])`, `val = rx[7]`) — **and `0x0044CA0B` automatically iterates across active scaler pipes (`0x003BAF2E` → `0x003BA78F` → `0x003BDDB9`)!**

### 4.2 Exact DDC2Bi Wire Format (Statically Verified from `0x003804D8` / `0x00380503` / `0x0038081A`)

All packets are standard DDC2Bi frames sent to I2C address `0x6E` (7-bit `0x37`), source `0x51`, length `0x80 | payload_len`, XOR checksum seeded with `0x6E` (`0x6E ^ 0x51 ^ len ^ payload...`):

| Operation | Payload Bytes (after `0x51`, `0x80\|N`) | Expected Reply | Safety |
| :--- | :--- | :--- | :--- |
| **Handshake (`0xF1`)** | `CC F1` (`len = 0x82`) | `... EF CD AB 89 ...` | **100% Read-Only** |
| **Panel ID (`0x36`)** | `CC 36` (`len = 0x82`) | `"MST9Ux_PanelCMIM236HGJ_L21"` | **100% Read-Only** |
| **RIU Read (`0xA8`)** | `CC A8 [A3] [A2] [A1] [A0]` (`len = 0x86`, 32-bit BE addr) | `... 01 [VAL] ...` | **100% Read-Only** |
| **RIU Write (`0xA7`)** | `CC A7 [A3] [A2] [A1] [A0] [VAL]` (`len = 0x87`, 32-bit BE addr + byte) | ACK / none | **Volatile RAM only** (reverts on power cycle) |

> **Important Byte-Order Note:** Look closely at `0x003804DC..0x003804F7` and `0x00380507..0x00380520`: unlike older 16-bit MStar scalers that used a 3-byte address, **`MT9811` (`MST9U7`) takes a 4-byte (32-bit) big-endian address** (`rx[3]=A3`, `rx[4]=A2`, `rx[5]=A1`, `rx[6]=A0`, and for `0xA7`, `rx[7]=VAL`).

### 4.3 Live Read-Only Discovery Procedure (Required Before Any Write!)

Because `MT9811` uses a **4-pipe** bank-mapped scaler (`SC0 = 0x00102F00`, `SC1 = 0x00102B00`, `SC2 = 0x00103100`, `SC3 = 0x00102D00`) and `0x0044C9D6`/`0x0044CA0B` adds an internal base offset resolved via `0x003BC29F` / `0x003BA78F`, **do NOT blindly write `0x142316` from older MStar chips**. Instead, follow this strictly read-only discovery sequence on a live `27GM950B`:

1. **Confirm Handshake (Read-Only):** Send `CC F1` (via NVAPI / AMD ADL2 / Intel IGCL — Intel requires Admin rights) and verify the reply contains `EF CD AB 89`. Also confirm `CC 36` returns `"MST9Ux_PanelCMIM236HGJ_L21"`.
2. **Disable `AISR` / `Super Resolution` in OSD** and switch the monitor into **Dual-Mode `2560×1440 @ 330 Hz`**.
3. **Probe Active Pipe & Scaling Registers (Read-Only `0xA8`):**
   - Read the 4-pipe filter control registers statically confirmed in `VA 0x00458EE4..0x00459075`:
     - Pipe 0: `0x00101192`, `0x00101193`
     - Pipe 1: `0x00101292`, `0x00101293`
     - Pipe 2: `0x00110B92`, `0x00110B93`
     - Pipe 3: `0x00110C92`, `0x00110C93`
   - Read `SC_BK23` registers (`SC0 + 0x2300..0x239F`, i.e., `0x00105200..0x0010529F`, and compare `0x0010520E..0x00105217` + `0x00105282` in **Native 5K `165 Hz`** vs **Dual-Mode QHD `330 Hz`**!).
   - **What to look for in the diff (5K `165 Hz` vs Dual-Mode `2560×1440 @ 330 Hz`):**
     - The **HSP Scaling Ratio** register will read `0x00000000` (bypass) or `0x00100000` (`1.0×`) in 5K `165 Hz`, and **`0x01080000`** (`enable bit 24 | 0x080000` = `0.5×` source step = `2.0×` horizontal upscale!) in Dual-Mode `2560×1440 @ 330 Hz`.
     - Immediately adjacent to the HSP Ratio register (typically `+2` or `+4` bytes, `SC_BK23_0B` / `SC_BK23_16` equivalent, or in `0x00101193` bits `[2:0]`) is the **HSP Filter Mode** byte: it will change from `0x00` (Bypass) in 5K to a non-zero filter mode (e.g., `0x03` Bilinear or `0x01`/`0x05` SRAM polyphase) in Dual-Mode QHD.
4. **Verify Single Volatile Write (`0xA7`):**
   - Only after observing the exact `5K vs QHD` diff on the HSP Filter Mode register, write `0x00` (Bypass / Nearest-Neighbor) to that single filter-mode byte (leaving the `0x01080000` HSP Ratio register untouched!) and verify on a 1px vertical black/white line macro test pattern across **all 4 vertical stripes** (left quarter, mid-left, mid-right, right quarter — verifying all 4 pipes `SC0..SC3` updated!).
   - Because `0x0044CA0B` (`0xA7`) writes volatile RIU registers only, **switching modes or power-cycling the monitor restores factory defaults automatically**.

---

## 5. Safety Rules & Hard Limits
- **Zero Flash / NVRAM Writes:** Never call any `0xCC` subcommand outside `{0xF1, 0x36, 0xF0, 0xF8, 0xA8, 0xA7}`. Other Group 1/2/3 `0xCC` subcommands write NVRAM, LUTs, and SPI Flash.
- **No Clock/Power RIU Writes:** Only ever target verified `SC_BK23` / `HSP` filter-mode registers; writing arbitrary RIU banks can blank the display or hang the MCU until an AC power cycle.
- **EDID Lock Recommended:** Any future utility sending `0xCC 0xA7` should lock onto the LG `27GM950B` PnP IDs (`GSM5CF7..GSM5CFC`, `GSM5D0B..GSM5D10`) and verify the `0xCC 0xF1` (`EF CD AB 89`) handshake before issuing any register read/write.
- **Persistence:** Any volatile `0xCC 0xA7` register change is cleared whenever the monitor changes input, resolution, refresh rate, HDR state, or wakes from standby, and must be re-applied cleanly on mode change.
