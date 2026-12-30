using System;
using System.Drawing;
using System.Windows;
using WinForms = System.Windows.Forms;

namespace DualModeScaler.Services
{
    public sealed class TrayController : IDisposable
    {
        private WinForms.NotifyIcon? _notifyIcon;
        private Icon? _loadedIcon;
        private bool _disposed;

        public event Action? OpenRequested;
        public event Action? EnableAllRequested;
        public event Action? RestoreAllRequested;
        public event Action? ExitRequested;

        public void Initialize()
        {
            if (_notifyIcon != null || _disposed) return;

            try
            {
                var uri = new Uri("pack://application:,,,/app.ico", UriKind.Absolute);
                var info = Application.GetResourceStream(uri);
                if (info?.Stream != null)
                    _loadedIcon = new Icon(info.Stream);
            }
            catch { }

            var menu = new WinForms.ContextMenuStrip();

            var itemOpen = new WinForms.ToolStripMenuItem("Open Integer Scaling Fix");
            itemOpen.Font = new Font(itemOpen.Font, System.Drawing.FontStyle.Bold);
            itemOpen.Click += (_, _) => OpenRequested?.Invoke();

            var itemEnable = new WinForms.ToolStripMenuItem("Enable Crisp 2×2 (Active Dual-Mode)");
            itemEnable.Click += (_, _) => EnableAllRequested?.Invoke();

            var itemRestore = new WinForms.ToolStripMenuItem("Restore Stock Bilinear");
            itemRestore.Click += (_, _) => RestoreAllRequested?.Invoke();

            var itemExit = new WinForms.ToolStripMenuItem("Exit");
            itemExit.Click += (_, _) => ExitRequested?.Invoke();

            menu.Items.Add(itemOpen);
            menu.Items.Add(new WinForms.ToolStripSeparator());
            menu.Items.Add(itemEnable);
            menu.Items.Add(itemRestore);
            menu.Items.Add(new WinForms.ToolStripSeparator());
            menu.Items.Add(itemExit);

            _notifyIcon = new WinForms.NotifyIcon
            {
                Icon = _loadedIcon ?? SystemIcons.Application,
                Text = "Integer Scaling Fix",
                ContextMenuStrip = menu,
                Visible = true
            };
            _notifyIcon.DoubleClick += (_, _) => OpenRequested?.Invoke();
        }

        public void UpdateTooltip(string text)
        {
            if (_notifyIcon == null || _disposed) return;
            // NotifyIcon.Text is limited to 63 characters on Windows
            _notifyIcon.Text = text.Length > 63 ? text.Substring(0, 60) + "..." : text;
        }

        public void ShowBalloon(string title, string text, WinForms.ToolTipIcon icon = WinForms.ToolTipIcon.Info)
        {
            if (_notifyIcon == null || _disposed) return;
            try { _notifyIcon.ShowBalloonTip(2500, title, text, icon); } catch { }
        }

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            if (_notifyIcon != null)
            {
                try
                {
                    _notifyIcon.Visible = false;
                    _notifyIcon.ContextMenuStrip?.Dispose();
                    _notifyIcon.Dispose();
                }
                catch { }
                _notifyIcon = null;
            }
            if (_loadedIcon != null)
            {
                try { _loadedIcon.Dispose(); } catch { }
                _loadedIcon = null;
            }
        }
    }
}
