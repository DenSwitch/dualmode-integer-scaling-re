using System;
using DualModeScaler.Core;

namespace DualModeScaler.Drivers
{
    /// <summary>
    /// KTC M27P6 (Non-S, EDID: SKG2774) — MediaTek MT9801 (MST9U6), Live Verified Single-Pipe SC0.
    /// </summary>
    public sealed class KtcM27p6Driver : IMonitorFixDriver
    {
        private static readonly MstPipeDef[] VerifiedPipes = { Mst9u6Protocol.PipeSc0 };

        public MonitorDriverMetadata Metadata { get; } = new(
            Id: "ktc-m27p6",
            DisplayName: "KTC M27P6",
            EdidIds: new[] { "SKG2774" },
            DualModeSpec: "4K 160 Hz / FHD 320 Hz",
            SocAndPipes: "MT9801 (SC0)",
            Tier: DriverSupportTier.LiveVerified,
            Notes: "Verified single-pipe 2×2 integer scaling fix.");

        public bool MatchesEdid(string edidId) =>
            string.Equals(edidId, "SKG2774", StringComparison.OrdinalIgnoreCase);

        public FixOperationResult ReadStatus(IDisplayEndpoint endpoint, bool verboseDiag = false) =>
            Mst9u6Protocol.ExecuteVerifiedPipes(Metadata, VerifiedPipes, endpoint, "status", verboseDiag);

        public FixOperationResult ApplyInteger(IDisplayEndpoint endpoint, bool allowExperimental = false) =>
            Mst9u6Protocol.ExecuteVerifiedPipes(Metadata, VerifiedPipes, endpoint, "on", verboseDiag: false);

        public FixOperationResult RestoreStock(IDisplayEndpoint endpoint, bool allowExperimental = false) =>
            Mst9u6Protocol.ExecuteVerifiedPipes(Metadata, VerifiedPipes, endpoint, "off", verboseDiag: false);
    }
}
