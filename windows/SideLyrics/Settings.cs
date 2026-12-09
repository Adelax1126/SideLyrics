using System.Text.Json;
using System.Text.Json.Serialization;

namespace SideLyrics;

enum DisplayMode { Single, Double, Vertical }

enum TextTone { Auto, Light, Dark }

/// A window rectangle in device-independent units.
sealed record SavedFrame(double X, double Y, double Width, double Height);

/// User settings, kept as JSON in `%LOCALAPPDATA%\SideLyrics\settings.json`.
sealed class Settings
{
    public static readonly string Directory =
        Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "SideLyrics");
    static readonly string FilePath = Path.Combine(Directory, "settings.json");
    static readonly JsonSerializerOptions Options = new() { WriteIndented = true, Converters = { new JsonStringEnumConverter() } };

    public static readonly (string Name, string Hex)[] Highlights =
    {
        ("珊瑚红", "F04B5A"), ("QQ 绿", "1ECE9A"), ("天空蓝", "3B9BFF"),
        ("琥珀黄", "FFC53D"), ("丁香紫", "A980FF"), ("纯白", "FFFFFF"),
    };

    public DisplayMode Mode { get; set; } = DisplayMode.Vertical;
    public TextTone Tone { get; set; } = TextTone.Auto;
    public double FontSize { get; set; } = 24;
    public string Highlight { get; set; } = Highlights[0].Hex;
    public bool Locked { get; set; }
    public bool Visible { get; set; } = true;
    public SavedFrame? VerticalFrame { get; set; }
    public SavedFrame? HorizontalFrame { get; set; }

    public static Settings Load()
    {
        try
        {
            if (File.Exists(FilePath) && JsonSerializer.Deserialize<Settings>(File.ReadAllText(FilePath), Options) is Settings s) return s;
        }
        catch (Exception e) when (e is IOException or JsonException or UnauthorizedAccessException) { }
        return new Settings();
    }

    public void Save()
    {
        try
        {
            System.IO.Directory.CreateDirectory(Directory);
            File.WriteAllText(FilePath, JsonSerializer.Serialize(this, Options));
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException) { }
    }

    public SavedFrame? Frame(bool vertical) => vertical ? VerticalFrame : HorizontalFrame;

    public void SetFrame(SavedFrame frame, bool vertical)
    {
        if (vertical) VerticalFrame = frame; else HorizontalFrame = frame;
        Save();
    }
}
