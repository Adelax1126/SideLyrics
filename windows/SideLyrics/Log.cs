using System.Diagnostics;

namespace SideLyrics;

/// Debug log: the debugger output, plus `%LOCALAPPDATA%\SideLyrics\log.txt` (kept short).
static class Log
{
    static readonly object Gate = new();
    static readonly string FilePath = Path.Combine(Settings.Directory, "log.txt");
    static bool started;
    static Reporter? reporter;

    /// Also POSTs every line to `url` (a development machine collecting test runs).
    public static void ReportTo(string url) => reporter = new Reporter(null, url);

    public static void Write(string message)
    {
        var line = $"{DateTime.Now:HH:mm:ss.fff} {message}";
        Debug.WriteLine(line);
        reporter?.Line(line);
        lock (Gate)
        {
            try
            {
                if (!started)
                {
                    started = true;
                    Directory.CreateDirectory(Settings.Directory);
                    if (File.Exists(FilePath) && new FileInfo(FilePath).Length > 512 * 1024) File.Delete(FilePath);
                }
                File.AppendAllText(FilePath, line + Environment.NewLine);
            }
            catch (IOException) { }
            catch (UnauthorizedAccessException) { }
        }
    }
}
