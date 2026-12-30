using System;
using DualModeScaler.Core;

namespace DualModeScaler.Drivers
{
    /// <summary>
    /// Titan Army P275MV Plus (EDID: LHC907D) — MediaTek MT9802 (MST9U6), Live Verified Single-Pipe SC0.
    /// </summary>
    public sealed class TitanArmyP275mvPlusDriver : IMonitorFixDriver
    {
        private static readonly MstPipeDef[] VerifiedPipes = { Mst9u6Protocol.PipeSc0 };

        public MonitorDriverMetadata Metadata { get; } = new(
            Id: "titan-army-p275mv-plus",
            DisplayName: "Titan Army P275MV Plus",
            EdidIds: new[] { "LHC907D" },
            DualModeSpec: "4K 160 Hz / FHD 320 Hz",
            SocAndPipes: "MT9802 (SC0)",
            Tier: DriverSupportTier.LiveVerified,
            Notes: "Verified single-pipe 2×2 integer scaling fix.");

        public bool MatchesEdid(string edidId) =>
            string.Equals(edidId, "LHC907D", StringComparison.OrdinalIgnoreCase);

        public FixOperationResult ReadStatus(IDisplayEndpoint endpoint, bool verboseDiag = false) =>
            Mst9u6Protocol.ExecuteVerifiedPipes(Metadata, VerifiedPipes, endpoint, "status", verboseDiag);

        public FixOperationResult ApplyInteger(IDisplayEndpoint endpoint, bool allowExperimental = false) =>
            Mst9u6Protocol.ExecuteVerifiedPipes(Metadata, VerifiedPipes, endpoint, "on", verboseDiag: false);

        public FixOperationResult RestoreStock(IDisplayEndpoint endpoint, bool allowExperimental = false) =>
            Mst9u6Protocol.ExecuteVerifiedPipes(Metadata, VerifiedPipes, endpoint, "off", verboseDiag: false);
    }
}
