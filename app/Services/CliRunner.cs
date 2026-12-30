using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text.Json;
using System.Threading;
using DualModeScaler.Core;

namespace DualModeScaler.Services
{
    /// <summary>
    /// Built-in CLI + Intel IGCL elevated UAC helper inside the same DualModeScaler.exe.
    /// </summary>
    public static class CliRunner
    {
        [DllImport("kernel32.dll")]
        private static extern bool AttachConsole(int dwProcessId);

        [DllImport("kernel32.dll")]
        private static extern bool FreeConsole();

        private const int ATTACH_PARENT_PROCESS = -1;

        public static bool IsCliInvocation(string[] args)
        {
            if (args.Length == 0) return false;
            // --tray starts the GUI hidden in the system tray, not CLI
            if (args.Length == 1 && args[0].Equals("--tray", StringComparison.OrdinalIgnoreCase)) return false;
            return true;
        }

        public static int Run(string[] args)
        {
            bool attached = AttachConsole(ATTACH_PARENT_PROCESS);
            try
            {
                return RunCore(args);
            }
            finally
            {
                if (attached) FreeConsole();
            }
        }

        private static int RunCore(string[] args)
        {
            string mode = "status";
            string? outputFilter = null;
            string? edidFilter = null;
            string? driverId = null;
            string? outFile = null;
            bool applyAll = false;
            bool experimental = false;
            bool wantJson = false;
            bool verbose = false;

            for (int i = 0; i < args.Length; i++)
            {
                string a = args[i].ToLowerInvariant();
                switch (a)
                {
                    case "-h":
                    case "--help":
                    case "/?":
                        PrintHelp();
                        return 0;
                    case "--list":
                        mode = "list";
                        break;
                    case "--status":
                        mode = "status";
                        break;
                    case "--on":
                        mode = "on";
                        break;
                    case "--off":
                        mode = "off";
                        break;
                    case "--test":
                        mode = "test";
                        break;
                    case "--scan":
                        mode = "scan";
                        break;
                    case "--all":
                        applyAll = true;
                        break;
                    case "--experimental":
                        experimental = true;
                        break;
                    case "--json":
                    case "-j":
                        wantJson = true;
                        break;
                    case "--verbose":
                    case "-v":
                        verbose = true;
                        break;
                    case "--output":
                        if (i + 1 < args.Length) outputFilter = args[++i];
                        break;
                    case "--edid":
                        if (i + 1 < args.Length) edidFilter = args[++i];
                        break;
                    case "--driver":
                        if (i + 1 < args.Length) driverId = args[++i];
                        break;
                    case "--out":
                        if (i + 1 < args.Length) outFile = args[++i];
                        break;
                }
            }

            using var session = RawI2cSession.Open();
            var endpoints = session.Endpoints;

            void WriteOut(string text)
            {
                if (!string.IsNullOrWhiteSpace(outFile))
                    File.WriteAllText(outFile, text);
                else
                    Console.WriteLine(text);
            }

            if (mode == "list")
            {
                var items = endpoints.Select(ep =>
                {
                    var drv = MonitorDriverRegistry.FindVerifiedDriver(ep.EdidId);
                    return new
                    {
                        outputKey = ep.OutputKey,
                        backend = ep.BackendName,
                        edidId = ep.EdidId,
                        edidName = ep.EdidName,
                        edidSerial = ep.EdidSerial,
                        edidSummary = ep.EdidSummary,
                        verified = drv != null,
                        driverId = drv?.Metadata.Id,
                        driverName = drv?.Metadata.DisplayName
                    };
                }).ToList();

                if (wantJson)
                {
                    WriteOut(JsonSerializer.Serialize(new { displays = items, providers = session.ProviderNotes }));
                }
                else
                {
                    Console.WriteLine("Connected Displays:");
                    foreach (var it in items)
                    {
                        string badge = it.verified ? $"[Verified: {it.driverName}]" : "[Unsupported / Experimental Scan]";
                        Console.WriteLine($"  {it.outputKey}  |  {it.edidSummary}  {badge}");
                    }
                }
                return 0;
            }

            if (mode == "scan")
            {
                var results = new List<FixOperationResult>();
                var univDrv = MonitorDriverRegistry.GetUniversalDriver(driverId);
                foreach (var ep in endpoints)
                {
                    var drv = MonitorDriverRegistry.FindVerifiedDriver(ep.EdidId) ?? univDrv;
                    results.Add(drv.ReadStatus(ep, verboseDiag: true));
                }
                if (wantJson)
                {
                    WriteOut(JsonSerializer.Serialize(results));
                }
                else
                {
                    foreach (var r in results)
                    {
                        Console.WriteLine($"\n[{r.OutputKey}] {r.EdidSummary} ({r.DriverId})");
                        Console.WriteLine($"  State  : {r.State} — {r.Message}");
                        if (!string.IsNullOrWhiteSpace(r.DiagnosticLog))
                            Console.WriteLine(r.DiagnosticLog);
                    }
                }
                return 0;
            }

            // Filter target endpoints
            IEnumerable<IDisplayEndpoint> q = endpoints;
            if (!string.IsNullOrWhiteSpace(outputFilter))
                q = q.Where(e => e.OutputKey.Equals(outputFilter, StringComparison.OrdinalIgnoreCase));
            if (!string.IsNullOrWhiteSpace(edidFilter))
                q = q.Where(e => e.EdidId.Equals(edidFilter, StringComparison.OrdinalIgnoreCase));

            var matched = q.ToList();
            if (string.IsNullOrWhiteSpace(outputFilter) && string.IsNullOrWhiteSpace(edidFilter))
                matched = matched.Where(e => MonitorDriverRegistry.FindVerifiedDriver(e.EdidId) != null).ToList();

            if (matched.Count == 0)
            {
                var emptyRes = new FixOperationResult(false, ScalingState.Unsupported, "none", outputFilter ?? "", "", edidFilter ?? "", "", "", "No matching display found.");
                WriteOut(wantJson ? JsonSerializer.Serialize(new[] { emptyRes }) : emptyRes.Message);
                return 1;
            }

            if (matched.Count > 1 && !applyAll)
            {
                string msg = $"Multiple displays matched ({matched.Count}). Pass --output <key> or --all.";
                WriteOut(wantJson ? JsonSerializer.Serialize(new { error = msg }) : msg);
                return 1;
            }

            var opResults = new List<FixOperationResult>();
            var universalDrv = MonitorDriverRegistry.GetUniversalDriver(driverId);
            foreach (var ep in matched)
            {
                var verifiedDrv = MonitorDriverRegistry.FindVerifiedDriver(ep.EdidId);
                IMonitorFixDriver drv = verifiedDrv ?? universalDrv;

                FixOperationResult res;
                if (mode == "status")
                {
                    res = drv.ReadStatus(ep, verboseDiag: verbose);
                }
                else if (mode == "on")
                {
                    res = drv.ApplyInteger(ep, allowExperimental: experimental);
                }
                else if (mode == "off")
                {
                    res = drv.RestoreStock(ep, allowExperimental: experimental);
                }
                else // test (7s volatile preview with auto-restore)
                {
                    res = drv.ApplyInteger(ep, allowExperimental: experimental);
                    if (res.Success)
                    {
                        if (!wantJson) Console.WriteLine($"Preview active ({res.PipeSummary}) for 7 seconds...");
                        Thread.Sleep(7000);
                        res = drv.RestoreStock(ep, allowExperimental: experimental);
                    }
                }
                opResults.Add(res);
            }

            if (wantJson)
            {
                WriteOut(JsonSerializer.Serialize(opResults));
            }
            else
            {
                foreach (var r in opResults)
                {
                    Console.WriteLine($"[{r.OutputKey}] {r.EdidId}: {r.Message}");
                    if (verbose && !string.IsNullOrWhiteSpace(r.DiagnosticLog))
                        Console.WriteLine(r.DiagnosticLog);
                }
            }

            return opResults.All(r => r.Success || (applyAll && r.State == ScalingState.NotInDualMode)) ? 0 : 1;
        }

        private static void PrintHelp()
        {
            Console.WriteLine("Dual-Mode Integer Scaler — GUI & CLI Utility");
            Console.WriteLine("Usage: DualModeScaler.exe [options]");
            Console.WriteLine("  (no args)              Launch GUI");
            Console.WriteLine("  --tray                 Launch minimized to system tray");
            Console.WriteLine("  --list [--json]        List all connected displays and support tier");
            Console.WriteLine("  --status [--verbose]   Read-only status check");
            Console.WriteLine("  --on                   Enable Crisp 2x2 Integer Scaling (volatile)");
            Console.WriteLine("  --off                  Restore Stock Bilinear filter");
            Console.WriteLine("  --test                 7-second volatile preview with auto-restore");
            Console.WriteLine("  --scan [--json]        Read-only universal scaler scan across all displays");
            Console.WriteLine("  --driver <id>          Select universal driver for unlisted displays");
            Console.WriteLine("  --output <key>         Target specific output (e.g. nvapi:gpu0/out1)");
            Console.WriteLine("  --edid <id>            Target specific EDID ID (e.g. SKG27AE)");
            Console.WriteLine("  --all                  Apply to all active Dual-Mode displays");
            Console.WriteLine("  --experimental         Allow Universal MST9U6 writes on unlisted displays");
            Console.WriteLine("  --json [--out <file>]  Output JSON (stdout or file)");
        }
    }
}
