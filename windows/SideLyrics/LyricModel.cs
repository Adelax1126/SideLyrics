using System.Globalization;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace SideLyrics;

/// A timed piece of a line; `Location` / `Length` index UTF-16 units of the line's text.
sealed record LyricWord(double Start, double Duration, int Location, int Length);

sealed record LyricLine(double Start, double Duration, string Text, IReadOnlyList<LyricWord> Words)
{
    /// Fractional UTF-16 index up to which the line is "sung" at time `t`.
    public double FillIndex(double t)
    {
        double length = Text.Length;
        if (Words.Count == 0)
        {
            if (Duration <= 0) return t >= Start ? length : 0;
            return Math.Clamp((t - Start) / Duration, 0, 1) * length;
        }
        foreach (var word in Words)
        {
            if (t < word.Start) return word.Location;
            if (t < word.Start + word.Duration) return word.Location + word.Length * (t - word.Start) / word.Duration;
        }
        return length;
    }
}

sealed class Lyrics
{
    public IReadOnlyList<LyricLine> Lines { get; }

    public Lyrics(IReadOnlyList<LyricLine> lines) => Lines = lines;

    /// Index of the line being sung at `t` (the first line before the song reaches it).
    public int CurrentIndex(double t)
    {
        int low = 0, high = Lines.Count - 1, result = 0;
        while (low <= high)
        {
            int mid = (low + high) / 2;
            if (Lines[mid].Start <= t) { result = mid; low = mid + 1; } else high = mid - 1;
        }
        return result;
    }

    /// The same lyrics on a time axis moved by `offset` seconds.
    public Lyrics Shifted(double offset) => offset == 0 ? this : new Lyrics(Lines.Select(line =>
        line with { Start = line.Start + offset, Words = line.Words.Select(w => w with { Start = w.Start + offset }).ToList() }).ToList());

    static readonly string[] Newlines = { "\r\n", "\r", "\n" };
    static double Ms(string digits) => double.Parse(digits, CultureInfo.InvariantCulture) / 1000;

    // MARK: QRC (QQ Music, word-level)

    static readonly Regex QrcContent = new(@"LyricContent=""(.*?)""\s*/>", RegexOptions.Singleline | RegexOptions.Compiled);
    static readonly Regex TimedLine = new(@"^\[(\d+),(\d+)\](.*)$", RegexOptions.Compiled);
    static readonly Regex QrcWord = new(@"(.*?)\((\d+),(\d+)\)", RegexOptions.Compiled);

    public static Lyrics? ParseQrc(string xml)
    {
        var match = QrcContent.Match(xml);
        var content = match.Success ? Unescape(match.Groups[1].Value) : xml;
        var lines = new List<LyricLine>();
        foreach (var raw in content.Split(Newlines, StringSplitOptions.None))
        {
            var m = TimedLine.Match(raw);
            if (!m.Success) continue;
            var body = m.Groups[3].Value;
            var pieces = QrcWord.Matches(body).Select(w => (w.Groups[1].Value, Ms(w.Groups[2].Value), Ms(w.Groups[3].Value))).ToList();
            var line = WordTimedLine(Ms(m.Groups[1].Value), Ms(m.Groups[2].Value), pieces, body);
            if (line != null) lines.Add(line);
        }
        return lines.Count == 0 ? null : new Lyrics(lines.OrderBy(l => l.Start).ToList());
    }

    /// A line assembled from timed pieces, trimmed of surrounding whitespace with the word
    /// ranges kept aligned. `fallback` is the text of a line that carries no word timing.
    static LyricLine? WordTimedLine(double start, double duration, List<(string Text, double Start, double Duration)> pieces, string fallback)
    {
        var text = new StringBuilder();
        var words = new List<LyricWord>();
        foreach (var piece in pieces)
        {
            words.Add(new LyricWord(piece.Start, Math.Max(piece.Duration, 0.001), text.Length, piece.Text.Length));
            text.Append(piece.Text);
        }
        var full = words.Count == 0 ? fallback : text.ToString();
        int leading = 0;
        while (leading < full.Length && char.IsWhiteSpace(full[leading])) leading++;
        var trimmed = full.Trim();
        if (trimmed.Length == 0) return null;
        var shifted = new List<LyricWord>();
        foreach (var word in words)
        {
            int lower = Math.Max(word.Location - leading, 0);
            int upper = Math.Min(word.Location + word.Length - leading, trimmed.Length);
            if (upper > lower) shifted.Add(word with { Location = lower, Length = upper - lower });
        }
        return new LyricLine(start, duration, trimmed, shifted);
    }

    // MARK: YRC (NetEase, word-level)

    static readonly Regex YrcTag = new(@"\((\d+),(\d+),-?\d+\)", RegexOptions.Compiled);

    /// NetEase's word-timed format: `[start,duration](start,duration,0)word(start,duration,0)word…`
    /// with the tag before each word, times in milliseconds.
    public static Lyrics? ParseYrc(string yrc)
    {
        var lines = new List<LyricLine>();
        foreach (var raw in yrc.Split(Newlines, StringSplitOptions.None))
        {
            if (CreditLine(raw) is { } credit)
            {
                lines.Add(new LyricLine(credit.Start, 0, credit.Text, Array.Empty<LyricWord>()));
                continue;
            }
            var m = TimedLine.Match(raw);
            if (!m.Success) continue;
            var body = m.Groups[3].Value;
            var tags = YrcTag.Matches(body);
            var pieces = new List<(string, double, double)>();
            for (int i = 0; i < tags.Count; i++)
            {
                int textStart = tags[i].Index + tags[i].Length;
                int textEnd = i + 1 < tags.Count ? tags[i + 1].Index : body.Length;
                pieces.Add((body[textStart..textEnd], Ms(tags[i].Groups[1].Value), Ms(tags[i].Groups[2].Value)));
            }
            var line = WordTimedLine(Ms(m.Groups[1].Value), Ms(m.Groups[2].Value), pieces, body);
            if (line != null) lines.Add(line);
        }
        return lines.Count == 0 ? null : new Lyrics(WithLinearDurations(lines.OrderBy(l => l.Start).ToList()));
    }

    /// NetEase puts credits ("作词: …") in JSON lines: `{"t": ms, "c": [{"tx": "…"}, …]}`.
    static (double Start, string Text)? CreditLine(string raw)
    {
        if (!raw.StartsWith('{')) return null;
        try
        {
            using var doc = JsonDocument.Parse(raw);
            if (!doc.RootElement.TryGetProperty("c", out var parts) || parts.ValueKind != JsonValueKind.Array) return null;
            var text = string.Concat(parts.EnumerateArray()
                .Select(p => p.TryGetProperty("tx", out var tx) && tx.ValueKind == JsonValueKind.String ? tx.GetString() : "")).Trim();
            double t = doc.RootElement.TryGetProperty("t", out var time) && time.ValueKind == JsonValueKind.Number ? time.GetDouble() : 0;
            return text.Length == 0 ? null : (t / 1000, text);
        }
        catch (JsonException) { return null; }
    }

    /// Gives lines without word timing a duration for their linear fill: up to the next line,
    /// capped so that interludes do not make it crawl.
    static List<LyricLine> WithLinearDurations(List<LyricLine> lines) => lines.Select((line, index) =>
    {
        if (line.Words.Count > 0 || line.Duration > 0) return line;
        double natural = Math.Max(3, new StringInfo(line.Text).LengthInTextElements * 0.5);
        double gap = index + 1 < lines.Count ? lines[index + 1].Start - line.Start : natural;
        return line with { Duration = Math.Min(gap, natural) };
    }).ToList();

    // MARK: LRC (line-level)

    static readonly Regex LrcTag = new(@"\[(\d+):(\d+(?:[.:]\d+)?)\]", RegexOptions.Compiled);

    public static Lyrics? ParseLrc(string lrc)
    {
        var lines = new List<LyricLine>();
        foreach (var raw in Unescape(lrc).Split(Newlines, StringSplitOptions.None))
        {
            if (CreditLine(raw) is { } credit)
            {
                lines.Add(new LyricLine(credit.Start, 0, credit.Text, Array.Empty<LyricWord>()));
                continue;
            }
            var tags = LrcTag.Matches(raw);
            if (tags.Count == 0) continue;
            var last = tags[^1];
            var text = raw[(last.Index + last.Length)..].Trim();
            if (text.Length == 0) continue;
            foreach (Match tag in tags)
            {
                double minutes = double.Parse(tag.Groups[1].Value, CultureInfo.InvariantCulture);
                double.TryParse(tag.Groups[2].Value.Replace(':', '.'), NumberStyles.Float, CultureInfo.InvariantCulture, out var seconds);
                lines.Add(new LyricLine(minutes * 60 + seconds, 0, text, Array.Empty<LyricWord>()));
            }
        }
        return lines.Count == 0 ? null : new Lyrics(WithLinearDurations(lines.OrderBy(l => l.Start).ToList()));
    }

    static readonly (string Entity, string Value)[] Entities =
    {
        ("&quot;", "\""), ("&apos;", "'"), ("&#39;", "'"), ("&#10;", "\n"), ("&#13;", ""), ("&#32;", " "),
        ("&#40;", "("), ("&#41;", ")"), ("&#45;", "-"), ("&#46;", "."), ("&#58;", ":"), ("&nbsp;", " "),
        ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&"),
    };

    static string Unescape(string s)
    {
        if (!s.Contains('&')) return s;
        foreach (var (entity, value) in Entities) s = s.Replace(entity, value);
        return s;
    }
}
