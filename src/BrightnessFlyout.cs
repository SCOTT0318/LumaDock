using System;
using System.Collections.Generic;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Automation;
using System.Windows.Controls;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Threading;
using Forms = System.Windows.Forms;

namespace MonitorControl
{
    internal sealed class BrightnessFlyout : Window
    {
        private readonly MonitorService service;
        private readonly Action<string> status;
        private readonly Func<Task> rescan;
        private readonly StackPanel list;
        private readonly List<FeatureRow> rows = new List<FeatureRow>();
        private readonly DispatcherTimer allTimer;
        private List<MonitorDevice> monitors = new List<MonitorDevice>();
        private Slider allSlider;
        private TextBlock allValue;
        private int? pendingAll;
        private bool updatingAll, applyingAll;
        internal BrightnessFlyout(MonitorService monitorService, ResourceDictionary styles, Action<string> report, Func<Task> refresh, Action open, Action settings)
        {
            service = monitorService; status = report; rescan = refresh;
            allTimer = new DispatcherTimer(DispatcherPriority.Input) { Interval = TimeSpan.FromMilliseconds(35) };
            allTimer.Tick += delegate { allTimer.Stop(); ApplyAllBrightness(); };
            Title = "LumaDock 밝기"; Width = 390; SizeToContent = SizeToContent.Height; MaxHeight = Math.Max(300, SystemParameters.WorkArea.Height - 30);
            WindowStyle = WindowStyle.None; ResizeMode = ResizeMode.NoResize; ShowInTaskbar = false; Topmost = true;
            Background = GlassTheme.Canvas; Foreground = MainWindow.Brush("#EDF6FA"); Icon = AppIdentity.WindowIcon();
            GlassTheme.Attach(this);
            Resources.MergedDictionaries.Add(styles);
            var frame = new Border { Background = Background, Padding = new Thickness(18), BorderThickness = new Thickness(1), BorderBrush = GlassTheme.Edge }; Content = frame;
            var body = new Grid(); frame.Child = body;
            body.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto }); body.RowDefinitions.Add(new RowDefinition()); body.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            var header = new DockPanel { Margin = new Thickness(3, 0, 0, 16) };
            var close = new Button { Content = "×", Padding = new Thickness(8, 3, 8, 3), Background = Brushes.Transparent, BorderThickness = new Thickness(0) };
            AutomationProperties.SetName(close, "밝기 팝업 닫기"); close.Click += delegate { HidePopup(); }; DockPanel.SetDock(close, Dock.Right); header.Children.Add(close);
            header.Children.Add(MainWindow.Text("밝기", 19, "#E9F6F9")); body.Children.Add(header);
            var scroll = new ScrollViewer { VerticalScrollBarVisibility = ScrollBarVisibility.Auto, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled, MaxHeight = 530 };
            list = new StackPanel(); scroll.Content = list; Grid.SetRow(scroll, 1); body.Children.Add(scroll);
            var actions = new Grid { Margin = new Thickness(0, 6, 0, 0) }; actions.ColumnDefinitions.Add(new ColumnDefinition()); actions.ColumnDefinitions.Add(new ColumnDefinition());
            var settingsButton = new Button { Content = "설정", Margin = new Thickness(0, 0, 5, 0) }; AutomationProperties.SetName(settingsButton, "밝기 설정");
            settingsButton.Click += delegate { HidePopup(); settings(); }; actions.Children.Add(settingsButton);
            var openButton = new Button { Content = "LumaDock 열기", Margin = new Thickness(5, 0, 0, 0) }; AutomationProperties.SetName(openButton, "밝기 팝업에서 앱 열기");
            openButton.Click += delegate { HidePopup(); open(); }; Grid.SetColumn(openButton, 1); actions.Children.Add(openButton); Grid.SetRow(actions, 2); body.Children.Add(actions);
            Deactivated += delegate { if (IsVisible) HidePopup(); };
        }

        internal void Bind(IList<MonitorDevice> monitors)
        {
            Suspend(); rows.Clear(); list.Children.Clear();
            this.monitors = monitors.ToList();
            BuildAllBrightness();
            if (monitors.Count == 0) list.Children.Add(MainWindow.Text("연결된 모니터 없음", 12, "#90AAB8"));
            foreach (var monitor in monitors)
            {
                var name = MainWindow.Text(monitor.Name, 13, "#E8F1F6"); name.FontWeight = FontWeights.SemiBold; name.TextTrimming = TextTrimming.CharacterEllipsis; name.Margin = new Thickness(3, 2, 3, 4); list.Children.Add(name);
                var location = MainWindow.Text(monitor.Display + " · " + monitor.PositionLabel, 10, "#88A4B5"); location.Margin = new Thickness(3, 0, 3, 10); list.Children.Add(location);
                var feature = monitor.Features.FirstOrDefault(x => x.Definition.Code == 0x10);
                if (feature == null) { var unsupported = MainWindow.Text("밝기 제어 미지원", 11, "#819BAA"); unsupported.Margin = new Thickness(4, 0, 0, 17); list.Children.Add(unsupported); continue; }
                var row = new FeatureRow(service, monitor, feature, status, rescan, true, false, CancelAllPending); rows.Add(row); list.Children.Add(row);
            }
        }

        private void BuildAllBrightness()
        {
            var card = new Border { Background = GlassTheme.Selected, BorderBrush = GlassTheme.Edge, BorderThickness = new Thickness(1), CornerRadius = new CornerRadius(11), Padding = new Thickness(14), Margin = new Thickness(0, 0, 0, 18) };
            var body = new StackPanel(); card.Child = body; list.Children.Add(card);
            var heading = new DockPanel(); body.Children.Add(heading);
            allValue = MainWindow.Text("", 15, "#8CE8D3"); DockPanel.SetDock(allValue, Dock.Right); heading.Children.Add(allValue);
            var label = MainWindow.Text("전체 밝기", 13, "#EDF9F6"); label.FontWeight = FontWeights.SemiBold; heading.Children.Add(label);
            var hint = MainWindow.Text("연결된 모니터를 같은 밝기로 조절합니다", 10, "#A3BFB5"); hint.Margin = new Thickness(0, 6, 0, 0); body.Children.Add(hint);
            allSlider = new Slider { Minimum = 0, Maximum = 100, SmallChange = 1, LargeChange = 5, Margin = new Thickness(0, 13, 0, 0) };
            AutomationProperties.SetName(allSlider, "전체 밝기");
            AutomationProperties.SetHelpText(allSlider, "밝기 제어를 지원하는 모든 연결 모니터에 적용합니다."); body.Children.Add(allSlider);
            allSlider.ValueChanged += delegate {
                if (updatingAll) return;
                pendingAll = (int)Math.Round(allSlider.Value);
                allValue.Text = pendingAll.Value + "%";
                foreach (var row in rows) row.CancelPending();
                if (!applyingAll && !allTimer.IsEnabled) allTimer.Start();
            };
            RefreshAllBrightness();
        }

        private List<MonitorDevice> AllTargets()
        { return monitors.Where(x => x.Features.Any(f => f.Definition.Code == 0x10 && f.Writable)).ToList(); }

        private void RefreshAllBrightness()
        {
            if (allSlider == null || pendingAll.HasValue || applyingAll) return;
            var values = AllTargets().Select(x => x.Features.First(f => f.Definition.Code == 0x10)).Select(x => x.Percent(x.Current)).ToArray();
            updatingAll = true;
            allSlider.IsEnabled = values.Length > 0;
            allSlider.Value = values.Length == 0 ? 0 : values.Average();
            allValue.Text = values.Length == 0 ? "지원 없음" : values.Distinct().Count() == 1 ? values[0] + "%" : "서로 다름";
            updatingAll = false;
        }

        private void CancelAllPending()
        { allTimer.Stop(); pendingAll = null; RefreshAllBrightness(); }

        private async void ApplyAllBrightness()
        {
            if (applyingAll) return;
            applyingAll = true;
            try
            {
                while (pendingAll.HasValue)
                {
                    int percent = pendingAll.Value; pendingAll = null;
                    var batch = AllTargets().ToDictionary(x => x, x => percent);
                    var results = await service.SetBrightnessAsync(batch);
                    var failed = results.Where(x => x.Error != null).ToList();
                    status(failed.Count == 0 ? "전체 밝기 " + percent + "% 적용됨" : "전체 밝기 · " + failed[0].Device.Name + " 변경 실패 · " + failed[0].Error.Message);
                }
            }
            catch (Exception ex) { pendingAll = null; status("전체 밝기 변경 실패 · " + ex.Message); }
            finally { applyingAll = false; RefreshAllBrightness(); }
        }

        internal void ShowPopup()
        {
            Show(); UpdateLayout();
            var cursor = Forms.Control.MousePosition;
            var area = Forms.Screen.FromPoint(cursor).WorkingArea;
            var handle = new WindowInteropHelper(this).Handle; NativeMethods.Rect rect;
            if (NativeMethods.GetWindowRect(handle, out rect))
            {
                int width = rect.Right - rect.Left, height = rect.Bottom - rect.Top;
                int x = Math.Max(area.Left, Math.Min(cursor.X - width / 2, area.Right - width - 8));
                int y = Math.Max(area.Top + 8, area.Bottom - height - 8);
                NativeMethods.SetWindowPos(handle, IntPtr.Zero, x, y, 0, 0, 0x0001 | 0x0004);
            }
            Activate();
        }
        internal void RefreshValues(MonitorFeature feature) { foreach (var row in rows) row.RefreshFromModel(feature); RefreshAllBrightness(); }
        internal void Suspend() { CancelAllPending(); foreach (var row in rows) row.Stop(); }
        internal void HidePopup() { allTimer.Stop(); ApplyAllBrightness(); foreach (var row in rows) row.Stop(true); Hide(); }
        internal void Shutdown() { Suspend(); Close(); }
    }

    internal sealed class BrightnessFeedback : Window
    {
        private readonly MonitorDevice monitor;
        private readonly TextBlock value;
        private readonly ProgressBar level;
        private readonly DispatcherTimer dismissTimer;

        internal BrightnessFeedback(MonitorDevice device)
        {
            monitor = device;
            Title = "LumaDock 밝기";
            Width = 254;
            Height = 79;
            WindowStyle = WindowStyle.None;
            ResizeMode = ResizeMode.NoResize;
            AllowsTransparency = true;
            Background = Brushes.Transparent;
            ShowInTaskbar = false;
            ShowActivated = false;
            Topmost = true;
            Focusable = false;
            IsHitTestVisible = false;

            var content = new StackPanel();
            var heading = new DockPanel { Margin = new Thickness(0, 0, 0, 10) };
            value = MainWindow.Text("", 14, "#8CE8D3");
            DockPanel.SetDock(value, Dock.Right);
            heading.Children.Add(value);
            var label = MainWindow.Text("밝기", 14, "#EDF6FA");
            label.FontWeight = FontWeights.SemiBold;
            heading.Children.Add(label);
            content.Children.Add(heading);
            level = new ProgressBar { Maximum = 100, Height = 5, Background = GlassTheme.Edge, Foreground = GlassTheme.Accent };
            AutomationProperties.SetName(level, "현재 밝기");
            content.Children.Add(level);
            Content = new Border
            {
                Background = GlassTheme.Canvas, BorderBrush = GlassTheme.Edge, BorderThickness = new Thickness(1),
                CornerRadius = new CornerRadius(12), Padding = new Thickness(16, 14, 16, 14), Child = content
            };
            SourceInitialized += delegate {
                const int extendedStyle = -20, transparent = 0x20, noActivate = 0x08000000;
                var handle = new WindowInteropHelper(this).Handle;
                SetWindowLong(handle, extendedStyle, GetWindowLong(handle, extendedStyle) | transparent | noActivate);
            };
            dismissTimer = new DispatcherTimer { Interval = TimeSpan.FromMilliseconds(1400) };
            dismissTimer.Tick += delegate { dismissTimer.Stop(); Hide(); };
            Closed += delegate { dismissTimer.Stop(); };
        }

        internal void Present(int percent, bool failed)
        {
            UpdateValue(percent, failed);
            if (!IsVisible)
            {
                Show();
                UpdateLayout();
                var center = new System.Drawing.Point(monitor.Left + monitor.Width / 2, monitor.Top + monitor.Height / 2);
                var area = Forms.Screen.FromPoint(center).WorkingArea;
                var handle = new WindowInteropHelper(this).Handle;
                // Moving to a monitor with a different DPI can change the HWND size.
                Position(handle, area);
                Position(handle, area);
            }
            dismissTimer.Stop();
            dismissTimer.Start();
        }

        internal void UpdateValue(int percent, bool failed)
        {
            value.Text = failed ? "적용 실패" : percent + "%";
            level.Value = percent;
        }

        private static void Position(IntPtr handle, System.Drawing.Rectangle area)
        {
            NativeMethods.Rect rect;
            if (!NativeMethods.GetWindowRect(handle, out rect)) return;
            int width = rect.Right - rect.Left, height = rect.Bottom - rect.Top;
            NativeMethods.SetWindowPos(handle, IntPtr.Zero, area.Left + (area.Width - width) / 2,
                Math.Max(area.Top, area.Bottom - height - 48), 0, 0, 0x0001 | 0x0004 | 0x0010);
        }

        [DllImport("user32.dll", EntryPoint = "GetWindowLongW")] private static extern int GetWindowLong(IntPtr hwnd, int index);
        [DllImport("user32.dll", EntryPoint = "SetWindowLongW")] private static extern int SetWindowLong(IntPtr hwnd, int index, int style);
    }

    internal sealed class MonitorIdentifier : Window
    {
        internal MonitorIdentifier(MonitorDevice monitor, int number)
        {
            Width = 280; Height = 160; WindowStyle = WindowStyle.None; ResizeMode = ResizeMode.NoResize; ShowInTaskbar = false; ShowActivated = false; Topmost = true;
            Background = GlassTheme.Canvas;
            GlassTheme.Attach(this);
            var panel = new StackPanel { VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(20) };
            var id = MainWindow.Text(number.ToString(), 60, "#8CE8D3"); id.HorizontalAlignment = HorizontalAlignment.Center; panel.Children.Add(id);
            var name = MainWindow.Text(monitor.Name, 14, "#F0F8FA"); name.HorizontalAlignment = HorizontalAlignment.Center; name.TextTrimming = TextTrimming.CharacterEllipsis; panel.Children.Add(name);
            Content = new Border { Background = GlassTheme.Canvas, BorderBrush = GlassTheme.Edge, BorderThickness = new Thickness(2), Child = panel };
            Loaded += delegate {
                var handle = new WindowInteropHelper(this).Handle;
                var screen = Forms.Screen.AllScreens.FirstOrDefault(x => x.DeviceName.Replace(@"\\.\", "") == monitor.Display);
                if (screen != null)
                {
                    var bounds = screen.Bounds;
                    NativeMethods.SetWindowPos(handle, IntPtr.Zero, bounds.Left + (bounds.Width - 280) / 2, bounds.Top + (bounds.Height - 160) / 2, 0, 0, 0x0001 | 0x0004 | 0x0010);
                }
                var timer = new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromSeconds(2) };
                timer.Tick += delegate { timer.Stop(); Close(); }; timer.Start();
            };
        }
    }
}
