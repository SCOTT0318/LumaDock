using System;
using System.Collections.Generic;
using System.ComponentModel;
using System.Runtime.InteropServices;
using System.Security;
using System.Windows;
using System.Windows.Data;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;
using Microsoft.Win32;

namespace MonitorControl
{
    internal static class GlassTheme
    {
        // WPF can freeze a brush used in a shared control template. A color binding
        // keeps existing controls, including detached popup templates, responsive to
        // changes in the user's contrast theme and transparency preference.
        private sealed class PaletteColor : INotifyPropertyChanged
        {
            internal Color Glass, Solid;
            internal Func<Color> Contrast;
            public Color Value { get { return SystemParameters.HighContrast ? Contrast() : transparency ? Glass : Solid; } }
            public event PropertyChangedEventHandler PropertyChanged;
            internal void Refresh()
            {
                var handler = PropertyChanged;
                if (handler != null) handler(this, new PropertyChangedEventArgs("Value"));
            }
        }

        private static readonly List<PaletteColor> colors = new List<PaletteColor>();
        private static readonly Dictionary<string, SolidColorBrush> inks = new Dictionary<string, SolidColorBrush>();
        private static bool transparency = TransparencyEnabled();
        private static readonly Func<Color> paper = delegate { return SystemColors.WindowColor; };
        private static readonly Func<Color> pen = delegate { return SystemColors.WindowTextColor; };
        private static readonly Func<Color> choice = delegate { return SystemColors.HighlightColor; };
        private static readonly Func<Color> choiceText = delegate { return SystemColors.HighlightTextColor; };

        internal static readonly Brush Canvas = Material("#B82B4654", "#DA101C29", "#172632");
        internal static readonly Brush LightCanvas = Material("#DEEFF9F8", "#DFD2E5E9", "#ECF5F6");
        internal static readonly Brush Chrome = Material("#AC324854", "#B0192B38", "#1D2F3A");
        internal static readonly Brush Surface = Material("#B3405862", "#AD21333F", "#253B47");
        internal static readonly Brush LightSurface = Material("#BAFFFFFF", "#B2D3E6E8", "#DEECEE");
        internal static readonly Brush Selected = Material("#CE3A635D", "#C2244444", "#294C4A");
        internal static readonly Brush Field = Solid("#21343F", paper);
        internal static readonly Brush Edge = Solid("#798F98", pen);
        internal static readonly Brush LightEdge = Solid("#8AA9AF", pen);
        internal static readonly Brush Track = Solid("#586F79", pen);
        internal static readonly Brush Accent = Solid("#A1EBD8", choice);
        internal static readonly Brush OnAccent = Solid("#14352F", choiceText);
        internal static readonly Brush Thumb = Solid("#D2FAF0", pen);
        internal static readonly Brush ThumbEdge = Solid("#46786F", paper);

        internal static void Install(ResourceDictionary resources)
        {
            resources["GlassCanvas"] = Canvas; resources["GlassChrome"] = Chrome;
            resources["GlassSurface"] = Surface; resources["GlassSelected"] = Selected; resources["GlassField"] = Field;
            resources["GlassEdge"] = Edge; resources["GlassTrack"] = Track; resources["GlassAccent"] = Accent;
            resources["GlassOnAccent"] = OnAccent; resources["GlassThumb"] = Thumb; resources["GlassThumbEdge"] = ThumbEdge;
            resources["GlassText"] = Ink("#EFF7F8"); resources["GlassMuted"] = Ink("#B4C8CE");
            resources["GlassMintText"] = Ink("#AEECD9");
        }

        internal static SolidColorBrush Ink(string hex)
        {
            SolidColorBrush brush;
            if (!inks.TryGetValue(hex, out brush)) inks[hex] = brush = Solid(hex, pen);
            return brush;
        }

        private static Binding ColorBinding(string normal, string solid, Func<Color> contrast)
        {
            var slot = new PaletteColor { Glass = (Color)ColorConverter.ConvertFromString(normal),
                Solid = (Color)ColorConverter.ConvertFromString(solid), Contrast = contrast };
            colors.Add(slot);
            return new Binding("Value") { Source = slot, Mode = BindingMode.OneWay };
        }

        private static SolidColorBrush Solid(string value, Func<Color> contrast)
        {
            var brush = new SolidColorBrush();
            BindingOperations.SetBinding(brush, SolidColorBrush.ColorProperty, ColorBinding(value, value, contrast));
            return brush;
        }

        private static Brush Material(string top, string bottom, string opaque)
        {
            var brush = new LinearGradientBrush { StartPoint = new Point(0, 0), EndPoint = new Point(0.9, 1) };
            var upper = new GradientStop { Offset = 0 };
            var lower = new GradientStop { Offset = 1 };
            BindingOperations.SetBinding(upper, GradientStop.ColorProperty, ColorBinding(top, opaque, paper));
            BindingOperations.SetBinding(lower, GradientStop.ColorProperty, ColorBinding(bottom, opaque, paper));
            brush.GradientStops.Add(upper); brush.GradientStops.Add(lower);
            return brush;
        }

        private static bool TransparencyEnabled()
        {
            try
            {
                const string key = @"HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize";
                return Object.Equals(Registry.GetValue(key, "EnableTransparency", 1), 1);
            }
            catch (SecurityException) { return false; }
            catch (UnauthorizedAccessException) { return false; }
            catch (System.IO.IOException) { return false; }
        }

        internal static WindowBackdrop Attach(Window window)
        {
            return new WindowBackdrop(window);
        }

        internal sealed class WindowBackdrop
        {
            private readonly Window window;
            private HwndSource source;
            private bool light;
            private bool refreshPending;

            internal WindowBackdrop(Window target)
            {
                window = target;
                window.SourceInitialized += delegate {
                    source = HwndSource.FromHwnd(new WindowInteropHelper(window).Handle);
                    if (source == null) return;
                    source.AddHook(WindowMessage);
                    Apply();
                };
                window.Closed += delegate { if (source != null && !source.IsDisposed) source.RemoveHook(WindowMessage); source = null; };
            }

            internal void SetLight(bool value)
            {
                if (light == value) return;
                light = value;
                Apply();
            }

            private IntPtr WindowMessage(IntPtr hwnd, int message, IntPtr wParam, IntPtr lParam, ref bool handled)
            {
                // WM_SETTINGCHANGE, WM_SYSCOLORCHANGE, WM_THEMECHANGED, WM_DWMCOMPOSITIONCHANGED
                if ((message == 0x1A || message == 0x15 || message == 0x31A || message == 0x31E) && !refreshPending)
                {
                    refreshPending = true;
                    window.Dispatcher.BeginInvoke(new Action(delegate {
                        refreshPending = false; transparency = TransparencyEnabled();
                        foreach (var color in colors) color.Refresh();
                        Apply();
                    }), DispatcherPriority.Background);
                }
                return IntPtr.Zero;
            }

            private void Apply()
            {
                if (source == null || source.IsDisposed || source.CompositionTarget == null) return;
                IntPtr hwnd = source.Handle;
                bool highContrast = SystemParameters.HighContrast;
                int dark = !light && !highContrast ? 1 : 0;
                if (DwmSetWindowAttribute(hwnd, 20, ref dark, 4) != 0) DwmSetWindowAttribute(hwnd, 19, ref dark, 4);
                int corners = 2; // DWMWCP_ROUND
                DwmSetWindowAttribute(hwnd, 33, ref corners, 4);

                // Desktop Acrylic is available on Windows 11 22H2 onward. Let
                // DWM report support instead of relying on a version comparison.
                int material = transparency && !highContrast && !SystemParameters.IsRemoteSession ? 3 : 1;
                bool acrylic = DwmSetWindowAttribute(hwnd, 38, ref material, 4) == 0 && material == 3;
                if (acrylic)
                {
                    var fullClient = new Margins { Left = -1, Right = -1, Top = -1, Bottom = -1 };
                    acrylic = DwmExtendFrameIntoClientArea(hwnd, ref fullClient) == 0;
                }
                if (!acrylic)
                {
                    var standard = new Margins();
                    DwmExtendFrameIntoClientArea(hwnd, ref standard);
                }
                Color baseColor = highContrast ? SystemColors.WindowColor : light ? Color.FromRgb(226, 239, 241) : Color.FromRgb(17, 31, 42);
                source.CompositionTarget.BackgroundColor = acrylic ? Colors.Transparent : baseColor;
                window.Background = acrylic ? Brushes.Transparent : new SolidColorBrush(baseColor);
            }
        }

        [StructLayout(LayoutKind.Sequential)]
        private struct Margins { public int Left, Right, Top, Bottom; }
        [DllImport("dwmapi.dll")]
        private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attribute, ref int value, int size);
        [DllImport("dwmapi.dll")]
        private static extern int DwmExtendFrameIntoClientArea(IntPtr hwnd, ref Margins margins);
    }
}
