param(
    [ValidateSet("status", "test", "on", "off")]
    [string]$Mode = "status",
    [string]$EdidId = "LHCFFFF"
)

# Titan Army P275MV Plus (MT9802 / MST9U6, FW M001)
# Dual-Mode 1920x1080 @ 320 Hz Volatile Dual-Pipe Integer Scaling Controller
#
# Usage:
#   powershell -ExecutionPolicy Bypass -File .\titan_p275mv_plus_hsp_integer.ps1 -Mode status   (Read-Only Probe)
#   powershell -ExecutionPolicy Bypass -File .\titan_p275mv_plus_hsp_integer.ps1 -Mode test     (7-second volatile preview)
#   powershell -ExecutionPolicy Bypass -File .\titan_p275mv_plus_hsp_integer.ps1 -Mode on       (Enable 2x2 Integer Scaling)
#   powershell -ExecutionPolicy Bypass -File .\titan_p275mv_plus_hsp_integer.ps1 -Mode off      (Restore stock Bilinear 0x03)
#   (Optional if retail EEPROM uses a custom EDID ID: -EdidId "XXXXXXX")
#
# Notes:
# - 100% volatile RIU writes (SC0 0x00142316 & SC1 0x00152316). Never writes to SPI flash or EEPROM.
# - NVIDIA NVAPI & AMD ADL2 work without Admin rights. Intel IGCL requires an Administrator terminal.

$code = @"
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Threading;

public interface ITitanRawDdcTransport : IDisposable
{
    string VendorName { get; }
    List<string> DetectedDisplays { get; }
    bool TryBindTarget(string targetEdidId);
    int DdcWriteRaw(byte[] payload);
    bool DdcReadRaw(byte[] rx);
}

public static class TitanDdcPacket
{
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
        if (edid == null || edid.Length < 126) return "";
        int[] offs = new int[] { 0x36, 0x48, 0x5A, 0x6C };
        foreach (int o in offs)
        {
            if (edid[o] == 0 && edid[o + 1] == 0 && edid[o + 2] == 0 && edid[o + 3] == 0xFC)
            {
                string s = System.Text.Encoding.ASCII.GetString(edid, o + 5, 13);
                return s.Trim('\0', '\r', '\n', ' ');
            }
        }
        return "";
    }
}

// ==================== 1. NVIDIA NVAPI ====================
public class TitanNvApiTransport : ITitanRawDdcTransport
{
    public string VendorName { get { return "NVIDIA NVAPI"; } }
    public List<string> DetectedDisplays { get { return _detected; } }
    private readonly List<string> _detected = new List<string>();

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

    private NvAPI_I2CWrite_t _w;
    private NvAPI_I2CRead_t _r;
    private IntPtr _gpu = IntPtr.Zero;
    private uint _mask = 0;

    private static T GetFunc<T>(uint id) where T : class
    {
        IntPtr p = NvAPI_QueryInterface(id);
        if (p == IntPtr.Zero) return null;
        return Marshal.GetDelegateForFunctionPointer(p, typeof(T)) as T;
    }

    public bool TryBindTarget(string targetEdidId)
    {
        try
        {
            var init = GetFunc<NvAPI_Initialize_t>(0x0150E828);
            var enumGpus = GetFunc<NvAPI_EnumPhysicalGPUs_t>(0xE5AC921F);
            var getActive = GetFunc<NvAPI_GPU_GetActiveOutputs_t>(0xE3E89B6F);
            var getEdid = GetFunc<NvAPI_GPU_GetEDID_t>(0x37D32E69);
            _w = GetFunc<NvAPI_I2CWrite_t>(0xE812EB07);
            _r = GetFunc<NvAPI_I2CRead_t>(0x2FDE12C5);
            if (init == null || init() != 0) return false;

            IntPtr[] gpus = new IntPtr[64]; uint count = 0;
            if (enumGpus(gpus, out count) != 0) return false;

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
                        string id = TitanDdcPacket.ParseEdidId(edid.EDID_Data);
                        string name = TitanDdcPacket.ParseEdidName(edid.EDID_Data);
                        _detected.Add("NVAPI: " + id + " ('" + name + "')");
                        if (string.Equals(id, targetEdidId, StringComparison.OrdinalIgnoreCase))
                        {
                            _gpu = gpus[g]; _mask = m;
                            return true;
                        }
                    }
                }
            }
        }
        catch { }
        return false;
    }

    public int DdcWriteRaw(byte[] payload)
    {
        byte[] tx = TitanDdcPacket.BuildWritePayload(payload);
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

    public void Dispose() { }
}

// ==================== 2. AMD ADL2 (atiadlxx.dll) ====================
public class TitanAdl2Transport : ITitanRawDdcTransport
{
    public string VendorName { get { return "AMD ADL2 (atiadlxx.dll)"; } }
    public List<string> DetectedDisplays { get { return _detected; } }
    private readonly List<string> _detected = new List<string>();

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

    private IntPtr _ctx = IntPtr.Zero;
    private int _adapterIdx = -1;
    private int _displayIdx = -1;
    private readonly List<IntPtr> _allocs = new List<IntPtr>();
    private ADL_Main_Memory_Alloc_t _allocCb;

    private IntPtr AllocMem(int size)
    {
        IntPtr p = Marshal.AllocHGlobal(size);
        _allocs.Add(p);
        return p;
    }

    public bool TryBindTarget(string targetEdidId)
    {
        try
        {
            _allocCb = new ADL_Main_Memory_Alloc_t(AllocMem);
            if (ADL2_Main_Control_Create(_allocCb, 1, out _ctx) != 0 || _ctx == IntPtr.Zero) return false;
            int numAdapters = 0;
            if (ADL2_Adapter_NumberOfAdapters_Get(_ctx, out numAdapters) != 0 || numAdapters <= 0) return false;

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
                        string id = TitanDdcPacket.ParseEdidId(edid.cEDIDData);
                        string name = TitanDdcPacket.ParseEdidName(edid.cEDIDData);
                        _detected.Add("ADL2: " + id + " ('" + name + "')");
                        if (string.Equals(id, targetEdidId, StringComparison.OrdinalIgnoreCase))
                        {
                            _adapterIdx = a;
                            _displayIdx = dispIdx;
                            return true;
                        }
                    }
                }
            }
        }
        catch { }
        return false;
    }

    public int DdcWriteRaw(byte[] payload)
    {
        byte[] body = TitanDdcPacket.BuildWritePayload(payload);
        byte[] pkt = new byte[body.Length + 2];
        pkt[0] = 0x6E;
        pkt[1] = 0x51;
        Array.Copy(body, 0, pkt, 2, body.Length);
        int recvLen = 0;
        return ADL2_Display_DDCBlockAccess_Get(_ctx, _adapterIdx, _displayIdx, 0, 0, pkt.Length, pkt, ref recvLen, null);
    }

    public bool DdcReadRaw(byte[] rx)
    {
        byte[] readAddr = new byte[] { 0x6F };
        int recvLen = rx.Length;
        return ADL2_Display_DDCBlockAccess_Get(_ctx, _adapterIdx, _displayIdx, 0, 0, 1, readAddr, ref recvLen, rx) == 0;
    }

    public void Dispose()
    {
        if (_ctx != IntPtr.Zero) { try { ADL2_Main_Control_Destroy(_ctx); } catch { } _ctx = IntPtr.Zero; }
        foreach (IntPtr p in _allocs) { try { Marshal.FreeHGlobal(p); } catch { } }
        _allocs.Clear();
    }
}

// ==================== 3. INTEL IGCL (ControlLib.dll - Requires Admin) ====================
public class TitanIgclTransport : ITitanRawDdcTransport
{
    public string VendorName { get { return "Intel IGCL (ControlLib.dll)"; } }
    public List<string> DetectedDisplays { get { return _detected; } }
    private readonly List<string> _detected = new List<string>();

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
        public uint OpType;   // 1 = READ, 2 = WRITE (Write requires Admin)
        public uint Offset;
        public uint Flags;
        public ulong RAD;
        [MarshalAs(UnmanagedType.ByValArray, SizeConst = 128)] public byte[] Data;
    }

    private IntPtr _api = IntPtr.Zero;
    private IntPtr _disp = IntPtr.Zero;
    private uint _i2cAddrW = 0x6E;
    private uint _i2cAddrR = 0x6F;
    public string LastError = "";

    private bool TryReadEdidViaI2c(IntPtr disp, uint addr, out byte[] edid)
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

    public bool TryBindTarget(string targetEdidId)
    {
        try
        {
            var initArgs = new ctl_init_args_t
            {
                Size = (uint)Marshal.SizeOf(typeof(ctl_init_args_t)),
                Version = 0, AppVersion = 0x00010000, flags = 0, ApplicationUID = new byte[16]
            };
            uint res = ctlInit(ref initArgs, out _api);
            if (res != 0 || _api == IntPtr.Zero) { LastError = "ctlInit=0x" + res.ToString("X8"); return false; }

            uint devCount = 0;
            res = ctlEnumerateDevices(_api, ref devCount, null);
            if (res != 0 || devCount == 0) { LastError = "enumDev=0x" + res.ToString("X8") + " cnt=" + devCount; return false; }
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
                    foreach (uint et in new uint[] { 1u, 2u, 0u })
                    {
                        var edidArgs = new ctl_edid_management_args_t
                        {
                            Size = (uint)Marshal.SizeOf(typeof(ctl_edid_management_args_t)),
                            Version = 0, OpType = 1, EdidType = et, EdidSize = 0, pEdidBuf = IntPtr.Zero
                        };
                        uint er = ctlEdidManagement(outs[d], ref edidArgs);
                        if (er == 0 && edidArgs.EdidSize >= 128)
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
                        if (TryReadEdidViaI2c(outs[d], 0xA0, out b)) { edidBuf = b; _i2cAddrW = 0x6E; _i2cAddrR = 0x6F; }
                        else if (TryReadEdidViaI2c(outs[d], 0x50, out b)) { edidBuf = b; _i2cAddrW = 0x37; _i2cAddrR = 0x37; }
                    }
                    if (edidBuf != null)
                    {
                        string id = TitanDdcPacket.ParseEdidId(edidBuf);
                        string name = TitanDdcPacket.ParseEdidName(edidBuf);
                        _detected.Add("IGCL: " + id + " ('" + name + "')");
                        if (string.Equals(id, targetEdidId, StringComparison.OrdinalIgnoreCase)) { _disp = outs[d]; return true; }
                    }
                }
            }
        }
        catch (Exception ex) { LastError = ex.GetType().Name + ": " + ex.Message; }
        return false;
    }

    public int DdcWriteRaw(byte[] payload)
    {
        byte[] tx = TitanDdcPacket.BuildWritePayload(payload);
        byte[] data = new byte[128];
        Array.Copy(tx, data, Math.Min(tx.Length, 128));
        var args = new ctl_i2c_access_args_t
        {
            Size = (uint)Marshal.SizeOf(typeof(ctl_i2c_access_args_t)),
            Version = 0, DataSize = (uint)tx.Length,
            Address = _i2cAddrW, OpType = 2, Offset = 0x51, Flags = 2, RAD = 0, Data = data
        };
        uint res = ctlI2CAccess(_disp, ref args);
        if (res != 0) Console.WriteLine("  [Intel IGCL] Write res=0x" + res.ToString("X8") + (res == 0x40000006 ? " (Run as Admin!)" : ""));
        return (int)res;
    }

    public bool DdcReadRaw(byte[] rx)
    {
        var args = new ctl_i2c_access_args_t
        {
            Size = (uint)Marshal.SizeOf(typeof(ctl_i2c_access_args_t)),
            Version = 0, DataSize = (uint)Math.Min(rx.Length, 128),
            Address = _i2cAddrR, OpType = 1, Offset = 0x00, Flags = 0, RAD = 0, Data = new byte[128]
        };
        uint res = ctlI2CAccess(_disp, ref args);
        if (res != 0) { Console.WriteLine("  [Intel IGCL] Read res=0x" + res.ToString("X8")); return false; }
        Array.Copy(args.Data, rx, Math.Min(rx.Length, 128));
        return true;
    }

    public void Dispose()
    {
        if (_api != IntPtr.Zero) { try { ctlClose(_api); } catch { } _api = IntPtr.Zero; }
    }
}

// ==================== MAIN CONTROLLER ====================
public class TitanP275mvPlusHspControl
{
    // MT9802 (MST9U6) Dual-Mode 3840x1080 @ 320 Hz parallel scaler pipes:
    //   SC0 (0x0014xxxx) = Left half  (x = 0..1919)
    //   SC1 (0x0015xxxx) = Right half (x = 1920..3839)
    private const uint REG_SC0_HSP_RATIO  = 0x0014230E;
    private const uint REG_SC0_VSP_RATIO  = 0x00142312;
    private const uint REG_SC0_HSP_FILTER = 0x00142316;
    private const uint REG_SC0_VSP_FILTER = 0x00142317;
    private const uint REG_SC1_HSP_RATIO  = 0x0015230E;
    private const uint REG_SC1_VSP_RATIO  = 0x00152312;
    private const uint REG_SC1_HSP_FILTER = 0x00152316;
    private const uint REG_SC1_VSP_FILTER = 0x00152317;

    private static string ToHex(byte[] buf)
    {
        if (buf == null) return "<null>";
        return BitConverter.ToString(buf).Replace("-", " ");
    }

    private static bool VerifyHandshake(ITitanRawDdcTransport t, out string diag)
    {
        byte[] rx = new byte[10];
        diag = "";
        for (int a = 0; a < 4; a++)
        {
            if (a > 0) Thread.Sleep(120);
            Array.Clear(rx, 0, rx.Length);
            int wRes = t.DdcWriteRaw(new byte[] { 0xCC, 0xF1 });
            if (wRes != 0)
            {
                diag = "attempt " + (a + 1) + ": write=0x" + wRes.ToString("X8");
                continue;
            }
            Thread.Sleep(80);
            bool rOk = t.DdcReadRaw(rx);
            diag = "attempt " + (a + 1) + ": write=0 read=" + rOk + " rx=[" + ToHex(rx) + "]";
            if (!rOk) continue;
            if (rx[0] == 0x6E && rx[1] == 0x84 && rx[2] == 0xEF && rx[3] == 0xCD && rx[4] == 0xAB && rx[5] == 0x89)
            {
                byte chk = (byte)(0x50 ^ rx[0] ^ rx[1] ^ rx[2] ^ rx[3] ^ rx[4] ^ rx[5]);
                if (rx[6] == chk) return true;
                diag += " (bad chk: got 0x" + rx[6].ToString("X2") + " exp 0x" + chk.ToString("X2") + ")";
            }
        }
        return false;
    }

    private static string ReadMstarToolVersion(ITitanRawDdcTransport t)
    {
        byte[] rx = new byte[16];
        for (int a = 0; a < 2; a++)
        {
            if (a > 0) Thread.Sleep(100);
            Array.Clear(rx, 0, rx.Length);
            if (t.DdcWriteRaw(new byte[] { 0xCC, 0x3A }) != 0) continue;
            Thread.Sleep(80);
            if (!t.DdcReadRaw(rx)) continue;
            if (rx[0] == 0x6E && (rx[1] & 0x80) != 0)
            {
                int len = rx[1] & 0x7F;
                if (len > 0 && len + 2 <= rx.Length)
                    return System.Text.Encoding.ASCII.GetString(rx, 2, len).Trim('\0') + " (raw: " + ToHex(rx) + ")";
            }
            return "unexpected raw: [" + ToHex(rx) + "]";
        }
        return "read failed";
    }

    private static string _lastRiuDiag = "";

    private static int ReadRiuByte(ITitanRawDdcTransport t, uint addr)
    {
        byte[] cmd = new byte[] { 0xCC, 0xA8, (byte)(addr >> 24), (byte)(addr >> 16), (byte)(addr >> 8), (byte)(addr & 0xFF) };
        byte[] rx = new byte[8];
        int lastErr = -1;
        for (int a = 0; a < 5; a++)
        {
            if (a > 0) Thread.Sleep(120);
            Array.Clear(rx, 0, rx.Length);
            int wRes = t.DdcWriteRaw(cmd);
            if (wRes != 0) { lastErr = -1; _lastRiuDiag = "0x" + addr.ToString("X8") + " write=0x" + wRes.ToString("X8"); continue; }
            Thread.Sleep(80);
            if (!t.DdcReadRaw(rx)) { lastErr = -2; _lastRiuDiag = "0x" + addr.ToString("X8") + " read=false"; continue; }
            if (rx[0] != 0x6E || rx[1] != 0x81) { lastErr = -3; _lastRiuDiag = "0x" + addr.ToString("X8") + " rx=[" + ToHex(rx) + "]"; continue; }
            byte chk = (byte)(0x50 ^ rx[0] ^ rx[1] ^ rx[2]);
            if (rx[3] != chk) { lastErr = -4; _lastRiuDiag = "0x" + addr.ToString("X8") + " badchk rx=[" + ToHex(rx) + "]"; continue; }
            return rx[2];
        }
        return lastErr;
    }

    private static bool TryReadU32LE(ITitanRawDdcTransport t, uint baseAddr, out uint val)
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

    private static int SetAndVerify(ITitanRawDdcTransport t, uint addr, byte val)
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

    public static void Run(string mode, string targetEdidId)
    {
        var nv = new TitanNvApiTransport();
        var amd = new TitanAdl2Transport();
        var igcl = new TitanIgclTransport();
        ITitanRawDdcTransport[] candidates = new ITitanRawDdcTransport[] { nv, amd, igcl };

        ITitanRawDdcTransport active = null;
        var seen = new List<string>();
        foreach (var c in candidates)
        {
            bool ok = c.TryBindTarget(targetEdidId);
            foreach (var d in c.DetectedDisplays)
                if (!seen.Contains(d)) seen.Add(d);
            if (ok) { active = c; break; }
            c.Dispose();
        }
        if (active == null)
        {
            Console.WriteLine("Target EDID '" + targetEdidId + "' not found on NVIDIA NVAPI, AMD ADL2, or Intel IGCL.");
            if (seen.Count > 0)
            {
                Console.WriteLine("Detected displays:");
                foreach (var s in seen) Console.WriteLine("  - " + s);
                Console.WriteLine("If your P275MV Plus reports a different EDID ID above, re-run with: -Mode status -EdidId <ID>");
            }
            if (!string.IsNullOrEmpty(igcl.LastError)) Console.WriteLine("  Intel IGCL detail: " + igcl.LastError);
            return;
        }

        using (active)
        {
            Console.WriteLine("Backend: " + active.VendorName + " (EDID locked: " + targetEdidId + ")");
            string hsDiag;
            if (!VerifyHandshake(active, out hsDiag))
            {
                Console.WriteLine("ERROR: MStar 0xCC 0xF1 handshake failed (check Admin rights on Intel, DDC/CI enabled in OSD, or cable/driver).");
                Console.WriteLine("  Diag: " + hsDiag);
                return;
            }
            Console.WriteLine("Handshake: 0xCC 0xF1 -> EF CD AB 89 OK");
            if (mode == "status")
            {
                Console.WriteLine("ToolVer (0xCC 0x3A): " + ReadMstarToolVersion(active));
            }

            uint hsp0 = 0, vsp0 = 0, hsp1 = 0, vsp1 = 0;
            bool okRatio = TryReadU32LE(active, REG_SC0_HSP_RATIO, out hsp0)
                        && TryReadU32LE(active, REG_SC0_VSP_RATIO, out vsp0)
                        && TryReadU32LE(active, REG_SC1_HSP_RATIO, out hsp1);
            if (mode == "status") TryReadU32LE(active, REG_SC1_VSP_RATIO, out vsp1);
            int f0 = ReadRiuByte(active, REG_SC0_HSP_FILTER);
            int f1 = ReadRiuByte(active, REG_SC1_HSP_FILTER);
            Console.WriteLine("SC0(L) 0x00142316: HSP=0x" + hsp0.ToString("X8") + " VSP=0x" + vsp0.ToString("X8") + " HSP_Filter=" + FmtByte(f0));
            Console.WriteLine("SC1(R) 0x00152316: HSP=0x" + hsp1.ToString("X8") + (mode == "status" ? " VSP=0x" + vsp1.ToString("X8") : "") + " HSP_Filter=" + FmtByte(f1));
            if (mode == "status")
            {
                int vf0 = ReadRiuByte(active, REG_SC0_VSP_FILTER);
                int vf1 = ReadRiuByte(active, REG_SC1_VSP_FILTER);
                Console.WriteLine("VSP_Filter (0x142317 / 0x152317): SC0(L)=" + FmtByte(vf0) + " SC1(R)=" + FmtByte(vf1));
            }
            if (!okRatio || f0 < 0 || f1 < 0)
            {
                Console.WriteLine("  Last RIU Diag: " + _lastRiuDiag);
            }

            bool isDualModeFhd = okRatio && hsp0 == 0x01080000 && vsp0 == 0x00000000 && hsp1 == 0x01080000;

            if (mode == "status")
            {
                if (!okRatio) Console.WriteLine("State: RATIO_READ_ERR");
                else if (!isDualModeFhd) Console.WriteLine("State: Not in 1920x1080 Dual-Mode (e.g. 4K 160 Hz)");
                else if (f0 == 0x00 && f1 == 0x00) Console.WriteLine("State: Native 2x2 Integer Scaling ACTIVE (SC0=0x00, SC1=0x00)");
                else if (f0 == 0x03 && f1 == 0x03) Console.WriteLine("State: Stock Bilinear (SC0=0x03, SC1=0x03)");
                else Console.WriteLine("State: Mixed (SC0=" + FmtByte(f0) + ", SC1=" + FmtByte(f1) + ")");
                return;
            }

            if (mode == "on" || mode == "test")
            {
                if (!isDualModeFhd)
                {
                    Console.WriteLine("Refused: switch monitor to 1920x1080 Dual-Mode first (expected SC0/SC1 HSP=0x01080000, VSP=0x00000000).");
                    return;
                }
            }

            if (mode == "on")
            {
                int a0 = SetAndVerify(active, REG_SC0_HSP_FILTER, 0x00);
                int a1 = SetAndVerify(active, REG_SC1_HSP_FILTER, 0x00);
                Console.WriteLine("Set 0x00 (Bypass/Nearest) on BOTH halves. Readback: SC0(L)=" + FmtByte(a0) + " SC1(R)=" + FmtByte(a1));
            }
            else if (mode == "off")
            {
                int a0 = SetAndVerify(active, REG_SC0_HSP_FILTER, 0x03);
                int a1 = SetAndVerify(active, REG_SC1_HSP_FILTER, 0x03);
                Console.WriteLine("Restored 0x03 (Bilinear) on BOTH halves. Readback: SC0(L)=" + FmtByte(a0) + " SC1(R)=" + FmtByte(a1));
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
            }
        }
    }
}
"@

Add-Type -TypeDefinition $code
[TitanP275mvPlusHspControl]::Run($Mode, $EdidId)
