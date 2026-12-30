# MediaTek / MStar `DDC_CMD 0xCC` Raw I2C Reference

Shared protocol notes for monitors built on **MediaTek / MStar `MST9U6` / `MST9U7`** scalers (**KTC M27P6S**, **KTC M27P6**, **Titan Army P275MV Plus**, and **LG 27GM950B**).

> [!CAUTION]
> `DDC_CMD 0xCC` exposes dangerous factory/ISP/reboot/flash commands alongside read-only queries and volatile RIU access. **Only use the exact commands and whitelisted volatile scaler addresses listed in each monitor's guide.**

## Transport & Framing
Standard DDC/CI over raw GPU I2C (**7-bit `0x37`**, 8-bit **`0x6E`** write / **`0x6F`** read, sub-address **`0x51`**):
- **Write packet:** `reg = [0x51]`, `data = [0x80 | payload.Length, payload..., chk]`
  - `chk = 0x6E ^ 0x51 ^ (0x80 | len) ^ payload[0] ^ ... ^ payload[n-1]`
- **Read reply:** from `0x6F` (`regAddrSize = 0`)
  - Format: `[0x6E, 0x80 | replyLen, data..., chk]`
  - `chk = 0x50 ^ rx[0] ^ rx[1] ^ ... ^ rx[2 + replyLen - 1]`

| Subcommand | Payload (`0x6E` / `0x51`) | Expected Reply (`0x6F`) | Purpose |
| :--- | :--- | :--- | :--- |
| **`0xF1`** | `CC F1` (`len=0x82`) | `6E 84 EF CD AB 89 BA` | Read-only MStar handshake magic |
| **`0x3A`** | `CC 3A` (`len=0x82`) | ASCII debug protocol version (e.g. `"1.2.3\0"`, `"1.1.9\0"`) | Info-only sanity check |
| **`0xA8`** | `CC A8 [A3] [A2] [A1] [A0]` (`len=0x86`) | `6E 81 [VAL] [chk]` | Read 1 RIU byte (big-endian 32-bit address) |
| **`0xA7`** | `CC A7 [A3] [A2] [A1] [A0] [VAL]` (`len=0x87`) | *(none — verify with `0xA8`)* | Write 1 volatile RIU byte |

## Scaler Pipes & `SC_BK23_16` (`HSP` Filter Mode)
On `MT9801` / `MT9802` Dual-Mode `3840×1080 @ 320 Hz`:
- **`MT9802` (KTC M27P6S, live-verified) — dual-pipe `SC0 + SC1`:**
  - **`SC0` (Left half, `x = 0..1919`):** ratio `0x0014230E..11` (`= 0x01080000`), VSP `0x00142312..15` (`= 0x00000000`), filter **`0x00142316`** (`0x03` = Bilinear → **`0x00`** = Bypass/Nearest).
  - **`SC1` (Right half, `x = 1920..3839`):** ratio `0x0015230E..11` (`= 0x01080000`), filter **`0x00152316`** (`0x03` = Bilinear → **`0x00`** = Bypass/Nearest).
  - **Both pipes must be updated**; writing only `SC0` leaves the right half blurry.
- **`MT9801` (KTC M27P6) & `MT9802` (Titan Army P275MV Plus), live-verified — single-pipe `SC0`:**
  - Drives the **entire `3840×1080` width via `SC0` (`0x0014230E..17`)** (`HSP = 0x01080000`, `VSP = 0x00000000`, `BK23_16 = 0x03 → 0x00`), while `SC1` (`0x0015`), `SC2` (`0x0024`), and `SC3` (`0x0025`) remain idle (`HSP = 0x00000000`, `VSP = 0x80000000`, `BK23_16 = 0x00`).
- **Best practice for scripts:** Because pipe layout varies per firmware/model even on the same SoC (`MT9802`), always auto-detect every active pipe (`SC0` `0x0014`, `SC1` `0x0015`, `SC2` `0x0024`, `SC3` `0x0025`) reporting `HSP = 0x01080000` & `VSP = 0x00000000`.

On `MT9811` (`LG 27GM950B`, 4-pipe `5120×1440 @ 330 Hz`):
- `0xCC` (`0xF1`/`0xA8`/`0xA7`) is statically proven unlocked, and `0x0044CA0B` iterates across active scaler pipes, but the exact `MT9811` `HSP` filter-bypass register bit requires a live read-only `0xA8` probe first.

## Windows GPU Backend Notes (Verified Live on KTC M27P6S, KTC M27P6 & Titan Army P275MV Plus)
- **NVIDIA (`nvapi64.dll`):** `NvAPI_I2CWrite` / `NvAPI_I2CRead` — no Admin required.
- **AMD (`atiadlxx.dll`, ADL2):** `ADL2_Display_DDCBlockAccess_Get` using split **Write → `80 ms` delay → Read (`[0x6F]`)** — no Admin required; works on both Ryzen iGPU and Radeon dGPU.
- **Intel (`ControlLib.dll`, IGCL):** `ctlI2CAccess` — **requires Administrator** for writes (returns `0x40000006` otherwise).
- **Linux:** Direct `/dev/i2c-*`.
- Always pace transactions (`80–120 ms` retries) and read back every write to verify.
