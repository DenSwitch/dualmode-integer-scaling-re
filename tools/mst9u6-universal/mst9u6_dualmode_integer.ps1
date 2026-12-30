param(
    [ValidateSet("status", "on", "off", "test", "scan")]
    [string]$Mode = "status",
    [string]$EdidId = "",
    [string]$Output = "",
    [switch]$All,
    [switch]$Experimental,
    [switch]$VerboseDiag
)

# ============================================================================
# Universal MediaTek / MStar MST9U6 (MT9801 / MT9802) Dual-Mode Integer Scaling
# Volatile 2x2 Nearest-Neighbor Override for 1920x1080 Hybrid Dual-Mode
# (NVIDIA NVAPI + AMD ADL2 + Intel IGCL)
#
# Verified Monitors (no -Experimental needed):
#   - SKG27AE : KTC M27P6S               (MT9802, live-verified dual-pipe SC0+SC1)
#   - SKG2774 : KTC M27P6                (MT9801, live-verified single-pipe SC0)
#   - LHC907D : Titan Army P275MV Plus   (MT9802, live-verified single-pipe SC0)
#
# Usage:
#   powershell -ExecutionPolicy Bypass -File .\mst9u6_dualmode_integer.ps1 -Mode status
#   powershell -ExecutionPolicy Bypass -File .\mst9u6_dualmode_integer.ps1 -Mode on
#   powershell -ExecutionPolicy Bypass -File .\mst9u6_dualmode_integer.ps1 -Mode off
#   powershell -ExecutionPolicy Bypass -File .\mst9u6_dualmode_integer.ps1 -Mode test
#   powershell -ExecutionPolicy Bypass -File .\mst9u6_dualmode_integer.ps1 -Mode scan
#
# Multi-monitor / duplicate EDIDs (run -Mode status or -Mode scan to see each <output_key>):
#   powershell -ExecutionPolicy Bypass -File .\mst9u6_dualmode_integer.ps1 -Mode on -Output <output_key>
#   powershell -ExecutionPolicy Bypass -File .\mst9u6_dualmode_integer.ps1 -Mode on -All
#
# Testing an unlisted MediaTek Dual-Mode monitor (strict 5-layer interlock):
#   1. Run read-only scan in Dual-Mode 1080p:
#      .\mst9u6_dualmode_integer.ps1 -Mode scan -VerboseDiag
#   2. Run safe 7-second volatile test (auto-restores 0x03):
#      .\mst9u6_dualmode_integer.ps1 -Mode test -EdidId <ID> -Experimental -VerboseDiag
#
# Safety:
# - 100% volatile RIU writes (SC_BK23_16: 0x03 -> 0x00) on active 2x pipes only.
# - ZERO SPI flash writes, ZERO EEPROM/NVRAM writes. Resets on mode change/power cycle.
# - Intel GPUs require running PowerShell as Administrator.
# ============================================================================

$code = @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public interface IDisplayEndpoint
{
    string BackendName { get; }
    string OutputKey { get; }
    string EdidId { get; }
    string EdidName { get; }
    string EdidSummary { get; }
    int DdcWriteRaw(byte[] payload);
    bool DdcReadRaw(byte[] rx);
}

public interface IDisplayProvider : IDisposable
{
    string VendorName { get; }
    string InitNote { get; }
    List<IDisplayEndpoint> EnumerateDisplays();
}

public static class MstDdcPacket
{
    public static readonly Dictionary<string, string> VERIFIED_MODELS = new Dictionary<string, string>(StringComparer.OrdinalIgnoreCase)
    {
        { "SKG27AE", "KTC M27P6S (MT9802, Dual-Pipe SC0+SC1)" },
        { "SKG2774", "KTC M27P6 (MT9801, Single-Pipe SC0)" },
        { "LHC907D", "Titan Army P275MV Plus (MT9802, Single-Pipe SC0)" }
    };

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
public class NvApiProvider : IDisplayProvider
{
    public string VendorName { get { return "NVIDIA NVAPI (nvapi64.dll)"; } }
    public string InitNote { get; private set; }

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

    private sealed class Endpoint : IDisplayEndpoint
    {
        private readonly NvAPI_I2CWrite_t _w;
        private readonly NvAPI_I2CRead_t _r;
        private readonly IntPtr _gpu;
        private readonly uint _mask;

        public string BackendName { get { return "NVIDIA NVAPI"; } }
        public string OutputKey { get; private set; }
        public string EdidId { get; private set; }
        public string EdidName { get; private set; }
        public string EdidSummary { get; private set; }

        public Endpoint(NvAPI_I2CWrite_t w, NvAPI_I2CRead_t r, IntPtr gpu, uint mask, string key, byte[] edid)
        {
            _w = w; _r = r; _gpu = gpu; _mask = mask;
            OutputKey = key;
            EdidId = MstDdcPacket.ParseEdidId(edid);
            EdidName = MstDdcPacket.ParseEdidName(edid);
            EdidSummary = MstDdcPacket.ParseEdidSummary(edid);
        }

        public int DdcWriteRaw(byte[] payload)
        {
            byte[] tx = MstDdcPacket.BuildWritePayload(payload);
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

    public List<IDisplayEndpoint> EnumerateDisplays()
    {
        var list = new List<IDisplayEndpoint>();
        try
        {
            var init = GetFunc<NvAPI_Initialize_t>(0x0150E828);
            var enumGpus = GetFunc<NvAPI_EnumPhysicalGPUs_t>(0xE5AC921F);
            var getActive = GetFunc<NvAPI_GPU_GetActiveOutputs_t>(0xE3E89B6F);
            var getEdid = GetFunc<NvAPI_GPU_GetEDID_t>(0x37D32E69);
            var w = GetFunc<NvAPI_I2CWrite_t>(0xE812EB07);
            var r = GetFunc<NvAPI_I2CRead_t>(0x2FDE12C5);
            if (init == null || init() != 0) { InitNote = "init failed"; return list; }

            IntPtr[] gpus = new IntPtr[64]; uint count = 0;
            if (enumGpus(gpus, out count) != 0) { InitNote = "enumGPUs failed"; return list; }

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
                        list.Add(new Endpoint(w, r, gpus[g], m, "nvapi:gpu" + g + "/out" + bit, edid.EDID_Data));
                    }
                }
            }
            InitNote = list.Count + " display(s)";
        }
        catch (Exception ex) { InitNote = ex.GetType().Name + ": " + ex.Message; }
        return list;
    }

    public void Dispose() { }
}

// ==================== 2. AMD ADL2 (atiadlxx.dll) ====================
public class Adl2Provider : IDisplayProvider
{
    public string VendorName { get { return "AMD ADL2 (atiadlxx.dll)"; } }
    public string InitNote { get; private set; }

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

    private sealed class Endpoint : IDisplayEndpoint
    {
        private readonly IntPtr _ctx;
        private readonly int _adp;
        private readonly int _disp;

        public string BackendName { get { return "AMD ADL2"; } }
        public string OutputKey { get; private set; }
        public string EdidId { get; private set; }
        public string EdidName { get; private set; }
        public string EdidSummary { get; private set; }

        public Endpoint(IntPtr ctx, int adp, int disp, string key, byte[] edid)
        {
            _ctx = ctx; _adp = adp; _disp = disp;
            OutputKey = key;
            EdidId = MstDdcPacket.ParseEdidId(edid);
            EdidName = MstDdcPacket.ParseEdidName(edid);
            EdidSummary = MstDdcPacket.ParseEdidSummary(edid);
        }

        public int DdcWriteRaw(byte[] payload)
        {
            byte[] body = MstDdcPacket.BuildWritePayload(payload);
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

    public List<IDisplayEndpoint> EnumerateDisplays()
    {
        var list = new List<IDisplayEndpoint>();
        var dedup = new HashSet<string>();
        try
        {
            _allocCb = new ADL_Main_Memory_Alloc_t(AllocMem);
            if (ADL2_Main_Control_Create(_allocCb, 1, out _ctx) != 0 || _ctx == IntPtr.Zero) { InitNote = "init failed"; return list; }
            int numAdapters = 0;
            if (ADL2_Adapter_NumberOfAdapters_Get(_ctx, out numAdapters) != 0 || numAdapters <= 0) { InitNote = "no adapters"; return list; }

            for (int a = 0; a < numAdapters; a++)
            {
                int numDisp = 0; IntPtr pDisp = IntPtr.Zero;
                if (ADL2_Display_DisplayInfo_Get(_ctx, a, out numDisp, out pDisp, 0) != 0 || pDisp == IntPtr.Zero) continue;
                int stride = Marshal.SizeOf(typeof(ADLDisplayInfo));
                for (int d = 0; d < numDisp; d++)
                {
                    var info = (ADLDisplayInfo)Marshal.PtrToStructure(IntPtr.Add(pDisp, d * stride), typeof(ADLDisplayInfo));
                    if ((info.iDisplayInfoValue & 1) == 0) continue;
                    var edid = new ADLDisplayEDIDData
                    {
                        iSize = Marshal.SizeOf(typeof(ADLDisplayEDIDData)),
                        iFlag = 0, iBlockIndex = 0,
                        cEDIDData = new byte[256], iReserved = new int[4]
                    };
                    int dispIdx = info.displayID.iDisplayLogicalIndex;
                    if (ADL2_Display_EdidData_Get(_ctx, a, dispIdx, ref edid) == 0 && edid.iEDIDSize >= 128)
                    {
                        string physKey = info.displayID.iDisplayPhysicalAdapterIndex + ":" + info.displayID.iDisplayPhysicalIndex + ":" + MstDdcPacket.ParseEdidId(edid.cEDIDData);
                        if (dedup.Add(physKey))
                            list.Add(new Endpoint(_ctx, a, dispIdx, "adl2:adp" + a + "/disp" + dispIdx, edid.cEDIDData));
                    }
                }
            }
            InitNote = list.Count + " display(s)";
        }
        catch (Exception ex) { InitNote = ex.GetType().Name + ": " + ex.Message; }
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
public class IgclProvider : IDisplayProvider
{
    public string VendorName { get { return "Intel IGCL (ControlLib.dll)"; } }
    public string InitNote { get; private set; }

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

    private sealed class Endpoint : IDisplayEndpoint
    {
        private readonly IntPtr _disp;
        private readonly uint _addrW;
        private readonly uint _addrR;

        public string BackendName { get { return "Intel IGCL"; } }
        public string OutputKey { get; private set; }
        public string EdidId { get; private set; }
        public string EdidName { get; private set; }
        public string EdidSummary { get; private set; }

        public Endpoint(IntPtr disp, uint addrW, uint addrR, string key, byte[] edid)
        {
            _disp = disp; _addrW = addrW; _addrR = addrR;
            OutputKey = key;
            EdidId = MstDdcPacket.ParseEdidId(edid);
            EdidName = MstDdcPacket.ParseEdidName(edid);
            EdidSummary = MstDdcPacket.ParseEdidSummary(edid);
        }

        public int DdcWriteRaw(byte[] payload)
        {
            byte[] tx = MstDdcPacket.BuildWritePayload(payload);
            byte[] data = new byte[128];
            Array.Copy(tx, data, Math.Min(tx.Length, 128));
            var args = new ctl_i2c_access_args_t
            {
                Size = (uint)Marshal.SizeOf(typeof(ctl_i2c_access_args_t)),
                Version = 0, DataSize = (uint)tx.Length,
                Address = _addrW, OpType = 2, Offset = 0x51, Flags = 2, RAD = 0, Data = data
            };
            uint res = ctlI2CAccess(_disp, ref args);
            if (res == 0x40000006)
                Console.WriteLine("  [Intel IGCL] INSUFFICIENT_PERMISSIONS (0x40000006): Run PowerShell as Administrator!");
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
            if (res != 0) return false;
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

    public List<IDisplayEndpoint> EnumerateDisplays()
    {
        var list = new List<IDisplayEndpoint>();
        try
        {
            var initArgs = new ctl_init_args_t
            {
                Size = (uint)Marshal.SizeOf(typeof(ctl_init_args_t)),
                Version = 0, AppVersion = 0x00010000, flags = 0, ApplicationUID = new byte[16]
            };
            uint res = ctlInit(ref initArgs, out _api);
            if (res != 0 || _api == IntPtr.Zero) { InitNote = "ctlInit=0x" + res.ToString("X8"); return list; }

            uint devCount = 0;
            res = ctlEnumerateDevices(_api, ref devCount, null);
            if (res != 0 || devCount == 0) { InitNote = "no devices"; return list; }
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
                        list.Add(new Endpoint(outs[d], addrW, addrR, "igcl:dev" + i + "/out" + d, edidBuf));
                }
            }
            InitNote = list.Count + " display(s)";
        }
        catch (Exception ex) { InitNote = ex.GetType().Name + ": " + ex.Message; }
        return list;
    }

    public void Dispose()
    {
        if (_api != IntPtr.Zero) { try { ctlClose(_api); } catch { } _api = IntPtr.Zero; }
    }
}

// ==================== UNIVERSAL MST9U6 CONTROLLER ====================
public class Mst9u6UniversalController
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

    private static bool VerifyHandshake(IDisplayEndpoint ep, int attempts, out string rawReply)
    {
        rawReply = "(none)";
        byte[] rx = new byte[10];
        for (int a = 0; a < attempts; a++)
        {
            if (a > 0) Thread.Sleep(120);
            Array.Clear(rx, 0, rx.Length);
            int wrc = ep.DdcWriteRaw(new byte[] { 0xCC, 0xF1 });
            if (wrc != 0) { rawReply = "write_err=0x" + wrc.ToString("X8"); continue; }
            Thread.Sleep(80);
            if (!ep.DdcReadRaw(rx)) { rawReply = "read_err"; continue; }
            rawReply = MstDdcPacket.HexBytes(rx, 8);
            if (rx[0] == 0x6E && rx[1] == 0x84 && rx[2] == 0xEF && rx[3] == 0xCD && rx[4] == 0xAB && rx[5] == 0x89)
            {
                byte chk = (byte)(0x50 ^ rx[0] ^ rx[1] ^ rx[2] ^ rx[3] ^ rx[4] ^ rx[5]);
                if (rx[6] == chk) return true;
                rawReply += " (bad_chk exp=0x" + chk.ToString("X2") + ")";
            }
        }
        return false;
    }

    private static string Read0xCCAscii(IDisplayEndpoint ep, byte subcmd)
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
                    return sb.ToString();
                }
            }
        }
        return "";
    }

    private static int ReadRiuByte(IDisplayEndpoint ep, uint addr)
    {
        byte[] cmd = new byte[] { 0xCC, 0xA8, (byte)(addr >> 24), (byte)(addr >> 16), (byte)(addr >> 8), (byte)(addr & 0xFF) };
        byte[] rx = new byte[8];
        int[] backoffs = new int[] { 0, 120, 160, 220, 300, 400, 500 };
        int lastErr = -1;
        for (int a = 0; a < backoffs.Length; a++)
        {
            if (a == 3)
            {
                string ignored;
                VerifyHandshake(ep, 1, out ignored);
            }
            if (backoffs[a] > 0) Thread.Sleep(backoffs[a]);
            Array.Clear(rx, 0, rx.Length);
            if (ep.DdcWriteRaw(cmd) != 0) { lastErr = -1; continue; }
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

    private static bool TryReadBlock(IDisplayEndpoint ep, uint baseAddr, int len, out byte[] block, out string failDetail)
    {
        block = new byte[len];
        failDetail = "";
        for (int i = 0; i < len; i++)
        {
            uint a = baseAddr + (uint)i;
            int b = ReadRiuByte(ep, a);
            if (b < 0)
            {
                failDetail = "0x" + a.ToString("X8") + " err=" + b;
                return false;
            }
            block[i] = (byte)b;
        }
        return true;
    }

    private static uint LeU32(byte[] b, int off)
    {
        return (uint)(b[off] | (b[off + 1] << 8) | (b[off + 2] << 16) | (b[off + 3] << 24));
    }

    private static int SetAndVerify(IDisplayEndpoint ep, uint addr, byte val)
    {
        byte[] cmd = new byte[] { 0xCC, 0xA7, (byte)(addr >> 24), (byte)(addr >> 16), (byte)(addr >> 8), (byte)(addr & 0xFF), val };
        int rb = -1;
        for (int a = 0; a < 3; a++)
        {
            if (a > 0) Thread.Sleep(120);
            ep.DdcWriteRaw(cmd);
            Thread.Sleep(80);
            rb = ReadRiuByte(ep, addr);
            if (rb == val) return rb;
        }
        return rb;
    }

    private static string FmtByte(int v) { return v >= 0 ? "0x" + v.ToString("X2") : "ERR(" + v + ")"; }

    private static bool ProbeAllPipes(IDisplayEndpoint ep, bool fullDump, out PipeInfo[] pipes, out List<PipeInfo> activePipes, out string failDetail)
    {
        pipes = new PipeInfo[]
        {
            new PipeInfo { Name = "SC0", BaseRatio = 0x0014230E, FilterAddr = 0x00142316 },
            new PipeInfo { Name = "SC1", BaseRatio = 0x0015230E, FilterAddr = 0x00152316 },
            new PipeInfo { Name = "SC2", BaseRatio = 0x0024230E, FilterAddr = 0x00242316 },
            new PipeInfo { Name = "SC3", BaseRatio = 0x0025230E, FilterAddr = 0x00252316 }
        };
        activePipes = new List<PipeInfo>();
        failDetail = "";
        Thread.Sleep(20);
        for (int i = 0; i < pipes.Length; i++)
        {
            if (!fullDump && i > 0)
            {
                // Fast pre-check: HSP enable byte (BK23_11 = BaseRatio + 3) is 0x01 only on active 2x pipes
                int hspHi = ReadRiuByte(ep, pipes[i].BaseRatio + 3);
                if (hspHi < 0)
                {
                    failDetail = pipes[i].Name + " @ 0x" + (pipes[i].BaseRatio + 3).ToString("X8") + " err=" + hspHi;
                    return false;
                }
                if (hspHi != 0x01)
                {
                    pipes[i].Raw = new byte[10];
                    pipes[i].IsActiveFhd2x = false;
                    continue;
                }
            }
            byte[] blk;
            string blkErr;
            if (!TryReadBlock(ep, pipes[i].BaseRatio, 10, out blk, out blkErr))
            {
                failDetail = pipes[i].Name + " @ " + blkErr;
                return false;
            }
            pipes[i].Raw = blk;
            pipes[i].Hsp = LeU32(blk, 0);
            pipes[i].Vsp = LeU32(blk, 4);
            pipes[i].FilterH = blk[8];
            pipes[i].FilterV = blk[9];
            pipes[i].IsActiveFhd2x = (pipes[i].Hsp == 0x01080000 && pipes[i].Vsp == 0x00000000);
            if (pipes[i].IsActiveFhd2x) activePipes.Add(pipes[i]);
        }
        return true;
    }

    private static void DumpPipeDetails(IDisplayEndpoint ep, PipeInfo[] pipes, bool extended)
    {
        for (int i = 0; i < pipes.Length; i++)
        {
            Console.WriteLine("  [DIAG] " + pipes[i].Name + " 0x" + pipes[i].BaseRatio.ToString("X8") + "..17: [" + MstDdcPacket.HexBytes(pipes[i].Raw, 10) + "] " + (pipes[i].IsActiveFhd2x ? "<-- ACTIVE 2x HSP" : "(idle)"));
            Console.WriteLine("         HSP=0x" + pipes[i].Hsp.ToString("X8") + " VSP=0x" + pipes[i].Vsp.ToString("X8") + " BK23_16=0x" + pipes[i].FilterH.ToString("X2") + " BK23_17=0x" + pipes[i].FilterV.ToString("X2"));
        }
        if (extended)
        {
            byte[] ext;
            string ignored;
            if (TryReadBlock(ep, 0x00142318, 16, out ext, out ignored))
                Console.WriteLine("  [DIAG] SC0 BK23_18..27 : [" + MstDdcPacket.HexBytes(ext, 16) + "]");
            if (TryReadBlock(ep, 0x0014234E, 11, out ext, out ignored))
                Console.WriteLine("  [DIAG] SC0 BK23_4E..58 : [" + MstDdcPacket.HexBytes(ext, 11) + "] BK23_56=0x" + ext[8].ToString("X2"));
            if (TryReadBlock(ep, 0x0014810E, 11, out ext, out ignored))
                Console.WriteLine("  [DIAG] SC0 BK81_0E..18 : [" + MstDdcPacket.HexBytes(ext, 11) + "] BK81_16=0x" + ext[8].ToString("X2"));
        }
    }

    // Returns: 0 = ok/applied, 1 = skipped (not in Dual-Mode under -All), 2 = refused/error
    private static int ProcessTarget(IDisplayEndpoint target, string mode, bool experimental, bool verbose, bool multiMode)
    {
        string knownDesc;
        bool verifiedTarget = MstDdcPacket.VERIFIED_MODELS.TryGetValue(target.EdidId, out knownDesc);

        Console.WriteLine("Target : " + target.EdidSummary + " via " + target.BackendName + " [" + target.OutputKey + "]" + (verifiedTarget ? " [" + knownDesc + "]" : " [UNLISTED]"));

        if (!verifiedTarget && mode != "status" && !experimental)
        {
            Console.WriteLine("Refused (SAFE): '" + target.EdidId + "' is not in the verified whitelist.");
            Console.WriteLine("First run read-only '-Mode status -EdidId " + target.EdidId + " -Output " + target.OutputKey + " -VerboseDiag', then add '-Experimental' for '-Mode test'.");
            return 2;
        }

        string hsOut;
        if (!VerifyHandshake(target, 4, out hsOut))
        {
            Console.WriteLine("ERROR: MStar 0xCC 0xF1 handshake failed (raw: " + hsOut + "). Check OSD DDC/CI=On, cable/driver, or Admin rights on Intel.");
            return 2;
        }
        if (verbose)
        {
            Console.WriteLine("  [DIAG] 0xCC 0xF1 : PASS [" + hsOut + "]");
            string v3a = Read0xCCAscii(target, 0x3A);
            string v36 = Read0xCCAscii(target, 0x36);
            if (v3a != "") Console.WriteLine("  [DIAG] 0xCC 0x3A : \"" + v3a + "\"");
            if (v36 != "") Console.WriteLine("  [DIAG] 0xCC 0x36 : \"" + v36 + "\"");
        }

        PipeInfo[] tPipes;
        List<PipeInfo> tActive;
        string probeErr;
        if (!ProbeAllPipes(target, verbose, out tPipes, out tActive, out probeErr))
        {
            Console.WriteLine("ERROR: RIU read failed (" + probeErr + "). Wait 1-2s after mode switch or close other DDC/CI apps and retry.");
            return 2;
        }
        if (verbose) DumpPipeDetails(target, tPipes, mode == "status");

        bool sc0Ok2x = tPipes[0].IsActiveFhd2x && tPipes[0].FilterV == 0x00;
        bool allFiltersKnown = (tActive.Count > 0);
        bool allInteger = (tActive.Count > 0);
        bool allStock = (tActive.Count > 0);
        var sum = new List<string>();
        foreach (var p in tActive)
        {
            sum.Add(p.Name + "=0x" + p.FilterH.ToString("X2"));
            if (p.FilterH != 0x03 && p.FilterH != 0x00) allFiltersKnown = false;
            if (p.FilterH != 0x00) allInteger = false;
            if (p.FilterH != 0x03) allStock = false;
        }

        if (mode == "status")
        {
            if (!sc0Ok2x)
                Console.WriteLine("State: Not in 1920x1080 Dual-Mode (SC0 HSP=0x" + tPipes[0].Hsp.ToString("X8") + " VSP=0x" + tPipes[0].Vsp.ToString("X8") + " VSP_Filter=0x" + tPipes[0].FilterV.ToString("X2") + ")");
            else if (allInteger)
                Console.WriteLine("State: Native 2x2 Integer Scaling ACTIVE (" + string.Join(" ", sum.ToArray()) + ")");
            else if (allStock)
                Console.WriteLine("State: Stock Bilinear (" + string.Join(" ", sum.ToArray()) + ")");
            else
                Console.WriteLine("State: Unexpected/Mixed (" + string.Join(" ", sum.ToArray()) + ")");
            return 0;
        }

        if (!sc0Ok2x)
        {
            if (multiMode)
            {
                Console.WriteLine("Skipped: not currently in 1920x1080 Dual-Mode.");
                return 1;
            }
            Console.WriteLine("Refused (SAFE): switch monitor to 1920x1080 Dual-Mode first (expected SC0 HSP=0x01080000, VSP=0x00000000, VSP_Filter=0x00).");
            return 2;
        }
        if (!allFiltersKnown)
        {
            Console.WriteLine("Refused (SAFE): unexpected initial SC_BK23_16 (" + string.Join(" ", sum.ToArray()) + "). Re-run with -VerboseDiag to inspect.");
            return 2;
        }

        if (mode == "on")
        {
            var rbList = new List<string>();
            foreach (var p in tActive)
                rbList.Add(p.Name + "=" + FmtByte(SetAndVerify(target, p.FilterAddr, 0x00)));
            Console.WriteLine("Set 0x00 (Nearest/Integer) on " + tActive.Count + " pipe(s). Readback: " + string.Join(" ", rbList.ToArray()));
        }
        else if (mode == "off")
        {
            var rbList = new List<string>();
            foreach (var p in tActive)
                rbList.Add(p.Name + "=" + FmtByte(SetAndVerify(target, p.FilterAddr, 0x03)));
            Console.WriteLine("Restored 0x03 (Bilinear) on " + tActive.Count + " pipe(s). Readback: " + string.Join(" ", rbList.ToArray()));
        }
        else if (mode == "test")
        {
            Console.WriteLine("Testing 0x00 (Nearest/Integer) on " + tActive.Count + " pipe(s) for 7 seconds (check BOTH left & right halves of screen)...");
            var durList = new List<string>();
            foreach (var p in tActive)
                durList.Add(p.Name + "=" + FmtByte(SetAndVerify(target, p.FilterAddr, 0x00)));
            Console.WriteLine("During : " + string.Join(" ", durList.ToArray()));
            Thread.Sleep(7000);
            var aftList = new List<string>();
            foreach (var p in tActive)
                aftList.Add(p.Name + "=" + FmtByte(SetAndVerify(target, p.FilterAddr, 0x03)));
            Console.WriteLine("After  : " + string.Join(" ", aftList.ToArray()) + " (restored)");
        }
        return 0;
    }

    public static int Run(string mode, string requestedEdid, string requestedOutput, bool applyAll, bool experimental, bool verbose)
    {
        var providers = new IDisplayProvider[]
        {
            new NvApiProvider(),
            new Adl2Provider(),
            new IgclProvider()
        };

        try
        {
            var allDisplays = new List<IDisplayEndpoint>();
            foreach (var p in providers)
            {
                var found = p.EnumerateDisplays();
                allDisplays.AddRange(found);
                if (verbose || mode == "scan")
                    Console.WriteLine("[SCAN] " + p.VendorName + ": " + p.InitNote);
            }

            if (allDisplays.Count == 0)
            {
                Console.WriteLine("No active displays found on NVIDIA NVAPI, AMD ADL2, or Intel IGCL.");
                return 1;
            }

            // Count EDID occurrences so scan/prompts know when duplicate models are attached
            var edidCounts = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
            foreach (var ep in allDisplays)
            {
                int c;
                edidCounts.TryGetValue(ep.EdidId, out c);
                edidCounts[ep.EdidId] = c + 1;
            }

            // ---- MODE: SCAN (100% Read-Only Discovery Across All Monitors) ----
            if (mode == "scan")
            {
                Console.WriteLine("======================================================================");
                Console.WriteLine("Universal MediaTek MST9U6 Dual-Mode Scanner (100% READ-ONLY)");
                Console.WriteLine("======================================================================");
                foreach (var ep in allDisplays)
                {
                    string modelNote;
                    bool isVerified = MstDdcPacket.VERIFIED_MODELS.TryGetValue(ep.EdidId, out modelNote);
                    string outFlag = (edidCounts[ep.EdidId] > 1) ? " -Output " + ep.OutputKey : "";
                    Console.WriteLine("\nDisplay [" + ep.BackendName + " / " + ep.OutputKey + "]");
                    Console.WriteLine("  EDID     : " + ep.EdidSummary + (isVerified ? "  [VERIFIED: " + modelNote + "]" : "  [UNLISTED]"));

                    string hsRaw;
                    if (!VerifyHandshake(ep, 2, out hsRaw))
                    {
                        Console.WriteLine("  0xCC 0xF1: NOT MStar/MediaTek or 0xCC closed (raw: " + hsRaw + ")");
                        continue;
                    }
                    Console.WriteLine("  0xCC 0xF1: PASS [" + hsRaw + "]  <-- Open MediaTek/MStar 0xCC!");
                    string v3a = Read0xCCAscii(ep, 0x3A);
                    string v36 = Read0xCCAscii(ep, 0x36);
                    if (v3a != "") Console.WriteLine("  0xCC 0x3A: \"" + v3a + "\"");
                    if (v36 != "") Console.WriteLine("  0xCC 0x36: \"" + v36 + "\"");

                    PipeInfo[] pipes;
                    List<PipeInfo> activePipes;
                    string scanProbeErr;
                    if (!ProbeAllPipes(ep, true, out pipes, out activePipes, out scanProbeErr))
                    {
                        Console.WriteLine("  RIU Probe: Read error (" + scanProbeErr + ").");
                        continue;
                    }
                    DumpPipeDetails(ep, pipes, verbose);

                    bool sc0Ok = pipes[0].IsActiveFhd2x && pipes[0].FilterV == 0x00;
                    bool allKnown = (activePipes.Count > 0);
                    foreach (var ap in activePipes)
                        if (ap.FilterH != 0x03 && ap.FilterH != 0x00) allKnown = false;

                    if (sc0Ok && allKnown)
                    {
                        if (isVerified)
                            Console.WriteLine("  Verdict  : COMPATIBLE (Verified) -> run: -Mode test -EdidId " + ep.EdidId + outFlag);
                        else
                            Console.WriteLine("  Verdict  : LIKELY COMPATIBLE (Unlisted MST9U6 in 2x Dual-Mode!) -> test safely with: -Mode test -EdidId " + ep.EdidId + outFlag + " -Experimental -VerboseDiag");
                    }
                    else
                    {
                        Console.WriteLine("  Verdict  : Open 0xCC detected, but NOT currently in 1920x1080 hybrid Dual-Mode (switch monitor to 1080p Dual-Mode and re-run -Mode scan).");
                    }
                }
                return 0;
            }

            if (applyAll && experimental && string.IsNullOrWhiteSpace(requestedEdid))
            {
                Console.WriteLine("Refused (SAFE): -All with -Experimental requires an explicit -EdidId <ID>.");
                return 1;
            }

            // ---- TARGET SELECTION (Optional -Output, -EdidId, or Verified Whitelist) ----
            var candidates = new List<IDisplayEndpoint>();
            if (!string.IsNullOrWhiteSpace(requestedOutput))
            {
                string wantOut = requestedOutput.Trim();
                foreach (var ep in allDisplays)
                    if (string.Equals(ep.OutputKey, wantOut, StringComparison.OrdinalIgnoreCase))
                        candidates.Add(ep);

                if (candidates.Count == 0)
                {
                    Console.WriteLine("Requested Output '" + wantOut + "' not found. Connected displays:");
                    foreach (var ep in allDisplays)
                        Console.WriteLine("  - " + ep.BackendName + " [" + ep.OutputKey + "]: " + ep.EdidSummary);
                    return 1;
                }
            }
            else
            {
                candidates.AddRange(allDisplays);
            }

            var matches = new List<IDisplayEndpoint>();
            if (!string.IsNullOrWhiteSpace(requestedEdid))
            {
                string want = requestedEdid.Trim();
                foreach (var ep in candidates)
                    if (string.Equals(ep.EdidId, want, StringComparison.OrdinalIgnoreCase))
                        matches.Add(ep);

                if (matches.Count == 0)
                {
                    Console.WriteLine("Requested EDID '" + want + "' not found" + (!string.IsNullOrWhiteSpace(requestedOutput) ? " on output '" + requestedOutput + "'" : "") + ". Connected displays:");
                    foreach (var ep in allDisplays)
                        Console.WriteLine("  - " + ep.BackendName + " [" + ep.OutputKey + "]: " + ep.EdidSummary);
                    return 1;
                }
            }
            else if (!string.IsNullOrWhiteSpace(requestedOutput))
            {
                // Explicit -Output selected a single specific port directly
                matches.AddRange(candidates);
            }
            else
            {
                foreach (var ep in candidates)
                    if (MstDdcPacket.VERIFIED_MODELS.ContainsKey(ep.EdidId))
                        matches.Add(ep);

                if (matches.Count == 0)
                {
                    Console.WriteLine("No verified MST9U6 Dual-Mode monitor (" + string.Join(", ", new List<string>(MstDdcPacket.VERIFIED_MODELS.Keys).ToArray()) + ") found.");
                    Console.WriteLine("Connected displays:");
                    foreach (var ep in allDisplays)
                        Console.WriteLine("  - " + ep.BackendName + " [" + ep.OutputKey + "]: " + ep.EdidSummary);
                    Console.WriteLine("Tip: to check an unlisted MediaTek Dual-Mode monitor safely (read-only), run:");
                    Console.WriteLine("  .\\mst9u6_dualmode_integer.ps1 -Mode scan");
                    return 1;
                }
            }

            if (matches.Count > 1 && !applyAll)
            {
                Console.WriteLine("Multiple matching displays found (" + matches.Count + "). Pick ONE with -Output <key>, or pass -All to act on all active Dual-Mode displays:");
                foreach (var ep in matches)
                    Console.WriteLine("  -Output " + ep.OutputKey + "  |  -EdidId " + ep.EdidId + "  |  " + ep.BackendName + ": " + ep.EdidSummary);
                return 1;
            }

            if (matches.Count == 1 && !applyAll)
                return ProcessTarget(matches[0], mode, experimental, verbose, false) == 0 ? 0 : 1;

            int okCount = 0;
            int skipCount = 0;
            int errCount = 0;
            for (int i = 0; i < matches.Count; i++)
            {
                if (i > 0) Console.WriteLine();
                int r = ProcessTarget(matches[i], mode, experimental, verbose, true);
                if (r == 0) okCount++;
                else if (r == 1) skipCount++;
                else errCount++;
            }
            if (matches.Count > 1)
                Console.WriteLine("\nSummary (-All): applied/checked=" + okCount + ", skipped(not Dual-Mode)=" + skipCount + ", errors/refused=" + errCount);

            if (mode == "status") return errCount == 0 ? 0 : 1;
            return (okCount > 0 && errCount == 0) ? 0 : 1;
        }
        finally
        {
            foreach (var p in providers) p.Dispose();
        }
    }
}
"@

Add-Type -TypeDefinition $code
$rc = [Mst9u6UniversalController]::Run($Mode, $EdidId, $Output, [bool]$All, [bool]$Experimental, [bool]$VerboseDiag)
exit $rc
