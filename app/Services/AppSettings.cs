using System;
using System.Collections.Generic;
using System.IO;
using System.Text.Json;

namespace DualModeScaler.Services
{
    public sealed class SavedTheme
    {
        public string Id { get; set; } = Guid.NewGuid().ToString("N");
        public string Name { get; set; } = "Custom Theme";
        public string ThemeMode { get; set; } = "dark";
        public string SurfaceMode { get; set; } = "neutral";
        public int SurfaceTintStrength { get; set; } = 35;
        public string CustomBackgroundColor { get; set; } = "#141415";
        public string AccentColor { get; set; } = "#5B9CF6";
        public bool ShowCardBorders { get; set; } = true;
        public bool ShowControlBorders { get; set; } = true;
        public bool ShowSectionDividers { get; set; } = true;
        public bool ShowSidebarDivider { get; set; } = false;
        public bool UseSeamlessTitleBar { get; set; } = true;
        public bool ShowWindowBorder { get; set; } = false;
        public bool ShowSidebarIcon { get; set; } = true;
    }

    public sealed class AppSettings
    {
        // Selection & scaling behavior
        public string? SelectedOutputKey { get; set; } = null;
        public string SelectedUniversalDriverId { get; set; } = "mst9u6-universal-experimental";
        public bool AutoApplyOnDualMode { get; set; } = false;
        public bool AutoApplyAllVerified { get; set; } = false;
        public bool AllowExperimentalUniversal { get; set; } = false;
        public List<string> ExperimentalAllowedEdids { get; set; } = new();

        // Tray & Windows startup
        public bool MinimizeToTrayOnMinimize { get; set; } = false;
        public bool MinimizeToTrayOnClose { get; set; } = false;
        public bool StartMinimizedToTray { get; set; } = false;
        public bool StartWithWindows { get; set; } = false;

        // Window & logging
        public bool RememberWindowSize { get; set; } = true;
        public double? WindowWidth { get; set; } = null;
        public double? WindowHeight { get; set; } = null;
        public bool EnableDiagnosticLogging { get; set; } = false;

        // Identical Design & Theme Settings (shared design language with KTC Control Center)
        public string AccentColor { get; set; } = "#5B9CF6";
        public List<string> CustomAccentColors { get; set; } = new();
        public string ThemeMode { get; set; } = "dark";          // "dark" | "light"
        public string SurfaceMode { get; set; } = "neutral";     // "neutral" | "accent" | "custom"
        public int SurfaceTintStrength { get; set; } = 35;       // 0..100
        public string CustomBackgroundColor { get; set; } = "#141415";
        public bool ShowCardBorders { get; set; } = true;
        public bool ShowControlBorders { get; set; } = true;
        public bool ShowSectionDividers { get; set; } = true;
        public bool ShowSidebarDivider { get; set; } = false;
        public bool UseSeamlessTitleBar { get; set; } = true;
        public bool ShowWindowBorder { get; set; } = false;
        public bool ShowSidebarIcon { get; set; } = true;
        public List<SavedTheme> SavedThemes { get; set; } = new();

        private static string SettingsPath => Path.Combine(AppDomain.CurrentDomain.BaseDirectory, "settings.json");

        public static AppSettings Load()
        {
            try
            {
                if (File.Exists(SettingsPath))
                {
                    var loaded = JsonSerializer.Deserialize<AppSettings>(File.ReadAllText(SettingsPath));
                    if (loaded != null)
                    {
                        loaded.CustomAccentColors ??= new List<string>();
                        loaded.SavedThemes ??= new List<SavedTheme>();
                        loaded.ExperimentalAllowedEdids ??= new List<string>();
                        loaded.SurfaceTintStrength = Math.Clamp(loaded.SurfaceTintStrength, 0, 100);
                        if (string.IsNullOrWhiteSpace(loaded.AccentColor)) loaded.AccentColor = "#5B9CF6";
                        if (string.IsNullOrWhiteSpace(loaded.ThemeMode)) loaded.ThemeMode = "dark";
                        if (string.IsNullOrWhiteSpace(loaded.SurfaceMode)) loaded.SurfaceMode = "neutral";
                        if (string.IsNullOrWhiteSpace(loaded.CustomBackgroundColor)) loaded.CustomBackgroundColor = "#141415";
                        return loaded;
                    }
                }
            }
            catch { }
            return new AppSettings();
        }

        public void Save()
        {
            try
            {
                var opts = new JsonSerializerOptions { WriteIndented = true };
                File.WriteAllText(SettingsPath, JsonSerializer.Serialize(this, opts));
            }
            catch { }
        }
    }
}
