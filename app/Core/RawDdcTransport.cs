using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading;

namespace DualModeScaler.Core
{
    public interface IDisplayEndpoint
    {
        string BackendName { get; }
        string OutputKey { get; }
        string EdidId { get; }
        string EdidName { get; }
        string EdidSerial { get; }
        string EdidSummary { get; }
        /// <summary>Returns 0 on success; 0x40000006 indicates Intel IGCL AdminRequired.</summary>
        int DdcWriteRaw(byte[] payload);
        bool DdcReadRaw(byte[] rx);
    }

    public interface IDisplayProvider : IDisposable
    {
        string VendorName { get; }
        string InitNote { get; }
        List<IDisplayEndpoint> EnumerateDisplays();
    }

    public sealed record DisplayDescriptor(
        string OutputKey,
        string BackendName,
        string EdidId,
        string EdidName,
        string EdidSerial,
        string EdidSummary);

    public sealed class RawI2cSession : IDisposable
    {
        // Shared cross-process I2C mutex (same name as KTC Control Center so both tools never collide on DDC/CI)
        public const string SharedMutexName = @"Local\KtcMonitorDdcciMutex";

        private readonly Mutex _mutex;
        private readonly bool _mutexOwned;
        private readonly IDisplayProvider[] _providers;

        public IReadOnlyList<IDisplayEndpoint> Endpoints { get; }
        public IReadOnlyList<string> ProviderNotes { get; }

        private RawI2cSession(Mutex mutex, bool owned, IDisplayProvider[] providers, List<IDisplayEndpoint> endpoints, List<string> notes)
        {
            _mutex = mutex;
            _mutexOwned = owned;
            _providers = providers;
            Endpoints = endpoints;
            ProviderNotes = notes;
        }

        public static RawI2cSession Open(int mutexTimeoutMs = 10000)
        {
            var mutex = new Mutex(false, SharedMutexName);
            bool owned = false;
            try
            {
                owned = mutex.WaitOne(mutexTimeoutMs);
            }
            catch (AbandonedMutexException)
            {
                owned = true;
            }

            var providers = new IDisplayProvider[]
            {
                new NvApiProvider(),
                new Adl2Provider(),
                new IgclProvider()
            };

            var endpoints = new List<IDisplayEndpoint>();
            var notes = new List<string>();
            foreach (var p in providers)
            {
                var found = p.EnumerateDisplays();
                endpoints.AddRange(found);
                notes.Add($"{p.VendorName}: {p.InitNote}");
            }

            return new RawI2cSession(mutex, owned, providers, endpoints, notes);
        }

        public void Dispose()
        {
            foreach (var p in _providers)
            {
                try { p.Dispose(); } catch { }
            }
            // Brief post-I2C settle before releasing cross-process mutex
            Thread.Sleep(40);
            if (_mutexOwned)
            {
                try { _mutex.ReleaseMutex(); } catch { }
            }
            try { _mutex.Dispose(); } catch { }
        }
    }

    public static class DdcPacketHelper
    {
        public const int IGCL_ADMIN_REQUIRED = 0x40000006;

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

        public static string ParseEdidId(byte[]? edid)
        {
            if (edid == null || edid.Length < 12) return "";
            ushort mfg = (ushort)((edid[8] << 8) | edid[9]);
            ushort pid = (ushort)(edid[10] | (edid[11] << 8));
            return "" + (char)(((mfg >> 10) & 31) + 64)
                      + (char)(((mfg >> 5) & 31) + 64)
                      + (char)((mfg & 31) + 64)
                      + pid.ToString("X4");
        }

        public static string ParseEdidName(byte[]? edid)
        {
            if (edid == null || edid.Length < 128) return "";
            int[] dtds = { 0x36, 0x48, 0x5A, 0x6C };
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

        public static string ParseEdidSerial(byte[]? edid)
        {
            if (edid == null || edid.Length < 128) return "";
            int[] dtds = { 0x36, 0x48, 0x5A, 0x6C };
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

        public static string ParseEdidSummary(byte[]? edid)
        {
            if (edid == null || edid.Length < 128) return "(invalid EDID)";
            string id = ParseEdidId(edid);
            string name = ParseEdidName(edid);
            string sn = ParseEdidSerial(edid);
            int week = edid[16];
            int year = 1990 + edid[17];
            return $"{id} Name=\"{name}\"" + (sn != "" ? $" SN={sn}" : "") + $" Mfg={year}w{week:D2} Size={edid[21]}x{edid[22]}cm";
        }

        public static string HexBytes(byte[]? buf, int count)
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
    internal sealed class NvApiProvider : IDisplayProvider
    {
        public string VendorName => "NVIDIA NVAPI";
        public string InitNote { get; private set; } = "";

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

            public string BackendName => "NVIDIA NVAPI";
            public string OutputKey { get; }
            public string EdidId { get; }
            public string EdidName { get; }
            public string EdidSerial { get; }
            public string EdidSummary { get; }

            public Endpoint(NvAPI_I2CWrite_t w, NvAPI_I2CRead_t r, IntPtr gpu, uint mask, string key, byte[] edid)
            {
                _w = w; _r = r; _gpu = gpu; _mask = mask;
                OutputKey = key;
                EdidId = DdcPacketHelper.ParseEdidId(edid);
                EdidName = DdcPacketHelper.ParseEdidName(edid);
                EdidSerial = DdcPacketHelper.ParseEdidSerial(edid);
                EdidSummary = DdcPacketHelper.ParseEdidSummary(edid);
            }

            public int DdcWriteRaw(byte[] payload)
            {
                byte[] tx = DdcPacketHelper.BuildWritePayload(payload);
                byte[] reg = { 0x51 };
                GCHandle hReg = GCHandle.Alloc(reg, GCHandleType.Pinned);
                GCHandle hTx = GCHandle.Alloc(tx, GCHandleType.Pinned);
                try
                {
                    var info = new NV_I2C_INFO_V3
                    {
                        version = (uint)(Marshal.SizeOf<NV_I2C_INFO_V3>() | (3 << 16)),
                        displayMask = _mask,
                        bIsDDCPort = 1,
                        i2cDevAddress = 0x6E,
                        pbI2cRegAddress = hReg.AddrOfPinnedObject(),
                        regAddrSize = 1,
                        pbData = hTx.AddrOfPinnedObject(),
                        cbSize = (uint)tx.Length,
                        i2cSpeed = 0xFFFF,
                        i2cSpeedKhz = 0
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
                        version = (uint)(Marshal.SizeOf<NV_I2C_INFO_V3>() | (3 << 16)),
                        displayMask = _mask,
                        bIsDDCPort = 1,
                        i2cDevAddress = 0x6F,
                        pbI2cRegAddress = IntPtr.Zero,
                        regAddrSize = 0,
                        pbData = hRx.AddrOfPinnedObject(),
                        cbSize = (uint)rx.Length,
                        i2cSpeed = 0xFFFF,
                        i2cSpeedKhz = 0
                    };
                    return _r(_gpu, ref info) == 0;
                }
                finally { hRx.Free(); }
            }
        }

        private static T? GetFunc<T>(uint id) where T : class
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
                if (init == null || enumGpus == null || getActive == null || getEdid == null || w == null || r == null || init() != 0)
                {
                    InitNote = "unavailable";
                    return list;
                }

                IntPtr[] gpus = new IntPtr[64];
                if (enumGpus(gpus, out uint count) != 0) { InitNote = "no GPUs"; return list; }

                for (int g = 0; g < count; g++)
                {
                    if (getActive(gpus[g], out uint active) != 0) continue;
                    for (int bit = 0; bit < 32; bit++)
                    {
                        uint m = 1u << bit;
                        if ((active & m) == 0) continue;
                        var edid = new NV_EDID_V3
                        {
                            version = (uint)(Marshal.SizeOf<NV_EDID_V3>() | (3 << 16)),
                            EDID_Data = new byte[256]
                        };
                        if (getEdid(gpus[g], m, ref edid) == 0 && edid.sizeofEDID >= 128)
                        {
                            list.Add(new Endpoint(w, r, gpus[g], m, $"nvapi:gpu{g}/out{bit}", edid.EDID_Data));
                        }
                    }
                }
                InitNote = $"{list.Count} display(s)";
            }
            catch (DllNotFoundException) { InitNote = "not installed"; }
            catch (Exception ex) { InitNote = $"{ex.GetType().Name}: {ex.Message}"; }
            return list;
        }

        public void Dispose() { }
    }

    // ==================== 2. AMD ADL2 (atiadlxx.dll) ====================
    internal sealed class Adl2Provider : IDisplayProvider
    {
        public string VendorName => "AMD ADL2";
        public string InitNote { get; private set; } = "";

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
            int iSendMsgLen, byte[] lpucSendMsgBuf, ref int lpulRecvMsgLen, byte[]? lpucRecvMsgBuf);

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

            public string BackendName => "AMD ADL2";
            public string OutputKey { get; }
            public string EdidId { get; }
            public string EdidName { get; }
            public string EdidSerial { get; }
            public string EdidSummary { get; }

            public Endpoint(IntPtr ctx, int adp, int disp, string key, byte[] edid)
            {
                _ctx = ctx; _adp = adp; _disp = disp;
                OutputKey = key;
                EdidId = DdcPacketHelper.ParseEdidId(edid);
                EdidName = DdcPacketHelper.ParseEdidName(edid);
                EdidSerial = DdcPacketHelper.ParseEdidSerial(edid);
                EdidSummary = DdcPacketHelper.ParseEdidSummary(edid);
            }

            public int DdcWriteRaw(byte[] payload)
            {
                byte[] body = DdcPacketHelper.BuildWritePayload(payload);
                byte[] pkt = new byte[body.Length + 2];
                pkt[0] = 0x6E; pkt[1] = 0x51;
                Array.Copy(body, 0, pkt, 2, body.Length);
                int recvLen = 0;
                return ADL2_Display_DDCBlockAccess_Get(_ctx, _adp, _disp, 0, 0, pkt.Length, pkt, ref recvLen, null);
            }

            public bool DdcReadRaw(byte[] rx)
            {
                byte[] readAddr = { 0x6F };
                int recvLen = rx.Length;
                return ADL2_Display_DDCBlockAccess_Get(_ctx, _adp, _disp, 0, 0, 1, readAddr, ref recvLen, rx) == 0;
            }
        }

        private IntPtr _ctx = IntPtr.Zero;
        private readonly List<IntPtr> _allocs = new();
        private ADL_Main_Memory_Alloc_t? _allocCb;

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
                _allocCb = AllocMem;
                if (ADL2_Main_Control_Create(_allocCb, 1, out _ctx) != 0 || _ctx == IntPtr.Zero)
                {
                    InitNote = "unavailable";
                    return list;
                }
                if (ADL2_Adapter_NumberOfAdapters_Get(_ctx, out int numAdapters) != 0 || numAdapters <= 0)
                {
                    InitNote = "no adapters";
                    return list;
                }

                for (int a = 0; a < numAdapters; a++)
                {
                    if (ADL2_Display_DisplayInfo_Get(_ctx, a, out int numDisp, out IntPtr pDisp, 0) != 0 || pDisp == IntPtr.Zero) continue;
                    int stride = Marshal.SizeOf<ADLDisplayInfo>();
                    for (int d = 0; d < numDisp; d++)
                    {
                        var info = Marshal.PtrToStructure<ADLDisplayInfo>(IntPtr.Add(pDisp, d * stride));
                        if ((info.iDisplayInfoValue & 1) == 0) continue;
                        int dispIdx = info.displayID.iDisplayLogicalIndex;
                        var edid = new ADLDisplayEDIDData
                        {
                            iSize = Marshal.SizeOf<ADLDisplayEDIDData>(),
                            iFlag = 0,
                            iBlockIndex = 0,
                            cEDIDData = new byte[256],
                            iReserved = new int[4]
                        };
                        if (ADL2_Display_EdidData_Get(_ctx, a, dispIdx, ref edid) == 0 && edid.iEDIDSize >= 128)
                        {
                            string physKey = $"{info.displayID.iDisplayPhysicalAdapterIndex}:{info.displayID.iDisplayPhysicalIndex}:{DdcPacketHelper.ParseEdidId(edid.cEDIDData)}";
                            if (dedup.Add(physKey))
                                list.Add(new Endpoint(_ctx, a, dispIdx, $"adl2:adp{a}/disp{dispIdx}", edid.cEDIDData));
                        }
                    }
                }
                InitNote = $"{list.Count} display(s)";
            }
            catch (DllNotFoundException) { InitNote = "not installed"; }
            catch (Exception ex) { InitNote = $"{ex.GetType().Name}: {ex.Message}"; }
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
    internal sealed class IgclProvider : IDisplayProvider
    {
        public string VendorName => "Intel IGCL";
        public string InitNote { get; private set; } = "";

        [DllImport("ControlLib.dll", CallingConvention = CallingConvention.Cdecl)]
        private static extern uint ctlInit(ref ctl_init_args_t pInitDesc, out IntPtr phAPIHandle);
        [DllImport("ControlLib.dll", CallingConvention = CallingConvention.Cdecl)]
        private static extern uint ctlClose(IntPtr hAPIHandle);
        [DllImport("ControlLib.dll", CallingConvention = CallingConvention.Cdecl)]
        private static extern uint ctlEnumerateDevices(IntPtr hAPIHandle, ref uint pCount, [Out] IntPtr[]? phDevices);
        [DllImport("ControlLib.dll", CallingConvention = CallingConvention.Cdecl)]
        private static extern uint ctlEnumerateDisplayOutputs(IntPtr hDeviceAdapter, ref uint pCount, [Out] IntPtr[]? phDisplayOutputs);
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

            public string BackendName => "Intel IGCL";
            public string OutputKey { get; }
            public string EdidId { get; }
            public string EdidName { get; }
            public string EdidSerial { get; }
            public string EdidSummary { get; }

            public Endpoint(IntPtr disp, uint addrW, uint addrR, string key, byte[] edid)
            {
                _disp = disp; _addrW = addrW; _addrR = addrR;
                OutputKey = key;
                EdidId = DdcPacketHelper.ParseEdidId(edid);
                EdidName = DdcPacketHelper.ParseEdidName(edid);
                EdidSerial = DdcPacketHelper.ParseEdidSerial(edid);
                EdidSummary = DdcPacketHelper.ParseEdidSummary(edid);
            }

            public int DdcWriteRaw(byte[] payload)
            {
                byte[] tx = DdcPacketHelper.BuildWritePayload(payload);
                byte[] data = new byte[128];
                Array.Copy(tx, data, Math.Min(tx.Length, 128));
                var args = new ctl_i2c_access_args_t
                {
                    Size = (uint)Marshal.SizeOf<ctl_i2c_access_args_t>(),
                    Version = 0,
                    DataSize = (uint)tx.Length,
                    Address = _addrW,
                    OpType = 2,
                    Offset = 0x51,
                    Flags = 2,
                    RAD = 0,
                    Data = data
                };
                return unchecked((int)ctlI2CAccess(_disp, ref args));
            }

            public bool DdcReadRaw(byte[] rx)
            {
                var args = new ctl_i2c_access_args_t
                {
                    Size = (uint)Marshal.SizeOf<ctl_i2c_access_args_t>(),
                    Version = 0,
                    DataSize = (uint)Math.Min(rx.Length, 128),
                    Address = _addrR,
                    OpType = 1,
                    Offset = 0x00,
                    Flags = 0,
                    RAD = 0,
                    Data = new byte[128]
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
                Size = (uint)Marshal.SizeOf<ctl_i2c_access_args_t>(),
                Version = 0,
                DataSize = 128,
                Address = addr,
                OpType = 1,
                Offset = 0,
                Flags = 0,
                RAD = 0,
                Data = new byte[128]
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
                    Size = (uint)Marshal.SizeOf<ctl_init_args_t>(),
                    Version = 0,
                    AppVersion = 0x00010000,
                    flags = 0,
                    ApplicationUID = new byte[16]
                };
                uint res = ctlInit(ref initArgs, out _api);
                if (res != 0 || _api == IntPtr.Zero) { InitNote = $"ctlInit=0x{res:X8}"; return list; }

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
                        byte[]? edidBuf = null;
                        uint addrW = 0x6E, addrR = 0x6F;
                        foreach (uint et in new uint[] { 1u, 2u, 0u })
                        {
                            var edidArgs = new ctl_edid_management_args_t
                            {
                                Size = (uint)Marshal.SizeOf<ctl_edid_management_args_t>(),
                                Version = 0,
                                OpType = 1,
                                EdidType = et,
                                EdidSize = 0,
                                pEdidBuf = IntPtr.Zero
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
                            if (TryReadEdidViaI2c(outs[d], 0xA0, out byte[] b)) { edidBuf = b; addrW = 0x6E; addrR = 0x6F; }
                            else if (TryReadEdidViaI2c(outs[d], 0x50, out b)) { edidBuf = b; addrW = 0x37; addrR = 0x37; }
                        }
                        if (edidBuf != null)
                            list.Add(new Endpoint(outs[d], addrW, addrR, $"igcl:dev{i}/out{d}", edidBuf));
                    }
                }
                InitNote = $"{list.Count} display(s)";
            }
            catch (DllNotFoundException) { InitNote = "not installed"; }
            catch (Exception ex) { InitNote = $"{ex.GetType().Name}: {ex.Message}"; }
            return list;
        }

        public void Dispose()
        {
            if (_api != IntPtr.Zero) { try { ctlClose(_api); } catch { } _api = IntPtr.Zero; }
        }
    }
}
