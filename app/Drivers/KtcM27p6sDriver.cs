using System;
using DualModeScaler.Core;

namespace DualModeScaler.Drivers
{
    /// <summary>
    /// KTC M27P6S (EDID: SKG27AE) — MediaTek MT9802 (MST9U6), Live Verified Dual-Pipe SC0 + SC1.
    /// </summary>
    public sealed class KtcM27p6sDriver : IMonitorFixDriver
    {
        private static readonly MstPipeDef[] VerifiedPipes = { Mst9u6Protocol.PipeSc0, Mst9u6Protocol.PipeSc1 };

        public MonitorDriverMetadata Metadata { get; } = new(
            Id: "ktc-m27p6s",
            DisplayName: "KTC M27P6S",
            EdidIds: new[] { "SKG27AE" },
            DualModeSpec: "4K 160 Hz / FHD 320 Hz",
            SocAndPipes: "MT9802 (SC0 + SC1)",
            Tier: DriverSupportTier.LiveVerified,
            Notes: "Verified dual-pipe 2×2 integer scaling fix.");

        public bool MatchesEdid(string edidId) =>
            string.Equals(edidId, "SKG27AE", StringComparison.OrdinalIgnoreCase);

        public FixOperationResult ReadStatus(IDisplayEndpoint endpoint, bool verboseDiag = false) =>
            Mst9u6Protocol.ExecuteVerifiedPipes(Metadata, VerifiedPipes, endpoint, "status", verboseDiag);

        public FixOperationResult ApplyInteger(IDisplayEndpoint endpoint, bool allowExperimental = false) =>
            Mst9u6Protocol.ExecuteVerifiedPipes(Metadata, VerifiedPipes, endpoint, "on", verboseDiag: false);

        public FixOperationResult RestoreStock(IDisplayEndpoint endpoint, bool allowExperimental = false) =>
            Mst9u6Protocol.ExecuteVerifiedPipes(Metadata, VerifiedPipes, endpoint, "off", verboseDiag: false);
    }
}
