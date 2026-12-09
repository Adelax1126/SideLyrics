namespace SideLyrics;

/// How a player's SMTC reports relate to what is heard, measured per player (see the README).
readonly record struct PlayerTiming(double PauseFade, double StartLag, double ResumeLag)
{
    /// QQ Music for Windows (the x86 build in Program Files (x86), on Windows 11 ARM), from
    /// `--status` runs:
    /// - Playing: a report every ~0.32 s, millisecond positions, `LastUpdatedTime` the moment
    ///   of the report; jitter around a straight line ~0.03 s (sd). Now and then the previous
    ///   position is sent again with a newer time (then the next one is back on the line).
    /// - Pause: the position it settles on is the one at the "Paused" signal plus ~1 s (0.93 to
    ///   1.02 s in four pauses), and playback resumes from there: the playhead runs on through a 1 s fade-out.
    ///   Before settling it may send one report short of the end of the fade; that is ignored.
    /// - Resume: the first moving report says the playhead started ~0.06 s after the signal.
    /// - Next track: "Stopped", "Changing", the new title (timeline still the old song's), then
    ///   "Playing" with the old position, and only ~1.1 s later the new song's position and
    ///   length; the new song started ~0.05 s after the "Playing" report.
    public static readonly PlayerTiming QQMusic = new(PauseFade: 1.0, StartLag: 0.05, ResumeLag: 0.06);

    /// NetEase Cloud Music for Windows publishes no timeline through SMTC; its position comes
    /// from its event log (`NeteaseElog`), whose events carry their own time.
    public static readonly PlayerTiming Netease = new(PauseFade: 0, StartLag: 0, ResumeLag: 0);

    public static PlayerTiming For(Player player) => player == Player.QQMusic ? QQMusic : Netease;
}

/// Tracks the playback position between the reports a player publishes through SMTC.
///
/// position(t) = anchor + (t - baseTime) while running. Reports are read in the player's own
/// time (`LastUpdatedTime`, on the same clock as ours), and a report close to where the clock
/// already is only nudges it, which smooths the players' jitter out of the karaoke fill.
sealed class PlaybackClock
{
    /// One timeline report: position (s), when the player says it was true (Unix s).
    public readonly record struct Report(double Position, double Updated);

    double anchor;
    double baseTime;
    bool playing;
    /// While paused, the playhead still runs until this time (a player's fade-out).
    double runsUntil = double.NegativeInfinity;
    double duration;
    Report? last;
    /// The fade-out after a pause, from the position at the signal to where it should settle.
    double fadeFrom = double.NaN, fadeTo = double.NaN;
    double lastAppliedPosition = double.NaN;

    /// Share of the difference between a report and the clock taken per report while the two
    /// agree within `NudgeLimit`; anything further off is a jump (seek) and taken whole.
    const double NudgeShare = 0.35;
    const double NudgeLimit = 0.25;
    /// Reports older than this while playing are stale.
    const double StaleAge = 2;

    /// Position of the last report taken (NaN before any), for spotting it repeated later.
    public double LastReportedPosition => last?.Position ?? double.NaN;

    /// Whether the last update moved the clock (a report, a seek), for redrawing while paused.
    public bool Moved { get; private set; }

    public double Position(double now)
    {
        double end = playing ? now : Math.Min(now, runsUntil);
        double position = anchor + Math.Max(end - baseTime, 0);
        if (!playing && end < baseTime) position = anchor;
        return duration > 0 ? Math.Clamp(position, 0, duration + 1) : Math.Max(position, 0);
    }

    bool Running(double now) => playing || now < runsUntil;

    /// - Parameter report: null when there is none for this track yet (or only a stale one).
    /// - Parameter signal: when the player says its state last changed, if it says so.
    /// - Parameter newTrack: the followed song changed; the clock restarts at 0.
    public void Update(Report? report, bool isPlaying, double duration, double now, bool newTrack, PlayerTiming timing,
                       double? signal = null)
    {
        Moved = false;
        this.duration = duration;
        bool started = isPlaying && !playing;
        bool stopped = !isPlaying && playing;

        if (newTrack)
        {
            Moved = true;
            last = report;
            lastAppliedPosition = double.NaN;
            runsUntil = double.NegativeInfinity;
            fadeFrom = fadeTo = double.NaN;
            anchor = 0;
            // The song starts a moment after the player says it plays.
            baseTime = (isPlaying ? Recent(signal, now) : now) + timing.StartLag;
            playing = isPlaying;
            // A fresh report (we launched mid-song) says where it is.
            if (report is Report fresh) Apply(fresh, isPlaying, now, wholeJump: true, lag: 0);
            return;
        }

        if (stopped)
        {
            // Keep running through the player's fade-out; its settled report arrives later.
            anchor = Position(now);
            baseTime = now;
            runsUntil = now + timing.PauseFade;
            fadeFrom = anchor;
            fadeTo = anchor + timing.PauseFade;
            playing = false;
            Moved = true;
        }
        else if (started)
        {
            anchor = Position(now);
            baseTime = Recent(signal, now) + (double.IsNaN(lastAppliedPosition) ? timing.StartLag : timing.ResumeLag);
            runsUntil = double.NegativeInfinity;
            fadeFrom = fadeTo = double.NaN;
            playing = true;
            Moved = true;
        }

        if (report is Report r && r != last)
        {
            last = r;
            // Sent again with a newer time while moving: not a new position.
            if (Running(now) && r.Position == lastAppliedPosition && !started) return;
            // A report sent with the play signal carries the paused position: sound comes back
            // (or the song starts) a moment later.
            Apply(r, isPlaying, now, wholeJump: started, lag: started ? (double.IsNaN(lastAppliedPosition) ? timing.StartLag : timing.ResumeLag) : 0);
        }
    }

    static double Recent(double? signal, double now) => signal is double s && s <= now && now - s < 0.5 ? s : now;

    void Apply(Report r, bool isPlaying, double now, bool wholeJump, double lag)
    {
        Moved = true;
        lastAppliedPosition = r.Position;
        double at = Math.Min(r.Updated, now);
        if (!isPlaying)
        {
            // Reports between the paused position and the end of the fade-out are the player
            // catching up (QQ Music sends the position at the signal, or one even short of it);
            // the one it settles on is the truth, as is any report elsewhere (a seek).
            if (!double.IsNaN(fadeTo) && r.Position > fadeFrom - 0.5 && r.Position < fadeTo - 0.25) return;
            anchor = r.Position;
            baseTime = now;
            runsUntil = double.NegativeInfinity;
            fadeFrom = fadeTo = double.NaN;
            return;
        }
        if (isPlaying && now - at > StaleAge)
        {
            // An old report while playing (e.g. one sent before a resume): the clock knows better,
            // unless it has nothing.
            return;
        }
        // Where the clock says the song was when the player made the report.
        double predicted = anchor + Math.Max(at - baseTime, 0);
        double error = r.Position - predicted;
        double position = !wholeJump && Math.Abs(error) < NudgeLimit ? predicted + error * NudgeShare : r.Position;
        anchor = position;
        baseTime = at + lag;
    }
}

/// Wall-clock seconds, on the same scale as SMTC's LastUpdatedTime.
static class Clock
{
    public static double Now => DateTimeOffset.UtcNow.ToUnixTimeMilliseconds() / 1000.0;
}
