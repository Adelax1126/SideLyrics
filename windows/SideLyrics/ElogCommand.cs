namespace SideLyrics;

/// `SideLyrics --elog [seconds] [--report URL]`: follows NetEase Cloud Music's event log
/// (see `NeteaseElog`) and prints each playback event with the state it leads to.
static class ElogCommand
{
    public static int Run(string[] args)
    {
        double seconds = 120;
        string? url = null;
        for (int i = 1; i < args.Length; i++)
        {
            if (args[i] == "--report" && i + 1 < args.Length) url = args[++i];
            else if (double.TryParse(args[i], out var s)) seconds = s;
        }
        using var report = new Reporter("SideLyrics-elog.txt", url);
        var elog = new NeteaseElog();
        report.Line($"# SideLyrics --elog  {DateTime.Now:yyyy-MM-dd HH:mm:ss}  log exists: {elog.Exists}");
        bool initial = true;
        elog.Event += (body, state) =>
        {
            var text = body.Length > 260 ? body[..260] + "…" : body;
            report.Line($"{(initial ? "(past)" : DateTime.Now.ToString("HH:mm:ss.fff"))} {text}");
            report.Line($"        -> {Describe(state)}");
        };
        elog.Poll();
        initial = false;
        report.Line($"{DateTime.Now:HH:mm:ss.fff} --- live; state now {Describe(elog.Current)}");
        var stop = DateTime.Now.AddSeconds(seconds);
        var lastBeat = DateTime.Now;
        while (DateTime.Now < stop)
        {
            elog.Poll();
            if (DateTime.Now - lastBeat > TimeSpan.FromSeconds(5))
            {
                lastBeat = DateTime.Now;
                report.Line($"{DateTime.Now:HH:mm:ss.fff} heartbeat {Describe(elog.Current)}");
            }
            Thread.Sleep(50);
        }
        report.Line($"{DateTime.Now:HH:mm:ss.fff} done");
        return 0;
    }

    static string Describe(NeteaseElog.State? s)
    {
        if (s == null) return "(no song)";
        double now = Clock.Now;
        double position = s.Position + (s.Playing ? now - s.At : 0);
        return $"song {s.SongId} \"{s.Name}\" {s.Duration:0.0}s {(s.Playing ? "playing" : "paused")} " +
               $"pos {s.Position:0.000} at {DateTimeOffset.FromUnixTimeMilliseconds((long)(s.At * 1000)).ToLocalTime():HH:mm:ss.fff} → now {position:0.000}";
    }
}
