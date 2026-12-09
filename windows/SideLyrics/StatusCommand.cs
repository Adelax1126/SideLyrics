using System.Diagnostics;
using Windows.Media.Control;

namespace SideLyrics;

/// `SideLyrics --status [seconds] [--report URL]`: prints every SMTC (System Media Transport
/// Controls) session and every change in what it reports, to learn how each player publishes
/// its position. For each new timeline report it also prints `Δ`, the difference from where
/// the previous report, run forward at the playback rate, says the song should be: a player
/// that reports exactly keeps Δ near 0; one that truncates or lags shows it there.
static class StatusCommand
{
    sealed class State
    {
        public string Media = "";
        public string Playback = "";
        public string Timeline = "";
        public double? Position;          // seconds, as reported
        public DateTimeOffset Updated;     // LastUpdatedTime of that report
        public bool Playing;
        public double Rate = 1;
        public DateTime SeenAt;            // when we noticed the report
    }

    public static int Run(string[] args)
    {
        double seconds = 180;
        string? url = null;
        for (int i = 1; i < args.Length; i++)
        {
            if (args[i] == "--report" && i + 1 < args.Length) url = args[++i];
            else if (double.TryParse(args[i], out var s)) seconds = s;
        }
        using var report = new Reporter("SideLyrics-status.txt", url);
        try { RunAsync(report, TimeSpan.FromSeconds(seconds)).GetAwaiter().GetResult(); }
        catch (Exception e) { report.Line("ERROR " + e); }
        return 0;
    }

    static string Now() => DateTime.Now.ToString("HH:mm:ss.fff");
    static string Clock(DateTimeOffset t) => t.ToLocalTime().ToString("HH:mm:ss.fff");

    static async Task RunAsync(Reporter report, TimeSpan length)
    {
        report.Line($"# SideLyrics --status  {DateTime.Now:yyyy-MM-dd HH:mm:ss}  OS {Environment.OSVersion.Version}  " +
                    $"process {System.Runtime.InteropServices.RuntimeInformation.ProcessArchitecture}  " +
                    $"OS arch {System.Runtime.InteropServices.RuntimeInformation.OSArchitecture}");
        foreach (var p in Process.GetProcesses().Where(p => p.ProcessName.Contains("music", StringComparison.OrdinalIgnoreCase)
                                                            || p.ProcessName.Contains("QQ", StringComparison.OrdinalIgnoreCase)))
        {
            string path = "";
            try { path = p.MainModule?.FileName ?? ""; } catch (Exception) { }
            report.Line($"# process {p.ProcessName} pid={p.Id} {path}");
        }

        foreach (var path in new NeteaseLocalQueue().Paths)
            report.Line($"# NetEase queue file {(File.Exists(path) ? $"exists ({new FileInfo(path).Length} bytes)" : "missing")}: {path}");

        var manager = await GlobalSystemMediaTransportControlsSessionManager.RequestAsync();
        var states = new Dictionary<string, State>();
        var hooked = new HashSet<GlobalSystemMediaTransportControlsSession>();
        string lastCurrent = "";
        manager.SessionsChanged += (_, _) => report.Line($"{Now()} event SessionsChanged");
        manager.CurrentSessionChanged += (_, _) => report.Line($"{Now()} event CurrentSessionChanged");

        var stop = DateTime.Now + length;
        var lastHeartbeat = DateTime.MinValue;
        var lastMedia = DateTime.MinValue;
        while (DateTime.Now < stop)
        {
            var sessions = manager.GetSessions();
            var current = manager.GetCurrentSession()?.SourceAppUserModelId ?? "(none)";
            if (current != lastCurrent) { report.Line($"{Now()} current session: {current}"); lastCurrent = current; }

            bool refreshMedia = DateTime.Now - lastMedia > TimeSpan.FromMilliseconds(500);
            if (refreshMedia) lastMedia = DateTime.Now;
            foreach (var session in sessions)
            {
                var id = session.SourceAppUserModelId;
                if (!states.TryGetValue(id, out var state))
                {
                    states[id] = state = new State();
                    report.Line($"{Now()} [{id}] session appeared");
                }
                if (hooked.Add(session))
                {
                    session.TimelinePropertiesChanged += (_, _) => report.Line($"{Now()} [{id}] event TimelinePropertiesChanged");
                    session.PlaybackInfoChanged += (_, _) => report.Line($"{Now()} [{id}] event PlaybackInfoChanged");
                    session.MediaPropertiesChanged += (_, _) => report.Line($"{Now()} [{id}] event MediaPropertiesChanged");
                }

                if (refreshMedia)
                {
                    try
                    {
                        var media = await session.TryGetMediaPropertiesAsync();
                        var text = $"title=\"{media.Title}\" artist=\"{media.Artist}\" album=\"{media.AlbumTitle}\" " +
                                   $"albumArtist=\"{media.AlbumArtist}\" track={media.TrackNumber} type={media.PlaybackType}";
                        if (text != state.Media) { report.Line($"{Now()} [{id}] media {text}"); state.Media = text; }
                    }
                    catch (Exception e) { report.Line($"{Now()} [{id}] media error {e.Message}"); }
                }

                var playback = session.GetPlaybackInfo();
                var playbackText = $"status={playback.PlaybackStatus} rate={playback.PlaybackRate?.ToString() ?? "null"} " +
                                   $"type={playback.PlaybackType?.ToString() ?? "null"} " +
                                   $"canSeek={playback.Controls.IsPlaybackPositionEnabled} canNext={playback.Controls.IsNextEnabled}";
                if (playbackText != state.Playback)
                {
                    report.Line($"{Now()} [{id}] playback {playbackText}");
                    state.Playback = playbackText;
                    state.Playing = playback.PlaybackStatus == GlobalSystemMediaTransportControlsSessionPlaybackStatus.Playing;
                    state.Rate = playback.PlaybackRate ?? 1;
                }

                var timeline = session.GetTimelineProperties();
                var timelineText = $"pos={timeline.Position.TotalSeconds:0.000} start={timeline.StartTime.TotalSeconds:0.###} " +
                                   $"end={timeline.EndTime.TotalSeconds:0.000} minSeek={timeline.MinSeekTime.TotalSeconds:0.###} " +
                                   $"maxSeek={timeline.MaxSeekTime.TotalSeconds:0.###} updated={Clock(timeline.LastUpdatedTime)}";
                if (timelineText != state.Timeline)
                {
                    var position = timeline.Position.TotalSeconds;
                    var seenAt = DateTime.Now;
                    var delay = (seenAt - timeline.LastUpdatedTime.LocalDateTime).TotalSeconds;
                    string delta = "";
                    if (state.Position is double previous && state.Playing)
                    {
                        var expected = previous + (timeline.LastUpdatedTime - state.Updated).TotalSeconds * state.Rate;
                        delta = $"  Δ={position - expected:+0.000;-0.000}";
                    }
                    report.Line($"{Now()} [{id}] timeline {timelineText} (seen {delay:0.000}s after){delta}");
                    state.Timeline = timelineText;
                    state.Position = position;
                    state.Updated = timeline.LastUpdatedTime;
                    state.SeenAt = seenAt;
                }
            }

            if (DateTime.Now - lastHeartbeat > TimeSpan.FromSeconds(5))
            {
                lastHeartbeat = DateTime.Now;
                foreach (var (id, state) in states)
                {
                    if (state.Position is not double position) continue;
                    var run = state.Playing ? (DateTimeOffset.Now - state.Updated).TotalSeconds * state.Rate : 0;
                    report.Line($"{Now()} [{id}] heartbeat playing={state.Playing} extrapolated={position + run:0.000}");
                }
            }
            await Task.Delay(40);
        }
        report.Line($"{Now()} done");
    }
}
