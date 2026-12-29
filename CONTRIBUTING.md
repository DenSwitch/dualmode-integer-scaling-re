# Contributing & Hardware Verification

Thank you for helping verify Dual-Mode integer scaling fixes on real monitors!

## Safety First
- **Never attach or commit proprietary firmware binaries (`.bin`, `.rom`, `.fw`).** Only share technical notes, register dumps, and scripts.
- **Always run read-only diagnostics first** (`-Mode status` or read-only handshakes/reads) before attempting any volatile write.
- **Always lock scripts to the exact EDID ID** of the target monitor in multi-monitor setups.
- **Document provenance clearly:** mark findings as **`Static RE`** (from firmware analysis only) or **`Live Verified`** (observed on physical hardware, noting exact firmware version, GPU, and cable/port).

## How to Submit a Verification Report
Open an issue using the **Hardware Verification Report** template (`.github/ISSUE_TEMPLATE/verification-report.md`) and include:
1. Monitor model, firmware version (from OSD), EDID ID, GPU model/driver, connection (`DP` / `HDMI`), and OS.
2. Full output of the **read-only** `-Mode status` command (or equivalent raw readback).
3. If you also tested `-Mode test` / `-Mode on`: visual result across **both left and right halves** of the screen and confirmation that switching modes / power cycling restores stock behavior.
   - **Macro photos are strongly encouraged:** please try to capture **both** the monitor's **native full resolution** (reference `2×2` blocks) and **half-resolution Dual-Mode with the fix enabled** using **Marat Tanalin's Dual-Mode test pattern** ([tanalin.com/_x/dual-mode-monitor-test/](https://tanalin.com/_x/dual-mode-monitor-test/)).

## Adding a New Monitor
1. Create `monitors/<brand-model>/` (lowercase, hyphenated, no spaces).
2. Add:
   - An integer scaling guide (`DUALMODE_INTEGER_SCALING_GUIDE.md` or similar) clearly stating `Static RE` vs `Live Verified`.
   - Optional firmware RE doc (`FIRMWARE_RE_<VER>.md`).
   - Optional standalone scripts following the two-script convention: `<prefix>_hsp_integer.ps1` (clean daily-use toggle) and `<prefix>_hsp_integer_diag.ps1` (verbose read-only diagnostics & register dumps), with strict EDID lock, handshake verification, and ratio/register interlocks before writing.
3. Add a row to the table in the root `README.md`.
4. Use **relative links only** (never local `file:///` paths).
