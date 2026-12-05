import Foundation

/// Looks a track up on NetEase Cloud Music and returns its lyrics: word-level YRC when
/// available, line-level LRC otherwise. Both come from public endpoints that need no login.
final class NeteaseLyrics {
    private struct Song { let id: Int; let seconds: Double }

    private let client = JSONClient(referer: "https://music.163.com/")
    private let hosts = ["music.163.com"]
    private let queue = NeteaseLocalQueue()

    func fetch(_ track: Track) async -> Lyrics? {
        // The client's own play queue knows the exact song; searching can only guess the version.
        var song = queue.song(for: track).map { Song(id: $0.id, seconds: $0.seconds) }
        if song == nil { song = await search(track) }
        guard let song, let lyrics = await lyrics(id: song.id) else { return nil }
        guard Self.isTrialClip(playing: track.duration, full: song.seconds) else { return lyrics }
        // A trial clip is reported as a short track of its own, starting at 0.
        return lyrics.shifted(by: -(await trialStart(id: song.id)))
    }

    /// Non-members get a 30 to 60 s clip of members-only songs.
    private static func isTrialClip(playing: Double, full: Double) -> Bool {
        playing > 0 && playing <= 61 && full - playing >= 15
    }

    private func lyrics(id: Int) async -> Lyrics? {
        let query = [URLQueryItem(name: "id", value: String(id))]
            + ["cp": "false", "lv": "0", "kv": "0", "tv": "0", "rv": "0", "yv": "0", "ytv": "0", "yrv": "0"]
            .map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let json = await client.get(hosts: hosts, path: "/api/song/lyric/v1", query: query) else { return nil }
        func text(_ key: String) -> String? {
            ((json[key] as? [String: Any])?["lyric"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        }
        return text("yrc").flatMap(Lyrics.parse(yrc:)) ?? text("lrc").flatMap(Lyrics.parse(lrc:))
    }

    /// Where in the song its trial clip starts. NetEase does not tell which clip the client was
    /// given, so this is the clip its server hands an anonymous client — in every case seen,
    /// one cut from the beginning of the song.
    private func trialStart(id: Int) async -> Double {
        let query: [URLQueryItem] = [.init(name: "ids", value: "[\(id)]"), .init(name: "level", value: "standard"),
                                     .init(name: "encodeType", value: "aac")]
        let json = await client.get(hosts: hosts, path: "/api/song/enhance/player/url/v1", query: query, headers: ["Cookie": "os=pc"])
        let trial = (json?["data"] as? [[String: Any]])?.first?["freeTrialInfo"] as? [String: Any]
        return (trial?["start"] as? NSNumber)?.doubleValue ?? 0
    }

    private func search(_ track: Track) async -> Song? {
        let query: [URLQueryItem] = [.init(name: "s", value: "\(track.title) \(track.artist.replacingOccurrences(of: "/", with: " "))"),
                                     .init(name: "type", value: "1"), .init(name: "limit", value: "20"), .init(name: "offset", value: "0")]
        guard let json = await client.get(hosts: hosts, path: "/api/search/get", query: query),
              let songs = (json["result"] as? [String: Any])?["songs"] as? [[String: Any]]
        else { return nil }
        let candidates = songs.compactMap { item -> (song: Song, score: Int)? in
            guard let id = (item["id"] as? NSNumber)?.intValue else { return nil }
            let seconds = ((item["duration"] as? NSNumber)?.doubleValue ?? 0) / 1000
            let artists = (item["artists"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            let album = (item["album"] as? [String: Any])?["name"] as? String ?? ""
            let name = item["name"] as? String ?? ""
            if Self.isTrialClip(playing: track.duration, full: seconds) {
                // The clip's length says nothing about the song, so title and artist must carry the match.
                let score = track.matchScore(name: name, artists: artists, album: album, seconds: 0)
                return score >= 9 ? (Song(id: id, seconds: seconds), score) : nil
            }
            // NetEase reports the exact length of what is playing, so a different length is a
            // different recording.
            if seconds > 0, track.duration > 0, abs(seconds - track.duration) > 3 { return nil }
            return (Song(id: id, seconds: seconds), track.matchScore(name: name, artists: artists, album: album, seconds: seconds))
        }
        return candidates.max { $0.score < $1.score }.flatMap { $0.score > 0 ? $0.song : nil }
    }
}

/// The play queue NetEase Cloud Music keeps on disk, read to learn the id (and the full
/// length) of the song being played. Like `QQLocalLibrary`, reading it needs the user's
/// consent to access another app's data; without it lookups just miss.
struct NeteaseLocalQueue {
    private let paths: [String]

    init(paths: [String]? = nil) {
        // The App Store build is sandboxed; the build from the website is not.
        let relative = "Documents/storage/file_storage/webdata/file/"
        let roots = [NSHomeDirectory() + "/Library/Containers/com.netease.163music/Data/" + relative,
                     NSHomeDirectory() + "/Library/Application Support/com.netease.163music/" + relative]
        // `playingList` is the ordinary queue, `fmPlay` the private radio's.
        self.paths = paths ?? roots.flatMap { [$0 + "playingList", $0 + "fmPlay"] }
    }

    func song(for track: Track) -> (id: Int, seconds: Double)? {
        let title = track.title.matchKey, artist = track.artist.matchKey, album = track.album.matchKey
        var best: (id: Int, seconds: Double, score: Int)?
        for path in paths {
            guard let data = FileManager.default.contents(atPath: path),
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let entries = (json["list"] ?? json["queue"]) as? [[String: Any]] else { continue }
            for entry in entries {
                // Queue entries wrap the song in "track"; radio entries are the song itself.
                let song = entry["track"] as? [String: Any] ?? entry
                guard let id = Self.integer(song["id"]), (song["name"] as? String)?.matchKey == title else { continue }
                let artists = (song["artists"] as? [[String: Any]] ?? []).compactMap { ($0["name"] as? String)?.matchKey }
                guard artist.isEmpty || artists.contains(where: { !$0.isEmpty && artist.contains($0) }) else { continue }
                let seconds = ((song["duration"] as? NSNumber)?.doubleValue ?? 0) / 1000
                let sameAlbum = !album.isEmpty && ((song["album"] as? [String: Any])?["name"] as? String)?.matchKey == album
                // Same title and artist can still be another recording: prefer the album the
                // player names, then the length it reports.
                let score = (sameAlbum ? 2 : 0) + (seconds > 0 && abs(seconds - track.duration) <= 3 ? 1 : 0)
                if best == nil || score > best!.score { best = (id, seconds, score) }
            }
        }
        NSLog("SideLyrics: NetEase play queue lookup %@", best == nil ? "missed" : "hit")
        return best.map { ($0.id, $0.seconds) }
    }

    /// Ids appear as numbers or as strings of digits.
    private static func integer(_ value: Any?) -> Int? {
        (value as? NSNumber)?.intValue ?? (value as? String).flatMap(Int.init)
    }
}
