# Universal MediaTek / MStar `MST9U6` (`MT9801` / `MT9802`) Dual-Mode Integer Scaling Fix

Standalone volatile `2×2` nearest-neighbor scaling controller (`SC_BK23_16`: `0x03 → 0x00`) for `4K ↔ 1080p` Dual-Mode monitors powered by MediaTek/MStar `MST9U6` (`MT9801` / `MT9802`) scalers with open `DDC_CMD 0xCC`.

- **Script:** [`mst9u6_dualmode_integer.ps1`](./mst9u6_dualmode_integer.ps1)
- **GPU Backends:** NVIDIA NVAPI, AMD ADL2 (dGPU & iGPU), Intel IGCL *(Intel requires Administrator PowerShell)*.
- **Safety:** 100% volatile scaler RIU writes — zero SPI flash or EEPROM writes. Resets automatically on mode change, input switch, or power cycle.

---

## Live-Verified Monitors (Built-In Whitelist)

| EDID ID | Monitor | SoC | Active Pipes |
| :---: | :--- | :---: | :--- |
| `SKG27AE` | KTC M27P6S | `MT9802` | Dual-pipe (`SC0` `0x00142316` + `SC1` `0x00152316`) |
| `SKG2774` | KTC M27P6 | `MT9801` | Single-pipe (`SC0` `0x00142316`) |
| `LHC907D` | Titan Army P275MV Plus | `MT9802` | Single-pipe (`SC0` `0x00142316`) |

---

## Usage

### For Verified Monitors
```powershell
# Check current state (read-only)
powershell -ExecutionPolicy Bypass -File .\mst9u6_dualmode_integer.ps1 -Mode status

# Enable crisp 2x2 integer scaling (while in 1920x1080 Dual-Mode)
powershell -ExecutionPolicy Bypass -File .\mst9u6_dualmode_integer.ps1 -Mode on

# Restore stock bilinear (0x03)
powershell -ExecutionPolicy Bypass -File .\mst9u6_dualmode_integer.ps1 -Mode off

# 7-second volatile preview with auto-restore
powershell -ExecutionPolicy Bypass -File .\mst9u6_dualmode_integer.ps1 -Mode test
```

### Multi-Monitor / Identical Monitors Setup (e.g., 3× M27P6 + 1× M27P6S)
When multiple compatible or identical-EDID monitors are connected, the script refuses ambiguous writes and lists each monitor's port key (`-Output`) and EDID serial (`SN=...`):
```powershell
# Apply to EVERY verified monitor currently in 1920x1080 Dual-Mode (skips 4K displays safely)
powershell -ExecutionPolicy Bypass -File .\mst9u6_dualmode_integer.ps1 -Mode on -All

# Target one specific physical monitor even when multiple units share the same EDID
# (Run -Mode status or -Mode scan first to see each display's <output_key>, e.g. nvapi:gpu0/outX or adl2:adp0/dispX)
powershell -ExecutionPolicy Bypass -File .\mst9u6_dualmode_integer.ps1 -Mode on -Output <output_key>

# Check status of all verified monitors at once
powershell -ExecutionPolicy Bypass -File .\mst9u6_dualmode_integer.ps1 -Mode status -All
```

### Checking / Testing Any Unlisted MediaTek Dual-Mode Monitor
1. Switch the monitor to **`1920×1080` Dual-Mode** and run a **100% read-only scan**:
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\mst9u6_dualmode_integer.ps1 -Mode scan -VerboseDiag
   ```
2. If the scan reports **`0xCC 0xF1: PASS`** and **`LIKELY COMPATIBLE`** (`SC0 HSP=0x01080000`, `VSP=0x00000000`, `BK23_16=0x03`, `BK23_17=0x00`), run a safe 7-second preview:
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\mst9u6_dualmode_integer.ps1 -Mode test -EdidId <ID> -Experimental -VerboseDiag
   ```
3. Inspect a `1:1` unscaled `1920×1080` 1-pixel vertical-line / checkerboard pattern on **both left and right halves** of the screen.

---

## Built-In Safety Interlocks (Cannot Write to Incompatible Monitors)
1. **Verified Whitelist + `-Experimental` Gate:** Unlisted monitors are strictly read-only unless `-EdidId <ID> -Experimental` is passed explicitly.
2. **Checksummed `0xCC 0xF1` Handshake:** Requires exact `6E 84 EF CD AB 89 <chk>` — non-MediaTek scalers (Realtek, Novatek, LG) or locked firmwares fail read-only immediately.
3. **Hybrid Dual-Mode Ratio Lock:** Refuses writes unless `SC0` reports `HSP == 0x01080000`, `VSP == 0x00000000`, and `BK23_17 == 0x00`.
4. **Known Filter Value Lock:** Refuses writes if any active pipe's `SC_BK23_16` is not `0x03` or `0x00`.
5. **Active-Pipe Auto-Selection:** Probes `{SC0=0x14, SC1=0x15, SC2=0x24, SC3=0x25}` and writes **only** to active `2×` pipes.
