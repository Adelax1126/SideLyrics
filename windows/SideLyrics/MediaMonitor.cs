using System.Windows.Threading;
using Windows.Media.Control;

namespace SideLyrics;

/// What one SMTC session reports at one moment.
sealed record SessionSnapshot(
    string AppId, Player Player, string Title, string Artist, string Album, bool Playing, double Rate,
    double Position, double Duration, double Updated, bool Current, GlobalSystemMediaTransportControlsSession Session);

/// Follows the supported players through the System Media Transport Controls (SMTC).
///
/// Every session is polled on a background thread (the change events are not delivered
/// reliably for every app) and the result applied on the UI thread. Among the supported
/// players the one that is playing is followed; if several play at once, the one Windows
/// itself treats as current; if none plays, the one followed before.
sealed class MediaMonitor
{
    public Track? Track => follower.Track;
    public bool IsPlaying => follower.IsPlaying;
    public double Position => follower.Clock.Position(Clock.Now);
    public event Action? Changed;

    readonly Follower follower = new();
    readonly NeteaseElog elog = new();
    readonly Dispatcher dispatcher;
    readonly Dictionary<string, double> startedPlaying = new();
    readonly Dictionary<GlobalSystemMediaTransportControlsSession, (string Title, string Artist, string Album, double FetchedAt)> media = new();
    readonly HashSet<GlobalSystemMediaTransportControlsSession> dirtyMedia = new();
    GlobalSystemMediaTransportControlsSession? followedSession;
    CancellationTokenSource? cancel;

    public MediaMonitor(Dispatcher dispatcher) => this.dispatcher = dispatcher;

    public void Start()
    {
        cancel = new CancellationTokenSource();
        var token = cancel.Token;
        Task.Run(async () =>
        {
            GlobalSystemMediaTransportControlsSessionManager? manager = null;
            while (!token.IsCancellationRequested)
            {
                try
                {
                    manager ??= await GlobalSystemMediaTransportControlsSessionManager.RequestAsync();
                    var snapshots = await Poll(manager);
                    var now = Clock.Now;
                    await dispatcher.InvokeAsync(() => Apply(snapshots, now));
                }
                catch (Exception e)
                {
                    Log.Write($"SMTC poll failed: {e.Message}");
                    manager = null;
                    await Task.Delay(2000, token).ContinueWith(_ => { });
                }
                await Task.Delay(50, token).ContinueWith(_ => { });
            }
        }, token);
    }

    public void Stop() => cancel?.Cancel();

    /// `toggle`, `next` or `prev`, addressed to the player being followed.
    public async void Send(string command)
    {
        if (followedSession is not { } session) return;
        try
        {
            _ = command switch
            {
                "next" => await session.TrySkipNextAsync(),
                "prev" => await session.TrySkipPreviousAsync(),
                _ => await session.TryTogglePlayPauseAsync(),
            };
        }
        catch (Exception e) { Log.Write($"command {command} failed: {e.Message}"); }
    }

    /// NetEase's event log, when it describes the song with this title.
    NeteaseElog.State? ElogState(string title)
    {
        if (elog.Current is not { } state) return null;
        return state.Name.Length == 0 || state.Name.MatchKey() == title.MatchKey() ? state : null;
    }

    async Task<List<SessionSnapshot>> Poll(GlobalSystemMediaTransportControlsSessionManager manager)
    {
        if (elog.Poll()) Log.Write($"NetEase log: {elog.Current}");
        var current = manager.GetCurrentSession()?.SourceAppUserModelId;
        var result = new List<SessionSnapshot>();
        var now = Clock.Now;
        var seen = new HashSet<GlobalSystemMediaTransportControlsSession>();
        foreach (var session in manager.GetSessions())
        {
            var appId = session.SourceAppUserModelId ?? "";
            if (Players.ForAppId(appId) is not Player player) continue;
            seen.Add(session);
            bool dirty;
            lock (dirtyMedia) dirty = dirtyMedia.Remove(session);
            if (!media.TryGetValue(session, out var info) || dirty || now - info.FetchedAt > 1)
            {
                if (!media.ContainsKey(session))
                    session.MediaPropertiesChanged += (_, _) => { lock (dirtyMedia) dirtyMedia.Add(session); };
                var properties = await session.TryGetMediaPropertiesAsync();
                info = (properties?.Title ?? "", properties?.Artist ?? "", properties?.AlbumTitle ?? "", now);
                media[session] = info;
            }
            if (info.Title.Length == 0) continue;
            var playback = session.GetPlaybackInfo();
            var timeline = session.GetTimelineProperties();
            bool playing = playback.PlaybackStatus == GlobalSystemMediaTransportControlsSessionPlaybackStatus.Playing;
            double position = timeline.Position.TotalSeconds, duration = (timeline.EndTime - timeline.StartTime).TotalSeconds;
            double updated = timeline.LastUpdatedTime.ToUnixTimeMilliseconds() / 1000.0;
            // NetEase Cloud Music publishes an empty timeline (0 / 0, updated in 1970).
            if (duration <= 0 && timeline.LastUpdatedTime.Year < 2000) position = updated = double.NaN;
            if (player == Player.Netease && double.IsNaN(position) && ElogState(info.Title) is { } log)
            {
                // Its event log knows the position (and whether the song has started yet).
                (position, updated, duration, playing) = (log.Position, log.At, log.Duration, log.Playing);
            }
            result.Add(new SessionSnapshot(appId, player, info.Title, info.Artist, info.Album, playing, playback.PlaybackRate ?? 1,
                                           position, duration, updated, appId == current, session));
        }
        foreach (var gone in media.Keys.Where(s => !seen.Contains(s)).ToList()) media.Remove(gone);
        return result;
    }

    void Apply(List<SessionSnapshot> sessions, double now)
    {
        foreach (var player in Enum.GetValues<Player>())
        {
            var key = player.ToString();
            if (sessions.Any(s => s.Player == player && s.Playing)) startedPlaying.TryAdd(key, now);
            else startedPlaying.Remove(key);
        }
        var session = Followed(sessions);
        followedSession = session?.Session;
        var snapshot = session == null ? null : new Snapshot(session.Player, session.Title, session.Artist, session.Album,
                                                             session.Playing, session.Position, session.Duration, session.Updated);
        if (follower.Apply(snapshot, now)) Changed?.Invoke();
    }

    SessionSnapshot? Followed(List<SessionSnapshot> sessions)
    {
        var playing = sessions.Where(s => s.Playing).ToList();
        if (playing.Count == 1) return playing[0];
        if (playing.Count > 1)
            return playing.FirstOrDefault(s => s.Current)
                   ?? playing.OrderByDescending(s => startedPlaying.GetValueOrDefault(s.Player.ToString())).First();
        // Nothing is playing: stay with the player we were following.
        return sessions.FirstOrDefault(s => s.Player == Track?.Player) ?? sessions.FirstOrDefault(s => s.Current) ?? sessions.FirstOrDefault();
    }
}

