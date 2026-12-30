param(
    [ValidateSet("status", "test", "on", "off")]
    [string]$Mode = "status",
    [string]$Output = "",
    [switch]$All
)

# ============================================================================
# KTC M27P6S (MT9802 / MST9U6, EDID: SKG27AE) Dual-Mode 1920x1080 @ 320 Hz
# Volatile 2x2 Nearest-Neighbor Override (SC0 0x00142316 + SC1 0x00152316)
# (NVIDIA NVAPI + AMD ADL2 + Intel IGCL)
#
# Usage:
#   powershell -ExecutionPolicy Bypass -File .\ktc_hsp_integer.ps1 -Mode status
#   powershell -ExecutionPolicy Bypass -File .\ktc_hsp_integer.ps1 -Mode on
#   powershell -ExecutionPolicy Bypass -File .\ktc_hsp_integer.ps1 -Mode off
#   powershell -ExecutionPolicy Bypass -File .\ktc_hsp_integer.ps1 -Mode test
# Multi-monitor (multiple SKG27AE connected — run -Mode status first to list <output_key> values):
#   powershell -ExecutionPolicy Bypass -File .\ktc_hsp_integer.ps1 -Mode on -Output <output_key>
#   powershell -ExecutionPolicy Bypass -File .\ktc_hsp_integer.ps1 -Mode on -All
# (Intel GPUs require running PowerShell as Administrator.)
# ============================================================================

$code = @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

public interface IKtcDisplayEndpoint
{
    string BackendName { get; }
    string OutputKey { get; }
    string EdidId { get; }
    string EdidSummary { get; }
    int DdcWriteRaw(byte[] payload);
    bool DdcReadRaw(byte[] rx);
}

public interface IKtcDisplayProvider : IDisposable
{
    string VendorName { get; }
    string LastError { get; }
    List<IKtcDisplayEndpoint> EnumerateDisplays();
}

public static class DdcPacket
{
    public const string TARGET_EDID_ID = "SKG27AE";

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
}

// ==================== 1. NVIDIA NVAPI (VERIFIED LIVE) ====================
public class NvApiProvider : IKtcDisplayProvider
{
    public string VendorName { get { return "NVIDIA NVAPI"; } }
    public string LastError { get; private set; }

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

    private sealed class Endpoint : IKtcDisplayEndpoint
    {
        private readonly NvAPI_I2CWrite_t _w;
        private readonly NvAPI_I2CRead_t _r;
        private readonly IntPtr _gpu;
        private readonly uint _mask;

        public string BackendName { get { return "NVIDIA NVAPI"; } }
        public string OutputKey { get; private set; }
        public string EdidId { get; private set; }
        public string EdidSummary { get; private set; }

        public Endpoint(NvAPI_I2CWrite_t w, NvAPI_I2CRead_t r, IntPtr gpu, uint mask, string key, byte[] edid)
        {
            _w = w; _r = r; _gpu = gpu; _mask = mask;
            OutputKey = key;
            EdidId = DdcPacket.ParseEdidId(edid);
            EdidSummary = DdcPacket.ParseEdidSummary(edid);
        }

        public int DdcWriteRaw(byte[] payload)
        {
            byte[] tx = DdcPacket.BuildWritePayload(payload);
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

    public List<IKtcDisplayEndpoint> EnumerateDisplays()
    {
        var list = new List<IKtcDisplayEndpoint>();
        try
        {
            var init = GetFunc<NvAPI_Initialize_t>(0x0150E828);
            var enumGpus = GetFunc<NvAPI_EnumPhysicalGPUs_t>(0xE5AC921F);
            var getActive = GetFunc<NvAPI_GPU_GetActiveOutputs_t>(0xE3E89B6F);
            var getEdid = GetFunc<NvAPI_GPU_GetEDID_t>(0x37D32E69);
            var w = GetFunc<NvAPI_I2CWrite_t>(0xE812EB07);
            var r = GetFunc<NvAPI_I2CRead_t>(0x2FDE12C5);
            if (init == null || init() != 0) return list;

            IntPtr[] gpus = new IntPtr[64]; uint count = 0;
            if (enumGpus(gpus, out count) != 0) return list;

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
                        list.Add(new Endpoint(w, r, gpus[g], m, "nvapi:gpu" + g + "/out" + bit, edid.EDID_Data));
                }
            }
        }
        catch (Exception ex) { LastError = ex.Message; }
        return list;
    }

    public void Dispose() { }
}

// ==================== 2. AMD ADL2 (atiadlxx.dll - VERIFIED LIVE) ====================
public class Adl2Provider : IKtcDisplayProvider
{
    public string VendorName { get { return "AMD ADL2 (atiadlxx.dll)"; } }
    public string LastError { get; private set; }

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

    private sealed class Endpoint : IKtcDisplayEndpoint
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
            EdidId = DdcPacket.ParseEdidId(edid);
            EdidSummary = DdcPacket.ParseEdidSummary(edid);
        }

        public int DdcWriteRaw(byte[] payload)
        {
            byte[] body = DdcPacket.BuildWritePayload(payload);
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

    public List<IKtcDisplayEndpoint> EnumerateDisplays()
    {
        var list = new List<IKtcDisplayEndpoint>();
        var dedup = new HashSet<string>();
        try
        {
            _allocCb = new ADL_Main_Memory_Alloc_t(AllocMem);
            if (ADL2_Main_Control_Create(_allocCb, 1, out _ctx) != 0 || _ctx == IntPtr.Zero) return list;
            int numAdapters = 0;
            if (ADL2_Adapter_NumberOfAdapters_Get(_ctx, out numAdapters) != 0 || numAdapters <= 0) return list;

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
                        string id = DdcPacket.ParseEdidId(edid.cEDIDData);
                        string physKey = info.displayID.iDisplayPhysicalAdapterIndex + ":" + info.displayID.iDisplayPhysicalIndex + ":" + id;
                        if (dedup.Add(physKey))
                            list.Add(new Endpoint(_ctx, a, dispIdx, "adl2:adp" + a + "/disp" + dispIdx, edid.cEDIDData));
                    }
                }
            }
        }
        catch (Exception ex) { LastError = ex.Message; }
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
public class IgclProvider : IKtcDisplayProvider
{
    public string VendorName { get { return "Intel IGCL (ControlLib.dll)"; } }
    public string LastError { get; private set; }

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

    private sealed class Endpoint : IKtcDisplayEndpoint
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
            EdidId = DdcPacket.ParseEdidId(edid);
            EdidSummary = DdcPacket.ParseEdidSummary(edid);
        }

        public int DdcWriteRaw(byte[] payload)
        {
            byte[] tx = DdcPacket.BuildWritePayload(payload);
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

    public List<IKtcDisplayEndpoint> EnumerateDisplays()
    {
        var list = new List<IKtcDisplayEndpoint>();
        try
        {
            var initArgs = new ctl_init_args_t
            {
                Size = (uint)Marshal.SizeOf(typeof(ctl_init_args_t)),
                Version = 0, AppVersion = 0x00010000, flags = 0, ApplicationUID = new byte[16]
            };
            uint res = ctlInit(ref initArgs, out _api);
            if (res != 0 || _api == IntPtr.Zero) { LastError = "ctlInit=0x" + res.ToString("X8"); return list; }

            uint devCount = 0;
            res = ctlEnumerateDevices(_api, ref devCount, null);
            if (res != 0 || devCount == 0) { LastError = "enumDev=0x" + res.ToString("X8") + " cnt=" + devCount; return list; }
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
        }
        catch (Exception ex) { LastError = ex.GetType().Name + ": " + ex.Message; }
        return list;
    }

    public void Dispose()
    {
        if (_api != IntPtr.Zero) { try { ctlClose(_api); } catch { } _api = IntPtr.Zero; }
    }
}

// ==================== MAIN CONTROLLER ====================
public class KtcHspControl
{
    // MT9802 drives Dual-Mode 3840x1080 via 2 parallel scaler pipes:
    //   SC0 (0x0014xxxx) = Left half  (x = 0..1919)
    //   SC1 (0x0015xxxx) = Right half (x = 1920..3839)
    private const uint REG_SC0_HSP_RATIO  = 0x0014230E;
    private const uint REG_SC0_VSP_RATIO  = 0x00142312;
    private const uint REG_SC0_HSP_FILTER = 0x00142316;
    private const uint REG_SC1_HSP_RATIO  = 0x0015230E;
    private const uint REG_SC1_HSP_FILTER = 0x00152316;

    private static bool VerifyHandshake(IKtcDisplayEndpoint t, int attempts)
    {
        byte[] rx = new byte[10];
        for (int a = 0; a < attempts; a++)
        {
            if (a > 0) Thread.Sleep(120);
            Array.Clear(rx, 0, rx.Length);
            if (t.DdcWriteRaw(new byte[] { 0xCC, 0xF1 }) != 0) continue;
            Thread.Sleep(80);
            if (!t.DdcReadRaw(rx)) continue;
            if (rx[0] == 0x6E && rx[1] == 0x84 && rx[2] == 0xEF && rx[3] == 0xCD && rx[4] == 0xAB && rx[5] == 0x89)
            {
                byte chk = (byte)(0x50 ^ rx[0] ^ rx[1] ^ rx[2] ^ rx[3] ^ rx[4] ^ rx[5]);
                if (rx[6] == chk) return true;
            }
        }
        return false;
    }

    private static int ReadRiuByte(IKtcDisplayEndpoint t, uint addr)
    {
        byte[] cmd = new byte[] { 0xCC, 0xA8, (byte)(addr >> 24), (byte)(addr >> 16), (byte)(addr >> 8), (byte)(addr & 0xFF) };
        byte[] rx = new byte[8];
        int[] backoffs = new int[] { 0, 120, 160, 220, 300, 400, 500 };
        int lastErr = -1;
        for (int a = 0; a < backoffs.Length; a++)
        {
            if (a == 3) VerifyHandshake(t, 1);
            if (backoffs[a] > 0) Thread.Sleep(backoffs[a]);
            Array.Clear(rx, 0, rx.Length);
            if (t.DdcWriteRaw(cmd) != 0) { lastErr = -1; continue; }
            Thread.Sleep(80);
            if (!t.DdcReadRaw(rx)) { lastErr = -2; continue; }
            if (rx[0] != 0x6E || rx[1] != 0x81) { lastErr = -3; continue; }
            byte chk = (byte)(0x50 ^ rx[0] ^ rx[1] ^ rx[2]);
            if (rx[3] != chk) { lastErr = -4; continue; }
            Thread.Sleep(25);
            return rx[2];
        }
        return lastErr;
    }

    private static bool TryReadU32LE(IKtcDisplayEndpoint t, uint baseAddr, out uint val)
    {
        val = 0;
        for (uint i = 0; i < 4; i++)
        {
            int b = ReadRiuByte(t, baseAddr + i);
            if (b < 0) return false;
            val |= (uint)b << (int)(i * 8);
        }
        return true;
    }

    private static int SetAndVerify(IKtcDisplayEndpoint t, uint addr, byte val)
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

    private static int ProcessDisplay(IKtcDisplayEndpoint active, string mode, bool multiMode)
    {
        Console.WriteLine("Backend: " + active.BackendName + " [" + active.OutputKey + "] (EDID locked: " + active.EdidSummary + ")");
        if (!VerifyHandshake(active, 4))
        {
            Console.WriteLine("ERROR: MStar 0xCC 0xF1 handshake failed (check Admin rights on Intel or cable/driver).");
            return 2;
        }
        Thread.Sleep(20);

        uint hsp0 = 0, vsp0 = 0, hsp1 = 0;
        bool okRatio = TryReadU32LE(active, REG_SC0_HSP_RATIO, out hsp0)
                    && TryReadU32LE(active, REG_SC0_VSP_RATIO, out vsp0)
                    && TryReadU32LE(active, REG_SC1_HSP_RATIO, out hsp1);
        int f0 = ReadRiuByte(active, REG_SC0_HSP_FILTER);
        int f1 = ReadRiuByte(active, REG_SC1_HSP_FILTER);
        Console.WriteLine("SC0(L): HSP=0x" + hsp0.ToString("X8") + " VSP=0x" + vsp0.ToString("X8") + " Filter=" + FmtByte(f0));
        Console.WriteLine("SC1(R): HSP=0x" + hsp1.ToString("X8") + " Filter=" + FmtByte(f1));

        bool isDualModeFhd = okRatio && hsp0 == 0x01080000 && vsp0 == 0x00000000 && hsp1 == 0x01080000;

        if (mode == "status")
        {
            if (!okRatio) { Console.WriteLine("State: RATIO_READ_ERR"); return 2; }
            if (!isDualModeFhd) Console.WriteLine("State: Not in 1920x1080 Dual-Mode (e.g. 4K 160 Hz)");
            else if (f0 == 0x00 && f1 == 0x00) Console.WriteLine("State: Native 2x2 Integer Scaling ACTIVE (SC0=0x00, SC1=0x00)");
            else if (f0 == 0x03 && f1 == 0x03) Console.WriteLine("State: Stock Bilinear (SC0=0x03, SC1=0x03)");
            else Console.WriteLine("State: Mixed (SC0=" + FmtByte(f0) + ", SC1=" + FmtByte(f1) + ")");
            return 0;
        }

        if (!isDualModeFhd)
        {
            if (multiMode) { Console.WriteLine("Skipped: not in 1920x1080 Dual-Mode."); return 1; }
            Console.WriteLine("Refused: switch monitor to 1920x1080 Dual-Mode first (expected SC0/SC1 HSP=0x01080000, VSP=0x00000000).");
            return 2;
        }

        if (mode == "on")
        {
            int a0 = SetAndVerify(active, REG_SC0_HSP_FILTER, 0x00);
            int a1 = SetAndVerify(active, REG_SC1_HSP_FILTER, 0x00);
            Console.WriteLine("Set 0x00 (Bypass/Nearest) on BOTH halves. Readback: SC0(L)=" + FmtByte(a0) + " SC1(R)=" + FmtByte(a1));
            return (a0 == 0x00 && a1 == 0x00) ? 0 : 2;
        }
        else if (mode == "off")
        {
            int a0 = SetAndVerify(active, REG_SC0_HSP_FILTER, 0x03);
            int a1 = SetAndVerify(active, REG_SC1_HSP_FILTER, 0x03);
            Console.WriteLine("Restored 0x03 (Bilinear) on BOTH halves. Readback: SC0(L)=" + FmtByte(a0) + " SC1(R)=" + FmtByte(a1));
            return (a0 == 0x03 && a1 == 0x03) ? 0 : 2;
        }
        else if (mode == "test")
        {
            Console.WriteLine("Writing 0x00 to BOTH SC0(L) & SC1(R) for 7 seconds...");
            int d0 = SetAndVerify(active, REG_SC0_HSP_FILTER, 0x00);
            int d1 = SetAndVerify(active, REG_SC1_HSP_FILTER, 0x00);
            Console.WriteLine("Readback DURING: SC0(L)=" + FmtByte(d0) + " SC1(R)=" + FmtByte(d1));
            Thread.Sleep(7000);
            int r0 = SetAndVerify(active, REG_SC0_HSP_FILTER, 0x03);
            int r1 = SetAndVerify(active, REG_SC1_HSP_FILTER, 0x03);
            Console.WriteLine("Restored 0x03. Readback AFTER: SC0(L)=" + FmtByte(r0) + " SC1(R)=" + FmtByte(r1));
            return (d0 == 0x00 && d1 == 0x00 && r0 == 0x03 && r1 == 0x03) ? 0 : 2;
        }
        return 0;
    }

    public static int Run(string mode, string requestedOutput, bool applyAll)
    {
        var igcl = new IgclProvider();
        var providers = new IKtcDisplayProvider[] { new NvApiProvider(), new Adl2Provider(), igcl };
        try
        {
            var matches = new List<IKtcDisplayEndpoint>();
            foreach (var p in providers)
            {
                foreach (var ep in p.EnumerateDisplays())
                {
                    if (!string.Equals(ep.EdidId, DdcPacket.TARGET_EDID_ID, StringComparison.OrdinalIgnoreCase)) continue;
                    if (!string.IsNullOrWhiteSpace(requestedOutput) && !string.Equals(ep.OutputKey, requestedOutput.Trim(), StringComparison.OrdinalIgnoreCase)) continue;
                    matches.Add(ep);
                }
            }

            if (matches.Count == 0)
            {
                Console.WriteLine("SKG27AE not found on NVIDIA NVAPI, AMD ADL2, or Intel IGCL" + (!string.IsNullOrWhiteSpace(requestedOutput) ? " for -Output '" + requestedOutput + "'" : "") + ".");
                if (!string.IsNullOrEmpty(igcl.LastError)) Console.WriteLine("  Intel IGCL detail: " + igcl.LastError);
                return 1;
            }

            if (matches.Count > 1 && !applyAll)
            {
                Console.WriteLine("Multiple SKG27AE monitors found (" + matches.Count + "). Pick ONE with -Output <key>, or pass -All to apply to all active Dual-Mode displays:");
                foreach (var ep in matches)
                    Console.WriteLine("  -Output " + ep.OutputKey + "  |  " + ep.BackendName + ": " + ep.EdidSummary);
                return 1;
            }

            if (matches.Count == 1 && !applyAll)
                return ProcessDisplay(matches[0], mode, false) == 0 ? 0 : 1;

            int okCount = 0, skipCount = 0, errCount = 0;
            for (int i = 0; i < matches.Count; i++)
            {
                if (i > 0) Console.WriteLine();
                int r = ProcessDisplay(matches[i], mode, true);
                if (r == 0) okCount++;
                else if (r == 1) skipCount++;
                else errCount++;
            }
            if (matches.Count > 1)
                Console.WriteLine("\nSummary (-All): applied/checked=" + okCount + ", skipped(not Dual-Mode)=" + skipCount + ", errors=" + errCount);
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
$rc = [KtcHspControl]::Run($Mode, $Output, [bool]$All)
exit $rc
