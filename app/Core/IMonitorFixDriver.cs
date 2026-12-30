using System;
using System.Collections.Generic;

namespace DualModeScaler.Core
{
    public enum DriverSupportTier
    {
        LiveVerified,
        ExperimentalUniversal,
        Unsupported
    }

    public enum ScalingState
    {
        Unknown,
        IntegerNearestActive,
        BilinearStock,
        MixedOrUnexpected,
        NotInDualMode,
        HandshakeFailed,
        AdminRequired,
        IoError,
        Unsupported
    }

    public sealed record MonitorDriverMetadata(
        string Id,
        string DisplayName,
        string[] EdidIds,
        string DualModeSpec,
        string SocAndPipes,
        DriverSupportTier Tier,
        string Notes);

    public sealed record FixOperationResult(
        bool Success,
        ScalingState State,
        string DriverId,
        string OutputKey,
        string BackendName,
        string EdidId,
        string EdidSummary,
        string PipeSummary,
        string Message,
        string? DiagnosticLog = null,
        bool AdminRequired = false,
        bool LikelyCompatible = false);

    /// <summary>
    /// Implement this interface to add a new Dual-Mode monitor or scaler family via Pull Request.
    /// Register your driver in MonitorDriverRegistry.VerifiedDrivers (one line).
    /// </summary>
    public interface IMonitorFixDriver
    {
        MonitorDriverMetadata Metadata { get; }
        bool MatchesEdid(string edidId);
        FixOperationResult ReadStatus(IDisplayEndpoint endpoint, bool verboseDiag = false);
        FixOperationResult ApplyInteger(IDisplayEndpoint endpoint, bool allowExperimental = false);
        FixOperationResult RestoreStock(IDisplayEndpoint endpoint, bool allowExperimental = false);
    }
}
