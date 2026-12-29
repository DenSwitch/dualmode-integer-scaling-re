# Realtek `_DEBUG_MODE` (`ScalerDebug`) Raw I2C Reference

Shared protocol notes for monitors built on **Realtek `RTD2739`** scalers (currently **ASUS ROG Swift OLED PG27AQWP-W**, `FW: MCM107`).

> [!WARNING]
> **Static RE Only:** This sequence was derived statically from `PG27AQWP-W` (`FW: MCM107`) disassembly and has **not** yet been tested on a physically connected unit. Always perform read-only checks (`0x3A`) first and exit `_DEBUG_MODE` cleanly (`0xBB` / `0xCA` on `0x6A`).

## High-Level Flow
1. **Enter `_DEBUG_MODE`:** Send `[0x82, 0x77, 0xAA, 0x40]` to I2C address **`0x6E`**, sub-address **`0x71`** (note: **`0x71`**, not `0x51`), wait `80 ms`. The scaler switches to slave **`0x6A`**.
2. **Read/Write Scaler Registers on `0x6A`:**
   - Read byte: `[0x3A, <reg_lo>, <page>]` → read 1 byte.
   - Write byte: `[0x3B, <reg_lo>, <page>, <val>]`.
3. **Dual-Pipe Nearest-Neighbor `H-SU` Coefficient Upload (`M1` Page `0x00` + `S2` Page `0xC0`):**
   - Upload the 128-byte identity kernel (`Tap 1` = `+1024` / `0x0400` LE across all 16 phases; Taps 0, 2, 3 = `0`) into the **inactive** H-SU bank via `P0_35`/`P0_36` (left) and `PC0_35`/`PC0_36` (right), then flip the active bank bits `[5:4]` in `P0_33[0x19]` / `PC0_33[0x19]`.
4. **Exit `_DEBUG_MODE`:** Write `[0xBB]` (or `[0xCA]`) to **`0x6A`** to restore normal DDC/CI on `0x6E`.

For exact byte sequences, offsets, and the zero-I2C `2560×720` wire-timing fallback, see [`monitors/asus-pg27aqwp-w/DFR_720P_720HZ_INTEGER_SCALING_GUIDE.md`](../monitors/asus-pg27aqwp-w/DFR_720P_720HZ_INTEGER_SCALING_GUIDE.md).
