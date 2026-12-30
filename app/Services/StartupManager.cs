using System;
using Microsoft.Win32;

namespace DualModeScaler.Services
{
    public static class StartupManager
    {
        private const string RunSubKey = @"Software\Microsoft\Windows\CurrentVersion\Run";
        private const string ValueName = "DualModeIntegerScaler";

        public static bool IsEnabled()
        {
            try
            {
                using var key = Registry.CurrentUser.OpenSubKey(RunSubKey, writable: false);
                return key?.GetValue(ValueName) is string s && !string.IsNullOrWhiteSpace(s);
            }
            catch
            {
                return false;
            }
        }

        /// <summary>
        /// If Windows startup is enabled and the executable was moved to a new location,
        /// silently updates the HKCU Run path to match the current executable.
        /// </summary>
        public static bool SyncPathIfEnabled()
        {
            try
            {
                using var key = Registry.CurrentUser.OpenSubKey(RunSubKey, writable: true);
                if (key?.GetValue(ValueName) is not string existing || string.IsNullOrWhiteSpace(existing))
                    return false;

                string? exePath = Environment.ProcessPath;
                if (string.IsNullOrWhiteSpace(exePath)) return true;

                string desired = $"\"{exePath}\" --tray";
                if (!string.Equals(existing, desired, StringComparison.OrdinalIgnoreCase))
                {
                    key.SetValue(ValueName, desired);
                }
                return true;
            }
            catch
            {
                return IsEnabled();
            }
        }

        public static bool SetEnabled(bool enable, out string? error)
        {
            error = null;
            try
            {
                using var key = Registry.CurrentUser.OpenSubKey(RunSubKey, writable: true);
                if (key == null)
                {
                    error = "Could not open HKCU Run registry key.";
                    return false;
                }

                if (enable)
                {
                    string? exePath = Environment.ProcessPath;
                    if (string.IsNullOrWhiteSpace(exePath))
                    {
                        error = "Could not determine executable path.";
                        return false;
                    }
                    key.SetValue(ValueName, $"\"{exePath}\" --tray");
                }
                else
                {
                    if (key.GetValue(ValueName) != null)
                        key.DeleteValue(ValueName, throwOnMissingValue: false);
                }
                return true;
            }
            catch (Exception ex)
            {
                error = ex.Message;
                return false;
            }
        }
    }
}
