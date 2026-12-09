namespace SideLyrics;

/// What the followed SMTC session reports at one moment, independent of WinRT.
sealed record Snapshot(Player Player, string Title, string Artist, string Album, bool Playing,
                       double Position, double Duration, double Updated);

/// Turns successive snapshots of the followed session into the current track and a running
/// clock. Platform-independent, so recorded `--status` runs can be replayed in the tests.
sealed class Follower
{
    public Track? Track { get; private set; }
    public bool IsPlaying { get; private set; }
    public PlaybackClock Clock { get; } = new();

    /// The previous song's timeline, which players keep reporting for a moment after they
    /// announce the next song's title.
    (double Position, double Duration)? stale;

    /// Applies a snapshot (null: no supported player). Returns whether anything a viewer
    /// cares about changed: the song, its length, playing or not, or the clock jumped.
    public bool Apply(Snapshot? s, double now)
    {
        if (s == null)
        {
            bool had = Track != null;
            Track = null;
            IsPlaying = false;
            stale = null;
            Clock.Update(null, false, 0, now, false, PlayerTiming.Netease);
            return had;
        }
        var timing = PlayerTiming.For(s.Player);
        bool newSong = Track == null || !Track.SameSong(s.Title, s.Artist, s.Album, s.Player);
        // (Still the song before that when the previous title never got a timeline of its own.)
        if (newSong) stale = Track == null ? null : stale ?? (Clock.LastReportedPosition, Track.Duration);
        bool isStale = stale is var (position, duration) && s.Position == position && s.Duration == duration;
        if (!isStale) stale = null;

        // No position at all (NetEase without its log): the clock runs on play / pause alone.
        bool known = !double.IsNaN(s.Position) && !double.IsNaN(s.Updated);
        var report = isStale || !known ? (PlaybackClock.Report?)null : new PlaybackClock.Report(s.Position, s.Updated);
        var track = new Track(s.Title, s.Artist, s.Album, isStale ? 0 : Math.Max(s.Duration, 0), s.Player);
        bool changed = newSong || track != Track || s.Playing != IsPlaying;
        Track = track;
        IsPlaying = s.Playing;
        Clock.Update(report, s.Playing, track.Duration, now, newSong, timing, signal: known ? s.Updated : null);
        return changed || Clock.Moved;
    }
}
