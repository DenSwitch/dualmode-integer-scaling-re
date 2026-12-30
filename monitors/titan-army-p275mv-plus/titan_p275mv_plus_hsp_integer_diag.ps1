param(
    [ValidateSet("status", "test", "on", "off")]
    [string]$Mode = "status",
    [string]$EdidId = "",
    [string]$Output = "",
    [switch]$All
)

# ============================================================================
# Titan Army P275MV Plus (MT9802 / MST9U6, EDID: LHC907D)
# Dual-Mode 1920x1080 @ 320 Hz Integer Scaling — Diagnostic Build v3
# (NVIDIA NVAPI + AMD ADL2 + Intel IGCL)
#
# Safety:
# - Strictly EDID-locked to LHC907D (or explicit -EdidId). Never touches other monitors.
# - Volatile RAM override ONLY (SC_BK23_16 on active 2x pipes: 0x03 -> 0x00).
# - Supports multiple identical displays via -Output <key> or -All.
#
# Usage:
#   powershell -ExecutionPolicy Bypass -File .\titan_p275mv_plus_hsp_integer_diag.ps1 -Mode status
#   powershell -ExecutionPolicy Bypass -File .\titan_p275mv_plus_hsp_integer_diag.ps1 -Mode test
#   powershell -ExecutionPolicy Bypass -File .\titan_p275mv_plus_hsp_integer_diag.ps1 -Mode status -Output <output_key>
#   powershell -ExecutionPolicy Bypass -File .\titan_p275mv_plus_hsp_integer_diag.ps1 -Mode status -All
#   (When multiple identical monitors are connected, running without -Output prints each monitor's <output_key>.)
# (Intel GPUs require running PowerShell as Administrator.)
# ============================================================================

$code = @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public interface ITitanDiagEndpoint
{
    string BackendName { get; }
    string OutputKey { get; }
    string EdidId { get; }
    string EdidSummary { get; }
    int DdcWriteRaw(byte[] payload);
    bool DdcReadRaw(byte[] rx);
}

public interface ITitanDiagProvider : IDisposable
{
    string VendorName { get; }
    string DiagLog { get; }
    List<ITitanDiagEndpoint> EnumerateDisplays();
}

public static class TitanDiagPacket
{
    public static readonly string[] DEFAULT_EDID_IDS = new string[] { "LHC907D" };

    public static bool MatchesAny(string id, string[] targetIds)
    {
        if (string.IsNullOrEmpty(id) || targetIds == null) return false;
        foreach (string t in targetIds)
            if (string.Equals(id, t, StringComparison.OrdinalIgnoreCase)) return true;
        return false;
    }

    public static byte[] BuildWritePayload(byte[] payload)
    {
        byte lenByte = (byte)(0x80 | payload.Length);
        byte[] tx = new byte[payload.Length + 2];
        tx[0] = lenByte;
        Array.Copy(payload, 0, tx, 1, payload.Length);
        byte chk = (byte)(0x6E ^ 0x51 ^ lenByte);
        for (int i = 0; i < payload.Length; i++) chk ^= payload[i];
        tx[tx.Length - 1] = chk;
        return tx;
    }

    public static string ParseEdidId(byte[] edid)
    {
        if (edid == null || edid.Length < 12) return "";
        ushort mfg = (ushort)((edid[8] << 8) | edid[9]);
        ushort pid = (ushort)(edid[10] | (edid[11] << 8));
        return "" + (char)(((mfg >> 10) & 31) + 64)
                  + (char)(((mfg >> 5) & 31) + 64)
                  + (char)((mfg & 31) + 64)
                  + pid.ToString("X4");
    }

    public static string ParseEdidName(byte[] edid)
    {
        if (edid == null || edid.Length < 128) return "";
        int[] dtds = new int[] { 0x36, 0x48, 0x5A, 0x6C };
        foreach (int d in dtds)
        {
            if (edid[d] == 0 && edid[d + 1] == 0 && edid[d + 2] == 0 && edid[d + 3] == 0xFC)
            {
                var sb = new StringBuilder();
                for (int k = 5; k < 18; k++)
                {
                    byte c = edid[d + k];
                    if (c == 0x0A || c == 0x00) break;
                    if (c >= 32 && c <= 126) sb.Append((char)c);
                }
                return sb.ToString().Trim();
            }
        }
        return "";
    }

    public static string ParseEdidSerial(byte[] edid)
    {
        if (edid == null || edid.Length < 128) return "";
        int[] dtds = new int[] { 0x36, 0x48, 0x5A, 0x6C };
        foreach (int d in dtds)
        {
            if (edid[d] == 0 && edid[d + 1] == 0 && edid[d + 2] == 0 && edid[d + 3] == 0xFF)
            {
                var sb = new StringBuilder();
                for (int k = 5; k < 18; k++)
                {
                    byte c = edid[d + k];
                    if (c == 0x0A || c == 0x00) break;
                    if (c >= 32 && c <= 126) sb.Append((char)c);
                }
                string s = sb.ToString().Trim();
                if (s.Length > 0) return s;
            }
        }
        uint num = (uint)(edid[12] | (edid[13] << 8) | (edid[14] << 16) | (edid[15] << 24));
        return num != 0 ? num.ToString("X8") : "";
    }

    public static string ParseEdidSummary(byte[] edid)
    {
        if (edid == null || edid.Length < 128) return "(invalid EDID)";
        string id = ParseEdidId(edid);
        string name = ParseEdidName(edid);
        string sn = ParseEdidSerial(edid);
        int week = edid[16];
        int year = 1990 + edid[17];
        return id + " Name=\"" + name + "\"" + (sn != "" ? " SN=" + sn : "") + " Mfg=" + year + "w" + week.ToString("D2") + " Size=" + edid[21] + "x" + edid[22] + "cm";
    }

    public static string HexBytes(byte[] buf, int count)
    {
        if (buf == null) return "(null)";
        int n = Math.Min(count, buf.Length);
        var sb = new StringBuilder(n * 3);
        for (int i = 0; i < n; i++)
        {
            if (i > 0) sb.Append(' ');
            sb.Append(buf[i].ToString("X2"));
        }
        return sb.ToString();
    }
}

// ==================== 1. NVIDIA NVAPI ====================
public class TitanDiagNvApiProvider : ITitanDiagProvider
{
    public string VendorName { get { return "NVIDIA NVAPI (nvapi64.dll)"; } }
    public string DiagLog { get; private set; }

    [DllImport("nvapi64.dll", EntryPoint = "nvapi_QueryInterface", CallingConvention = CallingConvention.Cdecl)]
    private static extern IntPtr NvAPI_QueryInterface(uint id);

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate int NvAPI_Initialize_t();
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate int NvAPI_EnumPhysicalGPUs_t([Out] IntPtr[] handles, out uint count);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate int NvAPI_GPU_GetActiveOutputs_t(IntPtr gpuHandle, out uint pOutputsMask);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate int NvAPI_GPU_GetEDID_t(IntPtr gpuHandle, uint displayOutputId, ref NV_EDID_V3 pEDID);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate int NvAPI_I2CWrite_t(IntPtr gpuHandle, ref NV_I2C_INFO_V3 pI2cInfo);
    [UnmanagedFunctionPointer(CallingConvention.Cdecl)] private delegate int NvAPI_I2CRead_t(IntPtr gpuHandle, ref NV_I2C_INFO_V3 pI2cInfo);

    [StructLayout(LayoutKind.Sequential, Pack = 8)]
    private struct NV_EDID_V3
    {
        public uint version;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 256)] public byte[] EDID_Data;
        public uint sizeofEDID;
        public uint edidId;
        public uint offset;
    }

    [StructLayout(LayoutKind.Sequential, Pack = 8)]
    private struct NV_I2C_INFO_V3
    {
        public uint version;
        public uint displayMask;
        public byte bIsDDCPort;
        public byte i2cDevAddress;
        public IntPtr pbI2cRegAddress;
        public uint regAddrSize;
        public IntPtr pbData;
        public uint cbSize;
        public uint i2cSpeed;
        public uint i2cSpeedKhz;
        public byte portId;
        public uint bIsPortIdSet;
    }

    private sealed class Endpoint : ITitanDiagEndpoint
    {
        private readonly NvAPI_I2CWrite_t _w;
        private readonly NvAPI_I2CRead_t _r;
        private readonly IntPtr _gpu;
        private readonly uint _mask;

        public string BackendName { get { return "NVIDIA NVAPI (nvapi64.dll)"; } }
        public string OutputKey { get; private set; }
        public string EdidId { get; private set; }
        public string EdidSummary { get; private set; }

        public Endpoint(NvAPI_I2CWrite_t w, NvAPI_I2CRead_t r, IntPtr gpu, uint mask, string key, byte[] edid)
        {
            _w = w; _r = r; _gpu = gpu; _mask = mask;
            OutputKey = key;
            EdidId = TitanDiagPacket.ParseEdidId(edid);
            EdidSummary = TitanDiagPacket.ParseEdidSummary(edid);
        }

        public int DdcWriteRaw(byte[] payload)
        {
            byte[] tx = TitanDiagPacket.BuildWritePayload(payload);
            byte[] reg = new byte[] { 0x51 };
            GCHandle hReg = GCHandle.Alloc(reg, GCHandleType.Pinned);
            GCHandle hTx = GCHandle.Alloc(tx, GCHandleType.Pinned);
            try
            {
                var info = new NV_I2C_INFO_V3
                {
                    version = (uint)(Marshal.SizeOf(typeof(NV_I2C_INFO_V3)) | (3 << 16)),
                    displayMask = _mask, bIsDDCPort = 1, i2cDevAddress = 0x6E,
                    pbI2cRegAddress = hReg.AddrOfPinnedObject(), regAddrSize = 1,
                    pbData = hTx.AddrOfPinnedObject(), cbSize = (uint)tx.Length,
                    i2cSpeed = 0xFFFF, i2cSpeedKhz = 0
                };
                return _w(_gpu, ref info);
            }
            finally { hReg.Free(); hTx.Free(); }
        }

        public bool DdcReadRaw(byte[] rx)
        {
            GCHandle hRx = GCHandle.Alloc(rx, GCHandleType.Pinned);
            try
            {
                var info = new NV_I2C_INFO_V3
                {
                    version = (uint)(Marshal.SizeOf(typeof(NV_I2C_INFO_V3)) | (3 << 16)),
                    displayMask = _mask, bIsDDCPort = 1, i2cDevAddress = 0x6F,
                    pbI2cRegAddress = IntPtr.Zero, regAddrSize = 0,
                    pbData = hRx.AddrOfPinnedObject(), cbSize = (uint)rx.Length,
                    i2cSpeed = 0xFFFF, i2cSpeedKhz = 0
                };
                return _r(_gpu, ref info) == 0;
            }
            finally { hRx.Free(); }
        }
    }

    private static T GetFunc<T>(uint id) where T : class
    {
        IntPtr p = NvAPI_QueryInterface(id);
        return p == IntPtr.Zero ? null : Marshal.GetDelegateForFunctionPointer(p, typeof(T)) as T;
    }

    public List<ITitanDiagEndpoint> EnumerateDisplays()
    {
        var list = new List<ITitanDiagEndpoint>();
        var seen = new List<string>();
        try
        {
            var init = GetFunc<NvAPI_Initialize_t>(0x0150E828);
            var enumGpus = GetFunc<NvAPI_EnumPhysicalGPUs_t>(0xE5AC921F);
            var getActive = GetFunc<NvAPI_GPU_GetActiveOutputs_t>(0xE3E89B6F);
            var getEdid = GetFunc<NvAPI_GPU_GetEDID_t>(0x37D32E69);
            var w = GetFunc<NvAPI_I2CWrite_t>(0xE812EB07);
            var r = GetFunc<NvAPI_I2CRead_t>(0x2FDE12C5);
            if (init == null || init() != 0) { DiagLog = "init failed"; return list; }

            IntPtr[] gpus = new IntPtr[64]; uint count = 0;
            if (enumGpus(gpus, out count) != 0) { DiagLog = "enumGPUs failed"; return list; }

            for (int g = 0; g < count; g++)
            {
                uint active = 0;
                if (getActive(gpus[g], out active) != 0) continue;
                for (int bit = 0; bit < 32; bit++)
                {
                    uint m = 1u << bit;
                    if ((active & m) == 0) continue;
                    var edid = new NV_EDID_V3 { version = (uint)(Marshal.SizeOf(typeof(NV_EDID_V3)) | (3 << 16)), EDID_Data = new byte[256] };
                    if (getEdid(gpus[g], m, ref edid) == 0 && edid.sizeofEDID >= 128)
                    {
                        string key = "nvapi:gpu" + g + "/out" + bit;
                        var ep = new Endpoint(w, r, gpus[g], m, key, edid.EDID_Data);
                        list.Add(ep);
                        seen.Add(key + ":" + ep.EdidSummary);
                    }
                }
            }
            DiagLog = seen.Count > 0 ? "found [" + string.Join("; ", seen.ToArray()) + "]" : "no active displays";
        }
        catch (Exception ex) { DiagLog = ex.GetType().Name + ": " + ex.Message; }
        return list;
    }

    public void Dispose() { }
}

// ==================== 2. AMD ADL2 (atiadlxx.dll) ====================
public class TitanDiagAdl2Provider : ITitanDiagProvider
{
    public string VendorName { get { return "AMD ADL2 (atiadlxx.dll)"; } }
    public string DiagLog { get; private set; }

    [UnmanagedFunctionPointer(CallingConvention.Cdecl)]
    private delegate IntPtr ADL_Main_Memory_Alloc_t(int size);

    [DllImport("atiadlxx.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern int ADL2_Main_Control_Create(ADL_Main_Memory_Alloc_t callback, int iEnumConnectedAdapters, out IntPtr context);
    [DllImport("atiadlxx.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern int ADL2_Main_Control_Destroy(IntPtr context);
    [DllImport("atiadlxx.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern int ADL2_Adapter_NumberOfAdapters_Get(IntPtr context, out int numAdapters);
    [DllImport("atiadlxx.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern int ADL2_Display_DisplayInfo_Get(IntPtr context, int adapterIndex, out int numDisplays, out IntPtr lpInfo, int forceDetect);
    [DllImport("atiadlxx.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern int ADL2_Display_EdidData_Get(IntPtr context, int adapterIndex, int displayIndex, ref ADLDisplayEDIDData edidData);
    [DllImport("atiadlxx.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern int ADL2_Display_DDCBlockAccess_Get(IntPtr context, int adapterIndex, int displayIndex, int iOption, int iCommandIndex,
        int iSendMsgLen, byte[] lpucSendMsgBuf, ref int lpulRecvMsgLen, byte[] lpucRecvMsgBuf);

    [StructLayout(LayoutKind.Sequential)]
    private struct ADLDisplayID
    {
        public int iDisplayLogicalIndex;
        public int iDisplayPhysicalIndex;
        public int iDisplayLogicalAdapterIndex;
        public int iDisplayPhysicalAdapterIndex;
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Ansi)]
    private struct ADLDisplayInfo
    {
        public ADLDisplayID displayID;
        public int iDisplayControllerIndex;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string strDisplayName;
        [MarshalAs(UnmanagedType.ByValTStr, SizeConst = 256)] public string strDisplayManufacturerName;
        public int iDisplayType;
        public int iDisplayOutputType;
        public int iDisplayConnector;
        public int iDisplayInfoMask;
        public int iDisplayInfoValue;
    }

    [StructLayout(LayoutKind.Sequential)]
    private struct ADLDisplayEDIDData
    {
        public int iSize;
        public int iFlag;
        public int iEDIDSize;
        public int iBlockIndex;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 256)] public byte[] cEDIDData;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 4)] public int[] iReserved;
    }

    private sealed class Endpoint : ITitanDiagEndpoint
    {
        private readonly IntPtr _ctx;
        private readonly int _adp;
        private readonly int _disp;

        public string BackendName { get { return "AMD ADL2 (atiadlxx.dll)"; } }
        public string OutputKey { get; private set; }
        public string EdidId { get; private set; }
        public string EdidSummary { get; private set; }

        public Endpoint(IntPtr ctx, int adp, int disp, string key, byte[] edid)
        {
            _ctx = ctx; _adp = adp; _disp = disp;
            OutputKey = key;
            EdidId = TitanDiagPacket.ParseEdidId(edid);
            EdidSummary = TitanDiagPacket.ParseEdidSummary(edid);
        }

        public int DdcWriteRaw(byte[] payload)
        {
            byte[] body = TitanDiagPacket.BuildWritePayload(payload);
            byte[] pkt = new byte[body.Length + 2];
            pkt[0] = 0x6E; pkt[1] = 0x51;
            Array.Copy(body, 0, pkt, 2, body.Length);
            int recvLen = 0;
            return ADL2_Display_DDCBlockAccess_Get(_ctx, _adp, _disp, 0, 0, pkt.Length, pkt, ref recvLen, null);
        }

        public bool DdcReadRaw(byte[] rx)
        {
            byte[] readAddr = new byte[] { 0x6F };
            int recvLen = rx.Length;
            return ADL2_Display_DDCBlockAccess_Get(_ctx, _adp, _disp, 0, 0, 1, readAddr, ref recvLen, rx) == 0;
        }
    }

    private IntPtr _ctx = IntPtr.Zero;
    private readonly List<IntPtr> _allocs = new List<IntPtr>();
    private ADL_Main_Memory_Alloc_t _allocCb;

    private IntPtr AllocMem(int size)
    {
        IntPtr p = Marshal.AllocHGlobal(size);
        _allocs.Add(p);
        return p;
    }

    public List<ITitanDiagEndpoint> EnumerateDisplays()
    {
        var list = new List<ITitanDiagEndpoint>();
        var seen = new List<string>();
        var dedup = new HashSet<string>();
        try
        {
            _allocCb = new ADL_Main_Memory_Alloc_t(AllocMem);
            if (ADL2_Main_Control_Create(_allocCb, 1, out _ctx) != 0 || _ctx == IntPtr.Zero) { DiagLog = "init failed"; return list; }
            int numAdapters = 0;
            if (ADL2_Adapter_NumberOfAdapters_Get(_ctx, out numAdapters) != 0 || numAdapters <= 0) { DiagLog = "no adapters"; return list; }

            for (int a = 0; a < numAdapters; a++)
            {
                int numDisp = 0; IntPtr pDisp = IntPtr.Zero;
                if (ADL2_Display_DisplayInfo_Get(_ctx, a, out numDisp, out pDisp, 0) != 0 || pDisp == IntPtr.Zero) continue;
                int stride = Marshal.SizeOf(typeof(ADLDisplayInfo));
                for (int d = 0; d < numDisp; d++)
                {
                    var info = (ADLDisplayInfo)Marshal.PtrToStructure(IntPtr.Add(pDisp, d * stride), typeof(ADLDisplayInfo));
                    if ((info.iDisplayInfoValue & 1) == 0) continue;
                    int dispIdx = info.displayID.iDisplayLogicalIndex;
                    var edid = new ADLDisplayEDIDData
                    {
                        iSize = Marshal.SizeOf(typeof(ADLDisplayEDIDData)),
                        iFlag = 0, iBlockIndex = 0,
                        cEDIDData = new byte[256], iReserved = new int[4]
                    };
                    if (ADL2_Display_EdidData_Get(_ctx, a, dispIdx, ref edid) == 0 && edid.iEDIDSize >= 128)
                    {
                        string id = TitanDiagPacket.ParseEdidId(edid.cEDIDData);
                        string physKey = info.displayID.iDisplayPhysicalAdapterIndex + ":" + info.displayID.iDisplayPhysicalIndex + ":" + id;
                        if (dedup.Add(physKey))
                        {
                            string key = "adl2:adp" + a + "/disp" + dispIdx;
                            var ep = new Endpoint(_ctx, a, dispIdx, key, edid.cEDIDData);
                            list.Add(ep);
                            seen.Add(key + ":" + ep.EdidSummary);
                        }
                    }
                }
            }
            DiagLog = seen.Count > 0 ? "found [" + string.Join("; ", seen.ToArray()) + "]" : "no connected displays";
        }
        catch (Exception ex) { DiagLog = ex.GetType().Name + ": " + ex.Message; }
        return list;
    }

    public void Dispose()
    {
        if (_ctx != IntPtr.Zero) { try { ADL2_Main_Control_Destroy(_ctx); } catch { } _ctx = IntPtr.Zero; }
        foreach (IntPtr p in _allocs) { try { Marshal.FreeHGlobal(p); } catch { } }
        _allocs.Clear();
    }
}

// ==================== 3. INTEL IGCL (ControlLib.dll) ====================
public class TitanDiagIgclProvider : ITitanDiagProvider
{
    public string VendorName { get { return "Intel IGCL (ControlLib.dll)"; } }
    public string DiagLog { get; private set; }

    [DllImport("ControlLib.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern uint ctlInit(ref ctl_init_args_t pInitDesc, out IntPtr phAPIHandle);
    [DllImport("ControlLib.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern uint ctlClose(IntPtr hAPIHandle);
    [DllImport("ControlLib.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern uint ctlEnumerateDevices(IntPtr hAPIHandle, ref uint pCount, [Out] IntPtr[] phDevices);
    [DllImport("ControlLib.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern uint ctlEnumerateDisplayOutputs(IntPtr hDeviceAdapter, ref uint pCount, [Out] IntPtr[] phDisplayOutputs);
    [DllImport("ControlLib.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern uint ctlEdidManagement(IntPtr hDisplayOutput, ref ctl_edid_management_args_t pEdidManagement);
    [DllImport("ControlLib.dll", CallingConvention = CallingConvention.Cdecl)]
    private static extern uint ctlI2CAccess(IntPtr hDisplayOutput, ref ctl_i2c_access_args_t pI2cAccessArgs);

    [StructLayout(LayoutKind.Sequential, Pack = 8)]
    private struct ctl_init_args_t
    {
        public uint Size;
        public byte Version;
        public uint AppVersion;
        public uint flags;
        public uint SupportedVersion;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 16)] public byte[] ApplicationUID;
    }

    [StructLayout(LayoutKind.Sequential, Pack = 8)]
    private struct ctl_edid_management_args_t
    {
        public uint Size;
        public byte Version;
        public uint OpType;
        public uint EdidType;
        public uint EdidSize;
        public IntPtr pEdidBuf;
    }

    [StructLayout(LayoutKind.Sequential, Pack = 8)]
    private struct ctl_i2c_access_args_t
    {
        public uint Size;
        public byte Version;
        public uint DataSize;
        public uint Address;
        public uint OpType;
        public uint Offset;
        public uint Flags;
        public ulong RAD;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 128)] public byte[] Data;
    }

    private sealed class Endpoint : ITitanDiagEndpoint
    {
        private readonly IntPtr _disp;
        private readonly uint _addrW;
        private readonly uint _addrR;

        public string BackendName { get { return "Intel IGCL (ControlLib.dll)"; } }
        public string OutputKey { get; private set; }
        public string EdidId { get; private set; }
        public string EdidSummary { get; private set; }

        public Endpoint(IntPtr disp, uint addrW, uint addrR, string key, byte[] edid)
        {
            _disp = disp; _addrW = addrW; _addrR = addrR;
            OutputKey = key;
            EdidId = TitanDiagPacket.ParseEdidId(edid);
            EdidSummary = TitanDiagPacket.ParseEdidSummary(edid);
        }

        public int DdcWriteRaw(byte[] payload)
        {
            byte[] tx = TitanDiagPacket.BuildWritePayload(payload);
            byte[] data = new byte[128];
            Array.Copy(tx, data, Math.Min(tx.Length, 128));
            var args = new ctl_i2c_access_args_t
            {
                Size = (uint)Marshal.SizeOf(typeof(ctl_i2c_access_args_t)),
                Version = 0, DataSize = (uint)tx.Length,
                Address = _addrW, OpType = 2, Offset = 0x51, Flags = 2, RAD = 0, Data = data
            };
            uint res = ctlI2CAccess(_disp, ref args);
            if (res != 0) Console.WriteLine("  [DIAG][Intel IGCL] Write res=0x" + res.ToString("X8") + (res == 0x40000006 ? " (INSUFFICIENT_PERMISSIONS: Run PowerShell as Admin!)" : ""));
            return (int)res;
        }

        public bool DdcReadRaw(byte[] rx)
        {
            var args = new ctl_i2c_access_args_t
            {
                Size = (uint)Marshal.SizeOf(typeof(ctl_i2c_access_args_t)),
                Version = 0, DataSize = (uint)Math.Min(rx.Length, 128),
                Address = _addrR, OpType = 1, Offset = 0x00, Flags = 0, RAD = 0, Data = new byte[128]
            };
            uint res = ctlI2CAccess(_disp, ref args);
            if (res != 0) { Console.WriteLine("  [DIAG][Intel IGCL] Read res=0x" + res.ToString("X8")); return false; }
            Array.Copy(args.Data, rx, Math.Min(rx.Length, 128));
            return true;
        }
    }

    private IntPtr _api = IntPtr.Zero;

    private static bool TryReadEdidViaI2c(IntPtr disp, uint addr, out byte[] edid)
    {
        edid = new byte[128];
        var args = new ctl_i2c_access_args_t
        {
            Size = (uint)Marshal.SizeOf(typeof(ctl_i2c_access_args_t)),
            Version = 0, DataSize = 128,
            Address = addr, OpType = 1, Offset = 0, Flags = 0, RAD = 0, Data = new byte[128]
        };
        if (ctlI2CAccess(disp, ref args) == 0 && args.Data[0] == 0x00 && args.Data[1] == 0xFF)
        {
            Array.Copy(args.Data, edid, 128);
            return true;
        }
        return false;
    }

    public List<ITitanDiagEndpoint> EnumerateDisplays()
    {
        var list = new List<ITitanDiagEndpoint>();
        var seen = new List<string>();
        try
        {
            var initArgs = new ctl_init_args_t
            {
                Size = (uint)Marshal.SizeOf(typeof(ctl_init_args_t)),
                Version = 0, AppVersion = 0x00010000, flags = 0, ApplicationUID = new byte[16]
            };
            uint res = ctlInit(ref initArgs, out _api);
            if (res != 0 || _api == IntPtr.Zero) { DiagLog = "ctlInit=0x" + res.ToString("X8"); return list; }

            uint devCount = 0;
            res = ctlEnumerateDevices(_api, ref devCount, null);
            if (res != 0 || devCount == 0) { DiagLog = "enumDev=0x" + res.ToString("X8") + " cnt=" + devCount; return list; }
            IntPtr[] devs = new IntPtr[devCount];
            ctlEnumerateDevices(_api, ref devCount, devs);

            for (uint i = 0; i < devCount; i++)
            {
                uint outCount = 0;
                if (ctlEnumerateDisplayOutputs(devs[i], ref outCount, null) != 0 || outCount == 0) continue;
                IntPtr[] outs = new IntPtr[outCount];
                if (ctlEnumerateDisplayOutputs(devs[i], ref outCount, outs) != 0) continue;

                for (uint d = 0; d < outCount; d++)
                {
                    byte[] edidBuf = null;
                    uint addrW = 0x6E, addrR = 0x6F;
                    foreach (uint et in new uint[] { 1u, 2u, 0u })
                    {
                        var edidArgs = new ctl_edid_management_args_t
                        {
                            Size = (uint)Marshal.SizeOf(typeof(ctl_edid_management_args_t)),
                            Version = 0, OpType = 1, EdidType = et, EdidSize = 0, pEdidBuf = IntPtr.Zero
                        };
                        if (ctlEdidManagement(outs[d], ref edidArgs) == 0 && edidArgs.EdidSize >= 128)
                        {
                            byte[] buf = new byte[edidArgs.EdidSize];
                            GCHandle hBuf = GCHandle.Alloc(buf, GCHandleType.Pinned);
                            try
                            {
                                edidArgs.pEdidBuf = hBuf.AddrOfPinnedObject();
                                if (ctlEdidManagement(outs[d], ref edidArgs) == 0) { edidBuf = buf; break; }
                            }
                            finally { hBuf.Free(); }
                        }
                    }
                    if (edidBuf == null)
                    {
                        byte[] b;
                        if (TryReadEdidViaI2c(outs[d], 0xA0, out b)) { edidBuf = b; addrW = 0x6E; addrR = 0x6F; }
                        else if (TryReadEdidViaI2c(outs[d], 0x50, out b)) { edidBuf = b; addrW = 0x37; addrR = 0x37; }
                    }
                    if (edidBuf != null)
                    {
                        string key = "igcl:dev" + i + "/out" + d;
                        var ep = new Endpoint(outs[d], addrW, addrR, key, edidBuf);
                        list.Add(ep);
                        seen.Add(key + ":" + ep.EdidSummary);
                    }
                }
            }
            DiagLog = seen.Count > 0 ? "found [" + string.Join("; ", seen.ToArray()) + "]" : "no displays on " + devCount + " dev(s)";
        }
        catch (Exception ex) { DiagLog = ex.GetType().Name + ": " + ex.Message; }
        return list;
    }

    public void Dispose()
    {
        if (_api != IntPtr.Zero) { try { ctlClose(_api); } catch { } _api = IntPtr.Zero; }
    }
}

// ==================== MAIN DIAGNOSTIC CONTROLLER ====================
public class TitanP275mvPlusHspDiagControl
{
    private struct PipeInfo
    {
        public string Name;
        public uint BaseRatio;
        public uint FilterAddr;
        public byte[] Raw;
        public uint Hsp;
        public uint Vsp;
        public byte FilterH;
        public byte FilterV;
        public bool IsActiveFhd2x;
    }

    private static string _lastRiuDiag = "";

    private static bool VerifyHandshake(ITitanDiagEndpoint t, int attempts, out string rawReply)
    {
        rawReply = "(none)";
        byte[] rx = new byte[10];
        for (int a = 0; a < attempts; a++)
        {
            if (a > 0) Thread.Sleep(120);
            Array.Clear(rx, 0, rx.Length);
            int wrc = t.DdcWriteRaw(new byte[] { 0xCC, 0xF1 });
            if (wrc != 0) { rawReply = "write_err=0x" + wrc.ToString("X8"); continue; }
            Thread.Sleep(80);
            if (!t.DdcReadRaw(rx)) { rawReply = "read_err"; continue; }
            rawReply = TitanDiagPacket.HexBytes(rx, 8);
            if (rx[0] == 0x6E && rx[1] == 0x84 && rx[2] == 0xEF && rx[3] == 0xCD && rx[4] == 0xAB && rx[5] == 0x89)
            {
                byte chk = (byte)(0x50 ^ rx[0] ^ rx[1] ^ rx[2] ^ rx[3] ^ rx[4] ^ rx[5]);
                if (rx[6] == chk) return true;
                rawReply += " (bad_chk exp=0x" + chk.ToString("X2") + ")";
            }
        }
        return false;
    }

    private static string Read0xCCAsciiInfoOnly(ITitanDiagEndpoint t, byte subcmd)
    {
        byte[] rx = new byte[36];
        for (int a = 0; a < 3; a++)
        {
            if (a > 0) Thread.Sleep(120);
            Array.Clear(rx, 0, rx.Length);
            if (t.DdcWriteRaw(new byte[] { 0xCC, subcmd }) != 0) continue;
            Thread.Sleep(80);
            if (!t.DdcReadRaw(rx)) continue;
            if (rx[0] == 0x6E && (rx[1] & 0x80) != 0)
            {
                int n = rx[1] & 0x7F;
                if (n >= 1 && n + 3 <= rx.Length)
                {
                    byte chk = (byte)(0x50 ^ rx[0] ^ rx[1]);
                    for (int i = 0; i < n; i++) chk ^= rx[2 + i];
                    bool chkOk = (rx[2 + n] == chk);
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
                    return "\"" + sb.ToString() + "\" [" + TitanDiagPacket.HexBytes(rx, Math.Min(n + 3, 18)) + "]";
                }
            }
        }
        return "(no reply; non-fatal)";
    }

    private static int ReadRiuByte(ITitanDiagEndpoint t, uint addr)
    {
        byte[] cmd = new byte[] { 0xCC, 0xA8, (byte)(addr >> 24), (byte)(addr >> 16), (byte)(addr >> 8), (byte)(addr & 0xFF) };
        byte[] rx = new byte[8];
        int[] backoffs = new int[] { 0, 120, 160, 220, 300, 400, 500 };
        int lastErr = -1;
        for (int a = 0; a < backoffs.Length; a++)
        {
            if (a == 3) { string ig; VerifyHandshake(t, 1, out ig); }
            if (backoffs[a] > 0) Thread.Sleep(backoffs[a]);
            Array.Clear(rx, 0, rx.Length);
            int wrc = t.DdcWriteRaw(cmd);
            if (wrc != 0) { lastErr = -1; _lastRiuDiag = "0x" + addr.ToString("X8") + " write_err=0x" + wrc.ToString("X8"); continue; }
            Thread.Sleep(80);
            if (!t.DdcReadRaw(rx)) { lastErr = -2; _lastRiuDiag = "0x" + addr.ToString("X8") + " read_err"; continue; }
            if (rx[0] != 0x6E || rx[1] != 0x81) { lastErr = -3; _lastRiuDiag = "0x" + addr.ToString("X8") + " raw=[" + TitanDiagPacket.HexBytes(rx, 8) + "]"; continue; }
            byte chk = (byte)(0x50 ^ rx[0] ^ rx[1] ^ rx[2]);
            if (rx[3] != chk) { lastErr = -4; _lastRiuDiag = "0x" + addr.ToString("X8") + " badchk raw=[" + TitanDiagPacket.HexBytes(rx, 8) + "]"; continue; }
            Thread.Sleep(25);
            return rx[2];
        }
        return lastErr;
    }

    private static bool TryReadBlock(ITitanDiagEndpoint t, uint baseAddr, int len, out byte[] block)
    {
        block = new byte[len];
        for (int i = 0; i < len; i++)
        {
            int b = ReadRiuByte(t, baseAddr + (uint)i);
            if (b < 0) return false;
            block[i] = (byte)b;
        }
        return true;
    }

    private static uint LeU32(byte[] b, int off)
    {
        return (uint)(b[off] | (b[off + 1] << 8) | (b[off + 2] << 16) | (b[off + 3] << 24));
    }

    private static int SetAndVerify(ITitanDiagEndpoint t, uint addr, byte val)
    {
        byte[] cmd = new byte[] { 0xCC, 0xA7, (byte)(addr >> 24), (byte)(addr >> 16), (byte)(addr >> 8), (byte)(addr & 0xFF), val };
        int rb = -1;
        for (int a = 0; a < 3; a++)
        {
            if (a > 0) Thread.Sleep(120);
            t.DdcWriteRaw(cmd);
            Thread.Sleep(80);
            rb = ReadRiuByte(t, addr);
            if (rb == val) return rb;
        }
        return rb;
    }

    private static string FmtByte(int v) { return v >= 0 ? "0x" + v.ToString("X2") : "ERR(" + v + ")"; }

    private static int ProcessDisplay(ITitanDiagEndpoint active, string mode, bool multiMode)
    {
        Console.WriteLine("[DIAG] Backend   : " + active.BackendName + " [" + active.OutputKey + "]");
        Console.WriteLine("[DIAG] EDID Lock : " + active.EdidSummary);

        string hsRaw;
        bool hsOk = VerifyHandshake(active, 4, out hsRaw);
        Console.WriteLine("[DIAG] 0xCC 0xF1 : " + (hsOk ? "PASS" : "FAIL") + " | raw=[" + hsRaw + "]");
        if (!hsOk)
        {
            Console.WriteLine("[RESULT] FAIL: MStar 0xCC 0xF1 handshake failed (check OSD DDC/CI=On; on Intel GPUs run PowerShell as Admin).");
            return 2;
        }
        Thread.Sleep(20);

        Console.WriteLine("[DIAG] 0xCC 0x3A : " + Read0xCCAsciiInfoOnly(active, 0x3A) + " (info-only; FW M001 = \"1.2.3\")");
        Console.WriteLine("[DIAG] 0xCC 0x36 : " + Read0xCCAsciiInfoOnly(active, 0x36) + " (info-only; panel/SDK ID)");

        var pipes = new PipeInfo[]
        {
            new PipeInfo { Name = "SC0", BaseRatio = 0x0014230E, FilterAddr = 0x00142316 },
            new PipeInfo { Name = "SC1", BaseRatio = 0x0015230E, FilterAddr = 0x00152316 },
            new PipeInfo { Name = "SC2", BaseRatio = 0x0024230E, FilterAddr = 0x00242316 },
            new PipeInfo { Name = "SC3", BaseRatio = 0x0025230E, FilterAddr = 0x00252316 }
        };

        var activePipes = new List<PipeInfo>();
        for (int i = 0; i < pipes.Length; i++)
        {
            byte[] blk;
            if (!TryReadBlock(active, pipes[i].BaseRatio, 10, out blk))
            {
                Console.WriteLine("[RESULT] FAIL: RIU block read error on " + pipes[i].Name + " (0x" + pipes[i].BaseRatio.ToString("X8") + "). Diag: " + _lastRiuDiag);
                return 2;
            }
            pipes[i].Raw = blk;
            pipes[i].Hsp = LeU32(blk, 0);
            pipes[i].Vsp = LeU32(blk, 4);
            pipes[i].FilterH = blk[8];
            pipes[i].FilterV = blk[9];
            pipes[i].IsActiveFhd2x = (pipes[i].Hsp == 0x01080000 && pipes[i].Vsp == 0x00000000);

            Console.WriteLine("[DIAG] " + pipes[i].Name + " 0x" + pipes[i].BaseRatio.ToString("X8") + "..17: [" + TitanDiagPacket.HexBytes(blk, 10) + "] " + (pipes[i].IsActiveFhd2x ? "<-- ACTIVE 2x HSP" : "(idle)"));
            Console.WriteLine("       HSP=0x" + pipes[i].Hsp.ToString("X8") + " VSP=0x" + pipes[i].Vsp.ToString("X8") + " BK23_16(HSP_Filter)=0x" + pipes[i].FilterH.ToString("X2") + " BK23_17(VSP_Filter)=0x" + pipes[i].FilterV.ToString("X2"));
            if (pipes[i].IsActiveFhd2x) activePipes.Add(pipes[i]);
        }

        bool sc0Active = pipes[0].IsActiveFhd2x && pipes[0].FilterV == 0x00;
        bool allActiveFiltersKnown = (activePipes.Count > 0);
        bool allInteger = (activePipes.Count > 0);
        bool allStock = (activePipes.Count > 0);
        var activeNames = new List<string>();
        foreach (var p in activePipes)
        {
            activeNames.Add(p.Name + "(0x" + p.FilterAddr.ToString("X8") + "=0x" + p.FilterH.ToString("X2") + ")");
            if (p.FilterH != 0x03 && p.FilterH != 0x00) allActiveFiltersKnown = false;
            if (p.FilterH != 0x00) allInteger = false;
            if (p.FilterH != 0x03) allStock = false;
        }

        Console.WriteLine("[DIAG] Active 2x Pipes (" + activePipes.Count + "): " + (activeNames.Count > 0 ? string.Join(", ", activeNames.ToArray()) : "(none)"));
        Console.WriteLine("[DIAG] Interlock : SC0_2xMatch=" + sc0Active + " | AllActiveFiltersKnown(0x03|0x00)=" + allActiveFiltersKnown);

        if (mode == "status")
        {
            byte[] bExt;
            if (TryReadBlock(active, 0x00142318, 16, out bExt))
                Console.WriteLine("[DIAG] SC0 BK23_18..27   : [" + TitanDiagPacket.HexBytes(bExt, 16) + "] (2318/19/1A/1B phase, 2326/27 tap)");
            if (TryReadBlock(active, 0x0014234E, 11, out bExt))
            {
                uint h5 = LeU32(bExt, 0); uint v5 = LeU32(bExt, 4);
                Console.WriteLine("[DIAG] SC0 BK23_4E..58   : [" + TitanDiagPacket.HexBytes(bExt, 11) + "] HSP2=0x" + h5.ToString("X8") + " VSP2=0x" + v5.ToString("X8") + " BK23_56=0x" + bExt[8].ToString("X2") + " BK23_57=0x" + bExt[9].ToString("X2"));
            }
            if (TryReadBlock(active, 0x0014810E, 11, out bExt))
            {
                uint h8 = LeU32(bExt, 0); uint v8 = LeU32(bExt, 4);
                Console.WriteLine("[DIAG] SC0 BK81_0E..18   : [" + TitanDiagPacket.HexBytes(bExt, 11) + "] HSP81=0x" + h8.ToString("X8") + " VSP81=0x" + v8.ToString("X8") + " BK81_16=0x" + bExt[8].ToString("X2") + " BK81_17=0x" + bExt[9].ToString("X2"));
            }

            if (!sc0Active)
                Console.WriteLine("[RESULT] STATUS: Not in 1920x1080 Dual-Mode (SC0 HSP != 0x01080000 or VSP != 0x00000000).");
            else if (allInteger)
                Console.WriteLine("[RESULT] STATUS: Native 2x2 Integer Scaling ACTIVE on all " + activePipes.Count + " active pipe(s).");
            else if (allStock)
                Console.WriteLine("[RESULT] STATUS: Stock Bilinear (0x03) on " + activePipes.Count + " active pipe(s) — READY for '-Mode test' / '-Mode on'!");
            else
                Console.WriteLine("[RESULT] STATUS: Mixed/unexpected SC_BK23_16 on active pipe(s).");
            return 0;
        }

        if (!sc0Active)
        {
            if (multiMode) { Console.WriteLine("[RESULT] SKIPPED: Not in 1920x1080 Dual-Mode."); return 1; }
            Console.WriteLine("[RESULT] REFUSED (SAFE): Switch monitor to 1920x1080 Dual-Mode first (expected SC0 HSP=0x01080000, VSP=0x00000000).");
            return 2;
        }
        if (!allActiveFiltersKnown)
        {
            Console.WriteLine("[RESULT] REFUSED (SAFE): Unexpected initial SC_BK23_16 value on active pipe(s). Please share this log!");
            return 2;
        }

        if (mode == "on")
        {
            bool ok = true;
            var rbList = new List<string>();
            foreach (var p in activePipes)
            {
                int rb = SetAndVerify(active, p.FilterAddr, 0x00);
                rbList.Add(p.Name + "=" + FmtByte(rb));
                if (rb != 0x00) ok = false;
            }
            Console.WriteLine("[RESULT] " + (ok ? "SUCCESS" : "VERIFY_FAIL") + ": Wrote 0x00 (Nearest/Bypass). Readback: " + string.Join(" ", rbList.ToArray()));
            return ok ? 0 : 2;
        }
        else if (mode == "off")
        {
            bool ok = true;
            var rbList = new List<string>();
            foreach (var p in activePipes)
            {
                int rb = SetAndVerify(active, p.FilterAddr, 0x03);
                rbList.Add(p.Name + "=" + FmtByte(rb));
                if (rb != 0x03) ok = false;
            }
            Console.WriteLine("[RESULT] " + (ok ? "SUCCESS" : "VERIFY_FAIL") + ": Restored 0x03 (Bilinear). Readback: " + string.Join(" ", rbList.ToArray()));
            return ok ? 0 : 2;
        }
        else if (mode == "test")
        {
            Console.WriteLine("[TEST] Writing 0x00 to " + activePipes.Count + " active pipe(s) for 7 seconds (check BOTH left & right halves of screen!)...");
            bool ok = true;
            var durList = new List<string>();
            foreach (var p in activePipes)
            {
                int rb = SetAndVerify(active, p.FilterAddr, 0x00);
                durList.Add(p.Name + "=" + FmtByte(rb));
                if (rb != 0x00) ok = false;
            }
            Console.WriteLine("[DIAG] Readback DURING : " + string.Join(" ", durList.ToArray()));
            Thread.Sleep(7000);
            var aftList = new List<string>();
            foreach (var p in activePipes)
            {
                int rb = SetAndVerify(active, p.FilterAddr, 0x03);
                aftList.Add(p.Name + "=" + FmtByte(rb));
                if (rb != 0x03) ok = false;
            }
            Console.WriteLine("[DIAG] Readback AFTER  : " + string.Join(" ", aftList.ToArray()));
            Console.WriteLine("[RESULT] " + (ok ? "TEST PASS" : "TEST INCOMPLETE") + " — please share full console output + confirm whether BOTH left & right halves sharpened!");
            return ok ? 0 : 2;
        }
        return 0;
    }

    public static int Run(string mode, string customEdidId, string requestedOutput, bool applyAll)
    {
        string[] targets = string.IsNullOrWhiteSpace(customEdidId)
            ? TitanDiagPacket.DEFAULT_EDID_IDS
            : new string[] { customEdidId.Trim() };

        Console.WriteLine("======================================================================");
        Console.WriteLine("Titan Army P275MV Plus Dual-Mode 320 Hz Integer Scaling — Diagnostic v3");
        Console.WriteLine("Mode: " + mode.ToUpperInvariant() + " | Target EDID(s): " + string.Join(", ", targets));
        Console.WriteLine("======================================================================");

        var providers = new ITitanDiagProvider[] { new TitanDiagNvApiProvider(), new TitanDiagAdl2Provider(), new TitanDiagIgclProvider() };
        try
        {
            var matches = new List<ITitanDiagEndpoint>();
            var scanNotes = new List<string>();
            foreach (var p in providers)
            {
                foreach (var ep in p.EnumerateDisplays())
                {
                    if (!TitanDiagPacket.MatchesAny(ep.EdidId, targets)) continue;
                    if (!string.IsNullOrWhiteSpace(requestedOutput) && !string.Equals(ep.OutputKey, requestedOutput.Trim(), StringComparison.OrdinalIgnoreCase)) continue;
                    matches.Add(ep);
                }
                scanNotes.Add("  - " + p.VendorName + ": " + p.DiagLog);
            }

            if (matches.Count == 0)
            {
                Console.WriteLine("[RESULT] FAIL: Target Titan Army P275MV Plus (" + string.Join("/", targets) + ") not found" + (!string.IsNullOrWhiteSpace(requestedOutput) ? " for -Output '" + requestedOutput + "'" : "") + ".");
                Console.WriteLine("[DIAG] GPU / EDID scan summary:");
                foreach (string s in scanNotes) Console.WriteLine(s);
                Console.WriteLine("[HINT] If your monitor reports a different EDID ID above, re-run with: -Mode status -EdidId <ID>");
                return 1;
            }

            if (matches.Count > 1 && !applyAll)
            {
                Console.WriteLine("[RESULT] MULTIPLE: Found " + matches.Count + " matching monitors. Re-run with -Output <key> for ONE monitor, or -All for all:");
                foreach (var ep in matches)
                    Console.WriteLine("  -Output " + ep.OutputKey + "  |  " + ep.BackendName + ": " + ep.EdidSummary);
                return 1;
            }

            if (matches.Count == 1 && !applyAll)
                return ProcessDisplay(matches[0], mode, false) == 0 ? 0 : 1;

            int okCount = 0, skipCount = 0, errCount = 0;
            for (int i = 0; i < matches.Count; i++)
            {
                if (i > 0) Console.WriteLine("\n----------------------------------------------------------------------");
                int r = ProcessDisplay(matches[i], mode, true);
                if (r == 0) okCount++;
                else if (r == 1) skipCount++;
                else errCount++;
            }
            if (matches.Count > 1)
                Console.WriteLine("\n[SUMMARY] (-All): applied/checked=" + okCount + ", skipped(not Dual-Mode)=" + skipCount + ", errors=" + errCount);
            return mode == "status" ? (errCount == 0 ? 0 : 1) : (okCount > 0 && errCount == 0 ? 0 : 1);
        }
        finally
        {
            foreach (var p in providers) p.Dispose();
        }
    }
}
"@

Add-Type -TypeDefinition $code
$rc = [TitanP275mvPlusHspDiagControl]::Run($Mode, $EdidId, $Output, [bool]$All)
exit $rc
