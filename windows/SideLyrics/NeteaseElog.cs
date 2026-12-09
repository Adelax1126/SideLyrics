using System.Globalization;
using System.Text.RegularExpressions;

namespace SideLyrics;

/// NetEase Cloud Music's position, read from its own event log.
///
/// The Windows client (3.x) publishes an SMTC session with the title and the play state only:
/// no position, no length, no seeks. It does log every playback event, with a millisecond
/// tick count, to `%LOCALAPPDATA%\NetEase\CloudMusic\cloudmusic.elog`, a text file whose bytes
/// go through a fixed substitution table. That approach, the table and the event names are
/// documented by jx70/dsh-cloudmusic-player (MIT, see THIRD_PARTY_NOTICES.md); this is an
/// independent implementation.
sealed class NeteaseElog
{
    /// What the log says about the current song.
    public sealed record State(string SongId, string Name, double Duration, double Position, double At, bool Playing);

    public State? Current { get; private set; }
    /// The last lines that changed the state, for the diagnostics.
    public event Action<string, State?>? Event;

    readonly string path;
    long offset = -1;
    readonly List<byte> partial = new();

    static readonly byte[] Decode = BuildTable();
    static readonly byte EncodedNewline = (byte)Array.IndexOf(Decode, (byte)'\n');

    public NeteaseElog(string? path = null)
    {
        this.path = path ?? Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                                         "NetEase", "CloudMusic", "cloudmusic.elog");
    }

    public bool Exists => File.Exists(path);

    static byte[] BuildTable()
    {
        var table = new byte[256];
        for (int b = 0; b < 256; b++)
        {
            int high = b >> 4, low = b & 0x0f;
            int hex = (high ^ ((low + 8) % 16)) % 16;
            table[b] = (byte)((hex * 16 + (b >> 6) * 4 + (~high & 3)) & 0xff);
        }
        return table;
    }

    public static string DecodeBytes(ReadOnlySpan<byte> bytes)
    {
        var plain = new byte[bytes.Length];
        for (int i = 0; i < bytes.Length; i++) plain[i] = Decode[bytes[i]];
        return Encoding.UTF8.GetString(plain);
    }

    /// Reads what was appended since the last call (on the first call, the recent past) and
    /// updates `Current`. Returns whether the state changed.
    public bool Poll()
    {
        FileStream stream;
        try { stream = new FileStream(path, FileMode.Open, FileAccess.Read, FileShare.ReadWrite | FileShare.Delete); }
        catch (Exception) { return false; }
        using (stream)
        {
            long length = stream.Length;
            if (offset > length) { offset = -1; partial.Clear(); }  // rotated
            if (offset == length) return false;
            bool initial = offset < 0;
            // Start-up: the last few MB hold the current song's events.
            long from = initial ? Math.Max(0, length - 4 * 1024 * 1024) : offset;
            stream.Seek(from, SeekOrigin.Begin);
            var bytes = new byte[length - from];
            int read = 0;
            while (read < bytes.Length) { int n = stream.Read(bytes, read, bytes.Length - read); if (n <= 0) break; read += n; }
            offset = from + read;

            var lines = new List<string>();
            int start = 0;
            if (initial && from > 0)
            {
                // Skip the line cut by the start of the window.
                start = Array.IndexOf(bytes, EncodedNewline, 0, read) + 1;
                if (start <= 0) return false;
            }
            for (int i = start; i < read; i++)
            {
                if (bytes[i] != EncodedNewline) continue;
                partial.AddRange(new ArraySegment<byte>(bytes, start, i - start));
                lines.Add(DecodeBytes(partial.ToArray()));
                partial.Clear();
                start = i + 1;
            }
            partial.AddRange(new ArraySegment<byte>(bytes, start, read - start));

            var before = Current;
            double now = Clock.Now;
            long ticks = Environment.TickCount64;
            foreach (var line in lines) Apply(line, now, ticks);
            return !Equals(before, Current);
        }
    }

    // [16364:1792:1107/214204:19629515:INFO:app.cpp(1231)] [2026-11-07 21:42:04] 【playing】,...
    static readonly Regex Header = new(@"^\[\d+:\d+:\d{4}/\d{6}:(\d+):\w+:[^\]]*\]\s*(?:\[(\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)\])?(.*)$", RegexOptions.Compiled);
    static readonly Regex TrackId = new(@"""id""\s*:\s*""?(\d+)", RegexOptions.Compiled);
    static readonly Regex TrackName = new(@"""name""\s*:\s*""((?:[^""\\]|\\.)*)""", RegexOptions.Compiled);
    static readonly Regex TrackDuration = new(@"""duration""\s*:\s*""?(\d+)", RegexOptions.Compiled);
    static readonly Regex LoadedId = new(@"""songId""\s*:\s*""?(\d+)", RegexOptions.Compiled);
    static readonly Regex LoadedDuration = new(@"""songDuration""\s*:\s*""?(\d+)", RegexOptions.Compiled);
    static readonly Regex PlayState = new(@"""native播放state""\s*,\s*(\d)", RegexOptions.Compiled);
    static readonly Regex Seek = new(@"""setPlayingPosition""\s*,\s*""?([\d.]+)", RegexOptions.Compiled);

    /// When a line was logged: its tick count (ms since boot) put on our clock; the wall-clock
    /// field, which has whole seconds only, when the two disagree (sleep, clock changes).
    static double EventTime(Match header, double now, long ticks)
    {
        double byTicks = now - (ticks - long.Parse(header.Groups[1].Value, CultureInfo.InvariantCulture)) / 1000.0;
        if (header.Groups[2].Success &&
            DateTime.TryParseExact(header.Groups[2].Value, "yyyy-MM-dd HH:mm:ss", CultureInfo.InvariantCulture,
                                   DateTimeStyles.AssumeLocal, out var wall))
        {
            double byWall = new DateTimeOffset(wall).ToUnixTimeMilliseconds() / 1000.0;
            if (Math.Abs(byWall + 0.5 - byTicks) > 5) return byWall;
        }
        return byTicks;
    }

    double PositionAt(double time) => Current is not State s ? 0
        : Math.Clamp(s.Position + (s.Playing ? time - s.At : 0), 0, s.Duration > 0 ? s.Duration : double.MaxValue);

    void Apply(string line, double now, long ticks)
    {
        var header = Header.Match(line);
        if (!header.Success) return;
        var body = header.Groups[3].Value;
        double at = EventTime(header, now, ticks);
        var before = Current;

        if (body.Contains("\"playOneTrackInPlayingList\"") || body.Contains("\"checkPlayPrivilege\""))
        {
            int json = body.IndexOf('{');
            if (json < 0) return;
            var text = body[json..];
            var id = TrackId.Match(text);
            if (!id.Success) return;
            // The two arrive back to back for the same song.
            if (Current is State s && s.SongId == id.Groups[1].Value && at - s.At < 1.5 && s.Position == 0) return;
            var name = TrackName.Match(text);
            var duration = TrackDuration.Match(text);
            // Chosen, not yet playing: it starts when its audio has loaded.
            Current = new State(id.Groups[1].Value, name.Success ? Regex.Unescape(name.Groups[1].Value) : "",
                                duration.Success ? double.Parse(duration.Groups[1].Value, CultureInfo.InvariantCulture) / 1000 : 0,
                                0, at, false);
        }
        else if (body.Contains("native播放资源load完成"))
        {
            var id = LoadedId.Match(body);
            var duration = LoadedDuration.Match(body);
            string songId = id.Success ? id.Groups[1].Value : Current?.SongId ?? "";
            string name = Current?.SongId == songId ? Current.Name : "";
            double length = Current?.Duration ?? 0;
            if (duration.Success)
            {
                length = double.Parse(duration.Groups[1].Value, CultureInfo.InvariantCulture);
                if (length > 36000) length /= 1000;  // logged in ms
            }
            Current = new State(songId, name, length, 0, at, true);
        }
        else if (PlayState.Match(body) is { Success: true } state && Current is State playing)
        {
            Current = playing with { Position = PositionAt(at), At = at, Playing = state.Groups[1].Value == "1" };
        }
        else if (Seek.Match(body) is { Success: true } seek && Current is State seeking)
        {
            Current = seeking with { Position = double.Parse(seek.Groups[1].Value, CultureInfo.InvariantCulture), At = at };
        }
        else if (body.Contains("\"onPlayEnd handle reason\"") && body.Contains("\"reason\":\"end\"") && Current is State ended)
        {
            // Only a song that played out; "reason":"call" is the previous song being cut off
            // by a skip, logged after the next song was already announced.
            Current = ended with { Position = ended.Duration, At = at, Playing = false };
        }
        else if (body.Contains("exitApp"))
        {
            Current = null;
        }
        if (!Equals(before, Current)) Event?.Invoke(body, Current);
    }
}
