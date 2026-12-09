using System.Runtime.InteropServices;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Interop;
using System.Windows.Media;
using System.Windows.Media.Animation;
using System.Windows.Threading;

namespace SideLyrics;

/// The desktop lyric overlay: a transparent, topmost, never-activated window that is
/// click-through while locked and shows a background and a toolbar (playback, settings,
/// lock, close) on hover while unlocked.
///
/// Moving and resizing go through the system's own size/move loop (the window answers
/// WM_NCHITTEST with caption and border codes), so they get native cursors for free; the
/// edge attraction is applied in WM_MOVING.
sealed class OverlayWindow : Window
{
    public LyricView LyricView { get; } = new();
    public event Action<string>? Command;
    /// Builds the settings menu shown from the gear button and on right-click.
    public Func<System.Windows.Forms.ContextMenuStrip>? SettingsMenu { get; set; }

    readonly Settings settings;
    readonly Border halo = new();
    readonly Border toolbar = new();
    readonly Border toast = new();
    readonly TextBlock toastText = new();
    readonly ToolbarButton playButton;
    readonly ToolbarButton settingsButton;
    readonly UnlockPill unlockPill;
    readonly List<ToolbarButton> buttons = new();
    IntPtr hwnd;
    bool chromeVisible;
    bool menuOpen;
    bool menuHooked;
    bool interacting;
    int toastGeneration;

    const double StripHeight = 36;
    const double BottomPadding = 8;
    const double MinFont = 14, MaxFont = 40, FontStep = 2;
    /// Distances (DIPs) of the edge attraction: pulled within `Reach`, on the edge within `Dock`.
    const double Reach = 32, Dock = 14;
    const double Grip = 7;

    public bool IsLocked => settings.Locked;
    public DisplayMode Mode => settings.Mode;
    public bool IsShown => settings.Visible;

    public OverlayWindow(Settings settings)
    {
        this.settings = settings;
        WindowStyle = WindowStyle.None;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        Topmost = true;
        ShowInTaskbar = false;
        ShowActivated = false;
        // Resizable, so that the system's size loop accepts the border codes WM_NCHITTEST
        // returns; a transparent window draws no frame of its own either way.
        ResizeMode = ResizeMode.CanResize;
        Title = "SideLyrics";
        FontFamily = new FontFamily("Microsoft YaHei UI, Segoe UI");

        playButton = new ToolbarButton("", "播放 / 暂停", () => Command?.Invoke("toggle"));
        settingsButton = new ToolbarButton("", "设置：显示模式、字号、颜色、歌词偏移", ShowSettingsMenu);
        buttons.AddRange(new[]
        {
            new ToolbarButton("", "上一首", () => Command?.Invoke("prev")),
            playButton,
            new ToolbarButton("", "下一首", () => Command?.Invoke("next")),
            settingsButton,
            new ToolbarButton("", "锁定歌词（鼠标穿透）", () => SetLocked(true)),
            new ToolbarButton("", "关闭桌面歌词", () => SetShown(false)),
        });

        halo.CornerRadius = new CornerRadius(12);
        halo.BorderThickness = new Thickness(1);
        halo.Opacity = 0;

        var stack = new StackPanel { Orientation = Orientation.Horizontal, Margin = new Thickness(8, 2, 8, 2) };
        foreach (var button in buttons) stack.Children.Add(button);
        toolbar.Child = stack;
        toolbar.CornerRadius = new CornerRadius(16);
        toolbar.Background = new SolidColorBrush(Color.FromArgb(140, 0, 0, 0));
        toolbar.HorizontalAlignment = HorizontalAlignment.Center;
        toolbar.VerticalAlignment = VerticalAlignment.Top;
        toolbar.Margin = new Thickness(0, 3, 0, 0);
        toolbar.Opacity = 0;
        toolbar.IsHitTestVisible = false;

        toastText.Foreground = Brushes.White;
        toastText.FontSize = 12;
        toastText.Margin = new Thickness(8, 1, 8, 2);
        toast.Child = toastText;
        toast.CornerRadius = new CornerRadius(9);
        toast.Background = new SolidColorBrush(Color.FromArgb(153, 0, 0, 0));
        toast.HorizontalAlignment = HorizontalAlignment.Center;
        toast.VerticalAlignment = VerticalAlignment.Bottom;
        toast.Margin = new Thickness(0, 0, 0, 4);
        toast.Opacity = 0;
        toast.IsHitTestVisible = false;

        LyricView.Margin = new Thickness(0, StripHeight, 0, BottomPadding);
        var root = new Grid();
        root.Children.Add(halo);
        root.Children.Add(LyricView);
        root.Children.Add(toolbar);
        root.Children.Add(toast);
        Content = root;

        unlockPill = new UnlockPill(() => SetLocked(false));

        LyricView.Mode = settings.Mode;
        LyricView.LyricFontSize = Math.Clamp(settings.FontSize, MinFont, MaxFont);
        ApplyColors();

        SourceInitialized += (_, _) => Setup();
        var hover = new DispatcherTimer(TimeSpan.FromMilliseconds(100), DispatcherPriority.Normal, (_, _) => UpdateHover(), Dispatcher);
        hover.Start();
    }

    void Setup()
    {
        hwnd = new WindowInteropHelper(this).Handle;
        Native.SetExStyle(hwnd, Native.ExStyle(hwnd) | Native.WS_EX_TOOLWINDOW | Native.WS_EX_NOACTIVATE);
        HwndSource.FromHwnd(hwnd)!.AddHook(WndProc);
        ApplyFrame(RestoredFrame(settings.Mode == DisplayMode.Vertical));
        ApplyLocked();
    }

    // MARK: State

    public void SetPlaying(bool playing)
    {
        playButton.Glyph = playing ? "" : "";
        LyricView.Redraw();
    }

    public void SetShown(bool shown)
    {
        settings.Visible = shown;
        settings.Save();
        if (shown) Show(); else { Hide(); unlockPill.Hide(); }
    }

    public void SetLocked(bool locked)
    {
        settings.Locked = locked;
        settings.Save();
        ApplyLocked();
        UpdateHover();
    }

    void ApplyLocked()
    {
        if (hwnd == IntPtr.Zero) return;
        var style = Native.ExStyle(hwnd);
        Native.SetExStyle(hwnd, settings.Locked ? style | Native.WS_EX_TRANSPARENT : style & ~Native.WS_EX_TRANSPARENT);
    }

    public void SetMode(DisplayMode mode)
    {
        var old = settings.Mode;
        if (mode == old) return;
        SaveFrame();
        settings.Mode = mode;
        LyricView.Mode = mode;
        bool vertical = mode == DisplayMode.Vertical;
        if ((old == DisplayMode.Vertical) != vertical) ApplyFrame(RestoredFrame(vertical));
        else ApplyFrame(Fitted(CurrentFrame()));
        SaveFrame();
    }

    /// Changes the font size only; the window keeps its size (the single / double line
    /// layouts just follow the new line height).
    public void Zoom(bool larger)
    {
        var old = LyricView.LyricFontSize;
        var size = Math.Clamp(old + (larger ? FontStep : -FontStep), MinFont, MaxFont);
        if (size == old)
        {
            ShowToast(larger ? "已是最大字号" : "已是最小字号");
            return;
        }
        settings.FontSize = size;
        LyricView.LyricFontSize = size;
        ApplyFrame(Fitted(CurrentFrame()));
        SaveFrame();
        ShowToast($"字号 {size:0}");
    }

    public void ResetFrame()
    {
        ApplyFrame(DefaultFrame(settings.Mode == DisplayMode.Vertical));
        SaveFrame();
    }

    public void ApplyColors()
    {
        bool light = settings.Tone == TextTone.Light || (settings.Tone == TextTone.Auto && SystemUsesDarkTheme());
        LyricView.HighlightColor = Hex(settings.Highlight);
        LyricView.TextColor = light ? Color.FromRgb(247, 247, 247) : Color.FromRgb(28, 28, 28);
        // The tone is picked for an expected backdrop, but the window can end up over anything;
        // the contrasting outline keeps the text sharp there.
        LyricView.OutlineColor = light ? Color.FromArgb(178, 0, 0, 0) : Color.FromArgb(217, 255, 255, 255);
        LyricView.Effect = light ? new System.Windows.Media.Effects.DropShadowEffect
        {
            BlurRadius = 4, ShadowDepth = 1, Direction = 270, Opacity = 0.35, Color = Colors.Black,
        } : null;
        // Opaque enough to show the window's extent on any backdrop, with an outline on top.
        halo.Background = new SolidColorBrush(light ? Color.FromArgb(153, 0, 0, 0) : Color.FromArgb(224, 255, 255, 255));
        halo.BorderBrush = new SolidColorBrush(light ? Color.FromArgb(77, 255, 255, 255) : Color.FromArgb(64, 0, 0, 0));
        LyricView.Redraw();
    }

    static bool SystemUsesDarkTheme()
    {
        using var key = Microsoft.Win32.Registry.CurrentUser.OpenSubKey(@"Software\Microsoft\Windows\CurrentVersion\Themes\Personalize");
        return key?.GetValue("AppsUseLightTheme") is int value && value == 0;
    }

    public static Color Hex(string hex)
    {
        uint value = Convert.ToUInt32(hex, 16);
        return Color.FromRgb((byte)(value >> 16), (byte)(value >> 8), (byte)value);
    }

    public void ShowToast(string text)
    {
        toastText.Text = text;
        toast.BeginAnimation(OpacityProperty, null);
        toast.Opacity = 1;
        int generation = ++toastGeneration;
        var timer = new DispatcherTimer { Interval = TimeSpan.FromSeconds(1.2) };
        timer.Tick += (_, _) =>
        {
            timer.Stop();
            if (generation == toastGeneration) toast.BeginAnimation(OpacityProperty, new DoubleAnimation(0, TimeSpan.FromSeconds(0.25)));
        };
        timer.Start();
    }

    void ShowSettingsMenu()
    {
        if (SettingsMenu?.Invoke() is not { } menu) return;
        if (!menuHooked)
        {
            menuHooked = true;
            menu.Closed += (_, _) => menuOpen = false;
        }
        menuOpen = true;
        var rect = Native.WindowRect(hwnd);
        var cursor = Native.Cursor();
        menu.Show(new System.Drawing.Point(cursor.X, Math.Max(cursor.Y, rect.Top) + 12));
    }

    // MARK: Hover

    /// The window ignores the mouse while locked, so hover is polled instead of tracked.
    void UpdateHover()
    {
        if (hwnd == IntPtr.Zero) return;
        var rect = Native.WindowRect(hwnd);
        bool inside = IsVisible && rect.Contains(Native.Cursor());
        bool showUnlock = inside && settings.Locked;
        if (showUnlock && !unlockPill.IsVisible) unlockPill.ShowAbove(rect);
        else if (!showUnlock && unlockPill.IsVisible && !unlockPill.IsPointerInside) unlockPill.Hide();
        // Keep the chrome while moving / resizing, when the pointer can outrun the frame.
        SetChromeVisible(!settings.Locked && (inside || menuOpen || interacting));
    }

    void SetChromeVisible(bool visible)
    {
        if (visible == chromeVisible) return;
        chromeVisible = visible;
        toolbar.IsHitTestVisible = visible;
        var animation = new DoubleAnimation(visible ? 1 : 0, TimeSpan.FromSeconds(0.15));
        halo.BeginAnimation(OpacityProperty, animation);
        toolbar.BeginAnimation(OpacityProperty, animation);
    }

    // MARK: Window messages

    IntPtr WndProc(IntPtr hwnd, int message, IntPtr wParam, IntPtr lParam, ref bool handled)
    {
        switch (message)
        {
            case Native.WM_MOUSEACTIVATE:
                handled = true;
                return (IntPtr)Native.MA_NOACTIVATE;
            case Native.WM_NCHITTEST:
                handled = true;
                return (IntPtr)HitTest(new Native.POINT { X = (short)(lParam.ToInt64() & 0xffff), Y = (short)((lParam.ToInt64() >> 16) & 0xffff) });
            case Native.WM_NCLBUTTONDBLCLK:
            case 0x00A4: // WM_NCRBUTTONDOWN
                handled = true;
                return IntPtr.Zero;
            case 0x00A5: // WM_NCRBUTTONUP: our menu instead of the system menu
                handled = true;
                ShowSettingsMenu();
                return IntPtr.Zero;
            case Native.WM_ENTERSIZEMOVE:
                interacting = true;
                break;
            case Native.WM_EXITSIZEMOVE:
                interacting = false;
                ApplyFrame(Fitted(CurrentFrame(), docking: true));
                SaveFrame();
                break;
            case Native.WM_MOVING:
            {
                var rect = Marshal.PtrToStructure<Native.RECT>(lParam);
                var attracted = Attracted(rect, Native.WorkArea(rect), docking: false, Scale);
                Marshal.StructureToPtr(attracted, lParam, false);
                handled = true;
                return (IntPtr)1;
            }
            case Native.WM_SIZING:
            {
                var rect = Marshal.PtrToStructure<Native.RECT>(lParam);
                Marshal.StructureToPtr(Constrained(rect, (int)wParam), lParam, false);
                handled = true;
                return (IntPtr)1;
            }
            case Native.WM_SETTINGCHANGE:
                Dispatcher.BeginInvoke(ApplyColors, DispatcherPriority.Background);
                break;
        }
        return IntPtr.Zero;
    }

    double Scale => VisualTreeHelper.GetDpi(this).DpiScaleX;

    int HitTest(Native.POINT screen)
    {
        var rect = Native.WindowRect(hwnd);
        int grip = (int)Math.Round(Grip * Scale);
        bool left = screen.X < rect.Left + grip, right = screen.X >= rect.Right - grip;
        bool top = screen.Y < rect.Top + grip, bottom = screen.Y >= rect.Bottom - grip;
        if (settings.Mode != DisplayMode.Vertical) top = bottom = false;
        if (top && left) return Native.HTTOPLEFT;
        if (top && right) return Native.HTTOPRIGHT;
        if (bottom && left) return Native.HTBOTTOMLEFT;
        if (bottom && right) return Native.HTBOTTOMRIGHT;
        if (left) return Native.HTLEFT;
        if (right) return Native.HTRIGHT;
        if (top) return Native.HTTOP;
        if (bottom) return Native.HTBOTTOM;
        if (chromeVisible)
        {
            var point = PointFromScreen(new Point(screen.X, screen.Y));
            foreach (var button in buttons)
            {
                var local = TranslatePoint(point, button);
                if (local.X >= 0 && local.Y >= 0 && local.X < button.ActualWidth && local.Y < button.ActualHeight) return Native.HTCLIENT;
            }
        }
        return Native.HTCAPTION;
    }

    /// Pulls a window rectangle (physical pixels) towards the work area's edges: within
    /// `Reach` it is drawn in, within `Dock` (or, when `docking`, anywhere within reach) it sits on the edge.
    public static Native.RECT Attracted(Native.RECT frame, Native.RECT bounds, bool docking, double scale)
    {
        double reach = Reach * scale, dock = Dock * scale;
        double Gap(double free)
        {
            if (free >= reach) return free;
            if (docking || free <= dock) return 0;
            return free * Math.Pow((free - dock) / (reach - dock), 0.6);
        }
        int width = frame.Width, height = frame.Height;
        double left = frame.Left - bounds.Left, right = bounds.Right - frame.Right;
        int x = left <= right ? bounds.Left + (int)Math.Round(Gap(left)) : bounds.Right - width - (int)Math.Round(Gap(right));
        double top = frame.Top - bounds.Top, bottom = bounds.Bottom - frame.Bottom;
        int y = top <= bottom ? bounds.Top + (int)Math.Round(Gap(top)) : bounds.Bottom - height - (int)Math.Round(Gap(bottom));
        return new Native.RECT { Left = x, Top = y, Right = x + width, Bottom = y + height };
    }

    /// Keeps a resize within the minimum width and, in the line layouts, at the fixed height.
    Native.RECT Constrained(Native.RECT rect, int edge)
    {
        int minWidth = (int)Math.Round(MinimumWidth * Scale);
        int minHeight = (int)Math.Round((settings.Mode == DisplayMode.Vertical ? 240 : HorizontalHeight) * Scale);
        bool leftEdge = edge is 1 or 4 or 7, topEdge = edge is 3 or 4 or 5;
        if (rect.Width < minWidth)
        {
            if (leftEdge) rect.Left = rect.Right - minWidth; else rect.Right = rect.Left + minWidth;
        }
        if (settings.Mode != DisplayMode.Vertical) rect.Bottom = rect.Top + minHeight;
        else if (rect.Height < minHeight)
        {
            if (topEdge) rect.Top = rect.Bottom - minHeight; else rect.Bottom = rect.Top + minHeight;
        }
        return rect;
    }

    // MARK: Geometry (DIPs)

    double MinimumWidth => Math.Max(toolbar.ActualWidth, 230) + 16;
    double HorizontalHeight => StripHeight + LyricView.HorizontalContentHeight(settings.Mode) + BottomPadding;

    Rect CurrentFrame() => new(Left, Top, ActualWidth > 0 ? ActualWidth : Width, ActualHeight > 0 ? ActualHeight : Height);

    void ApplyFrame(Rect frame)
    {
        Left = frame.X;
        Top = frame.Y;
        Width = frame.Width;
        Height = frame.Height;
    }

    /// The frame sized for the layout and moved onto the screen (and onto a near edge).
    Rect Fitted(Rect frame, bool docking = true)
    {
        frame.Width = Math.Max(frame.Width, MinimumWidth);
        if (settings.Mode != DisplayMode.Vertical) frame.Height = HorizontalHeight;
        else frame.Height = Math.Max(frame.Height, 240);
        var work = WorkAreaDips(frame);
        frame.X = Math.Clamp(frame.X, work.Left, Math.Max(work.Left, work.Right - frame.Width));
        frame.Y = Math.Clamp(frame.Y, work.Top, Math.Max(work.Top, work.Bottom - frame.Height));
        if (!docking) return frame;
        // A window never rests inside an edge's reach without sitting on it.
        double Snap(double near, double far, double free1, double free2) => free1 < Reach && free1 <= free2 ? near : free2 < Reach ? far : double.NaN;
        var x = Snap(work.Left, work.Right - frame.Width, frame.Left - work.Left, work.Right - frame.Right);
        if (!double.IsNaN(x)) frame.X = x;
        var y = Snap(work.Top, work.Bottom - frame.Height, frame.Top - work.Top, work.Bottom - frame.Bottom);
        if (!double.IsNaN(y)) frame.Y = y;
        return frame;
    }

    /// Work area of the monitor showing most of `frame`, in DIPs of this window.
    Rect WorkAreaDips(Rect frame)
    {
        double scale = hwnd == IntPtr.Zero ? 1 : Scale;
        var px = new Native.RECT
        {
            Left = (int)(frame.Left * scale), Top = (int)(frame.Top * scale),
            Right = (int)(frame.Right * scale), Bottom = (int)(frame.Bottom * scale),
        };
        var work = Native.WorkArea(px);
        return new Rect(work.Left / scale, work.Top / scale, work.Width / scale, work.Height / scale);
    }

    Rect DefaultFrame(bool vertical)
    {
        var work = SystemParameters.WorkArea;
        if (vertical)
        {
            double height = Math.Min(600, work.Height - 80);
            return new Rect(work.Right - 400, work.Top + (work.Height - height) / 2, 400, height);
        }
        double width = Math.Min(820, work.Width - 80);
        return new Rect(work.Left + (work.Width - width) / 2, work.Bottom - 90 - HorizontalHeight, width, HorizontalHeight);
    }

    Rect RestoredFrame(bool vertical)
    {
        if (settings.Frame(vertical) is not { } saved) return DefaultFrame(vertical);
        var frame = new Rect(saved.X, saved.Y, saved.Width, saved.Height);
        var virtualScreen = new Rect(SystemParameters.VirtualScreenLeft, SystemParameters.VirtualScreenTop,
                                     SystemParameters.VirtualScreenWidth, SystemParameters.VirtualScreenHeight);
        if (!virtualScreen.IntersectsWith(frame)) return DefaultFrame(vertical);
        return Fitted(frame);
    }

    void SaveFrame()
    {
        var frame = CurrentFrame();
        settings.SetFrame(new SavedFrame(frame.X, frame.Y, frame.Width, frame.Height), settings.Mode == DisplayMode.Vertical);
    }
}

/// A round glyph button of the hover toolbar (Segoe Fluent Icons / Segoe MDL2 Assets).
sealed class ToolbarButton : Border
{
    readonly TextBlock glyph = new()
    {
        FontFamily = new FontFamily("Segoe Fluent Icons, Segoe MDL2 Assets"),
        FontSize = 14,
        Foreground = Brushes.White,
        HorizontalAlignment = HorizontalAlignment.Center,
        VerticalAlignment = VerticalAlignment.Center,
    };

    public string Glyph { get => glyph.Text; set => glyph.Text = value; }

    public ToolbarButton(string symbol, string tip, Action action)
    {
        Glyph = symbol;
        Child = glyph;
        Width = 30;
        Height = 28;
        CornerRadius = new CornerRadius(14);
        Background = Brushes.Transparent;
        ToolTip = tip;
        Cursor = Cursors.Hand;
        MouseEnter += (_, _) => Background = new SolidColorBrush(Color.FromArgb(56, 255, 255, 255));
        MouseLeave += (_, _) => Background = Brushes.Transparent;
        MouseLeftButtonUp += (_, e) => { e.Handled = true; action(); };
    }
}

/// The small "解锁" window shown above a locked overlay while the pointer is over it.
sealed class UnlockPill : Window
{
    IntPtr hwnd;

    public UnlockPill(Action unlock)
    {
        WindowStyle = WindowStyle.None;
        AllowsTransparency = true;
        Background = Brushes.Transparent;
        Topmost = true;
        ShowInTaskbar = false;
        ShowActivated = false;
        ResizeMode = ResizeMode.NoResize;
        // A fixed size: sized to content, the window was measured before it took the monitor's
        // scale and came out twice too large, with the label in its top-left corner.
        Width = 78;
        Height = 28;
        var row = new StackPanel
        {
            Orientation = Orientation.Horizontal, HorizontalAlignment = HorizontalAlignment.Center, VerticalAlignment = VerticalAlignment.Center,
        };
        row.Children.Add(new TextBlock
        {
            Text = "", FontFamily = new FontFamily("Segoe Fluent Icons, Segoe MDL2 Assets"), FontSize = 12,
            Foreground = Brushes.White, VerticalAlignment = VerticalAlignment.Center, Margin = new Thickness(0, 0, 6, 0),
        });
        row.Children.Add(new TextBlock
        {
            Text = "解锁", FontSize = 12, Foreground = Brushes.White, VerticalAlignment = VerticalAlignment.Center,
            FontFamily = new FontFamily("Microsoft YaHei UI, Segoe UI"),
        });
        Content = new Border
        {
            Child = row,
            CornerRadius = new CornerRadius(14),
            Background = new SolidColorBrush(Color.FromArgb(217, 102, 102, 102)),
            Cursor = Cursors.Hand,
            ToolTip = "解锁歌词",
        };
        MouseLeftButtonUp += (_, _) => { Hide(); unlock(); };
        SourceInitialized += (_, _) =>
        {
            hwnd = new WindowInteropHelper(this).Handle;
            Native.SetExStyle(hwnd, Native.ExStyle(hwnd) | Native.WS_EX_TOOLWINDOW | Native.WS_EX_NOACTIVATE);
        };
    }

    public bool IsPointerInside => hwnd != IntPtr.Zero && IsVisible && Native.WindowRect(hwnd).Contains(Native.Cursor());

    /// Shows the pill centred at the top of `overlay` (physical pixels).
    public void ShowAbove(Native.RECT overlay)
    {
        Show();
        UpdateLayout();
        // In physical pixels: WPF's Left / Top are not yet in the monitor's scale right after the
        // first Show, which put the pill beside the overlay.
        var own = Native.WindowRect(hwnd);
        double scale = VisualTreeHelper.GetDpi(this).DpiScaleX;
        int x = overlay.Left + (overlay.Width - own.Width) / 2;
        int y = overlay.Top + (int)Math.Round(4 * scale);
        Native.SetWindowPos(hwnd, IntPtr.Zero, x, y, 0, 0, Native.SWP_NOSIZE | Native.SWP_NOZORDER | Native.SWP_NOACTIVATE);
    }
}
