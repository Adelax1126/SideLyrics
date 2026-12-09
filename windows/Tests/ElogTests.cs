using System.Globalization;

namespace SideLyrics;

/// Feeds NetEase event-log lines, in the shapes logged by NetEase Cloud Music 3.x on Windows,
/// through `NeteaseElog` and checks the state it arrives at. Lines are encoded with the
/// inverse of the log's byte table, so the file path is the same as in the app.
static class ElogTests
{
    static readonly byte[] Encode = BuildEncode();

    static byte[] BuildEncode()
    {
        var table = new byte[256];
        var decode = typeof(NeteaseElog).GetField("Decode", System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Static)!
                                        .GetValue(null) as byte[];
        for (int b = 0; b < 256; b++) table[decode![b]] = (byte)b;
        return table;
    }

    static long ticks = Environment.TickCount64 - 600_000;

    static string Line(string body, double secondsLater)
    {
        long t = ticks + (long)(secondsLater * 1000);
        return $"[16364:1792:1209/095400:{t}:INFO:app.cpp(1231)] {body}\n";
    }

    public static int Run()
    {
        var path = Path.Combine(Path.GetTempPath(), $"elog-test-{Environment.ProcessId}.elog");
        var lines = new[]
        {
            Line("【playing】,\"playOneTrackInPlayingList\",{\"id\":\"111\",\"displayOrder\":2,\"track\":{\"name\":\"示例歌曲\",\"id\":111,\"duration\":200000}}", 0),
            Line("【playing】,\"onPlayEnd handle reason\",{\"reason\":\"call\",\"code\":-1,\"playedTime\":0}", 0.8),
            Line("【playing】,\"native播放资源load完成，开始播放\",{\"bitrate\":320,\"songId\":\"111\",\"songDuration\":\"200000\"}", 1.0),
            Line("【playing】,\"native播放state\",1,\"111_ABCDEF\"", 1.2),
            Line("【playing】,\"setPlayingPosition\",120.5", 11.0),
            Line("【playing】,\"native播放state\",2,\"111_ABCDEF\"", 21.0),
        };
        File.WriteAllBytes(path, lines.SelectMany(l => Encoding.UTF8.GetBytes(l).Select(b => Encode[b])).ToArray());
        var elog = new NeteaseElog(path);
        elog.Poll();
        File.Delete(path);
        var s = elog.Current;
        bool ok = s != null && s.SongId == "111" && s.Name == "示例歌曲" && Math.Abs(s.Duration - 200) < 0.01
                  && !s.Playing && Math.Abs(s.Position - 130.5) < 0.01;
        Console.WriteLine(ok ? "elog: ok" : $"elog: FAILED, got {s}");
        return ok ? 0 : 1;
    }
}
