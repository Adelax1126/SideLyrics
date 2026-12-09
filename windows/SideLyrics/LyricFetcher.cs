using System.Net;
using System.Text.Json;
using System.Text.Json.Nodes;

namespace SideLyrics;

/// Fetches the lyrics of a track from the service of the player it is playing in.
sealed class LyricFetcher
{
    readonly QQMusicLyrics qqMusic = new();
    readonly NeteaseLyrics netease = new();

    public Task<Lyrics?> Fetch(Track track) => track.Player switch
    {
        Player.QQMusic => qqMusic.Fetch(track),
        _ => netease.Fetch(track),
    };
}

/// Minimal JSON-over-HTTPS client shared by the lyric services.
sealed class JsonClient
{
    readonly HttpClient http;

    public JsonClient(string referer)
    {
        http = new HttpClient(new HttpClientHandler { UseCookies = false, AutomaticDecompression = DecompressionMethods.All })
        {
            Timeout = TimeSpan.FromSeconds(6),
        };
        http.DefaultRequestHeaders.TryAddWithoutValidation("Referer", referer);
        http.DefaultRequestHeaders.TryAddWithoutValidation("User-Agent", "Mozilla/5.0");
    }

    /// First host that answers 200 with a JSON object wins; a POST is sent when `body` is given.
    public async Task<JsonObject?> Get(IEnumerable<string> hosts, string path, IEnumerable<(string Name, string Value)>? query = null,
                                       JsonNode? body = null, IDictionary<string, string>? headers = null)
    {
        var queryString = query == null ? "" : string.Join("&", query.Select(q => $"{Uri.EscapeDataString(q.Name)}={Uri.EscapeDataString(q.Value)}"));
        foreach (var host in hosts)
        {
            var url = $"https://{host}{path}" + (queryString.Length > 0 ? "?" + queryString : "");
            using var request = new HttpRequestMessage(body == null ? HttpMethod.Get : HttpMethod.Post, url);
            if (body != null) request.Content = new StringContent(body.ToJsonString(), Encoding.UTF8, "application/json");
            if (headers != null)
                foreach (var (field, value) in headers)
                {
                    request.Headers.Remove(field);
                    request.Headers.TryAddWithoutValidation(field, value);
                }
            try
            {
                using var response = await http.SendAsync(request);
                if (response.StatusCode != HttpStatusCode.OK) continue;
                var text = await response.Content.ReadAsStringAsync();
                if (JsonNode.Parse(text) is JsonObject json) return json;
            }
            catch (Exception e) when (e is HttpRequestException or TaskCanceledException or JsonException) { }
        }
        return null;
    }
}

/// Lenient readers for JSON whose numbers sometimes come as strings.
static class Json
{
    public static JsonNode? At(this JsonNode? node, params string[] path)
    {
        foreach (var key in path) node = node is JsonObject o && o.TryGetPropertyValue(key, out var next) ? next : null;
        return node;
    }

    public static string? Str(this JsonNode? node) =>
        node is JsonValue v && v.TryGetValue<string>(out var s) ? s : null;

    public static double? Num(this JsonNode? node)
    {
        if (node is not JsonValue v) return null;
        if (v.TryGetValue<double>(out var d)) return d;
        if (v.TryGetValue<long>(out var l)) return l;
        if (v.TryGetValue<string>(out var s) && double.TryParse(s, System.Globalization.NumberStyles.Float,
                                                                 System.Globalization.CultureInfo.InvariantCulture, out var p)) return p;
        return null;
    }

    public static long? Int(this JsonNode? node) => node.Num() is double d ? (long)d : null;

    public static IEnumerable<JsonNode> Items(this JsonNode? node) =>
        node is JsonArray a ? a.Where(n => n != null).Select(n => n!) : Enumerable.Empty<JsonNode>();
}
