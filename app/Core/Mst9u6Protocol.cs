using System;
using System.Collections.Generic;
using System.Linq;
using System.Text;
using System.Threading;

namespace DualModeScaler.Core
{
    public sealed class MstPipeDef
    {
        public string Name { get; }
        public uint BaseRatioAddr { get; }
        public uint FilterAddr { get; }

        public MstPipeDef(string name, uint baseRatioAddr, uint filterAddr)
        {
            Name = name;
            BaseRatioAddr = baseRatioAddr;
            FilterAddr = filterAddr;
        }
    }

    public sealed class MstPipeSnapshot
    {
        public MstPipeDef Def { get; init; } = null!;
        public byte[] Raw { get; set; } = new byte[10];
        public uint Hsp { get; set; }
        public uint Vsp { get; set; }
        public byte FilterH { get; set; }
        public byte FilterV { get; set; }
        public bool IsActive2x { get; set; }
    }

    /// <summary>
    /// Shared MediaTek / MStar MST9U6 (MT9801 / MT9802) DDC_CMD 0xCC protocol helpers.
    /// Strictly volatile RIU reads (0xA8) and whitelisted SC_BK23_16 writes (0xA7: 0x00 / 0x03).
    /// </summary>
    public static class Mst9u6Protocol
    {
        public const uint EXPECTED_HSP_2X = 0x01080000;
        public const uint EXPECTED_VSP_1X = 0x00000000;

        public static readonly MstPipeDef PipeSc0 = new("SC0", 0x0014230E, 0x00142316);
        public static readonly MstPipeDef PipeSc1 = new("SC1", 0x0015230E, 0x00152316);
        public static readonly MstPipeDef PipeSc2 = new("SC2", 0x0024230E, 0x00242316);
        public static readonly MstPipeDef PipeSc3 = new("SC3", 0x0025230E, 0x00252316);
        public static readonly MstPipeDef[] AllMst9u6Pipes = { PipeSc0, PipeSc1, PipeSc2, PipeSc3 };

        public static bool VerifyHandshake(IDisplayEndpoint ep, int attempts, out string rawReply, out bool adminRequired)
        {
            rawReply = "(none)";
            adminRequired = false;
            byte[] rx = new byte[10];
            for (int a = 0; a < attempts; a++)
            {
                if (a > 0) Thread.Sleep(120);
                Array.Clear(rx, 0, rx.Length);
                int wrc = ep.DdcWriteRaw(new byte[] { 0xCC, 0xF1 });
                if (wrc != 0)
                {
                    if (wrc == DdcPacketHelper.IGCL_ADMIN_REQUIRED)
                    {
                        adminRequired = true;
                        rawReply = "IGCL_ADMIN_REQUIRED (0x40000006)";
                        return false;
                    }
                    rawReply = $"write_err=0x{wrc:X8}";
                    continue;
                }
                Thread.Sleep(80);
                if (!ep.DdcReadRaw(rx))
                {
                    rawReply = "read_err";
                    continue;
                }
                rawReply = DdcPacketHelper.HexBytes(rx, 8);
                if (rx[0] == 0x6E && rx[1] == 0x84 && rx[2] == 0xEF && rx[3] == 0xCD && rx[4] == 0xAB && rx[5] == 0x89)
                {
                    byte chk = (byte)(0x50 ^ rx[0] ^ rx[1] ^ rx[2] ^ rx[3] ^ rx[4] ^ rx[5]);
                    if (rx[6] == chk) return true;
                    rawReply += $" (bad_chk exp=0x{chk:X2})";
                }
            }
            return false;
        }

        public static string Read0xCcAscii(IDisplayEndpoint ep, byte subcmd)
        {
            byte[] rx = new byte[36];
            for (int a = 0; a < 2; a++)
            {
                if (a > 0) Thread.Sleep(120);
                Array.Clear(rx, 0, rx.Length);
                if (ep.DdcWriteRaw(new byte[] { 0xCC, subcmd }) != 0) continue;
                Thread.Sleep(80);
                if (!ep.DdcReadRaw(rx)) continue;
                if (rx[0] == 0x6E && (rx[1] & 0x80) != 0)
                {
                    int n = rx[1] & 0x7F;
                    if (n >= 1 && n + 3 <= rx.Length)
                    {
                        byte chk = (byte)(0x50 ^ rx[0] ^ rx[1]);
                        for (int i = 0; i < n; i++) chk ^= rx[2 + i];
                        bool chkOk = rx[2 + n] == chk;
                        int limit = chkOk ? n : Math.Min(n, 14);
                        var sb = new StringBuilder();
                        for (int i = 0; i < limit; i++)
                        {
                            byte c = rx[2 + i];
                            if (c == 0) break;
                            if (c >= 32 && c <= 126) sb.Append((char)c);
                            else if (!chkOk) break;
                            else sb.Append('.');
                        }
                        if (!chkOk && n > 14 && sb.Length > 0) sb.Append("...");
                        return sb.ToString();
                    }
                }
            }
            return "";
        }

        public static int ReadRiuByte(IDisplayEndpoint ep, uint addr, out bool adminRequired)
        {
            adminRequired = false;
            byte[] cmd = { 0xCC, 0xA8, (byte)(addr >> 24), (byte)(addr >> 16), (byte)(addr >> 8), (byte)(addr & 0xFF) };
            byte[] rx = new byte[8];
            int[] backoffs = { 0, 120, 160, 220, 300, 400 };
            int lastErr = -1;
            for (int a = 0; a < backoffs.Length; a++)
            {
                if (a == 3) VerifyHandshake(ep, 1, out _, out _);
                if (backoffs[a] > 0) Thread.Sleep(backoffs[a]);
                Array.Clear(rx, 0, rx.Length);
                int wrc = ep.DdcWriteRaw(cmd);
                if (wrc != 0)
                {
                    if (wrc == DdcPacketHelper.IGCL_ADMIN_REQUIRED) { adminRequired = true; return -10; }
                    lastErr = -1;
                    continue;
                }
                Thread.Sleep(80);
                if (!ep.DdcReadRaw(rx)) { lastErr = -2; continue; }
                if (rx[0] != 0x6E || rx[1] != 0x81) { lastErr = -3; continue; }
                byte chk = (byte)(0x50 ^ rx[0] ^ rx[1] ^ rx[2]);
                if (rx[3] != chk) { lastErr = -4; continue; }
                Thread.Sleep(25);
                return rx[2];
            }
            return lastErr;
        }

        public static bool TryReadBlock(IDisplayEndpoint ep, uint baseAddr, int len, out byte[] block, out string failDetail, out bool adminRequired)
        {
            block = new byte[len];
            failDetail = "";
            adminRequired = false;
            for (int i = 0; i < len; i++)
            {
                uint a = baseAddr + (uint)i;
                int b = ReadRiuByte(ep, a, out bool adm);
                if (adm) { adminRequired = true; failDetail = "AdminRequired"; return false; }
                if (b < 0) { failDetail = $"0x{a:X8} err={b}"; return false; }
                block[i] = (byte)b;
            }
            return true;
        }

        public static int SetFilterAndVerify(IDisplayEndpoint ep, uint filterAddr, byte val, out bool adminRequired)
        {
            adminRequired = false;
            if (val != 0x00 && val != 0x03)
                throw new ArgumentOutOfRangeException(nameof(val), "Only whitelisted SC_BK23_16 values 0x00 or 0x03 are permitted.");

            byte[] cmd = { 0xCC, 0xA7, (byte)(filterAddr >> 24), (byte)(filterAddr >> 16), (byte)(filterAddr >> 8), (byte)(filterAddr & 0xFF), val };
            int rb = -1;
            for (int a = 0; a < 3; a++)
            {
                if (a > 0) Thread.Sleep(120);
                int wrc = ep.DdcWriteRaw(cmd);
                if (wrc == DdcPacketHelper.IGCL_ADMIN_REQUIRED)
                {
                    adminRequired = true;
                    return -10;
                }
                Thread.Sleep(80);
                rb = ReadRiuByte(ep, filterAddr, out adminRequired);
                if (adminRequired) return -10;
                if (rb == val) return rb;
            }
            return rb;
        }

        public static uint LeU32(byte[] b, int off) =>
            (uint)(b[off] | (b[off + 1] << 8) | (b[off + 2] << 16) | (b[off + 3] << 24));

        public static bool ProbePipes(
            IDisplayEndpoint ep,
            MstPipeDef[] pipesToProbe,
            bool fullDump,
            out MstPipeSnapshot[] snapshots,
            out List<MstPipeSnapshot> activePipes,
            out string failDetail,
            out bool adminRequired)
        {
            snapshots = new MstPipeSnapshot[pipesToProbe.Length];
            activePipes = new List<MstPipeSnapshot>();
            failDetail = "";
            adminRequired = false;
            Thread.Sleep(20);

            for (int i = 0; i < pipesToProbe.Length; i++)
            {
                var def = pipesToProbe[i];
                var snap = new MstPipeSnapshot { Def = def };
                snapshots[i] = snap;

                if (!fullDump && i > 0)
                {
                    // Fast 1-byte pre-check on secondary pipes (BK23_11 == 0x01 only on active 2x pipes)
                    int hspHi = ReadRiuByte(ep, def.BaseRatioAddr + 3, out adminRequired);
                    if (adminRequired) { failDetail = "AdminRequired"; return false; }
                    if (hspHi < 0) { failDetail = $"{def.Name} @ 0x{def.BaseRatioAddr + 3:X8} err={hspHi}"; return false; }
                    if (hspHi != 0x01)
                    {
                        snap.IsActive2x = false;
                        continue;
                    }
                }

                if (!TryReadBlock(ep, def.BaseRatioAddr, 10, out byte[] blk, out string blkErr, out adminRequired))
                {
                    failDetail = $"{def.Name} @ {blkErr}";
                    return false;
                }

                snap.Raw = blk;
                snap.Hsp = LeU32(blk, 0);
                snap.Vsp = LeU32(blk, 4);
                snap.FilterH = blk[8];
                snap.FilterV = blk[9];
                snap.IsActive2x = snap.Hsp == EXPECTED_HSP_2X && snap.Vsp == EXPECTED_VSP_1X;
                if (snap.IsActive2x) activePipes.Add(snap);
            }
            return true;
        }

        public static string BuildDiagnosticDump(IDisplayEndpoint ep, string hsRaw, string v3a, string v36, MstPipeSnapshot[] pipes, bool extended)
        {
            var sb = new StringBuilder();
            sb.AppendLine($"Display  : {ep.EdidSummary}");
            sb.AppendLine($"Backend  : {ep.BackendName} [{ep.OutputKey}]");
            sb.AppendLine($"0xCC 0xF1: PASS [{hsRaw}]");
            if (!string.IsNullOrEmpty(v3a)) sb.AppendLine($"0xCC 0x3A: \"{v3a}\"");
            if (!string.IsNullOrEmpty(v36)) sb.AppendLine($"0xCC 0x36: \"{v36}\"");
            foreach (var p in pipes)
            {
                sb.AppendLine($"{p.Def.Name} 0x{p.Def.BaseRatioAddr:X8}..17: [{DdcPacketHelper.HexBytes(p.Raw, 10)}] {(p.IsActive2x ? "<-- ACTIVE 2x HSP" : "(idle)")}");
                sb.AppendLine($"    HSP=0x{p.Hsp:X8} VSP=0x{p.Vsp:X8} BK23_16=0x{p.FilterH:X2} BK23_17=0x{p.FilterV:X2}");
            }
            if (extended)
            {
                if (TryReadBlock(ep, 0x00142318, 16, out byte[] ext1, out _, out _))
                    sb.AppendLine($"SC0 BK23_18..27 : [{DdcPacketHelper.HexBytes(ext1, 16)}]");
                if (TryReadBlock(ep, 0x0014234E, 11, out byte[] ext2, out _, out _))
                    sb.AppendLine($"SC0 BK23_4E..58 : [{DdcPacketHelper.HexBytes(ext2, 11)}] BK23_56=0x{ext2[8]:X2}");
                if (TryReadBlock(ep, 0x0014810E, 11, out byte[] ext3, out _, out _))
                    sb.AppendLine($"SC0 BK81_0E..18 : [{DdcPacketHelper.HexBytes(ext3, 11)}] BK81_16=0x{ext3[8]:X2}");
            }
            return sb.ToString().TrimEnd();
        }

        /// <summary>
        /// Shared execution helper for verified MST9U6 drivers with fixed verified pipe sets.
        /// </summary>
        public static FixOperationResult ExecuteVerifiedPipes(
            MonitorDriverMetadata meta,
            MstPipeDef[] verifiedPipes,
            IDisplayEndpoint ep,
            string action, // "status" | "on" | "off"
            bool verboseDiag)
        {
            if (!VerifyHandshake(ep, 4, out string hsRaw, out bool admReq))
            {
                return new FixOperationResult(
                    false,
                    admReq ? ScalingState.AdminRequired : ScalingState.HandshakeFailed,
                    meta.Id, ep.OutputKey, ep.BackendName, ep.EdidId, ep.EdidSummary, "",
                    admReq
                        ? "Intel IGCL requires Administrator rights for raw I2C."
                        : $"MStar 0xCC 0xF1 handshake failed ({hsRaw}). Check DDC/CI = On in OSD.",
                    DiagnosticLog: $"Display: {ep.EdidSummary}\nBackend: {ep.BackendName} [{ep.OutputKey}]\n0xCC 0xF1: FAIL ({hsRaw})",
                    AdminRequired: admReq);
            }

            string v3a = verboseDiag ? Read0xCcAscii(ep, 0x3A) : "";
            string v36 = verboseDiag ? Read0xCcAscii(ep, 0x36) : "";

            MstPipeDef[] toProbe = verboseDiag ? AllMst9u6Pipes : verifiedPipes;
            if (!ProbePipes(ep, toProbe, fullDump: true, out var snaps, out var active, out string failDetail, out admReq))
            {
                return new FixOperationResult(
                    false,
                    admReq ? ScalingState.AdminRequired : ScalingState.IoError,
                    meta.Id, ep.OutputKey, ep.BackendName, ep.EdidId, ep.EdidSummary, "",
                    admReq ? "Intel IGCL requires Administrator rights." : $"RIU read failed ({failDetail}).",
                    AdminRequired: admReq);
            }

            // Restrict write targets strictly to the verified pipe set for this model
            var verifiedNames = new HashSet<string>(verifiedPipes.Select(p => p.Name));
            var targetSnaps = snaps.Where(s => verifiedNames.Contains(s.Def.Name)).ToList();

            string? diagLog = verboseDiag ? BuildDiagnosticDump(ep, hsRaw, v3a, v36, snaps, extended: action == "status") : null;

            bool allVerifiedActive = targetSnaps.Count == verifiedPipes.Length &&
                                     targetSnaps.All(s => s.IsActive2x) &&
                                     targetSnaps[0].FilterV == 0x00;

            string pipeSummary = string.Join(" ", targetSnaps.Select(s => $"{s.Def.Name}=0x{s.FilterH:X2}"));

            if (!allVerifiedActive)
            {
                return new FixOperationResult(
                    action == "status",
                    ScalingState.NotInDualMode,
                    meta.Id, ep.OutputKey, ep.BackendName, ep.EdidId, ep.EdidSummary, pipeSummary,
                    $"Not in Dual-Mode (SC0 HSP=0x{targetSnaps[0].Hsp:X8}, VSP=0x{targetSnaps[0].Vsp:X8}). Switch monitor to Dual-Mode first.",
                    DiagnosticLog: diagLog);
            }

            bool allKnown = targetSnaps.All(s => s.FilterH == 0x00 || s.FilterH == 0x03);
            bool allInt = targetSnaps.All(s => s.FilterH == 0x00);
            bool allStock = targetSnaps.All(s => s.FilterH == 0x03);

            if (action == "status")
            {
                var st = allInt ? ScalingState.IntegerNearestActive
                    : allStock ? ScalingState.BilinearStock
                    : ScalingState.MixedOrUnexpected;
                string msg = st switch
                {
                    ScalingState.IntegerNearestActive => $"Crisp 2×2 Integer Scaling ACTIVE ({pipeSummary})",
                    ScalingState.BilinearStock => $"Stock Bilinear filter ({pipeSummary})",
                    _ => $"Mixed/unexpected filter state ({pipeSummary})"
                };
                return new FixOperationResult(true, st, meta.Id, ep.OutputKey, ep.BackendName, ep.EdidId, ep.EdidSummary, pipeSummary, msg, diagLog, LikelyCompatible: allKnown);
            }

            if (!allKnown)
            {
                return new FixOperationResult(
                    false, ScalingState.MixedOrUnexpected,
                    meta.Id, ep.OutputKey, ep.BackendName, ep.EdidId, ep.EdidSummary, pipeSummary,
                    $"Refused (safe interlock): unexpected initial SC_BK23_16 ({pipeSummary}).",
                    diagLog);
            }

            byte targetVal = action == "on" ? (byte)0x00 : (byte)0x03;
            var rbParts = new List<string>();
            bool allOk = true;
            foreach (var s in targetSnaps)
            {
                int rb = SetFilterAndVerify(ep, s.Def.FilterAddr, targetVal, out admReq);
                if (admReq)
                {
                    return new FixOperationResult(false, ScalingState.AdminRequired, meta.Id, ep.OutputKey, ep.BackendName, ep.EdidId, ep.EdidSummary, pipeSummary,
                        "Intel IGCL requires Administrator rights to write raw I2C.", diagLog, AdminRequired: true);
                }
                if (rb != targetVal) allOk = false;
                rbParts.Add($"{s.Def.Name}={(rb >= 0 ? $"0x{rb:X2}" : $"ERR({rb})")}");
            }

            string rbSummary = string.Join(" ", rbParts);
            var finalState = allOk
                ? (targetVal == 0x00 ? ScalingState.IntegerNearestActive : ScalingState.BilinearStock)
                : ScalingState.IoError;

            return new FixOperationResult(
                allOk,
                finalState,
                meta.Id, ep.OutputKey, ep.BackendName, ep.EdidId, ep.EdidSummary, rbSummary,
                allOk
                    ? (targetVal == 0x00
                        ? $"Crisp 2×2 Integer Scaling enabled ({rbSummary})"
                        : $"Restored Stock Bilinear ({rbSummary})")
                    : $"Write/readback mismatch ({rbSummary})",
                diagLog);
        }
    }
}
