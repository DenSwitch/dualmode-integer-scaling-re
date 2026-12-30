# Adding a New Monitor via Pull Request

**Dual-Mode Integer Scaler** separates the GPU I2C transport, UI, system tray, CLI, and monitor drivers so adding a new monitor (whether MediaTek/MStar, Realtek, Novatek, or any other scaler) requires **one driver file + one registration line**.

## Quick Steps

1. **Create a new driver class** in `app/Drivers/<BrandModel>Driver.cs` implementing `IMonitorFixDriver` (see [`Core/IMonitorFixDriver.cs`](Core/IMonitorFixDriver.cs)):
   - **MediaTek / MStar `MST9U6` (`MT9801` / `MT9802`):** reuse `Mst9u6Protocol.ExecuteVerifiedPipes(...)` with your hardware-verified pipe array (e.g., `{ PipeSc0 }` for single-pipe or `{ PipeSc0, PipeSc1 }` for dual-pipe). See [`Drivers/KtcM27p6Driver.cs`](Drivers/KtcM27p6Driver.cs) (~30 lines total!).
   - **Other scalers (Realtek `RTD2739`, MediaTek `MT9811`, etc.):** use `endpoint.DdcWriteRaw(...)` and `endpoint.DdcReadRaw(...)` directly inside your driver — all 3 GPU backends (`NVIDIA NVAPI`, `AMD ADL2`, `Intel IGCL`) and cross-process mutex locking (`Local\KtcMonitorDdcciMutex`) are handled automatically.

2. **Register the driver** with one line in [`Core/MonitorDriverRegistry.cs`](Core/MonitorDriverRegistry.cs):
   - For a **hardware-verified monitor model**, add it to `VerifiedDrivers`.
   - For a **new universal / scaler-family scanner** (e.g. Realtek `RTD2739` or MediaTek `MT9811`), add it to `UniversalDrivers` — it will automatically appear in the driver dropdowns on both `Universal Scans` and `Scaling Control` (Experimental mode).
   ```csharp
   public static readonly IMonitorFixDriver[] VerifiedDrivers =
   {
       new KtcM27p6sDriver(),
       new KtcM27p6Driver(),
       new TitanArmyP275mvPlusDriver(),
       new YourNewMonitorDriver(), // <-- add here
   };
   ```

3. **Safety Requirements (strictly enforced for PRs):**
   - **Volatile RAM writes only** — never transmit SPI flash, EEPROM/NVRAM, OTA, or factory-mode commands (`0xDD`, `0x82` SET, `0x7B` SET, etc.).
   - **Strict read-only interlocks before any write** — verify handshake, Dual-Mode active ratio/resolution, and expected stock filter byte before writing, then verify readback.
   - **Live hardware verification required** — attach a Verification Report (from `Universal Scan → Copy GitHub Verification Report` or a `.ps1` diagnostic script) plus left/right sharpness confirmation in your PR.
   - **Intel IGCL propagation:** if `endpoint.DdcWriteRaw(...)` returns `DdcPacketHelper.IGCL_ADMIN_REQUIRED` (`0x40000006`), return `FixOperationResult(..., State: ScalingState.AdminRequired, AdminRequired: true)` so the GUI automatically handles on-demand UAC elevation.

4. **Build & Test:**
   ```powershell
   powershell -ExecutionPolicy Bypass -File .\app\build.ps1
   ```
