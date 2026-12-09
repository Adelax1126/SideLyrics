using System.Globalization;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using System.Windows.Media.Imaging;

namespace SideLyrics;

/// `SideLyrics --snapshot <dir> [lyrics.lrc] [--report URL]`: renders every layout offscreen
/// to PNG files (with docs/demo.lrc, never real lyrics, for anything published), and POSTs
/// them to URL/<name>.png when a report URL is given.
static class SnapshotCommand
{
    public static int Run(string[] args)
    {
        string directory = args[1];
        string? lrcPath = null, url = null;
        for (int i = 2; i < args.Length; i++)
        {
            if (args[i] == "--report" && i + 1 < args.Length) url = args[++i];
            else lrcPath = args[i];
        }
        Directory.CreateDirectory(directory);
        var lyrics = lrcPath != null ? Lyrics.ParseLrc(File.ReadAllText(lrcPath)) : DemoLyrics();
        var shots = new (string Name, DisplayMode Mode, double Width, double Height, bool Light, double Time)[]
        {
            ("vertical-dark-text", DisplayMode.Vertical, 400, 520, false, 73.2),
            ("vertical-light-text", DisplayMode.Vertical, 300, 520, true, 73.2),
            ("double", DisplayMode.Double, 760, 100, true, 73.2),
            ("double-odd", DisplayMode.Double, 760, 100, false, 80.5),
            ("single", DisplayMode.Single, 760, 60, true, 73.2),
            ("single-overflow", DisplayMode.Single, 260, 60, false, 75.5),
            ("placeholder", DisplayMode.Vertical, 300, 200, true, 0),
        };
        using var http = new HttpClient();
        foreach (var shot in shots)
        {
            var view = new LyricView
            {
                Mode = shot.Mode,
                Lyrics = shot.Name == "placeholder" ? null : lyrics,
                Placeholder = "示例歌曲 - 示例歌手",
                TextColor = shot.Light ? Color.FromRgb(247, 247, 247) : Color.FromRgb(28, 28, 28),
                OutlineColor = shot.Light ? Color.FromArgb(178, 0, 0, 0) : Color.FromArgb(217, 255, 255, 255),
                Position = () => shot.Time,
            };
            var host = new Grid
            {
                Width = shot.Width, Height = shot.Height,
                Background = new SolidColorBrush(shot.Light ? Color.FromRgb(0x24, 0x26, 0x2B) : Color.FromRgb(0xF9, 0xDF, 0xE2)),
            };
            host.Children.Add(view);
            host.Measure(new Size(shot.Width, shot.Height));
            host.Arrange(new Rect(0, 0, shot.Width, shot.Height));
            host.UpdateLayout();
            var bitmap = new RenderTargetBitmap((int)shot.Width * 2, (int)shot.Height * 2, 192, 192, PixelFormats.Pbgra32);
            bitmap.Render(host);
            var encoder = new PngBitmapEncoder();
            encoder.Frames.Add(BitmapFrame.Create(bitmap));
            using var stream = new MemoryStream();
            encoder.Save(stream);
            var path = Path.Combine(directory, shot.Name + ".png");
            File.WriteAllBytes(path, stream.ToArray());
            Console.WriteLine(path);
            if (url != null)
            {
                try { http.PostAsync($"{url.TrimEnd('/')}/{shot.Name}.png", new ByteArrayContent(stream.ToArray())).Wait(5000); }
                catch (Exception) { }
            }
        }
        return 0;
    }

    /// A few lines with word timing, so the karaoke fill shows without any file.
    static Lyrics DemoLyrics()
    {
        var texts = new[] { "这是一行示例歌词", "窗外的风轻轻吹过", "Sample lyrics for the overlay", "第四行用来演示逐字高亮的效果", "最后一行" };
        var lines = new List<LyricLine>();
        double start = 10;
        foreach (var text in texts)
        {
            var words = new List<LyricWord>();
            double t = start;
            for (int i = 0; i < text.Length; i++) { words.Add(new LyricWord(t, 0.35, i, 1)); t += 0.35; }
            lines.Add(new LyricLine(start, t - start, text, words));
            start = t + 0.6;
        }
        return new Lyrics(lines);
    }
}
