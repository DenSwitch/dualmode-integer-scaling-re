using System.Collections.Generic;
using System.Linq;
using DualModeScaler.Drivers;

namespace DualModeScaler.Core
{
    /// <summary>
    /// Central registry of all monitor fix drivers.
    /// Contributors: add your new IMonitorFixDriver instance to VerifiedDrivers below (1 line).
    /// </summary>
    public static class MonitorDriverRegistry
    {
        public static readonly IMonitorFixDriver[] VerifiedDrivers =
        {
            new KtcM27p6sDriver(),
            new KtcM27p6Driver(),
            new TitanArmyP275mvPlusDriver(),
        };

        /// <summary>
        /// Universal / experimental scaler-family drivers for unlisted monitors.
        /// Contributors can register additional scaler scanners/fixes here (1 line).
        /// </summary>
        public static readonly IMonitorFixDriver[] UniversalDrivers =
        {
            new Mst9u6UniversalExperimentalDriver(),
        };

        public static IMonitorFixDriver? FindVerifiedDriver(string edidId)
        {
            if (string.IsNullOrWhiteSpace(edidId)) return null;
            return VerifiedDrivers.FirstOrDefault(d => d.MatchesEdid(edidId));
        }

        public static IMonitorFixDriver GetUniversalDriver(string? driverId)
        {
            if (!string.IsNullOrWhiteSpace(driverId))
            {
                var found = UniversalDrivers.FirstOrDefault(d =>
                    string.Equals(d.Metadata.Id, driverId, System.StringComparison.OrdinalIgnoreCase));
                if (found != null) return found;
            }
            return UniversalDrivers[0];
        }

        public static IReadOnlyList<MonitorDriverMetadata> GetAllSupportedMetadata() =>
            VerifiedDrivers.Select(d => d.Metadata).ToList();
    }
}
