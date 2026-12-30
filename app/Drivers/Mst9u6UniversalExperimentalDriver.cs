using System;
using System.Collections.Generic;
using System.Linq;
using DualModeScaler.Core;

namespace DualModeScaler.Drivers
{
    /// <summary>
    /// Universal Experimental MediaTek/MStar MST9U6 (MT9801 / MT9802) Driver.
    /// Ports mst9u6_dualmode_integer.ps1 with its strict 5-layer safety interlock:
    /// 1. Explicit Experimental opt-in required for any write on unlisted EDIDs.
    /// 2. Checksummed 0xCC 0xF1 handshake.
    /// 3. SC0 Hybrid Dual-Mode ratio lock (HSP=0x01080000, VSP=0x00000000, BK23_17=0x00).
    /// 4. Known filter value lock (active pipes must be 0x03 or 0x00).
    /// 5. Active-pipe auto-selection across {SC0, SC1, SC2, SC3}.
    /// </summary>
    public sealed class Mst9u6UniversalExperimentalDriver : IMonitorFixDriver
    {
        public MonitorDriverMetadata Metadata { get; } = new(
            Id: "mst9u6-universal-experimental",
            DisplayName: "MediaTek MST9U6 (MT9801 / MT9802)",
            EdidIds: Array.Empty<string>(),
            DualModeSpec: "Hybrid 2× Dual-Mode",
            SocAndPipes: "MT9801 / MT9802 (Auto-detect SC0..SC3)",
            Tier: DriverSupportTier.ExperimentalUniversal,
            Notes: "Read-only scan checks for open MediaTek DDC_CMD 0xCC and active 2× pipes. Safe on any display.");

        public bool MatchesEdid(string edidId) => false; // Fallback / explicit experimental scanner only

        public FixOperationResult ReadStatus(IDisplayEndpoint endpoint, bool verboseDiag = false) =>
            ExecuteUniversal(endpoint, "status", allowExperimental: true, verboseDiag: verboseDiag);

        public FixOperationResult ApplyInteger(IDisplayEndpoint endpoint, bool allowExperimental = false) =>
            ExecuteUniversal(endpoint, "on", allowExperimental, verboseDiag: false);

        public FixOperationResult RestoreStock(IDisplayEndpoint endpoint, bool allowExperimental = false) =>
            ExecuteUniversal(endpoint, "off", allowExperimental, verboseDiag: false);

        private FixOperationResult ExecuteUniversal(IDisplayEndpoint ep, string action, bool allowExperimental, bool verboseDiag)
        {
            if (action != "status" && !allowExperimental)
            {
                return new FixOperationResult(
                    false, ScalingState.Unsupported,
                    Metadata.Id, ep.OutputKey, ep.BackendName, ep.EdidId, ep.EdidSummary, "",
                    "Refused (SAFE): unlisted monitor. Enable Experimental Universal MST9U6 Mode after running a Read-Only Scan.");
            }

            if (!Mst9u6Protocol.VerifyHandshake(ep, action == "status" ? 2 : 4, out string hsRaw, out bool admReq))
            {
                return new FixOperationResult(
                    false,
                    admReq ? ScalingState.AdminRequired : ScalingState.HandshakeFailed,
                    Metadata.Id, ep.OutputKey, ep.BackendName, ep.EdidId, ep.EdidSummary, "",
                    admReq
                        ? "Intel IGCL requires Administrator rights for raw I2C."
                        : $"Not MediaTek/MStar or 0xCC closed (raw: {hsRaw}).",
                    DiagnosticLog: $"Display  : {ep.EdidSummary}\nBackend  : {ep.BackendName} [{ep.OutputKey}]\n0xCC 0xF1: NOT MStar/MediaTek or 0xCC closed (raw: {hsRaw})",
                    AdminRequired: admReq);
            }

            string v3a = Mst9u6Protocol.Read0xCcAscii(ep, 0x3A);
            string v36 = Mst9u6Protocol.Read0xCcAscii(ep, 0x36);

            if (!Mst9u6Protocol.ProbePipes(ep, Mst9u6Protocol.AllMst9u6Pipes, fullDump: verboseDiag || action == "status",
                out var snaps, out var activePipes, out string failDetail, out admReq))
            {
                return new FixOperationResult(
                    false,
                    admReq ? ScalingState.AdminRequired : ScalingState.IoError,
                    Metadata.Id, ep.OutputKey, ep.BackendName, ep.EdidId, ep.EdidSummary, "",
                    admReq ? "Intel IGCL requires Administrator rights." : $"RIU probe failed ({failDetail}).",
                    AdminRequired: admReq);
            }

            string diag = Mst9u6Protocol.BuildDiagnosticDump(ep, hsRaw, v3a, v36, snaps, extended: verboseDiag && action == "status");
            bool sc0Ok2x = snaps[0].IsActive2x && snaps[0].FilterV == 0x00;
            bool allKnown = activePipes.Count > 0 && activePipes.All(p => p.FilterH == 0x00 || p.FilterH == 0x03);
            bool allInt = activePipes.Count > 0 && activePipes.All(p => p.FilterH == 0x00);
            bool allStock = activePipes.Count > 0 && activePipes.All(p => p.FilterH == 0x03);
            string pipeSummary = activePipes.Count > 0
                ? string.Join(" ", activePipes.Select(p => $"{p.Def.Name}=0x{p.FilterH:X2}"))
                : $"SC0=0x{snaps[0].FilterH:X2}";

            if (action == "status")
            {
                if (!sc0Ok2x)
                {
                    return new FixOperationResult(
                        true, ScalingState.NotInDualMode,
                        Metadata.Id, ep.OutputKey, ep.BackendName, ep.EdidId, ep.EdidSummary, pipeSummary,
                        "Open MediaTek 0xCC detected, but not currently in 2× Dual-Mode.",
                        diag, LikelyCompatible: false);
                }
                if (!allKnown)
                {
                    return new FixOperationResult(
                        true, ScalingState.MixedOrUnexpected,
                        Metadata.Id, ep.OutputKey, ep.BackendName, ep.EdidId, ep.EdidSummary, pipeSummary,
                        $"Open 0xCC in 2× mode, but unexpected filter byte(s): {pipeSummary}.",
                        diag, LikelyCompatible: false);
                }

                var st = allInt ? ScalingState.IntegerNearestActive
                    : allStock ? ScalingState.BilinearStock
                    : ScalingState.MixedOrUnexpected;
                string verdict = allInt
                    ? $"LIKELY COMPATIBLE — Crisp 2×2 ACTIVE ({pipeSummary})"
                    : $"LIKELY COMPATIBLE — Unlisted MST9U6 in 2× Dual-Mode ({pipeSummary})";
                return new FixOperationResult(true, st, Metadata.Id, ep.OutputKey, ep.BackendName, ep.EdidId, ep.EdidSummary, pipeSummary, verdict, diag, LikelyCompatible: true);
            }

            if (!sc0Ok2x)
            {
                return new FixOperationResult(
                    false, ScalingState.NotInDualMode,
                    Metadata.Id, ep.OutputKey, ep.BackendName, ep.EdidId, ep.EdidSummary, pipeSummary,
                    "Refused (SAFE): switch monitor to Dual-Mode first (SC0 HSP=0x01080000, VSP=0x00000000, BK23_17=0x00).",
                    diag);
            }
            if (!allKnown)
            {
                return new FixOperationResult(
                    false, ScalingState.MixedOrUnexpected,
                    Metadata.Id, ep.OutputKey, ep.BackendName, ep.EdidId, ep.EdidSummary, pipeSummary,
                    $"Refused (SAFE): unexpected SC_BK23_16 ({pipeSummary}).",
                    diag);
            }

            byte targetVal = action == "on" ? (byte)0x00 : (byte)0x03;
            var rbParts = new List<string>();
            bool allOk = true;
            foreach (var p in activePipes)
            {
                int rb = Mst9u6Protocol.SetFilterAndVerify(ep, p.Def.FilterAddr, targetVal, out admReq);
                if (admReq)
                {
                    return new FixOperationResult(false, ScalingState.AdminRequired, Metadata.Id, ep.OutputKey, ep.BackendName, ep.EdidId, ep.EdidSummary, pipeSummary,
                        "Intel IGCL requires Administrator rights to write raw I2C.", diag, AdminRequired: true);
                }
                if (rb != targetVal) allOk = false;
                rbParts.Add($"{p.Def.Name}={(rb >= 0 ? $"0x{rb:X2}" : $"ERR({rb})")}");
            }

            string rbSummary = string.Join(" ", rbParts);
            var finalState = allOk
                ? (targetVal == 0x00 ? ScalingState.IntegerNearestActive : ScalingState.BilinearStock)
                : ScalingState.IoError;

            return new FixOperationResult(
                allOk, finalState,
                Metadata.Id, ep.OutputKey, ep.BackendName, ep.EdidId, ep.EdidSummary, rbSummary,
                allOk
                    ? (targetVal == 0x00
                        ? $"[Experimental] Enabled 0x00 on {activePipes.Count} pipe(s): {rbSummary}"
                        : $"[Experimental] Restored 0x03 on {activePipes.Count} pipe(s): {rbSummary}")
                    : $"[Experimental] Readback mismatch: {rbSummary}",
                diag, LikelyCompatible: true);
        }
    }
}
