using System.Windows;
using Forms = System.Windows.Forms;

namespace SideLyrics;

/// Ties the SMTC monitor, the lyric services, the overlay and the tray icon together.
sealed class AppController : IDisposable
{
    readonly Settings settings = Settings.Load();
    readonly MediaMonitor monitor;
    readonly LyricFetcher fetcher = new();
    readonly OverlayWindow overlay;
    readonly Forms.NotifyIcon tray;
    readonly Forms.ContextMenuStrip settingsMenu;
    /// Set when a stepper item is pressed, so that the menu stays open for the next step.
    bool keepMenuOpen;
    Track? track;
    double offset;
    const string IdleText = "没有正在播放的歌曲";

    public AppController()
    {
        monitor = new MediaMonitor(Application.Current.Dispatcher);
        overlay = new OverlayWindow(settings);
        overlay.LyricView.Placeholder = IdleText;
        overlay.LyricView.Position = () => monitor.Position + offset;
        overlay.LyricView.IsPlaying = () => monitor.IsPlaying;
        overlay.Command += monitor.Send;
        settingsMenu = NewMenu();
        settingsMenu.Opening += (_, _) => Fill(settingsMenu, tray: false);
        overlay.SettingsMenu = () => settingsMenu;

        tray = new Forms.NotifyIcon
        {
            Icon = System.Drawing.Icon.ExtractAssociatedIcon(Environment.ProcessPath!),
            Text = "SideLyrics 桌面歌词",
            Visible = true,
        };
        tray.MouseUp += (_, e) =>
        {
            if (e.Button != Forms.MouseButtons.Left) return;
            overlay.SetShown(!overlay.IsShown);
        };
        // Menus live as long as the app and are refilled on every opening (so check marks are
        // current); disposing one from its own events crashes WinForms.
        tray.ContextMenuStrip = NewMenu();
        tray.ContextMenuStrip.Opening += (_, _) => Fill(tray.ContextMenuStrip, tray: true);

        monitor.Changed += PlaybackChanged;
        // A trace of what is followed, to compare with what is heard (no lyric text).
        var trace = new System.Windows.Threading.DispatcherTimer { Interval = TimeSpan.FromSeconds(2) };
        trace.Tick += (_, _) =>
        {
            if (!monitor.IsPlaying || overlay.LyricView.Lyrics is not Lyrics lyrics) return;
            double position = monitor.Position + offset;
            int index = lyrics.CurrentIndex(position);
            Log.Write($"at {position:0.00}s line {index + 1}/{lyrics.Lines.Count} (starts {lyrics.Lines[index].Start:0.00}s)");
        };
        trace.Start();
        if (settings.Visible) overlay.Show();
        monitor.Start();
    }

    public void Dispose()
    {
        monitor.Stop();
        tray.Visible = false;
        tray.Dispose();
    }

    void PlaybackChanged()
    {
        overlay.SetPlaying(monitor.IsPlaying);
        overlay.LyricView.Redraw();
        if (monitor.Track is Track known && known.SameSong(track))
        {
            track = known;  // its length may have just become known
            return;
        }
        if (monitor.Track == null && track == null) return;
        track = monitor.Track;
        offset = 0;
        overlay.LyricView.Lyrics = null;
        if (track is not Track current)
        {
            overlay.LyricView.Placeholder = IdleText;
            return;
        }
        overlay.LyricView.Placeholder = current.Artist.Length == 0 ? current.Title : $"{current.Title} - {current.Artist}";
        Log.Write($"now playing [{current.Player}] {current.Title} - {current.Artist} ({current.Duration:0.0} s)");
        _ = LoadLyrics(current);
    }

    async Task LoadLyrics(Track current)
    {
        // Players announce the title before the length; the search wants the length.
        for (int i = 0; i < 20 && current.Player == Player.QQMusic && track?.Duration == 0 && current.SameSong(track); i++)
            await Task.Delay(100);
        if (!current.SameSong(track)) return;
        current = track!;
        // The lyric endpoints fail intermittently, so a miss is retried a couple of times.
        foreach (var delay in new[] { 0, 5, 15 })
        {
            await Task.Delay(TimeSpan.FromSeconds(delay));
            // The song may have changed while waiting or while the request was in flight.
            if (!current.SameSong(track)) return;
            Lyrics? lyrics = null;
            try { lyrics = await fetcher.Fetch(current); }
            catch (Exception e) { Log.Write($"fetch failed: {e}"); }
            Log.Write($"lyrics for {current.Title}: {(lyrics == null ? "none" : $"{lyrics.Lines.Count} lines")}");
            if (lyrics != null)
            {
                if (current.SameSong(track)) overlay.LyricView.Lyrics = lyrics;
                return;
            }
        }
    }

    void AdjustOffset(double delta)
    {
        offset += delta;
        overlay.LyricView.Redraw();
        if (Math.Abs(offset) < 0.01)
        {
            offset = 0;
            overlay.ShowToast("歌词偏移已还原");
        }
        else overlay.ShowToast($"歌词{(offset > 0 ? "提前" : "延后")} {Math.Abs(offset):0.0} 秒");
    }

    static System.Drawing.Bitmap Swatch(System.Windows.Media.Color c)
    {
        var bitmap = new System.Drawing.Bitmap(16, 16);
        using var g = System.Drawing.Graphics.FromImage(bitmap);
        g.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
        using var brush = new System.Drawing.SolidBrush(System.Drawing.Color.FromArgb(c.R, c.G, c.B));
        g.FillEllipse(brush, 2, 2, 12, 12);
        using var pen = new System.Drawing.Pen(System.Drawing.Color.FromArgb(70, 0, 0, 0));
        g.DrawEllipse(pen, 2, 2, 12, 12);
        return bitmap;
    }

    string OffsetText => offset == 0 ? "无" : $"{(offset > 0 ? "提前" : "延后")} {Math.Abs(offset):0.0} 秒";

    // MARK: Menus

    static readonly (DisplayMode Mode, string Title)[] Modes =
        { (DisplayMode.Single, "单行"), (DisplayMode.Double, "双行"), (DisplayMode.Vertical, "竖屏") };
    static readonly (TextTone Tone, string Title)[] Tones =
        { (TextTone.Auto, "跟随系统外观"), (TextTone.Light, "浅色文字"), (TextTone.Dark, "深色文字") };

    Forms.ContextMenuStrip NewMenu()
    {
        var menu = new Forms.ContextMenuStrip { ShowImageMargin = true, ShowCheckMargin = true };
        menu.Closing += (_, e) =>
        {
            // Steppers stay open while clicked, unlike ordinary items.
            if (e.CloseReason == Forms.ToolStripDropDownCloseReason.ItemClicked && keepMenuOpen) e.Cancel = true;
            keepMenuOpen = false;
        };
        return menu;
    }

    /// Fills the tray menu, or (`tray` false) the settings menu of the overlay's gear button.
    void Fill(Forms.ContextMenuStrip menu, bool tray)
    {
        var old = menu.Items.Cast<Forms.ToolStripItem>().ToList();
        menu.Items.Clear();
        // Disposed later: an item may still be finishing the click that refills the menu.
        Application.Current.Dispatcher.BeginInvoke(() => old.ForEach(item => item.Dispose()),
                                                   System.Windows.Threading.DispatcherPriority.ApplicationIdle);
        Forms.ToolStripMenuItem Item(string title, Action action, bool check = false)
        {
            var item = new Forms.ToolStripMenuItem(title) { Checked = check };
            item.Click += (_, _) => action();
            return item;
        }
        Forms.ToolStripMenuItem Stepper(Func<string> title, Action action)
        {
            var item = new Forms.ToolStripMenuItem(title());
            // MouseDown comes before the menu decides to close; Click after.
            item.MouseDown += (_, _) => keepMenuOpen = true;
            item.Click += (_, _) => { action(); item.Text = title(); };
            return item;
        }
        Forms.ToolStripMenuItem Submenu(string title, IEnumerable<Forms.ToolStripItem> items)
        {
            var item = new Forms.ToolStripMenuItem(title);
            item.DropDownItems.AddRange(items.ToArray());
            return item;
        }
        IEnumerable<Forms.ToolStripItem> ModeItems() => Modes.Select(m => (Forms.ToolStripItem)Item(m.Title, () => overlay.SetMode(m.Mode), m.Mode == overlay.Mode));

        if (tray)
        {
            menu.Items.Add(Item("显示桌面歌词", () => overlay.SetShown(!overlay.IsShown), overlay.IsShown));
            menu.Items.Add(Item("锁定歌词", () => overlay.SetLocked(!overlay.IsLocked), overlay.IsLocked));
            menu.Items.Add(Submenu("显示模式", ModeItems()));
            menu.Items.Add(new Forms.ToolStripSeparator());
            menu.Items.Add(Stepper(() => $"放大（字号 {settings.FontSize:0}）", () => overlay.Zoom(true)));
            menu.Items.Add(Stepper(() => $"缩小（字号 {settings.FontSize:0}）", () => overlay.Zoom(false)));
            menu.Items.Add(Item("重置窗口位置", overlay.ResetFrame));
            menu.Items.Add(new Forms.ToolStripSeparator());
            if (monitor.Track is Track t)
                menu.Items.Add(new Forms.ToolStripMenuItem($"{(t.Player == Player.QQMusic ? "QQ 音乐" : "网易云音乐")}：{t.Title}") { Enabled = false });
            menu.Items.Add(Item("退出", () => Application.Current.Shutdown()));
            return;
        }

        menu.Items.Add(new Forms.ToolStripMenuItem("显示模式") { Enabled = false });
        menu.Items.AddRange(ModeItems().ToArray());
        menu.Items.Add(new Forms.ToolStripSeparator());
        menu.Items.Add(Stepper(() => $"字号放大（{settings.FontSize:0}）", () => overlay.Zoom(true)));
        menu.Items.Add(Stepper(() => $"字号缩小（{settings.FontSize:0}）", () => overlay.Zoom(false)));
        menu.Items.Add(Stepper(() => $"歌词提前 0.5 秒（当前 {OffsetText}）", () => AdjustOffset(0.5)));
        menu.Items.Add(Stepper(() => $"歌词延后 0.5 秒（当前 {OffsetText}）", () => AdjustOffset(-0.5)));
        menu.Items.Add(new Forms.ToolStripSeparator());
        menu.Items.Add(Submenu("高亮颜色", Settings.Highlights.Select(h =>
        {
            var item = Item(h.Name, () => { settings.Highlight = h.Hex; settings.Save(); overlay.ApplyColors(); }, h.Hex == settings.Highlight);
            item.Image = Swatch(OverlayWindow.Hex(h.Hex));
            return (Forms.ToolStripItem)item;
        })));
        menu.Items.Add(Submenu("文字颜色", Tones.Select(t =>
            (Forms.ToolStripItem)Item(t.Title, () => { settings.Tone = t.Tone; settings.Save(); overlay.ApplyColors(); }, t.Tone == settings.Tone))));
        menu.Items.Add(new Forms.ToolStripSeparator());
        menu.Items.Add(Item("重置窗口位置", overlay.ResetFrame));
    }
}
