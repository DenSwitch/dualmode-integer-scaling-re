using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Diagnostics;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;
using DualModeScaler.Core;
using DualModeScaler.Services;
using Microsoft.Win32;
using MediaColor = System.Windows.Media.Color;
using MediaBrush = System.Windows.Media.Brush;
using MediaBrushes = System.Windows.Media.Brushes;
using MediaSolidColorBrush = System.Windows.Media.SolidColorBrush;

namespace DualModeScaler
{
    public sealed class MonitorListItem
    {
        public string OutputKey { get; init; } = "";
        public string BackendName { get; init; } = "";
        public string EdidId { get; init; } = "";
        public string EdidName { get; init; } = "";
        public string EdidSerial { get; init; } = "";
        public string EdidSummary { get; init; } = "";
        public IMonitorFixDriver? VerifiedDriver { get; init; }
        public bool IsVerified => VerifiedDriver != null;
        public string DisplayLabel { get; init; } = "";
        public string ToolTipText { get; init; } = "";
    }

    public partial class MainWindow : Window
    {
        [DllImport("dwmapi.dll", PreserveSig = true)]
        private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int attrValue, int attrSize);

        [DllImport("user32.dll", SetLastError = true)]
        private static extern IntPtr RegisterPowerSettingNotification(IntPtr hRecipient, ref Guid powerSettingGuid, int flags);

        [DllImport("user32.dll", SetLastError = true)]
        private static extern bool UnregisterPowerSettingNotification(IntPtr handle);

        [StructLayout(LayoutKind.Sequential)]
        private struct POWERBROADCAST_SETTING
        {
            public Guid PowerSetting;
            public uint DataLength;
            public byte Data;
        }

        private static Guid GUID_CONSOLE_DISPLAY_STATE = new("6FE69556-704A-47A0-8F24-C28D936FDA47");
        private const int DEVICE_NOTIFY_WINDOW_HANDLE = 0x00000000;
        private const int WM_DISPLAYCHANGE = 0x007E;
        private const int WM_POWERBROADCAST = 0x0218;
        private const int PBT_POWERSETTINGCHANGE = 0x8013;

        private IntPtr _displayPowerNotifyHandle = IntPtr.Zero;
        private bool _hookAttached;
        private int _lastConsoleDisplayState = -1;

        private readonly AppSettings _settings;
        private readonly TrayController _tray = new();
        private readonly SemaphoreSlim _i2cGate = new(1, 1);

        private bool _isInitialized;
        private bool _isUpdatingUi;
        private bool _isUpdatingColorPicker;
        private bool _isExiting;
        private string _colorPickerTarget = "accent";

        private List<MonitorListItem> _monitors = new();
        private MonitorListItem? _selectedMonitor;
        private FixOperationResult? _lastStatusResult;
        private string _lastScanText = "";

        // Debounced auto-apply timer (zero background I2C polling)
        private readonly DispatcherTimer _autoApplyTimer = new();
        private CancellationTokenSource? _autoApplyCts;
        private bool _previewInProgress;

        private static readonly (string Name, string Hex)[] BuiltInAccents =
        {
            ("Blue", "#5B9CF6"),
            ("Rose", "#D94B75"),
            ("Amber", "#E5944D"),
            ("Sage", "#4CC38A"),
            ("Violet", "#9B8AFB"),
            ("Mono", "#EDEDED")
        };

        public MainWindow(AppSettings settings, bool startInTray)
        {
            _settings = settings;
            InitializeComponent();

            if (_settings.RememberWindowSize && _settings.WindowWidth >= MinWidth && _settings.WindowHeight >= MinHeight)
            {
                Width = _settings.WindowWidth.Value;
                Height = _settings.WindowHeight.Value;
            }

            // Sync startup checkbox with actual HKCU registry state and update path if exe was moved
            _settings.StartWithWindows = StartupManager.SyncPathIfEnabled();

            _autoApplyTimer.Tick += AutoApplyTimer_Tick;

            _tray.OpenRequested += () => Dispatcher.BeginInvoke(RestoreFromTray);
            _tray.EnableAllRequested += () => Dispatcher.BeginInvoke(() => _ = TrayApplyAllAsync(enable: true));
            _tray.RestoreAllRequested += () => Dispatcher.BeginInvoke(() => _ = TrayApplyAllAsync(enable: false));
            _tray.ExitRequested += () => Dispatcher.BeginInvoke(ExitApplication);
            _tray.Initialize();

            StateChanged += MainWindow_StateChanged;
            Closing += MainWindow_Closing;
            Loaded += MainWindow_Loaded;
            SystemEvents.PowerModeChanged += SystemEvents_PowerModeChanged;
            SystemEvents.SessionEnding += SystemEvents_SessionEnding;

            _isUpdatingUi = true;
            try
            {
                PopulateUniversalDrivers();
                SyncSettingsUi();
                ApplyTheme(save: false);
                RenderAccentSwatches();
                RenderSavedThemes();
                RenderSupportedModelsList();
            }
            finally
            {
                _isUpdatingUi = false;
                _isInitialized = true;
            }

            if (startInTray)
            {
                _ = RefreshDisplaysAsync(autoApplyIfEnabled: _settings.AutoApplyOnDualMode);
            }
        }

        private void AttachWindowHooks(IntPtr hwnd)
        {
            if (hwnd == IntPtr.Zero || _hookAttached) return;
            _hookAttached = true;
            var source = HwndSource.FromHwnd(hwnd);
            source?.AddHook(WndProc);
            try
            {
                Guid guid = GUID_CONSOLE_DISPLAY_STATE;
                _displayPowerNotifyHandle = RegisterPowerSettingNotification(hwnd, ref guid, DEVICE_NOTIFY_WINDOW_HANDLE);
            }
            catch { }
        }

        public void EnsureWindowHandleForBackground()
        {
            var helper = new WindowInteropHelper(this);
            IntPtr hwnd = helper.EnsureHandle();
            AttachWindowHooks(hwnd);
        }

        protected override void OnSourceInitialized(EventArgs e)
        {
            base.OnSourceInitialized(e);
            UpdateWindowTitleBarTheme();
            var helper = new WindowInteropHelper(this);
            AttachWindowHooks(helper.Handle);
        }

        private async void MainWindow_Loaded(object sender, RoutedEventArgs e)
        {
            await RefreshDisplaysAsync(autoApplyIfEnabled: false);
        }

        private void MainWindow_StateChanged(object? sender, EventArgs e)
        {
            UpdateWindowMaximizeState();
            if (WindowState == WindowState.Minimized && _settings.MinimizeToTrayOnMinimize && !_isExiting)
            {
                MinimizeToTray();
            }
        }

        private void MainWindow_Closing(object? sender, CancelEventArgs e)
        {
            SaveWindowSize();
            if (!_isExiting && _settings.MinimizeToTrayOnClose)
            {
                e.Cancel = true;
                MinimizeToTray();
                return;
            }
            CleanupResources();
            System.Windows.Application.Current.Shutdown(0);
        }

        private void SystemEvents_SessionEnding(object? sender, SessionEndingEventArgs e)
        {
            CleanupResources();
        }

        private void CleanupResources()
        {
            try { SystemEvents.PowerModeChanged -= SystemEvents_PowerModeChanged; } catch { }
            try { SystemEvents.SessionEnding -= SystemEvents_SessionEnding; } catch { }
            if (_displayPowerNotifyHandle != IntPtr.Zero)
            {
                try { UnregisterPowerSettingNotification(_displayPowerNotifyHandle); } catch { }
                _displayPowerNotifyHandle = IntPtr.Zero;
            }
            try { _autoApplyTimer.Stop(); } catch { }
            try { _autoApplyCts?.Cancel(); } catch { }
            _tray.Dispose();
        }

        private void SaveWindowSize()
        {
            if (_settings.RememberWindowSize && WindowState == WindowState.Normal && ActualWidth >= MinWidth && ActualHeight >= MinHeight)
            {
                _settings.WindowWidth = Math.Round(ActualWidth);
                _settings.WindowHeight = Math.Round(ActualHeight);
                _settings.Save();
            }
        }

        public void MinimizeToTray()
        {
            SaveWindowSize();
            ShowInTaskbar = false;
            Hide();
            Log("Minimized to system tray.");
        }

        public void RestoreFromTray()
        {
            ShowInTaskbar = true;
            Show();
            if (WindowState == WindowState.Minimized) WindowState = WindowState.Normal;
            Activate();
            Topmost = true;
            Topmost = false;
            Focus();
        }

        private void ExitApplication()
        {
            _isExiting = true;
            SaveWindowSize();
            CleanupResources();
            Close();
            System.Windows.Application.Current.Shutdown(0);
        }

        // ==================== DISPLAY CHANGE & WAKE AUTO-APPLY ====================

        private IntPtr WndProc(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, ref bool handled)
        {
            if (msg == WM_DISPLAYCHANGE)
            {
                Log("WM_DISPLAYCHANGE received.");
                if (_settings.AutoApplyOnDualMode && !_previewInProgress)
                {
                    ScheduleAutoApply(2800, "Display mode change");
                }
            }
            else if (msg == WM_POWERBROADCAST && wParam.ToInt32() == PBT_POWERSETTINGCHANGE && lParam != IntPtr.Zero)
            {
                try
                {
                    var ps = Marshal.PtrToStructure<POWERBROADCAST_SETTING>(lParam);
                    if (ps.PowerSetting == GUID_CONSOLE_DISPLAY_STATE)
                    {
                        int state = ps.Data; // 0 = Off, 1 = On, 2 = Dimmed
                        int prev = _lastConsoleDisplayState;
                        _lastConsoleDisplayState = state;
                        Log($"GUID_CONSOLE_DISPLAY_STATE: {prev} -> {state}");
                        // Trigger only on actual wake transition (Off/Dimmed -> On), ignoring the initial registration notification
                        if (prev >= 0 && prev != 1 && state == 1 && _settings.AutoApplyOnDualMode && !_previewInProgress)
                        {
                            ScheduleAutoApply(3500, "Display wake");
                        }
                    }
                }
                catch { }
            }
            return IntPtr.Zero;
        }

        private void SystemEvents_PowerModeChanged(object? sender, PowerModeChangedEventArgs e)
        {
            if (e.Mode == PowerModes.Resume)
            {
                Log("PowerModes.Resume received.");
                if (_settings.AutoApplyOnDualMode && !_previewInProgress)
                {
                    Dispatcher.BeginInvoke(() => ScheduleAutoApply(4500, "System resume"));
                }
            }
        }

        private void ScheduleAutoApply(int delayMs, string reason)
        {
            _autoApplyTimer.Stop();
            _autoApplyTimer.Tag = reason;
            _autoApplyTimer.Interval = TimeSpan.FromMilliseconds(delayMs);
            _autoApplyTimer.Start();
            Log($"Scheduled auto-apply in {delayMs}ms ({reason}).");
        }

        private async void AutoApplyTimer_Tick(object? sender, EventArgs e)
        {
            _autoApplyTimer.Stop();
            string reason = _autoApplyTimer.Tag as string ?? "Event";
            if (!_settings.AutoApplyOnDualMode || _previewInProgress) return;

            _autoApplyCts?.Cancel();
            _autoApplyCts = new CancellationTokenSource();
            var ct = _autoApplyCts.Token;

            await RunAutoApplyPassAsync(reason, ct);
        }

        private async Task RunAutoApplyPassAsync(string reason, CancellationToken ct)
        {
            try
            {
                await _i2cGate.WaitAsync(ct);
            }
            catch (OperationCanceledException) { return; }

            List<FixOperationResult> results = new();
            try
            {
                results = await Task.Run(() =>
                {
                    var list = new List<FixOperationResult>();
                    // Up to 3 passes (0s -> +2.0s -> +2.5s) in case the scaler MCU / DP PHY wakes up slowly
                    int[] retryDelays = { 0, 2000, 2500 };
                    for (int pass = 0; pass < retryDelays.Length; pass++)
                    {
                        if (ct.IsCancellationRequested) break;
                        if (retryDelays[pass] > 0) Thread.Sleep(retryDelays[pass]);

                        list.Clear();
                        bool anyWakingUp = false;
                        using var session = RawI2cSession.Open();
                        foreach (var ep in session.Endpoints)
                        {
                            var drv = MonitorDriverRegistry.FindVerifiedDriver(ep.EdidId);
                            if (drv == null) continue;
                            if (!_settings.AutoApplyAllVerified &&
                                !string.IsNullOrEmpty(_settings.SelectedOutputKey) &&
                                !ep.OutputKey.Equals(_settings.SelectedOutputKey, StringComparison.OrdinalIgnoreCase))
                            {
                                continue;
                            }

                            var status = drv.ReadStatus(ep);
                            if (status.AdminRequired)
                            {
                                // Do not spam UAC prompts during background auto-apply
                                list.Add(status);
                                continue;
                            }
                            if (status.State == ScalingState.HandshakeFailed || status.State == ScalingState.IoError)
                            {
                                anyWakingUp = true;
                                list.Add(status);
                                continue;
                            }
                            if (status.State == ScalingState.BilinearStock)
                            {
                                var applied = drv.ApplyInteger(ep);
                                list.Add(applied);
                            }
                            else
                            {
                                list.Add(status);
                            }
                        }

                        if (!anyWakingUp) break;
                    }
                    return list;
                }, ct);
            }
            catch (OperationCanceledException) { return; }
            catch (Exception ex) { Log($"AutoApply EXCEPTION: {ex.Message}"); }
            finally { _i2cGate.Release(); }

            if (ct.IsCancellationRequested) return;

            int appliedCount = results.Count(r => r.Success && r.State == ScalingState.IntegerNearestActive);
            var selectedRes = results.FirstOrDefault(r => _selectedMonitor != null && r.OutputKey.Equals(_selectedMonitor.OutputKey, StringComparison.OrdinalIgnoreCase));
            if (selectedRes != null)
            {
                _lastStatusResult = selectedRes;
                UpdateSelectedMonitorUi();
            }

            if (appliedCount > 0)
            {
                string msg = $"Auto-applied Crisp 2×2 on {appliedCount} monitor(s) ({reason}).";
                SetStatus(msg);
                Log(msg);
                _tray.UpdateTooltip($"Dual-Mode Scaler — Crisp 2×2 Active ({appliedCount})");
            }
            else if (results.Any(r => r.AdminRequired))
            {
                SetStatus("Auto-apply skipped on Intel IGCL (run as Administrator for background auto-apply).");
            }
        }

        // ==================== DISPLAY ENUMERATION & STATUS ====================

        private async Task RefreshDisplaysAsync(bool autoApplyIfEnabled)
        {
            SetBusy(true);
            SetStatus("Enumerating connected displays (NVAPI / ADL2 / IGCL)...");
            try
            {
                (List<MonitorListItem> items, List<string> notes) data;
                await _i2cGate.WaitAsync();
                try
                {
                    data = await Task.Run(() =>
                    {
                        using var session = RawI2cSession.Open();
                        var edidCounts = session.Endpoints
                            .GroupBy(e => e.EdidId, StringComparer.OrdinalIgnoreCase)
                            .ToDictionary(g => g.Key, g => g.Count(), StringComparer.OrdinalIgnoreCase);

                        var list = new List<MonitorListItem>();
                        foreach (var ep in session.Endpoints)
                        {
                            var drv = MonitorDriverRegistry.FindVerifiedDriver(ep.EdidId);
                            bool dup = edidCounts.TryGetValue(ep.EdidId, out int cnt) && cnt > 1;
                            string title = drv?.Metadata.DisplayName
                                ?? (string.IsNullOrWhiteSpace(ep.EdidName) ? ep.EdidId : ep.EdidName);
                            string suffix = dup
                                ? $" [{ep.OutputKey.Split('/').Last()}]"
                                : "";
                            string tier = drv != null ? "" : " — Unsupported";
                            list.Add(new MonitorListItem
                            {
                                OutputKey = ep.OutputKey,
                                BackendName = ep.BackendName,
                                EdidId = ep.EdidId,
                                EdidName = ep.EdidName,
                                EdidSerial = ep.EdidSerial,
                                EdidSummary = ep.EdidSummary,
                                VerifiedDriver = drv,
                                DisplayLabel = $"{title}{suffix} ({ep.EdidId}){tier}",
                                ToolTipText = $"{ep.EdidSummary}\n{ep.BackendName} · {ep.OutputKey}"
                            });
                        }
                        return (list, session.ProviderNotes.ToList());
                    });
                }
                finally { _i2cGate.Release(); }

                _monitors = data.items;
                _isUpdatingUi = true;
                try
                {
                    CmbMonitorSelector.ItemsSource = _monitors;
                    MonitorListItem? pick = null;
                    if (!string.IsNullOrWhiteSpace(_settings.SelectedOutputKey))
                        pick = _monitors.FirstOrDefault(m => m.OutputKey.Equals(_settings.SelectedOutputKey, StringComparison.OrdinalIgnoreCase));
                    pick ??= _monitors.FirstOrDefault(m => m.IsVerified) ?? _monitors.FirstOrDefault();
                    CmbMonitorSelector.SelectedItem = pick;
                    _selectedMonitor = pick;
                    if (pick != null && pick.OutputKey != _settings.SelectedOutputKey)
                    {
                        _settings.SelectedOutputKey = pick.OutputKey;
                        _settings.Save();
                    }
                }
                finally { _isUpdatingUi = false; }

                int verifiedCount = _monitors.Count(m => m.IsVerified);
                BtnApplyAll.Visibility = verifiedCount > 1 ? Visibility.Visible : Visibility.Collapsed;

                _lastStatusResult = null;
                UpdateSelectedMonitorUi();

                if (_selectedMonitor != null && _selectedMonitor.IsVerified)
                {
                    await QuerySelectedMonitorStatusAsync(verbose: false);
                    if (autoApplyIfEnabled && _lastStatusResult?.State == ScalingState.BilinearStock)
                    {
                        await ExecuteSelectedActionAsync("on");
                    }
                }
                else
                {
                    SetStatus($"Found {_monitors.Count} display(s), {verifiedCount} live-verified. ({string.Join(" · ", data.notes)})");
                }
            }
            catch (Exception ex)
            {
                Log($"RefreshDisplaysAsync EXCEPTION: {ex.Message}");
                SetStatus($"Error enumerating displays: {ex.Message}");
            }
            finally
            {
                SetBusy(false);
            }
        }

        private async Task QuerySelectedMonitorStatusAsync(bool verbose)
        {
            if (_selectedMonitor == null) return;
            var mon = _selectedMonitor;
            SetBusy(true);
            SetStatus($"Querying {mon.EdidId} ({mon.OutputKey})...");
            try
            {
                FixOperationResult res;
                await _i2cGate.WaitAsync();
                try
                {
                    res = await Task.Run(() => RunDriverActionOnOutput(mon.OutputKey, "status", allowExperimental: true, verbose: verbose));
                }
                finally { _i2cGate.Release(); }

                if (res.AdminRequired)
                {
                    res = await RunElevatedSelfCliAsync("--status", mon.OutputKey, experimental: !mon.IsVerified, verbose: verbose);
                }

                _lastStatusResult = res;
                UpdateSelectedMonitorUi();
                SetStatus(res.Message);
            }
            catch (Exception ex)
            {
                Log($"QuerySelectedMonitorStatusAsync EXCEPTION: {ex.Message}");
                SetStatus($"Status check error: {ex.Message}");
            }
            finally
            {
                SetBusy(false);
            }
        }

        private async Task ExecuteSelectedActionAsync(string action) // "on" | "off"
        {
            if (_selectedMonitor == null) return;
            var mon = _selectedMonitor;
            bool allowExp = _settings.AllowExperimentalUniversal;

            if (!mon.IsVerified && !allowExp)
            {
                SetStatus("Unlisted monitor: run Universal Scan and enable Experimental Mode first.");
                return;
            }

            SetBusy(true);
            SetStatus(action == "on" ? $"Enabling Crisp 2×2 on {mon.EdidId}..." : $"Restoring Stock Bilinear on {mon.EdidId}...");
            try
            {
                FixOperationResult res;
                await _i2cGate.WaitAsync();
                try
                {
                    res = await Task.Run(() => RunDriverActionOnOutput(mon.OutputKey, action, allowExperimental: allowExp, verbose: false));
                }
                finally { _i2cGate.Release(); }

                if (res.AdminRequired)
                {
                    res = await RunElevatedSelfCliAsync(action == "on" ? "--on" : "--off", mon.OutputKey, experimental: allowExp, verbose: false);
                }

                _lastStatusResult = res;
                UpdateSelectedMonitorUi();
                SetStatus(res.Message);
                if (res.Success)
                {
                    _tray.UpdateTooltip(res.State == ScalingState.IntegerNearestActive
                        ? $"Dual-Mode Scaler — {mon.EdidId}: Crisp 2×2"
                        : $"Dual-Mode Scaler — {mon.EdidId}: Stock");
                }
            }
            catch (Exception ex)
            {
                Log($"ExecuteSelectedActionAsync EXCEPTION: {ex.Message}");
                SetStatus($"Operation error: {ex.Message}");
            }
            finally
            {
                SetBusy(false);
            }
        }

        private IMonitorFixDriver GetSelectedUniversalDriver() =>
            MonitorDriverRegistry.GetUniversalDriver(_settings.SelectedUniversalDriverId);

        private void PopulateUniversalDrivers()
        {
            var list = MonitorDriverRegistry.UniversalDrivers;
            var current = GetSelectedUniversalDriver();
            CmbUniversalDriver.ItemsSource = list;
            CmbControlUniversalDriver.ItemsSource = list;
            CmbUniversalDriver.SelectedItem = current;
            CmbControlUniversalDriver.SelectedItem = current;
            TxtUniversalDriverDesc.Text = $"{current.Metadata.SocAndPipes} — {current.Metadata.Notes}";
        }

        private void CmbUniversalDriver_SelectionChanged(object sender, SelectionChangedEventArgs e)
        {
            if (!_isInitialized || _isUpdatingUi) return;
            if (sender is not System.Windows.Controls.ComboBox cb || cb.SelectedItem is not IMonitorFixDriver drv) return;

            _settings.SelectedUniversalDriverId = drv.Metadata.Id;
            _settings.Save();

            _isUpdatingUi = true;
            try
            {
                if (cb != CmbUniversalDriver) CmbUniversalDriver.SelectedItem = drv;
                if (cb != CmbControlUniversalDriver) CmbControlUniversalDriver.SelectedItem = drv;
                TxtUniversalDriverDesc.Text = $"{drv.Metadata.SocAndPipes} — {drv.Metadata.Notes}";
            }
            finally { _isUpdatingUi = false; }

            _lastStatusResult = null;
            UpdateSelectedMonitorUi();
            SetStatus($"Universal driver set to {drv.Metadata.DisplayName}");
        }

        private FixOperationResult RunDriverActionOnOutput(string outputKey, string action, bool allowExperimental, bool verbose)
        {
            using var session = RawI2cSession.Open();
            var ep = session.Endpoints.FirstOrDefault(e => e.OutputKey.Equals(outputKey, StringComparison.OrdinalIgnoreCase));
            if (ep == null)
            {
                return new FixOperationResult(false, ScalingState.IoError, "none", outputKey, "", "", "", "",
                    $"Display '{outputKey}' is no longer connected. Click Refresh Displays.");
            }

            var verified = MonitorDriverRegistry.FindVerifiedDriver(ep.EdidId);
            IMonitorFixDriver drv = verified ?? GetSelectedUniversalDriver();
            return action switch
            {
                "on" => drv.ApplyInteger(ep, allowExperimental),
                "off" => drv.RestoreStock(ep, allowExperimental),
                _ => drv.ReadStatus(ep, verbose)
            };
        }

        private async Task<FixOperationResult> RunElevatedSelfCliAsync(string modeFlag, string outputKey, bool experimental, bool verbose)
        {
            string? exePath = Environment.ProcessPath;
            if (string.IsNullOrWhiteSpace(exePath) || !File.Exists(exePath))
            {
                return new FixOperationResult(false, ScalingState.AdminRequired, "uac", outputKey, "Intel IGCL", "", "", "",
                    "Cannot locate executable for UAC elevation. Please run as Administrator.");
            }

            string tempJson = Path.Combine(Path.GetTempPath(), $"dm_scaler_{Guid.NewGuid():N}.json");
            try
            {
                string args = $"{modeFlag} --output \"{outputKey}\" --driver \"{_settings.SelectedUniversalDriverId}\" --json --out \"{tempJson}\""
                    + (experimental ? " --experimental" : "")
                    + (verbose ? " --verbose" : "");

                var psi = new ProcessStartInfo
                {
                    FileName = exePath,
                    Arguments = args,
                    UseShellExecute = true,
                    Verb = "runas",
                    WindowStyle = ProcessWindowStyle.Hidden
                };
                using var proc = Process.Start(psi);
                if (proc == null)
                {
                    return new FixOperationResult(false, ScalingState.AdminRequired, "uac", outputKey, "Intel IGCL", "", "", "",
                        "Could not start elevated helper.");
                }
                await proc.WaitForExitAsync();

                if (!File.Exists(tempJson))
                {
                    return new FixOperationResult(false, ScalingState.IoError, "uac", outputKey, "Intel IGCL", "", "", "",
                        $"Elevated helper failed (exit code {proc.ExitCode}).");
                }

                string json = await File.ReadAllTextAsync(tempJson);
                var parsed = JsonSerializer.Deserialize<List<FixOperationResult>>(json);
                if (parsed is { Count: > 0 }) return parsed[0];

                return new FixOperationResult(false, ScalingState.IoError, "uac", outputKey, "Intel IGCL", "", "", "",
                    "Elevated helper returned empty result.");
            }
            catch (Win32Exception)
            {
                return new FixOperationResult(false, ScalingState.AdminRequired, "uac", outputKey, "Intel IGCL", "", "", "",
                    "Administrator elevation cancelled.");
            }
            catch (Exception ex)
            {
                Log($"RunElevatedSelfCliAsync EXCEPTION: {ex.Message}");
                return new FixOperationResult(false, ScalingState.IoError, "uac", outputKey, "Intel IGCL", "", "", "", ex.Message);
            }
            finally
            {
                try { if (File.Exists(tempJson)) File.Delete(tempJson); } catch { }
            }
        }

        // ==================== UI BUTTON HANDLERS ====================

        private async void CmbMonitorSelector_SelectionChanged(object sender, SelectionChangedEventArgs e)
        {
            if (!_isInitialized || _isUpdatingUi) return;
            if (CmbMonitorSelector.SelectedItem is not MonitorListItem item) return;

            _selectedMonitor = item;
            _settings.SelectedOutputKey = item.OutputKey;
            _settings.Save();
            _lastStatusResult = null;
            UpdateSelectedMonitorUi();

            if (item.IsVerified)
            {
                await QuerySelectedMonitorStatusAsync(verbose: false);
            }
            else
            {
                SetStatus($"Selected unlisted display {item.EdidId}. Open Universal Scans to check compatibility.");
            }
        }

        private async void BtnRefresh_Click(object sender, RoutedEventArgs e)
        {
            await RefreshDisplaysAsync(autoApplyIfEnabled: false);
        }

        private async void BtnCheckStatus_Click(object sender, RoutedEventArgs e)
        {
            await QuerySelectedMonitorStatusAsync(verbose: false);
        }

        private async void BtnEnableInteger_Click(object sender, RoutedEventArgs e)
        {
            await ExecuteSelectedActionAsync("on");
        }

        private async void BtnRestoreStock_Click(object sender, RoutedEventArgs e)
        {
            await ExecuteSelectedActionAsync("off");
        }

        private async void BtnPreview7s_Click(object sender, RoutedEventArgs e)
        {
            if (_selectedMonitor == null || _previewInProgress) return;
            var mon = _selectedMonitor;
            bool allowExp = _settings.AllowExperimentalUniversal;
            if (!mon.IsVerified && !allowExp)
            {
                SetStatus("Enable Experimental Mode in Universal Scan first.");
                return;
            }

            _previewInProgress = true;
            SetBusy(true);
            try
            {
                await ExecuteSelectedActionAsync("on");
                if (_lastStatusResult?.Success == true)
                {
                    for (int sec = 7; sec >= 1; sec--)
                    {
                        SetStatus($"Previewing Crisp 2×2 on {mon.EdidId} — auto-restoring in {sec}s (check both left & right halves)...");
                        await Task.Delay(1000);
                    }
                    await ExecuteSelectedActionAsync("off");
                    SetStatus($"Preview finished on {mon.EdidId} — restored Stock Bilinear.");
                }
            }
            finally
            {
                _previewInProgress = false;
                SetBusy(false);
            }
        }

        private async void BtnApplyAll_Click(object sender, RoutedEventArgs e)
        {
            await TrayApplyAllAsync(enable: true);
        }

        private async Task TrayApplyAllAsync(bool enable)
        {
            SetBusy(true);
            SetStatus(enable ? "Applying Crisp 2×2 to all active Dual-Mode monitors..." : "Restoring Stock Bilinear on all active Dual-Mode monitors...");
            try
            {
                List<FixOperationResult> results;
                await _i2cGate.WaitAsync();
                try
                {
                    results = await Task.Run(() =>
                    {
                        var list = new List<FixOperationResult>();
                        using var session = RawI2cSession.Open();
                        foreach (var ep in session.Endpoints)
                        {
                            var drv = MonitorDriverRegistry.FindVerifiedDriver(ep.EdidId);
                            if (drv == null) continue;
                            list.Add(enable ? drv.ApplyInteger(ep) : drv.RestoreStock(ep));
                        }
                        return list;
                    });
                }
                finally { _i2cGate.Release(); }

                int ok = results.Count(r => r.Success && r.State != ScalingState.NotInDualMode);
                int skipped = results.Count(r => r.State == ScalingState.NotInDualMode);
                var sel = results.FirstOrDefault(r => _selectedMonitor != null && r.OutputKey.Equals(_selectedMonitor.OutputKey, StringComparison.OrdinalIgnoreCase));
                if (sel != null) { _lastStatusResult = sel; UpdateSelectedMonitorUi(); }

                string msg = enable
                    ? $"Enabled Crisp 2×2 on {ok} monitor(s) ({skipped} skipped — not in Dual-Mode)."
                    : $"Restored Stock Bilinear on {ok} monitor(s) ({skipped} skipped).";
                SetStatus(msg);
                if (!IsVisible) _tray.ShowBalloon("Dual-Mode Scaler", msg);
            }
            catch (Exception ex)
            {
                SetStatus($"Batch error: {ex.Message}");
            }
            finally
            {
                SetBusy(false);
            }
        }

        // ==================== UNIVERSAL MST9U6 READ-ONLY SCANNER ====================

        private async void BtnScanSelected_Click(object sender, RoutedEventArgs e)
        {
            if (_selectedMonitor == null) { SetStatus("No monitor selected."); return; }
            await RunUniversalScanAsync(new[] { _selectedMonitor.OutputKey });
        }

        private async void BtnScanAll_Click(object sender, RoutedEventArgs e)
        {
            await RunUniversalScanAsync(null);
        }

        private async Task RunUniversalScanAsync(string[]? onlyOutputs)
        {
            var univDrv = GetSelectedUniversalDriver();
            SetBusy(true);
            SetStatus($"Running read-only scan ({univDrv.Metadata.DisplayName})...");
            try
            {
                (string report, FixOperationResult? selectedRes) result;
                await _i2cGate.WaitAsync();
                try
                {
                    result = await Task.Run(() =>
                    {
                        var sb = new StringBuilder();
                        sb.AppendLine($"=== {univDrv.Metadata.DisplayName} — Read-Only Scan ===");
                        using var session = RawI2cSession.Open();
                        foreach (var note in session.ProviderNotes)
                            sb.AppendLine($"[GPU] {note}");

                        FixOperationResult? selRes = null;
                        foreach (var ep in session.Endpoints)
                        {
                            if (onlyOutputs != null && !onlyOutputs.Any(o => o.Equals(ep.OutputKey, StringComparison.OrdinalIgnoreCase)))
                                continue;

                            var verified = MonitorDriverRegistry.FindVerifiedDriver(ep.EdidId);
                            var res = verified != null
                                ? verified.ReadStatus(ep, verboseDiag: true)
                                : univDrv.ReadStatus(ep, verboseDiag: true);
                            if (_selectedMonitor != null && ep.OutputKey.Equals(_selectedMonitor.OutputKey, StringComparison.OrdinalIgnoreCase))
                                selRes = res;

                            sb.AppendLine();
                            sb.AppendLine($"Display : {ep.EdidSummary} {(verified != null ? $"[VERIFIED: {verified.Metadata.DisplayName}]" : "[UNLISTED]")}");
                            sb.AppendLine($"Output  : {ep.BackendName} [{ep.OutputKey}]");
                            sb.AppendLine($"Verdict : {res.Message}");
                            if (!string.IsNullOrWhiteSpace(res.DiagnosticLog))
                            {
                                foreach (var rawLine in res.DiagnosticLog.Split('\n'))
                                {
                                    string line = rawLine.TrimEnd('\r');
                                    // Skip duplicate Display/Backend header already printed above
                                    if (line.StartsWith("Display", StringComparison.Ordinal) || line.StartsWith("Backend", StringComparison.Ordinal))
                                        continue;
                                    sb.AppendLine(line);
                                }
                            }
                        }
                        return (sb.ToString().TrimEnd(), selRes);
                    });
                }
                finally { _i2cGate.Release(); }

                _lastScanText = result.report;
                TxtScanOutput.Text = _lastScanText;
                if (result.selectedRes != null)
                {
                    _lastStatusResult = result.selectedRes;
                    UpdateSelectedMonitorUi();
                }
                SetStatus($"Read-only scan completed ({univDrv.Metadata.DisplayName}).");
            }
            catch (Exception ex)
            {
                TxtScanOutput.Text = $"Scan error: {ex.Message}";
                SetStatus($"Scan error: {ex.Message}");
            }
            finally
            {
                SetBusy(false);
            }
        }

        private void BtnCopyReport_Click(object sender, RoutedEventArgs e)
        {
            string diag = string.IsNullOrWhiteSpace(_lastScanText) ? TxtScanOutput.Text : _lastScanText;
            string edid = _selectedMonitor?.EdidId ?? "<EDID>";
            string model = _selectedMonitor?.VerifiedDriver?.Metadata.DisplayName ?? _selectedMonitor?.EdidName ?? "<Monitor Model>";
            string backend = _selectedMonitor?.BackendName ?? "<GPU>";

            string md =
$@"## Hardware Setup
- **Monitor model & revision:** {model}
- **Firmware version (from OSD):** <fill in>
- **EDID ID:** `{edid}`
- **GPU backend:** `{backend}`
- **OS:** Windows ({Environment.OSVersion.Version})

## 1. Read-Only Diagnostic Output (Dual-Mode Integer Scaler)
```text
{diag}
```

## 2. Volatile Test Result (Optional)
- **Mode tested:** Preview (7s) / Enable Crisp 2×2
- **Left half sharpness:**
- **Right half sharpness:**
- **Restores cleanly on mode switch / power cycle?** Yes / No";

            try
            {
                System.Windows.Clipboard.SetText(md);
                SetStatus("Copied GitHub Verification Report Markdown to clipboard.");
            }
            catch (Exception ex)
            {
                SetStatus($"Clipboard error: {ex.Message}");
            }
        }

        // ==================== UI STATE BINDING ====================

        private void UpdateSelectedMonitorUi()
        {
            if (_selectedMonitor == null)
            {
                TxtSelectedModelName.Text = "No display detected";
                TxtSelectedModelMeta.Text = "Make sure your GPU driver is active and DDC/CI is enabled in OSD.";
                TxtSidebarMonitorInfo.Text = "No displays";
                TxtSupportTier.Text = "None";
                TxtScalerState.Text = "—";
                TxtPipeReadout.Text = "—";
                SetWriteButtonsEnabled(false);
                return;
            }

            var mon = _selectedMonitor;
            bool verified = mon.IsVerified;
            bool expAllowed = !verified && _settings.AllowExperimentalUniversal;
            var activeUniv = GetSelectedUniversalDriver();

            TxtSelectedModelName.Text = mon.VerifiedDriver?.Metadata.DisplayName
                ?? (string.IsNullOrWhiteSpace(mon.EdidName) ? mon.EdidId : mon.EdidName);
            TxtSelectedModelMeta.Text = $"{mon.EdidSummary}  ·  {mon.BackendName} [{mon.OutputKey}]";

            string shortTier = verified ? "Verified" : (expAllowed ? "Experimental" : "Unsupported");
            TxtSidebarMonitorInfo.Text = $"{mon.BackendName}\n{mon.OutputKey}\n{mon.VerifiedDriver?.Metadata.SocAndPipes ?? shortTier}";

            PanelControlUniversalPicker.Visibility = expAllowed ? Visibility.Visible : Visibility.Collapsed;

            if (verified)
            {
                TxtSupportTier.Text = "Verified";
                TxtSupportTier.Foreground = (MediaBrush)FindResource("TextMain");
                BadgeSupportTier.Background = (MediaBrush)FindResource("AccentSubtleBrush");
                BadgeSupportTier.BorderBrush = (MediaBrush)FindResource("AccentBorderBrush");
                BannerMonitorNotice.Visibility = Visibility.Collapsed;
            }
            else if (expAllowed)
            {
                TxtSupportTier.Text = "Experimental";
                TxtSupportTier.Foreground = (MediaBrush)FindResource("WarningText");
                BadgeSupportTier.Background = (MediaBrush)FindResource("WarningBg");
                BadgeSupportTier.BorderBrush = (MediaBrush)FindResource("WarningBorder");
                BannerMonitorNotice.Visibility = Visibility.Visible;
                TxtMonitorNotice.Text = $"Using {activeUniv.Metadata.DisplayName}. Safety checks still apply — try Preview (7s) first.";
            }
            else
            {
                TxtSupportTier.Text = "Unsupported";
                TxtSupportTier.Foreground = (MediaBrush)FindResource("TextDim");
                BadgeSupportTier.Background = (MediaBrush)FindResource("ControlBackground");
                BadgeSupportTier.BorderBrush = (MediaBrush)FindResource("ControlBorder");
                BannerMonitorNotice.Visibility = Visibility.Visible;
                TxtMonitorNotice.Text = "Not in the verified list yet. Open Universal Scans to check compatibility with universal scaler drivers.";
            }

            if (_lastStatusResult == null)
            {
                TxtScalerState.Text = verified ? "Ready (click Check Status)" : "Not scanned yet";
                TxtScalerState.Foreground = (MediaBrush)FindResource("TextSecondary");
                TxtPipeReadout.Text = mon.VerifiedDriver?.Metadata.SocAndPipes ?? (expAllowed ? activeUniv.Metadata.SocAndPipes : "—");
            }
            else
            {
                TxtScalerState.Text = _lastStatusResult.Message;
                TxtScalerState.Foreground = _lastStatusResult.State switch
                {
                    ScalingState.IntegerNearestActive => (MediaBrush)FindResource("AccentBrush"),
                    ScalingState.BilinearStock => (MediaBrush)FindResource("TextMain"),
                    ScalingState.NotInDualMode => (MediaBrush)FindResource("StatusWarning"),
                    ScalingState.AdminRequired => (MediaBrush)FindResource("StatusWarning"),
                    _ => (MediaBrush)FindResource("StatusNegative")
                };
                TxtPipeReadout.Text = string.IsNullOrWhiteSpace(_lastStatusResult.PipeSummary)
                    ? (mon.VerifiedDriver?.Metadata.SocAndPipes ?? "—")
                    : _lastStatusResult.PipeSummary;
            }

            SetWriteButtonsEnabled(verified || expAllowed);
        }

        private void SetWriteButtonsEnabled(bool canWrite)
        {
            BtnEnableInteger.IsEnabled = canWrite;
            BtnPreview7s.IsEnabled = canWrite;
            BtnRestoreStock.IsEnabled = canWrite;
            BtnCheckStatus.IsEnabled = _selectedMonitor != null;
        }

        private void SetBusy(bool busy)
        {
            BtnRefresh.IsEnabled = !busy;
            BtnApplyAll.IsEnabled = !busy;
            BtnScanSelected.IsEnabled = !busy;
            BtnScanAll.IsEnabled = !busy;
            CmbMonitorSelector.IsEnabled = !busy;
            if (busy)
            {
                BtnEnableInteger.IsEnabled = false;
                BtnPreview7s.IsEnabled = false;
                BtnRestoreStock.IsEnabled = false;
                BtnCheckStatus.IsEnabled = false;
            }
            else
            {
                UpdateSelectedMonitorUi();
            }
        }

        private void RenderSupportedModelsList()
        {
            PanelVerifiedModelsList.Children.Clear();
            foreach (var m in MonitorDriverRegistry.GetAllSupportedMetadata())
            {
                var card = new Border
                {
                    Background = (MediaBrush)FindResource("SubtleSurface"),
                    BorderBrush = (MediaBrush)FindResource("CardBorder"),
                    BorderThickness = new Thickness(1),
                    CornerRadius = new CornerRadius(8),
                    Padding = new Thickness(12, 10, 12, 10),
                    Margin = new Thickness(0, 0, 0, 8)
                };
                var sp = new StackPanel();
                var header = new Grid();
                header.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
                header.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });

                var nameTxt = new TextBlock
                {
                    Text = $"{m.DisplayName}  ({string.Join(", ", m.EdidIds)})",
                    FontSize = (double)FindResource("FontBody"),
                    FontWeight = FontWeights.SemiBold,
                    Foreground = (MediaBrush)FindResource("TextMain"),
                    TextWrapping = TextWrapping.Wrap,
                    Margin = new Thickness(0, 0, 8, 0)
                };
                var badge = new Border
                {
                    Background = (MediaBrush)FindResource("AccentSubtleBrush"),
                    BorderBrush = (MediaBrush)FindResource("AccentBorderBrush"),
                    BorderThickness = new Thickness(1),
                    CornerRadius = new CornerRadius(6),
                    Padding = new Thickness(8, 2, 8, 2),
                    VerticalAlignment = VerticalAlignment.Top,
                    Child = new TextBlock
                    {
                        Text = "Verified",
                        FontSize = 11,
                        Foreground = (MediaBrush)FindResource("TextMain")
                    }
                };
                Grid.SetColumn(badge, 1);
                header.Children.Add(nameTxt);
                header.Children.Add(badge);

                sp.Children.Add(header);
                sp.Children.Add(new TextBlock
                {
                    Text = $"{m.DualModeSpec}  ·  {m.SocAndPipes}",
                    FontFamily = (System.Windows.Media.FontFamily)FindResource("FontMono"),
                    FontSize = 11.5,
                    Foreground = (MediaBrush)FindResource("TextSecondary"),
                    TextWrapping = TextWrapping.Wrap,
                    Margin = new Thickness(0, 4, 0, 2)
                });
                sp.Children.Add(new TextBlock
                {
                    Text = m.Notes,
                    FontSize = (double)FindResource("FontCaption"),
                    Foreground = (MediaBrush)FindResource("TextDim"),
                    TextWrapping = TextWrapping.Wrap
                });

                card.Child = sp;
                PanelVerifiedModelsList.Children.Add(card);
            }
        }

        // ==================== NAVIGATION & BEHAVIOR SETTINGS ====================

        private void NavTab_Click(object sender, RoutedEventArgs e)
        {
            if (sender is not System.Windows.Controls.RadioButton rb || rb.Tag is not string tab) return;
            PanelControl.Visibility = tab == "control" ? Visibility.Visible : Visibility.Collapsed;
            PanelScanner.Visibility = tab == "scanner" ? Visibility.Visible : Visibility.Collapsed;
            PanelModels.Visibility = tab == "models" ? Visibility.Visible : Visibility.Collapsed;
            PanelAppSettings.Visibility = tab == "appsettings" ? Visibility.Visible : Visibility.Collapsed;

            (TxtPageTitle.Text, TxtPageSubtitle.Text) = tab switch
            {
                "scanner" => ("Universal Scans", "Safely check unlisted monitors and test universal fixes"),
                "models" => ("Supported Models", "Verified monitors with built-in support"),
                "appsettings" => ("App Settings", "Theme, surface tint, borders, window chrome, and diagnostics"),
                _ => ("Scaling Control", "Fix blurry horizontal scaling in Dual-Mode")
            };
        }

        private void SyncSettingsUi()
        {
            ChkAutoApply.IsChecked = _settings.AutoApplyOnDualMode;
            ChkAutoApplyAll.IsChecked = _settings.AutoApplyAllVerified;
            ChkAutoApplyAll.IsEnabled = _settings.AutoApplyOnDualMode;
            ChkMinimizeToTrayOnMinimize.IsChecked = _settings.MinimizeToTrayOnMinimize;
            ChkMinimizeToTray.IsChecked = _settings.MinimizeToTrayOnClose;
            ChkStartInTray.IsChecked = _settings.StartMinimizedToTray;
            ChkStartWithWindows.IsChecked = _settings.StartWithWindows;
            ChkAllowExperimental.IsChecked = _settings.AllowExperimentalUniversal;
            ChkRememberWindowSize.IsChecked = _settings.RememberWindowSize;
            ChkEnableLogging.IsChecked = _settings.EnableDiagnosticLogging;

            RbThemeDark.IsChecked = !string.Equals(_settings.ThemeMode, "light", StringComparison.OrdinalIgnoreCase);
            RbThemeLight.IsChecked = string.Equals(_settings.ThemeMode, "light", StringComparison.OrdinalIgnoreCase);

            string surf = (_settings.SurfaceMode ?? "neutral").ToLowerInvariant();
            RbSurfaceNeutral.IsChecked = surf == "neutral";
            RbSurfaceAccent.IsChecked = surf == "accent";
            RbSurfaceCustom.IsChecked = surf == "custom";
            PanelTintStrength.Visibility = surf == "accent" ? Visibility.Visible : Visibility.Collapsed;
            SliderTintStrength.Value = Math.Clamp(_settings.SurfaceTintStrength, 0, 100);
            TxtTintStrengthVal.Text = $"{_settings.SurfaceTintStrength}%";
            PanelCustomBgInput.Visibility = surf == "custom" ? Visibility.Visible : Visibility.Collapsed;
            TxtCustomBgHex.Text = _settings.CustomBackgroundColor ?? "#141415";

            ChkShowCardBorders.IsChecked = _settings.ShowCardBorders;
            ChkShowControlBorders.IsChecked = _settings.ShowControlBorders;
            ChkShowSectionDividers.IsChecked = _settings.ShowSectionDividers;
            ChkShowSidebarDivider.IsChecked = _settings.ShowSidebarDivider;
            ChkUseSeamlessTitleBar.IsChecked = _settings.UseSeamlessTitleBar;
            ChkShowWindowBorder.IsChecked = _settings.ShowWindowBorder;
            ChkShowWindowBorder.IsEnabled = _settings.UseSeamlessTitleBar;
            ChkShowSidebarIcon.IsChecked = _settings.ShowSidebarIcon;
        }

        private void BehaviorToggle_Changed(object sender, RoutedEventArgs e)
        {
            if (!_isInitialized || _isUpdatingUi) return;
            _settings.AutoApplyOnDualMode = ChkAutoApply.IsChecked == true;
            _settings.AutoApplyAllVerified = ChkAutoApplyAll.IsChecked == true;
            ChkAutoApplyAll.IsEnabled = _settings.AutoApplyOnDualMode;
            _settings.MinimizeToTrayOnMinimize = ChkMinimizeToTrayOnMinimize.IsChecked == true;
            _settings.MinimizeToTrayOnClose = ChkMinimizeToTray.IsChecked == true;
            _settings.StartMinimizedToTray = ChkStartInTray.IsChecked == true;
            _settings.AllowExperimentalUniversal = ChkAllowExperimental.IsChecked == true;
            _settings.RememberWindowSize = ChkRememberWindowSize.IsChecked == true;
            _settings.EnableDiagnosticLogging = ChkEnableLogging.IsChecked == true;
            _settings.Save();
            UpdateSelectedMonitorUi();
            SetStatus("Settings saved.");
        }

        private void ChkStartWithWindows_Click(object sender, RoutedEventArgs e)
        {
            if (!_isInitialized || _isUpdatingUi) return;
            bool want = ChkStartWithWindows.IsChecked == true;
            if (StartupManager.SetEnabled(want, out string? err))
            {
                _settings.StartWithWindows = want;
                _settings.Save();
                SetStatus(want ? "Windows startup enabled (starts hidden in tray)." : "Windows startup disabled.");
            }
            else
            {
                ChkStartWithWindows.IsChecked = !want;
                SetStatus($"Startup registry error: {err}");
            }
        }

        private void BtnMinimizeToTrayNow_Click(object sender, RoutedEventArgs e) => MinimizeToTray();
        private void BtnQuitApp_Click(object sender, RoutedEventArgs e) => ExitApplication();

        // ==================== WINDOW CHROME & FULL THEME ENGINE ====================

        private void BtnWinMinimize_Click(object sender, RoutedEventArgs e) => WindowState = WindowState.Minimized;
        private void BtnWinMaximize_Click(object sender, RoutedEventArgs e) =>
            WindowState = WindowState == WindowState.Maximized ? WindowState.Normal : WindowState.Maximized;
        private void BtnWinClose_Click(object sender, RoutedEventArgs e) => Close();

        private void UpdateWindowMaximizeState()
        {
            bool isMax = WindowState == WindowState.Maximized;
            if (RootGrid != null) RootGrid.Margin = isMax ? new Thickness(7) : new Thickness(0);
            if (PathWinMaximize != null)
            {
                PathWinMaximize.Data = Geometry.Parse(
                    isMax ? "M 2.5,0.5 H 9.5 V 7.5 M 0.5,2.5 H 7.5 V 9.5 H 0.5 Z" : "M 0.5,0.5 H 9.5 V 9.5 H 0.5 Z");
            }
            if (BtnWinMaximize != null) BtnWinMaximize.ToolTip = isMax ? "Restore" : "Maximize";
        }

        private void UpdateWindowTitleBarTheme()
        {
            try
            {
                bool seamless = _settings.UseSeamlessTitleBar;
                if (seamless)
                {
                    System.Windows.Shell.WindowChrome.SetWindowChrome(this, new System.Windows.Shell.WindowChrome
                    {
                        CaptionHeight = 36,
                        ResizeBorderThickness = new Thickness(6),
                        GlassFrameThickness = new Thickness(1),
                        UseAeroCaptionButtons = false
                    });
                }
                else
                {
                    System.Windows.Shell.WindowChrome.SetWindowChrome(this, null);
                }

                if (PanelCustomCaptionButtons != null)
                    PanelCustomCaptionButtons.Visibility = seamless ? Visibility.Visible : Visibility.Collapsed;
                if (BorderTopHeader != null)
                    BorderTopHeader.Padding = seamless ? new Thickness(0, 0, 128, 16) : new Thickness(0, 0, 0, 16);
                if (ChkShowWindowBorder != null)
                    ChkShowWindowBorder.IsEnabled = seamless;

                var hwnd = new WindowInteropHelper(this).Handle;
                if (hwnd == IntPtr.Zero) return;

                int roundPref = 2; // DWMWCP_ROUND
                DwmSetWindowAttribute(hwnd, 33, ref roundPref, sizeof(int));

                if (seamless)
                {
                    int borderColor = _settings.ShowWindowBorder
                        ? unchecked((int)0xFFFFFFFF)
                        : unchecked((int)0xFFFFFFFE);
                    DwmSetWindowAttribute(hwnd, 34, ref borderColor, sizeof(int));
                }
                else
                {
                    int defaultBorder = unchecked((int)0xFFFFFFFF);
                    DwmSetWindowAttribute(hwnd, 34, ref defaultBorder, sizeof(int));
                    if (Resources["SidebarBackground"] is MediaSolidColorBrush bgBrush)
                    {
                        var c = bgBrush.Color;
                        double lum = (0.299 * c.R + 0.587 * c.G + 0.114 * c.B) / 255.0;
                        int useDark = lum > 0.55 ? 0 : 1;
                        DwmSetWindowAttribute(hwnd, 20, ref useDark, sizeof(int));
                        int bgr = (c.B << 16) | (c.G << 8) | c.R;
                        DwmSetWindowAttribute(hwnd, 35, ref bgr, sizeof(int));
                    }
                }
            }
            catch { }
        }

        private static bool TryParseHexColor(string? input, out MediaColor color, out string normalizedHex)
        {
            color = default;
            normalizedHex = "";
            if (string.IsNullOrWhiteSpace(input)) return false;
            string s = input.Trim();
            if (!s.StartsWith("#")) s = "#" + s;
            if (s.Length != 7) return false;
            try
            {
                if (System.Windows.Media.ColorConverter.ConvertFromString(s) is MediaColor parsed)
                {
                    color = parsed;
                    normalizedHex = $"#{parsed.R:X2}{parsed.G:X2}{parsed.B:X2}";
                    return true;
                }
            }
            catch { }
            return false;
        }

        private static MediaColor BlendColor(MediaColor a, MediaColor b, double t)
        {
            byte Lerp(byte x, byte y) => (byte)Math.Clamp(Math.Round(x + (y - x) * t), 0, 255);
            return MediaColor.FromRgb(Lerp(a.R, b.R), Lerp(a.G, b.G), Lerp(a.B, b.B));
        }

        private static MediaColor ShiftColor(MediaColor c, int delta)
        {
            byte Clamp(int v) => (byte)Math.Clamp(v, 0, 255);
            return MediaColor.FromRgb(Clamp(c.R + delta), Clamp(c.G + delta), Clamp(c.B + delta));
        }

        private void ApplyTheme(bool save)
        {
            if (!TryParseHexColor(_settings.AccentColor, out var accent, out string normAccent))
            {
                accent = MediaColor.FromRgb(0x5B, 0x9C, 0xF6);
                normAccent = "#5B9CF6";
                _settings.AccentColor = normAccent;
            }

            string themeMode = string.Equals(_settings.ThemeMode, "light", StringComparison.OrdinalIgnoreCase) ? "light" : "dark";
            string surfMode = (_settings.SurfaceMode ?? "neutral").ToLowerInvariant();

            MediaColor winBg;
            bool isLight;

            if (surfMode == "custom" && TryParseHexColor(_settings.CustomBackgroundColor, out var customBg, out string normBg))
            {
                winBg = customBg;
                _settings.CustomBackgroundColor = normBg;
                double bgLum = (0.299 * winBg.R + 0.587 * winBg.G + 0.114 * winBg.B) / 255.0;
                isLight = bgLum > 0.55;
            }
            else if (themeMode == "light")
            {
                isLight = true;
                var baseLight = MediaColor.FromRgb(0xF5, 0xF5, 0xF7);
                double tintT = Math.Clamp(_settings.SurfaceTintStrength, 0, 100) / 100.0 * 0.16;
                winBg = surfMode == "accent" ? BlendColor(baseLight, accent, tintT) : baseLight;
            }
            else
            {
                isLight = false;
                var baseDark = MediaColor.FromRgb(0x14, 0x14, 0x15);
                double tintT = Math.Clamp(_settings.SurfaceTintStrength, 0, 100) / 100.0 * 0.28;
                winBg = surfMode == "accent"
                    ? BlendColor(MediaColor.FromRgb(0x10, 0x10, 0x12), accent, tintT)
                    : baseDark;
            }

            double accentLum = (0.299 * accent.R + 0.587 * accent.G + 0.114 * accent.B) / 255.0;
            var effectiveAccent = (isLight && accentLum > 0.80) ? MediaColor.FromRgb(0x27, 0x27, 0x2A) : accent;
            double effLum = (0.299 * effectiveAccent.R + 0.587 * effectiveAccent.G + 0.114 * effectiveAccent.B) / 255.0;
            var accentFg = effLum > 0.58 ? MediaColor.FromRgb(0x11, 0x11, 0x12) : MediaColor.FromRgb(0xFF, 0xFF, 0xFF);

            Resources["AccentBrush"] = new MediaSolidColorBrush(effectiveAccent);
            Resources["AccentSubtleBrush"] = new MediaSolidColorBrush(MediaColor.FromArgb((byte)(isLight ? 0x1F : 0x26), effectiveAccent.R, effectiveAccent.G, effectiveAccent.B));
            Resources["AccentBorderBrush"] = new MediaSolidColorBrush(MediaColor.FromArgb((byte)(isLight ? 0x80 : 0x99), effectiveAccent.R, effectiveAccent.G, effectiveAccent.B));
            Resources["AccentForegroundBrush"] = new MediaSolidColorBrush(accentFg);

            if (isLight)
            {
                Resources["WindowBackground"] = new MediaSolidColorBrush(winBg);
                Resources["SidebarBackground"] = new MediaSolidColorBrush(ShiftColor(winBg, -8));
                Resources["SidebarBorder"] = new MediaSolidColorBrush(ShiftColor(winBg, -22));
                Resources["CardBackground"] = new MediaSolidColorBrush(BlendColor(MediaColor.FromRgb(0xFF, 0xFF, 0xFF), winBg, 0.18));
                Resources["CardBorder"] = new MediaSolidColorBrush(ShiftColor(winBg, -22));
                Resources["SubtleSurface"] = new MediaSolidColorBrush(ShiftColor(winBg, -4));
                Resources["ControlBackground"] = new MediaSolidColorBrush(ShiftColor(winBg, -6));
                Resources["ControlBorder"] = new MediaSolidColorBrush(ShiftColor(winBg, -28));
                Resources["ButtonHover"] = new MediaSolidColorBrush(ShiftColor(winBg, -14));
                Resources["ButtonActive"] = new MediaSolidColorBrush(ShiftColor(winBg, -20));
                Resources["NavHoverBg"] = new MediaSolidColorBrush(ShiftColor(winBg, -14));
                Resources["NavActiveBg"] = new MediaSolidColorBrush(MediaColor.FromRgb(0xFF, 0xFF, 0xFF));
                Resources["SliderTrack"] = new MediaSolidColorBrush(ShiftColor(winBg, -28));
                Resources["SliderThumbFill"] = new MediaSolidColorBrush(MediaColor.FromRgb(0x18, 0x18, 0x1B));
                Resources["ScrollThumb"] = new MediaSolidColorBrush(ShiftColor(winBg, -34));
                Resources["ScrollThumbHover"] = new MediaSolidColorBrush(ShiftColor(winBg, -56));
                Resources["TextMain"] = new MediaSolidColorBrush(MediaColor.FromRgb(0x18, 0x18, 0x1B));
                Resources["TextSecondary"] = new MediaSolidColorBrush(MediaColor.FromRgb(0x52, 0x52, 0x5B));
                Resources["TextDim"] = new MediaSolidColorBrush(MediaColor.FromRgb(0x71, 0x71, 0x7A));
                Resources["WarningBg"] = new MediaSolidColorBrush(MediaColor.FromRgb(0xFE, 0xF6, 0xE7));
                Resources["WarningBorder"] = new MediaSolidColorBrush(MediaColor.FromRgb(0xE5, 0xC5, 0x8A));
                Resources["WarningText"] = new MediaSolidColorBrush(MediaColor.FromRgb(0x8A, 0x5A, 0x12));
                Resources["PositiveBg"] = new MediaSolidColorBrush(MediaColor.FromRgb(0xEA, 0xF7, 0xF0));
                Resources["PositiveBorder"] = new MediaSolidColorBrush(MediaColor.FromRgb(0xB5, 0xDF, 0xC7));
            }
            else
            {
                Resources["WindowBackground"] = new MediaSolidColorBrush(winBg);
                Resources["SidebarBackground"] = new MediaSolidColorBrush(ShiftColor(winBg, -5));
                Resources["SidebarBorder"] = new MediaSolidColorBrush(ShiftColor(winBg, +15));
                Resources["CardBackground"] = new MediaSolidColorBrush(ShiftColor(winBg, +6));
                Resources["CardBorder"] = new MediaSolidColorBrush(ShiftColor(winBg, +20));
                Resources["SubtleSurface"] = new MediaSolidColorBrush(ShiftColor(winBg, +3));
                Resources["ControlBackground"] = new MediaSolidColorBrush(ShiftColor(winBg, +14));
                Resources["ControlBorder"] = new MediaSolidColorBrush(ShiftColor(winBg, +29));
                Resources["ButtonHover"] = new MediaSolidColorBrush(ShiftColor(winBg, +22));
                Resources["ButtonActive"] = new MediaSolidColorBrush(ShiftColor(winBg, +28));
                Resources["NavHoverBg"] = new MediaSolidColorBrush(ShiftColor(winBg, +7));
                Resources["NavActiveBg"] = new MediaSolidColorBrush(ShiftColor(winBg, +13));
                Resources["SliderTrack"] = new MediaSolidColorBrush(ShiftColor(winBg, +25));
                Resources["SliderThumbFill"] = new MediaSolidColorBrush(MediaColor.FromRgb(0xED, 0xED, 0xED));
                Resources["ScrollThumb"] = new MediaSolidColorBrush(ShiftColor(winBg, +28));
                Resources["ScrollThumbHover"] = new MediaSolidColorBrush(ShiftColor(winBg, +48));
                Resources["TextMain"] = new MediaSolidColorBrush(MediaColor.FromRgb(0xED, 0xED, 0xED));
                Resources["TextSecondary"] = new MediaSolidColorBrush(MediaColor.FromRgb(0xA1, 0xA1, 0xA6));
                Resources["TextDim"] = new MediaSolidColorBrush(MediaColor.FromRgb(0x7C, 0x7C, 0x84));
                Resources["WarningBg"] = new MediaSolidColorBrush(MediaColor.FromRgb(0x24, 0x1E, 0x14));
                Resources["WarningBorder"] = new MediaSolidColorBrush(MediaColor.FromRgb(0x4A, 0x3A, 0x1E));
                Resources["WarningText"] = new MediaSolidColorBrush(MediaColor.FromRgb(0xE6, 0xC3, 0x7A));
                Resources["PositiveBg"] = new MediaSolidColorBrush(MediaColor.FromRgb(0x16, 0x22, 0x1C));
                Resources["PositiveBorder"] = new MediaSolidColorBrush(MediaColor.FromRgb(0x26, 0x40, 0x32));
            }

            if (TxtActiveAccentHex != null) TxtActiveAccentHex.Text = normAccent;
            Resources["SidebarDividerBrush"] = Resources["SidebarBorder"];
            if (SidebarPanel != null)
                SidebarPanel.BorderThickness = _settings.ShowSidebarDivider ? new Thickness(0, 0, 1, 0) : new Thickness(0);
            if (IconSidebarBrand != null)
                IconSidebarBrand.Visibility = _settings.ShowSidebarIcon ? Visibility.Visible : Visibility.Collapsed;
            if (TxtSidebarBrandSub != null)
                TxtSidebarBrandSub.Margin = _settings.ShowSidebarIcon ? new Thickness(26, 0, 0, 14) : new Thickness(0, 0, 0, 14);
            if (!_settings.ShowCardBorders) Resources["CardBorder"] = MediaBrushes.Transparent;
            if (!_settings.ShowControlBorders)
            {
                Resources["ControlBorder"] = MediaBrushes.Transparent;
                Resources["AccentBorderBrush"] = MediaBrushes.Transparent;
            }
            if (!_settings.ShowSectionDividers) Resources["SidebarBorder"] = MediaBrushes.Transparent;

            if (TxtCustomAccentHex != null && !TxtCustomAccentHex.IsKeyboardFocused) TxtCustomAccentHex.Text = normAccent;
            if (PreviewCustomAccent != null) PreviewCustomAccent.Background = new MediaSolidColorBrush(effectiveAccent);
            if (PreviewCustomBg != null) PreviewCustomBg.Background = new MediaSolidColorBrush(winBg);

            UpdateWindowTitleBarTheme();
            if (save)
            {
                _settings.Save();
                RenderAccentSwatches();
                RenderSavedThemes();
                RenderSupportedModelsList();
                UpdateSelectedMonitorUi();
            }
        }

        private void ApplyAccentColor(string? hex, bool save)
        {
            if (TryParseHexColor(hex, out _, out string norm)) _settings.AccentColor = norm;
            ApplyTheme(save);
            if (save) SetStatus($"Accent color set to {_settings.AccentColor}");
        }

        private void RbThemeMode_Click(object sender, RoutedEventArgs e)
        {
            if (!_isInitialized || sender is not System.Windows.Controls.RadioButton rb || rb.Tag is not string mode) return;
            _settings.ThemeMode = mode;
            ApplyTheme(save: true);
            SetStatus($"Theme set to {(mode == "light" ? "Light" : "Dark")}");
        }

        private void AppearanceToggle_Changed(object sender, RoutedEventArgs e)
        {
            if (!_isInitialized) return;
            _settings.ShowCardBorders = ChkShowCardBorders.IsChecked == true;
            _settings.ShowControlBorders = ChkShowControlBorders.IsChecked == true;
            _settings.ShowSectionDividers = ChkShowSectionDividers.IsChecked == true;
            _settings.ShowSidebarDivider = ChkShowSidebarDivider.IsChecked == true;
            _settings.UseSeamlessTitleBar = ChkUseSeamlessTitleBar.IsChecked == true;
            _settings.ShowWindowBorder = ChkShowWindowBorder.IsChecked == true;
            _settings.ShowSidebarIcon = ChkShowSidebarIcon.IsChecked == true;
            ApplyTheme(save: true);
        }

        private void RbSurfaceMode_Click(object sender, RoutedEventArgs e)
        {
            if (!_isInitialized || sender is not System.Windows.Controls.RadioButton rb || rb.Tag is not string mode) return;
            _settings.SurfaceMode = mode;
            PanelTintStrength.Visibility = mode == "accent" ? Visibility.Visible : Visibility.Collapsed;
            PanelCustomBgInput.Visibility = mode == "custom" ? Visibility.Visible : Visibility.Collapsed;
            if (mode != "custom" && _colorPickerTarget == "bg") PanelColorPicker.Visibility = Visibility.Collapsed;
            ApplyTheme(save: true);
            SetStatus($"Background surface set to {rb.Content}");
        }

        private void SliderTintStrength_ValueChanged(object sender, RoutedPropertyChangedEventArgs<double> e)
        {
            if (!_isInitialized || _isUpdatingUi) return;
            _settings.SurfaceTintStrength = Math.Clamp((int)Math.Round(SliderTintStrength.Value), 0, 100);
            if (TxtTintStrengthVal != null) TxtTintStrengthVal.Text = $"{_settings.SurfaceTintStrength}%";
            ApplyTheme(save: true);
        }

        private static (double h, double s, double l) RgbToHsl(MediaColor c)
        {
            double r = c.R / 255.0, g = c.G / 255.0, b = c.B / 255.0;
            double max = Math.Max(r, Math.Max(g, b)), min = Math.Min(r, Math.Min(g, b));
            double l = (max + min) / 2.0, d = max - min;
            if (d < 1e-6) return (0, 0, l * 100.0);
            double s = l > 0.5 ? d / (2.0 - max - min) : d / (max + min);
            double h = max == r ? ((g - b) / d + (g < b ? 6.0 : 0.0)) * 60.0
                : max == g ? ((b - r) / d + 2.0) * 60.0
                : ((r - g) / d + 4.0) * 60.0;
            return (h, s * 100.0, l * 100.0);
        }

        private static MediaColor HslToRgb(double h, double sPercent, double lPercent)
        {
            double s = Math.Clamp(sPercent, 0, 100) / 100.0;
            double l = Math.Clamp(lPercent, 0, 100) / 100.0;
            double c = (1.0 - Math.Abs(2.0 * l - 1.0)) * s;
            double x = c * (1.0 - Math.Abs((h / 60.0) % 2.0 - 1.0));
            double m = l - c / 2.0;
            double r1, g1, b1;
            if (h < 60) { r1 = c; g1 = x; b1 = 0; }
            else if (h < 120) { r1 = x; g1 = c; b1 = 0; }
            else if (h < 180) { r1 = 0; g1 = c; b1 = x; }
            else if (h < 240) { r1 = 0; g1 = x; b1 = c; }
            else if (h < 300) { r1 = x; g1 = 0; b1 = c; }
            else { r1 = c; g1 = 0; b1 = x; }
            return MediaColor.FromRgb(
                (byte)Math.Clamp(Math.Round((r1 + m) * 255.0), 0, 255),
                (byte)Math.Clamp(Math.Round((g1 + m) * 255.0), 0, 255),
                (byte)Math.Clamp(Math.Round((b1 + m) * 255.0), 0, 255));
        }

        private void OpenColorPicker(string target)
        {
            if (PanelColorPicker.Visibility == Visibility.Visible && _colorPickerTarget == target)
            {
                PanelColorPicker.Visibility = Visibility.Collapsed;
                return;
            }
            _colorPickerTarget = target;
            TxtColorPickerTitle.Text = target == "bg" ? "Pick Background Color" : "Pick Accent Color";
            string hex = target == "bg" ? (_settings.CustomBackgroundColor ?? "#141415") : (_settings.AccentColor ?? "#5B9CF6");
            if (TryParseHexColor(hex, out var col, out _))
            {
                var (h, s, l) = RgbToHsl(col);
                _isUpdatingColorPicker = true;
                try
                {
                    SliderPickHue.Value = h;
                    SliderPickSat.Value = s;
                    SliderPickLight.Value = Math.Clamp(l, 5, 95);
                }
                finally { _isUpdatingColorPicker = false; }
            }
            PanelColorPicker.Visibility = Visibility.Visible;
        }

        private void PreviewCustomAccent_Click(object sender, System.Windows.Input.MouseButtonEventArgs e) => OpenColorPicker("accent");
        private void BtnPickAccentColor_Click(object sender, RoutedEventArgs e) => OpenColorPicker("accent");
        private void PreviewCustomBg_Click(object sender, System.Windows.Input.MouseButtonEventArgs e) => OpenColorPicker("bg");
        private void BtnPickBgColor_Click(object sender, RoutedEventArgs e) => OpenColorPicker("bg");
        private void BtnCloseColorPicker_Click(object sender, RoutedEventArgs e) => PanelColorPicker.Visibility = Visibility.Collapsed;

        private void SliderColorPicker_ValueChanged(object sender, RoutedPropertyChangedEventArgs<double> e)
        {
            if (!_isInitialized || _isUpdatingUi || _isUpdatingColorPicker) return;
            var col = HslToRgb(SliderPickHue.Value, SliderPickSat.Value, SliderPickLight.Value);
            string hex = $"#{col.R:X2}{col.G:X2}{col.B:X2}";
            if (_colorPickerTarget == "bg")
            {
                _settings.SurfaceMode = "custom";
                _settings.CustomBackgroundColor = hex;
                TxtCustomBgHex.Text = hex;
                ApplyTheme(save: true);
            }
            else
            {
                _settings.AccentColor = hex;
                TxtCustomAccentHex.Text = hex;
                ApplyTheme(save: true);
            }
        }

        private void RenderAccentSwatches()
        {
            PanelAccentSwatches.Children.Clear();
            string current = _settings.AccentColor ?? "#5B9CF6";

            void AddSwatch(string label, string hex, bool isCustom)
            {
                if (!TryParseHexColor(hex, out var col, out string norm)) return;
                bool isSelected = string.Equals(norm, current, StringComparison.OrdinalIgnoreCase);

                var stack = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
                stack.Children.Add(new System.Windows.Shapes.Ellipse
                {
                    Width = 14, Height = 14,
                    Fill = new MediaSolidColorBrush(col),
                    Margin = new Thickness(0, 0, 8, 0),
                    VerticalAlignment = VerticalAlignment.Center
                });
                stack.Children.Add(new TextBlock
                {
                    Text = label,
                    FontSize = (double)FindResource("FontCaption"),
                    Foreground = (MediaBrush)FindResource(isSelected ? "TextMain" : "TextSecondary"),
                    FontWeight = isSelected ? FontWeights.Medium : FontWeights.Normal,
                    VerticalAlignment = VerticalAlignment.Center
                });

                var btn = new System.Windows.Controls.Button
                {
                    Content = stack,
                    Style = (Style)FindResource("QuickButton"),
                    Padding = new Thickness(10, 6, 12, 6),
                    Margin = new Thickness(0, 0, 8, 8),
                    ToolTip = isCustom ? $"{norm} (right-click to remove)" : $"{label} ({norm})"
                };
                if (isSelected)
                {
                    btn.BorderBrush = (MediaBrush)FindResource("AccentBorderBrush");
                    btn.Background = (MediaBrush)FindResource("AccentSubtleBrush");
                }
                btn.Click += (_, _) => ApplyAccentColor(norm, save: true);
                if (isCustom)
                {
                    btn.MouseRightButtonUp += (_, e) =>
                    {
                        _settings.CustomAccentColors.RemoveAll(x => string.Equals(x, norm, StringComparison.OrdinalIgnoreCase));
                        _settings.Save();
                        RenderAccentSwatches();
                        SetStatus($"Removed custom accent {norm}");
                        e.Handled = true;
                    };
                }
                PanelAccentSwatches.Children.Add(btn);
            }

            foreach (var (name, hex) in BuiltInAccents) AddSwatch(name, hex, false);
            foreach (var customHex in _settings.CustomAccentColors) AddSwatch(customHex.ToUpperInvariant(), customHex, true);
        }

        private void TxtCustomAccentHex_TextChanged(object sender, TextChangedEventArgs e)
        {
            if (PreviewCustomAccent == null || TxtCustomAccentHex == null) return;
            if (TryParseHexColor(TxtCustomAccentHex.Text, out var col, out _))
                PreviewCustomAccent.Background = new MediaSolidColorBrush(col);
        }

        private void BtnAddCustomAccent_Click(object sender, RoutedEventArgs e)
        {
            if (!TryParseHexColor(TxtCustomAccentHex.Text, out _, out string norm))
            {
                SetStatus("Enter a valid hex color (e.g. #4F9CF9)");
                return;
            }
            if (!_settings.CustomAccentColors.Any(x => string.Equals(x, norm, StringComparison.OrdinalIgnoreCase)) &&
                !BuiltInAccents.Any(x => string.Equals(x.Hex, norm, StringComparison.OrdinalIgnoreCase)))
            {
                _settings.CustomAccentColors.Add(norm);
            }
            ApplyAccentColor(norm, save: true);
        }

        private void TxtCustomBgHex_TextChanged(object sender, TextChangedEventArgs e)
        {
            if (PreviewCustomBg == null || TxtCustomBgHex == null) return;
            if (TryParseHexColor(TxtCustomBgHex.Text, out var col, out _))
                PreviewCustomBg.Background = new MediaSolidColorBrush(col);
        }

        private void BtnApplyCustomBg_Click(object sender, RoutedEventArgs e)
        {
            if (!TryParseHexColor(TxtCustomBgHex.Text, out _, out string norm))
            {
                SetStatus("Enter a valid hex background color (e.g. #121820)");
                return;
            }
            _settings.SurfaceMode = "custom";
            _settings.CustomBackgroundColor = norm;
            ApplyTheme(save: true);
            SetStatus($"Background color set to {norm}");
        }

        private void RenderSavedThemes()
        {
            PanelSavedThemes.Children.Clear();
            if (_settings.SavedThemes.Count == 0)
            {
                PanelSavedThemes.Children.Add(new TextBlock
                {
                    Text = "No saved themes yet",
                    FontSize = (double)FindResource("FontCaption"),
                    Foreground = (MediaBrush)FindResource("TextDim"),
                    Margin = new Thickness(0, 0, 0, 4)
                });
                return;
            }

            foreach (var theme in _settings.SavedThemes)
            {
                var t = theme;
                TryParseHexColor(t.AccentColor, out var accCol, out _);
                var bgPreviewCol = t.SurfaceMode == "custom" && TryParseHexColor(t.CustomBackgroundColor, out var cbg, out _)
                    ? cbg
                    : (t.ThemeMode == "light" ? MediaColor.FromRgb(0xF5, 0xF5, 0xF7) : MediaColor.FromRgb(0x16, 0x16, 0x18));

                var chip = new Border
                {
                    Width = 16, Height = 16, CornerRadius = new CornerRadius(4),
                    Background = new MediaSolidColorBrush(bgPreviewCol),
                    BorderBrush = (MediaBrush)FindResource("ControlBorder"),
                    BorderThickness = new Thickness(1),
                    Margin = new Thickness(0, 0, 8, 0),
                    Child = new System.Windows.Shapes.Ellipse
                    {
                        Width = 7, Height = 7,
                        Fill = new MediaSolidColorBrush(accCol),
                        HorizontalAlignment = System.Windows.HorizontalAlignment.Center,
                        VerticalAlignment = VerticalAlignment.Center
                    }
                };
                var stack = new StackPanel { Orientation = System.Windows.Controls.Orientation.Horizontal, VerticalAlignment = VerticalAlignment.Center };
                stack.Children.Add(chip);
                stack.Children.Add(new TextBlock
                {
                    Text = t.Name,
                    FontSize = (double)FindResource("FontCaption"),
                    Foreground = (MediaBrush)FindResource("TextMain"),
                    VerticalAlignment = VerticalAlignment.Center
                });

                var btn = new System.Windows.Controls.Button
                {
                    Content = stack,
                    Style = (Style)FindResource("QuickButton"),
                    Padding = new Thickness(10, 6, 12, 6),
                    Margin = new Thickness(0, 0, 8, 8),
                    ToolTip = $"{t.ThemeMode} · {t.SurfaceMode} ({t.SurfaceTintStrength}%) · {t.AccentColor} (right-click to remove)"
                };
                btn.Click += (_, _) =>
                {
                    _settings.ThemeMode = t.ThemeMode;
                    _settings.SurfaceMode = t.SurfaceMode;
                    _settings.SurfaceTintStrength = t.SurfaceTintStrength;
                    _settings.CustomBackgroundColor = t.CustomBackgroundColor;
                    _settings.AccentColor = t.AccentColor;
                    _settings.ShowCardBorders = t.ShowCardBorders;
                    _settings.ShowControlBorders = t.ShowControlBorders;
                    _settings.ShowSectionDividers = t.ShowSectionDividers;
                    _settings.ShowSidebarDivider = t.ShowSidebarDivider;
                    _settings.UseSeamlessTitleBar = t.UseSeamlessTitleBar;
                    _settings.ShowWindowBorder = t.ShowWindowBorder;
                    _settings.ShowSidebarIcon = t.ShowSidebarIcon;
                    _isUpdatingUi = true;
                    try { SyncSettingsUi(); } finally { _isUpdatingUi = false; }
                    ApplyTheme(save: true);
                    SetStatus($"Applied theme '{t.Name}'");
                };
                btn.MouseRightButtonUp += (_, e) =>
                {
                    _settings.SavedThemes.RemoveAll(x => x.Id == t.Id);
                    _settings.Save();
                    RenderSavedThemes();
                    SetStatus($"Removed saved theme '{t.Name}'");
                    e.Handled = true;
                };
                PanelSavedThemes.Children.Add(btn);
            }
        }

        private void BtnSaveTheme_Click(object sender, RoutedEventArgs e)
        {
            string name = TxtNewThemeName.Text.Trim();
            if (string.IsNullOrEmpty(name))
            {
                string modeLabel = string.Equals(_settings.ThemeMode, "light", StringComparison.OrdinalIgnoreCase) ? "Light" : "Dark";
                name = $"{modeLabel} {_settings.AccentColor}";
            }
            _settings.SavedThemes.Add(new SavedTheme
            {
                Name = name,
                ThemeMode = _settings.ThemeMode,
                SurfaceMode = _settings.SurfaceMode,
                SurfaceTintStrength = _settings.SurfaceTintStrength,
                CustomBackgroundColor = _settings.CustomBackgroundColor,
                AccentColor = _settings.AccentColor,
                ShowCardBorders = _settings.ShowCardBorders,
                ShowControlBorders = _settings.ShowControlBorders,
                ShowSectionDividers = _settings.ShowSectionDividers,
                ShowSidebarDivider = _settings.ShowSidebarDivider,
                UseSeamlessTitleBar = _settings.UseSeamlessTitleBar,
                ShowWindowBorder = _settings.ShowWindowBorder,
                ShowSidebarIcon = _settings.ShowSidebarIcon
            });
            _settings.Save();
            TxtNewThemeName.Text = "";
            RenderSavedThemes();
            SetStatus($"Saved theme '{name}'");
        }

        private void SetStatus(string msg)
        {
            TxtStatus.Text = $"{DateTime.Now:HH:mm:ss} — {msg}";
        }

        private void Log(string msg)
        {
            if (!_settings.EnableDiagnosticLogging) return;
            try
            {
                string logPath = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "app.log");
                File.AppendAllText(logPath, $"[{DateTime.Now:HH:mm:ss.fff}] {msg}\r\n");
            }
            catch { }
        }
    }

    public static class PopupPlacementHelper
    {
        public static readonly DependencyProperty ForceLeftAlignProperty =
            DependencyProperty.RegisterAttached(
                "ForceLeftAlign",
                typeof(bool),
                typeof(PopupPlacementHelper),
                new PropertyMetadata(false, OnForceLeftAlignChanged));

        public static bool GetForceLeftAlign(DependencyObject obj) => (bool)obj.GetValue(ForceLeftAlignProperty);
        public static void SetForceLeftAlign(DependencyObject obj, bool value) => obj.SetValue(ForceLeftAlignProperty, value);

        private static void OnForceLeftAlignChanged(DependencyObject d, DependencyPropertyChangedEventArgs e)
        {
            if (d is System.Windows.Controls.Primitives.Popup popup)
            {
                if ((bool)e.NewValue)
                {
                    popup.Placement = System.Windows.Controls.Primitives.PlacementMode.Custom;
                    popup.CustomPopupPlacementCallback = LeftAlignCallback;
                }
                else
                {
                    popup.CustomPopupPlacementCallback = null;
                }
            }
        }

        private static System.Windows.Controls.Primitives.CustomPopupPlacement[] LeftAlignCallback(
            System.Windows.Size popupSize, System.Windows.Size targetSize, System.Windows.Point offset)
        {
            return new[]
            {
                new System.Windows.Controls.Primitives.CustomPopupPlacement(
                    new System.Windows.Point(-8, targetSize.Height),
                    System.Windows.Controls.Primitives.PopupPrimaryAxis.Horizontal),
                new System.Windows.Controls.Primitives.CustomPopupPlacement(
                    new System.Windows.Point(-8, -popupSize.Height + 10),
                    System.Windows.Controls.Primitives.PopupPrimaryAxis.Horizontal)
            };
        }
    }
}
