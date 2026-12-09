using System.Text.Json.Nodes;

namespace SideLyrics;

/// Looks a track up on NetEase Cloud Music and returns its lyrics: word-level YRC when
/// available, line-level LRC otherwise. Both come from public endpoints that need no login.
sealed class NeteaseLyrics
{
    sealed record Song(long Id, double Seconds);

    readonly JsonClient client = new("https://music.163.com/");
    static readonly string[] Hosts = { "music.163.com" };
    readonly NeteaseLocalQueue queue = new();

    public async Task<Lyrics?> Fetch(Track track)
    {
        // The client's own play queue knows the exact song; searching can only guess the version.
        var song = queue.Song(track) is { } local ? new Song(local.Id, local.Seconds) : await Search(track);
        if (song == null || await LyricsFor(song.Id) is not Lyrics lyrics) return null;
        if (!IsTrialClip(track.Duration, song.Seconds)) return lyrics;
        // A trial clip is reported as a short track of its own, starting at 0.
        return lyrics.Shifted(-await TrialStart(song.Id));
    }

    /// Non-members get a 30 to 60 s clip of members-only songs.
    static bool IsTrialClip(double playing, double full) => playing > 0 && playing <= 61 && full - playing >= 15;

    async Task<Lyrics?> LyricsFor(long id)
    {
        var query = new List<(string, string)> { ("id", id.ToString()) };
        foreach (var key in new[] { "cp", "lv", "kv", "tv", "rv", "yv", "ytv", "yrv" }) query.Add((key, key == "cp" ? "false" : "0"));
        var json = await client.Get(Hosts, "/api/song/lyric/v1", query);
        if (json == null) return null;
        string? Text(string key) => json.At(key, "lyric").Str() is { Length: > 0 } s ? s : null;
        return (Text("yrc") is string yrc ? Lyrics.ParseYrc(yrc) : null) ?? (Text("lrc") is string lrc ? Lyrics.ParseLrc(lrc) : null);
    }

    /// Where in the song its trial clip starts. NetEase does not tell which clip the client was
    /// given, so this is the clip its server hands an anonymous client — in every case seen,
    /// one cut from the beginning of the song.
    async Task<double> TrialStart(long id)
    {
        var json = await client.Get(Hosts, "/api/song/enhance/player/url/v1",
                                    new[] { ("ids", $"[{id}]"), ("level", "standard"), ("encodeType", "aac") },
                                    headers: new Dictionary<string, string> { ["Cookie"] = "os=pc" });
        return json.At("data").Items().FirstOrDefault().At("freeTrialInfo", "start").Num() ?? 0;
    }

    async Task<Song?> Search(Track track)
    {
        var json = await client.Get(Hosts, "/api/search/get", new[]
        {
            ("s", $"{track.Title} {track.Artist.Replace("/", " ")}"), ("type", "1"), ("limit", "20"), ("offset", "0"),
        });
        (Song Song, int Score)? best = null;
        foreach (var item in json.At("result", "songs").Items())
        {
            if (item.At("id").Int() is not long id) continue;
            double seconds = (item.At("duration").Num() ?? 0) / 1000;
            var artists = item.At("artists").Items().Select(a => a.At("name").Str()).OfType<string>().ToList();
            var album = item.At("album", "name").Str() ?? "";
            var name = item.At("name").Str() ?? "";
            int score;
            if (IsTrialClip(track.Duration, seconds))
            {
                // The clip's length says nothing about the song, so title and artist must carry the match.
                score = track.MatchScore(name, artists, album, 0);
                if (score < 9) continue;
            }
            else
            {
                // NetEase reports the exact length of what is playing, so a different length is a
                // different recording.
                if (seconds > 0 && track.Duration > 0 && Math.Abs(seconds - track.Duration) > 3) continue;
                score = track.MatchScore(name, artists, album, seconds);
            }
            if (best == null || score > best.Value.Score) best = (new Song(id, seconds), score);
        }
        return best is { Score: > 0 } b ? b.Song : null;
    }
}

/// The play queue NetEase Cloud Music keeps on disk, read to learn the id (and the full
/// length) of the song being played. Lookups that find nothing just fall back to searching.
sealed class NeteaseLocalQueue
{
    readonly string[] paths;

    public NeteaseLocalQueue(string[]? paths = null)
    {
        var root = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
                                "NetEase", "CloudMusic", "webdata", "file");
        // `playingList` is the ordinary queue, `fmPlay` the private radio's.
        this.paths = paths ?? new[] { Path.Combine(root, "playingList"), Path.Combine(root, "fmPlay") };
    }

    public IReadOnlyList<string> Paths => paths;

    public (long Id, double Seconds)? Song(Track track)
    {
        string title = track.Title.MatchKey(), artist = track.Artist.MatchKey(), album = track.Album.MatchKey();
        (long Id, double Seconds, int Score)? best = null;
        foreach (var path in paths)
        {
            JsonNode? json;
            try { json = File.Exists(path) ? JsonNode.Parse(File.ReadAllText(path)) : null; }
            catch (Exception) { continue; }
            foreach (var entry in (json.At("list") ?? json.At("queue")).Items())
            {
                // Queue entries wrap the song in "track"; radio entries are the song itself.
                var song = entry.At("track") ?? entry;
                if (song.At("id").Int() is not long id || song.At("name").Str()?.MatchKey() != title) continue;
                var artists = song.At("artists").Items().Select(a => a.At("name").Str()?.MatchKey()).OfType<string>().ToList();
                if (artist.Length > 0 && !artists.Any(a => a.Length > 0 && artist.Contains(a, StringComparison.Ordinal))) continue;
                double seconds = (song.At("duration").Num() ?? 0) / 1000;
                bool sameAlbum = album.Length > 0 && song.At("album", "name").Str()?.MatchKey() == album;
                // Same title and artist can still be another recording: prefer the album the
                // player names, then the length it reports.
                int score = (sameAlbum ? 2 : 0) + (seconds > 0 && Math.Abs(seconds - track.Duration) <= 3 ? 1 : 0);
                if (best == null || score > best.Value.Score) best = (id, seconds, score);
            }
        }
        Log.Write($"NetEase play queue lookup {(best == null ? "missed" : "hit")}");
        return best is { } b ? (b.Id, b.Seconds) : null;
    }
}
