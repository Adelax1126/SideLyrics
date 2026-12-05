import Foundation

/// Looks a track up on QQ Music and returns its lyrics: word-level QRC when available,
/// line-level LRC otherwise.
final class QQMusicLyrics {
    private struct Song { let mid: String; let id: Int?; let name: String; let singers: [String]; let interval: Double }

    let library = QQLocalLibrary()

    private let client = JSONClient(referer: "https://y.qq.com/")

    // QQ Music takes single endpoints down per host from time to time (HTTP 500 on one host
    // while the same path answers on another), so every request walks a list of hosts.
    private let webHosts = ["c.y.qq.com", "shc.y.qq.com", "i.y.qq.com"]
    private let searchHosts = ["shc.y.qq.com", "c.y.qq.com"]
    private let gatewayHosts = ["u.y.qq.com", "u6.y.qq.com", "shu.y.qq.com"]

    func fetch(_ track: Track) async -> Lyrics? {
        // QQ Music's own library knows the exact song; searching can only guess the version.
        if let mid = library.songMID(for: track),
           let lyrics = await lyrics(for: Song(mid: mid, id: nil, name: track.title, singers: [], interval: track.duration), track) {
            return lyrics
        }
        guard let song = await search(track) else { return nil }
        return await lyrics(for: song, track)
    }

    private func lyrics(for song: Song, _ track: Track) async -> Lyrics? {
        if let qrc = await fetchQRC(song, duration: track.duration) { return qrc }
        return await fetchLRC(song)
    }

    // MARK: - Search

    private func search(_ track: Track) async -> Song? {
        let artist = track.artist.replacingOccurrences(of: "/", with: " ")
        var candidates = await searchSongs(keyword: "\(track.title) \(artist)")
        if candidates.isEmpty { candidates = await gatewaySearch(keyword: "\(track.title) \(artist)") }
        if candidates.isEmpty { candidates = await smartbox(keyword: "\(track.title) \(artist)") }
        // The suggestion box finds nothing for titles with a "(Live)"-style suffix.
        let plainTitle = track.title.withoutVersionSuffix
        if candidates.isEmpty, !plainTitle.isEmpty, plainTitle != track.title {
            candidates = await smartbox(keyword: "\(plainTitle) \(artist)")
        }
        if candidates.isEmpty { candidates = await searchSongs(keyword: track.title) }
        return candidates.map { ($0, track.matchScore(name: $0.name, artists: $0.singers, seconds: $0.interval)) }
            .max { $0.1 < $1.1 }.flatMap { $0.1 > 0 ? $0.0 : nil }
    }

    private func searchSongs(keyword: String) async -> [Song] {
        let query: [URLQueryItem] = [.init(name: "w", value: keyword), .init(name: "format", value: "json"),
                                     .init(name: "n", value: "10"), .init(name: "p", value: "1")]
        guard let json = await client.get(hosts: searchHosts, path: "/soso/fcgi-bin/client_search_cp", query: query),
              let list = ((json["data"] as? [String: Any])?["song"] as? [String: Any])?["list"] as? [[String: Any]]
        else { return [] }
        return songs(from: list)
    }

    /// The client gateway's search, for when the web search is down. It is rate limited
    /// (request code 2001), apparently per IP, so it is a best-effort fallback only.
    private func gatewaySearch(keyword: String) async -> [Song] {
        let param: [String: Any] = ["query": keyword, "num_per_page": 10, "page_num": 1, "search_type": 0]
        guard let data = await gateway("DoSearchForQQMusicDesktop", "music.search.SearchCgiService", param: param,
                                       comm: ["ct": "19", "cv": "1859"]),
              let list = ((data["body"] as? [String: Any])?["song"] as? [String: Any])?["list"] as? [[String: Any]]
        else { return [] }
        return songs(from: list)
    }

    private func songs(from list: [[String: Any]]) -> [Song] {
        list.compactMap { item in
            // Field names differ between the classic web shape and the gateway / new_json shape.
            guard let mid = (item["songmid"] ?? item["mid"]) as? String,
                  let id = ((item["songid"] ?? item["id"]) as? NSNumber)?.intValue else { return nil }
            let singers = (item["singer"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            return Song(mid: mid, id: id, name: (item["songname"] ?? item["name"]) as? String ?? "", singers: singers,
                        interval: (item["interval"] as? NSNumber)?.doubleValue ?? 0)
        }
    }

    /// One gateway call; nil unless both the envelope and the request report success.
    private func gateway(_ method: String, _ module: String, param: [String: Any], comm: [String: Any]) async -> [String: Any]? {
        let body: [String: Any] = ["comm": comm, "request": ["method": method, "module": module, "param": param]]
        let headers = ["Cookie": "tmeLoginType=-1;", "User-Agent": "okhttp/3.14.9"]
        guard let json = await client.get(hosts: gatewayHosts, path: "/cgi-bin/musicu.fcg",
                                       body: try? JSONSerialization.data(withJSONObject: body), headers: headers),
              (json["code"] as? NSNumber)?.intValue == 0,
              let request = json["request"] as? [String: Any], (request["code"] as? NSNumber)?.intValue == 0
        else { return nil }
        return request["data"] as? [String: Any]
    }

    private func smartbox(keyword: String) async -> [Song] {
        let query: [URLQueryItem] = [.init(name: "key", value: keyword), .init(name: "format", value: "json")]
        guard let json = await client.get(hosts: webHosts, path: "/splcloud/fcgi-bin/smartbox_new.fcg", query: query),
              let list = ((json["data"] as? [String: Any])?["song"] as? [String: Any])?["itemlist"] as? [[String: Any]]
        else { return [] }
        return list.compactMap { item in
            guard let mid = item["mid"] as? String else { return nil }
            return Song(mid: mid, id: Int(item["id"] as? String ?? ""), name: item["name"] as? String ?? "", singers: [item["singer"] as? String ?? ""], interval: 0)
        }
    }

    // MARK: - Lyrics

    private func fetchQRC(_ song: Song, duration: Double) async -> Lyrics? {
        // The song id is optional, but a wrong one overrides the mid, so it is only sent when known.
        var param: [String: Any] = ["songMID": song.mid, "qrc": 1, "qrc_t": 0, "trans": 0, "trans_t": 0,
                                    "roma": 0, "roma_t": 0, "crypt": 1, "lrc_t": 0, "interval": Int(duration), "ct": 19, "cv": 1859]
        if let id = song.id { param["songID"] = id }
        let body: [String: Any] = ["comm": ["ct": "19", "cv": "1859", "uin": "0"],
                                   "req": ["module": "music.musichallSong.PlayLyricInfo", "method": "GetPlayLyricInfo", "param": param]]
        guard let json = await client.get(hosts: gatewayHosts, path: "/cgi-bin/musicu.fcg", body: try? JSONSerialization.data(withJSONObject: body)),
              let data = (json["req"] as? [String: Any])?["data"] as? [String: Any],
              let hex = data["lyric"] as? String, !hex.isEmpty,
              let text = QRCDecrypt.decrypt(hex: hex)
        else { return nil }
        // The same endpoint returns plain LRC (still encrypted) for songs without word timing.
        return text.contains("LyricContent=") ? Lyrics.parse(qrc: text) : Lyrics.parse(lrc: text)
    }

    private func fetchLRC(_ song: Song) async -> Lyrics? {
        let query: [URLQueryItem] = [.init(name: "songmid", value: song.mid), .init(name: "format", value: "json"),
                                     .init(name: "nobase64", value: "1")]
        guard let json = await client.get(hosts: webHosts, path: "/lyric/fcgi-bin/fcg_query_lyric_new.fcg", query: query),
              let lrc = json["lyric"] as? String else { return nil }
        return Lyrics.parse(lrc: lrc)
    }
}
