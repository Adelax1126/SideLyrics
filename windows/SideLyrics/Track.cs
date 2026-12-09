using System.Text.RegularExpressions;

namespace SideLyrics;

/// The music apps the overlay can follow.
enum Player { QQMusic, Netease }

static class Players
{
    /// The player an SMTC app id belongs to: QQ Music registers `Tencent.QQMusic`; desktop
    /// apps without an AppUserModelID are identified by their executable name.
    public static Player? ForAppId(string appId)
    {
        var id = appId.ToLowerInvariant();
        if (id.Contains("qqmusic")) return Player.QQMusic;
        if (id.Contains("cloudmusic") || id.Contains("163music") || id.Contains("netease")) return Player.Netease;
        return null;
    }
}

sealed record Track(string Title, string Artist, string Album, double Duration, Player Player)
{
    /// The same song, whatever length is (or is not yet) known for it.
    public bool SameSong(string title, string artist, string album, Player player) =>
        Title == title && Artist == artist && Album == album && Player == player;

    public bool SameSong(Track? other) => other != null && SameSong(other.Title, other.Artist, other.Album, other.Player);

    /// How well a search result matches this track; anything not above zero is no match.
    public int MatchScore(string name, IEnumerable<string> artists, string album, double seconds)
    {
        int score = 0;
        string n = name.MatchKey(), title = Title.MatchKey();
        if (n == title) score += 6;
        else if (n.StartsWith(title, StringComparison.Ordinal) || title.StartsWith(n, StringComparison.Ordinal)) score += 3;
        else if (n.Contains(title, StringComparison.Ordinal) || title.Contains(n, StringComparison.Ordinal)) score += 1;
        var artist = Artist.MatchKey();
        if (artists.Any(a => a.Length > 0 && artist.Contains(a.MatchKey(), StringComparison.Ordinal))) score += 3;
        if (album.Length > 0 && album.MatchKey() == Album.MatchKey()) score += 2;
        if (seconds > 0 && Duration > 0)
        {
            var delta = Math.Abs(seconds - Duration);
            if (delta <= 2) score += 4; else if (delta <= 6) score += 1; else score -= 2;
        }
        return score;
    }
}

static class StringMatching
{
    /// Case- and whitespace-insensitive form for comparing titles and artist names.
    public static string MatchKey(this string s) =>
        new(s.ToLowerInvariant().Where(c => !char.IsWhiteSpace(c)).ToArray());

    static readonly Regex VersionSuffix = new(@"\s*[(（\[].*$", RegexOptions.Compiled);

    /// "Song (Live)" -> "Song".
    public static string WithoutVersionSuffix(this string s) => VersionSuffix.Replace(s, "");
}
