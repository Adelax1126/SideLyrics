using System.Runtime.InteropServices;

namespace SideLyrics;

/// Console plumbing for the developer commands. The app is a GUI executable, so a command run
/// from a terminal has no console of its own: it attaches to the terminal's, unless its output
/// is already redirected (`| Out-Host`, `> file`), in which case it writes there.
static class Cli
{
    [DllImport("kernel32.dll")] static extern bool AttachConsole(int processId);
    [DllImport("kernel32.dll")] static extern IntPtr GetStdHandle(int handle);

    public static void Attach()
    {
        var handle = GetStdHandle(-11);
        if (handle == IntPtr.Zero || handle == new IntPtr(-1)) AttachConsole(-1);
        try { Console.OutputEncoding = Encoding.UTF8; } catch (IOException) { }
    }
}

/// Writes diagnostic lines to stdout, to a file, and (optionally) POSTs them in batches to a
/// URL, so a run inside a test machine can be read from the development machine.
sealed class Reporter : IDisposable
{
    readonly StreamWriter? file;
    readonly string? url;
    readonly HttpClient http = new() { Timeout = TimeSpan.FromSeconds(5) };
    readonly List<string> pending = new();
    readonly object gate = new();
    readonly Timer? timer;

    public Reporter(string? filePath, string? url)
    {
        if (filePath != null) file = new StreamWriter(filePath, append: false, Encoding.UTF8) { AutoFlush = true };
        this.url = url;
        if (url != null) timer = new Timer(_ => Flush(), null, 1000, 1000);
    }

    public void Line(string text)
    {
        lock (gate)
        {
            try { Console.WriteLine(text); } catch (IOException) { }
            file?.WriteLine(text);
            if (url != null) pending.Add(text);
        }
    }

    public void Flush()
    {
        string body;
        lock (gate)
        {
            if (pending.Count == 0) return;
            body = string.Join("\n", pending) + "\n";
            pending.Clear();
        }
        try { http.PostAsync(url, new StringContent(body, Encoding.UTF8, "text/plain")).Wait(4000); }
        catch (Exception) { /* the report server is optional */ }
    }

    public void Dispose()
    {
        timer?.Dispose();
        Flush();
        file?.Dispose();
    }
}
