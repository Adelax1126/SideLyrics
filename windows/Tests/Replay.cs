using System.Globalization;
using System.Text.RegularExpressions;

namespace SideLyrics;

/// Replays a recorded `SideLyrics --status` run through the follower and clock, and checks the
/// clock against what the player reported next: before each report is applied, where did the
/// clock think the song was at the moment the report describes?
static class Replay
{
    static readonly Regex Line = new(@"^(\d\d:\d\d:\d\d\.\d+) \[(\S+)\] (\w+) (.*)$");
    static readonly Regex Timeline = new(@"pos=([\d.]+) .*end=([\d.]+) .*updated=(\S+)");
    static readonly Regex Media = new("title=\"(.*?)\" artist=\"(.*?)\" album=\"(.*?)\"");

    static double Seconds(string clock) => TimeSpan.ParseExact(clock, @"hh\:mm\:ss\.fff", CultureInfo.InvariantCulture).TotalSeconds;

    public static int Run(string path, bool verbose)
    {
        var follower = new Follower();
        string title = "", artist = "", album = "", status = "";
        double position = 0, end = 0, updated = 0;
        bool haveTimeline = false;
        var steady = new List<double>();
        var naive = new List<double>();
        double? lastPos = null, lastUpd = null;
        double playingSince = double.NaN;
        foreach (var raw in File.ReadLines(path))
        {
            var m = Line.Match(raw);
            if (!m.Success) continue;
            double now = Seconds(m.Groups[1].Value);
            string kind = m.Groups[3].Value, rest = m.Groups[4].Value;
            if (Players.ForAppId(m.Groups[2].Value) is not Player player) continue;
            bool report = false;
            if (kind == "media" && Media.Match(rest) is { Success: true } mm)
                (title, artist, album) = (mm.Groups[1].Value, mm.Groups[2].Value, mm.Groups[3].Value);
            else if (kind == "playback")
                status = Regex.Match(rest, @"status=(\w+)").Groups[1].Value;
            else if (kind == "timeline" && Timeline.Match(rest) is { Success: true } t)
            {
                position = double.Parse(t.Groups[1].Value, CultureInfo.InvariantCulture);
                end = double.Parse(t.Groups[2].Value, CultureInfo.InvariantCulture);
                updated = Seconds(t.Groups[3].Value);
                haveTimeline = report = true;
            }
            else continue;
            if (title.Length == 0 || !haveTimeline) continue;
            bool playing = status == "Playing";
            if (playing && double.IsNaN(playingSince)) playingSince = now;
            if (!playing) playingSince = double.NaN;

            if (report && playing && now - playingSince > 1.5 && follower.IsPlaying && follower.Track?.Title == title && follower.Track.Duration > 0)
            {
                double predicted = follower.Clock.Position(updated);
                double error = predicted - position;
                if (Math.Abs(error) < 1) steady.Add(error);
                if (lastPos is double lp && lastUpd is double lu && Math.Abs(lp + (updated - lu) - position) < 1)
                    naive.Add(lp + (updated - lu) - position);
                if (verbose || Math.Abs(error) > 0.08)
                    Console.WriteLine($"{m.Groups[1].Value} report {position:0.000}  clock {predicted:0.000}  error {error:+0.000;-0.000}");
            }
            if (report) { lastPos = position; lastUpd = updated; }
            var before = follower.Clock.Position(now);
            follower.Apply(new Snapshot(player, title, artist, album, playing, position, end, updated), now);
            var after = follower.Clock.Position(now);
            if (kind != "timeline" || Math.Abs(after - before) > 0.5 || !playing)
                Console.WriteLine($"{m.Groups[1].Value} {kind,-8} {status,-8} clock {before:0.000} -> {after:0.000}  track \"{follower.Track?.Title}\" {follower.Track?.Duration:0.00}s"
                                  + (report ? $"  (report {position:0.000})" : ""));
        }
        void Stats(string name, List<double> e) => Console.WriteLine(
            $"{name}: n={e.Count} mean={e.Average():+0.000;-0.000} rms={Math.Sqrt(e.Average(x => x * x)):0.000} max|e|={e.Max(Math.Abs):0.000}");
        Stats("clock vs next report", steady);
        Stats("raw last report vs next report", naive);
        return 0;
    }
}
