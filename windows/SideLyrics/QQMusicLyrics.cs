using System.Text.Json.Nodes;

namespace SideLyrics;

/// Looks a track up on QQ Music and returns its lyrics: word-level QRC when available,
/// line-level LRC otherwise.
sealed class QQMusicLyrics
{
    sealed record Song(string Mid, long? Id, string Name, List<string> Singers, double Interval);

    readonly JsonClient client = new("https://y.qq.com/");

    // QQ Music takes single endpoints down per host from time to time (HTTP 500 on one host
    // while the same path answers on another), so every request walks a list of hosts.
    static readonly string[] WebHosts = { "c.y.qq.com", "shc.y.qq.com", "i.y.qq.com" };
    static readonly string[] SearchHosts = { "shc.y.qq.com", "c.y.qq.com" };
    static readonly string[] GatewayHosts = { "u.y.qq.com", "u6.y.qq.com", "shu.y.qq.com" };

    public async Task<Lyrics?> Fetch(Track track)
    {
        var song = await Search(track);
        if (song == null) return null;
        return await FetchQrc(song, track.Duration) ?? await FetchLrc(song);
    }

    // MARK: Search

    async Task<Song?> Search(Track track)
    {
        var artist = track.Artist.Replace("/", " ");
        var keyword = $"{track.Title} {artist}";
        var candidates = await SearchSongs(keyword);
        if (candidates.Count == 0) candidates = await GatewaySearch(keyword);
        if (candidates.Count == 0) candidates = await Smartbox(keyword);
        // The suggestion box finds nothing for titles with a "(Live)"-style suffix.
        var plainTitle = track.Title.WithoutVersionSuffix();
        if (candidates.Count == 0 && plainTitle.Length > 0 && plainTitle != track.Title)
            candidates = await Smartbox($"{plainTitle} {artist}");
        if (candidates.Count == 0) candidates = await SearchSongs(track.Title);
        var best = candidates.Select(s => (Song: s, Score: track.MatchScore(s.Name, s.Singers, "", s.Interval)))
                             .OrderByDescending(c => c.Score).FirstOrDefault();
        return best.Song != null && best.Score > 0 ? best.Song : null;
    }

    async Task<List<Song>> SearchSongs(string keyword)
    {
        var json = await client.Get(SearchHosts, "/soso/fcgi-bin/client_search_cp",
                                    new[] { ("w", keyword), ("format", "json"), ("n", "10"), ("p", "1") });
        return Songs(json.At("data", "song", "list"));
    }

    /// The client gateway's search, for when the web search is down. It is rate limited
    /// (request code 2001), apparently per IP, so it is a best-effort fallback only.
    async Task<List<Song>> GatewaySearch(string keyword)
    {
        var param = new JsonObject { ["query"] = keyword, ["num_per_page"] = 10, ["page_num"] = 1, ["search_type"] = 0 };
        var data = await Gateway("DoSearchForQQMusicDesktop", "music.search.SearchCgiService", param,
                                 new JsonObject { ["ct"] = "19", ["cv"] = "1859" });
        return Songs(data.At("body", "song", "list"));
    }

    static List<Song> Songs(JsonNode? list) => list.Items().Select(item =>
    {
        // Field names differ between the classic web shape and the gateway / new_json shape.
        var mid = (item.At("songmid") ?? item.At("mid")).Str();
        var id = (item.At("songid") ?? item.At("id")).Int();
        if (mid == null || id == null) return null;
        var singers = item.At("singer").Items().Select(s => s.At("name").Str()).OfType<string>().ToList();
        return new Song(mid, id, (item.At("songname") ?? item.At("name")).Str() ?? "", singers, item.At("interval").Num() ?? 0);
    }).OfType<Song>().ToList();

    /// One gateway call; null unless both the envelope and the request report success.
    async Task<JsonNode?> Gateway(string method, string module, JsonObject param, JsonObject comm)
    {
        var body = new JsonObject { ["comm"] = comm, ["request"] = new JsonObject { ["method"] = method, ["module"] = module, ["param"] = param } };
        var headers = new Dictionary<string, string> { ["Cookie"] = "tmeLoginType=-1;", ["User-Agent"] = "okhttp/3.14.9" };
        var json = await client.Get(GatewayHosts, "/cgi-bin/musicu.fcg", body: body, headers: headers);
        if (json.At("code").Int() != 0 || json.At("request", "code").Int() != 0) return null;
        return json.At("request", "data");
    }

    async Task<List<Song>> Smartbox(string keyword)
    {
        var json = await client.Get(WebHosts, "/splcloud/fcgi-bin/smartbox_new.fcg", new[] { ("key", keyword), ("format", "json") });
        return json.At("data", "song", "itemlist").Items().Select(item =>
        {
            var mid = item.At("mid").Str();
            if (mid == null) return null;
            return new Song(mid, item.At("id").Int(), item.At("name").Str() ?? "", new List<string> { item.At("singer").Str() ?? "" }, 0);
        }).OfType<Song>().ToList();
    }

    // MARK: Lyrics

    async Task<Lyrics?> FetchQrc(Song song, double duration)
    {
        // The song id is optional, but a wrong one overrides the mid, so it is only sent when known.
        var param = new JsonObject
        {
            ["songMID"] = song.Mid, ["qrc"] = 1, ["qrc_t"] = 0, ["trans"] = 0, ["trans_t"] = 0, ["roma"] = 0, ["roma_t"] = 0,
            ["crypt"] = 1, ["lrc_t"] = 0, ["interval"] = (int)duration, ["ct"] = 19, ["cv"] = 1859,
        };
        if (song.Id is long id) param["songID"] = id;
        var body = new JsonObject
        {
            ["comm"] = new JsonObject { ["ct"] = "19", ["cv"] = "1859", ["uin"] = "0" },
            ["req"] = new JsonObject { ["module"] = "music.musichallSong.PlayLyricInfo", ["method"] = "GetPlayLyricInfo", ["param"] = param },
        };
        var json = await client.Get(GatewayHosts, "/cgi-bin/musicu.fcg", body: body);
        var hex = json.At("req", "data", "lyric").Str();
        if (string.IsNullOrEmpty(hex) || QrcDecrypt.Decrypt(hex) is not string text) return null;
        // The same endpoint returns plain LRC (still encrypted) for songs without word timing.
        return text.Contains("LyricContent=") ? Lyrics.ParseQrc(text) : Lyrics.ParseLrc(text);
    }

    async Task<Lyrics?> FetchLrc(Song song)
    {
        var json = await client.Get(WebHosts, "/lyric/fcgi-bin/fcg_query_lyric_new.fcg",
                                    new[] { ("songmid", song.Mid), ("format", "json"), ("nobase64", "1") });
        return json.At("lyric").Str() is string lrc ? Lyrics.ParseLrc(lrc) : null;
    }
}
