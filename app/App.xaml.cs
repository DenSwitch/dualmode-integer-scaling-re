using System;
using System.IO;
using System.Threading;
using System.Threading.Tasks;
using System.Windows;
using DualModeScaler.Services;

namespace DualModeScaler
{
    public partial class App : Application
    {
        private const string InstanceMutexName = @"Local\DualModeIntegerScalerInstanceMutex";
        private const string ShowEventName = @"Local\DualModeIntegerScalerShowEvent";

        private Mutex? _instanceMutex;
        private EventWaitHandle? _showEvent;
        private CancellationTokenSource? _showListenerCts;

        protected override void OnStartup(StartupEventArgs e)
        {
            DispatcherUnhandledException += (_, args) =>
            {
                WriteCrashLog("DispatcherUnhandledException", args.Exception);
                args.Handled = true;
            };
            AppDomain.CurrentDomain.UnhandledException += (_, args) =>
            {
                if (args.ExceptionObject is Exception ex) WriteCrashLog("UnhandledException", ex);
            };

            // CLI / Elevated Intel UAC helper path (runs headless without opening WPF window)
            if (CliRunner.IsCliInvocation(e.Args))
            {
                int rc = CliRunner.Run(e.Args);
                Shutdown(rc);
                return;
            }

            // Single-instance check for GUI/Tray mode
            _instanceMutex = new Mutex(true, InstanceMutexName, out bool isFirstInstance);
            if (!isFirstInstance)
            {
                try
                {
                    using var existing = EventWaitHandle.OpenExisting(ShowEventName);
                    existing.Set();
                }
                catch { }
                Shutdown(0);
                return;
            }

            _showEvent = new EventWaitHandle(false, EventResetMode.AutoReset, ShowEventName);
            _showListenerCts = new CancellationTokenSource();
            var ct = _showListenerCts.Token;

            bool startInTray = e.Args.Length == 1 && e.Args[0].Equals("--tray", StringComparison.OrdinalIgnoreCase);
            var settings = AppSettings.Load();
            if (settings.StartMinimizedToTray) startInTray = true;

            var win = new MainWindow(settings, startInTray);
            MainWindow = win;

            // Listen for second-instance launch signals so clicking the shortcut restores the tray window
            Task.Run(() =>
            {
                WaitHandle[] handles = { _showEvent, ct.WaitHandle };
                while (!ct.IsCancellationRequested)
                {
                    int idx = WaitHandle.WaitAny(handles);
                    if (idx == 0)
                    {
                        Dispatcher.BeginInvoke(() => win.RestoreFromTray());
                    }
                    else
                    {
                        break;
                    }
                }
            }, ct);

            if (startInTray)
            {
                // Ensure HWND is created (for WM_DISPLAYCHANGE auto-apply) without flashing the window on screen
                win.ShowInTaskbar = false;
                win.Visibility = Visibility.Hidden;
                win.EnsureWindowHandleForBackground();
            }
            else
            {
                win.Show();
            }
        }

        protected override void OnExit(ExitEventArgs e)
        {
            try { _showListenerCts?.Cancel(); } catch { }
            try { _showEvent?.Dispose(); } catch { }
            try { _instanceMutex?.ReleaseMutex(); } catch { }
            try { _instanceMutex?.Dispose(); } catch { }
            base.OnExit(e);
        }

        private static void WriteCrashLog(string kind, Exception ex)
        {
            try
            {
                string logPath = Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "crash.log");
                File.AppendAllText(logPath, $"[{DateTime.Now:yyyy-MM-dd HH:mm:ss}] {kind}: {ex}\r\n\r\n");
            }
            catch { }
        }
    }
}
