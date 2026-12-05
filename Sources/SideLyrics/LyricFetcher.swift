import Foundation

/// Fetches the lyrics of a track from the service of the player it is playing in.
final class LyricFetcher {
    private let qqMusic = QQMusicLyrics()
    private let netease = NeteaseLyrics()

    /// QQ Music's local song library (see `QQLocalLibrary`).
    var library: QQLocalLibrary { qqMusic.library }

    func fetch(_ track: Track) async -> Lyrics? {
        switch track.player {
        case .qqMusic: return await qqMusic.fetch(track)
        case .netease: return await netease.fetch(track)
        }
    }
}

/// Minimal JSON-over-HTTPS client shared by the lyric services.
struct JSONClient {
    private let session: URLSession

    init(referer: String) {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 6
        config.httpAdditionalHeaders = ["Referer": referer, "User-Agent": "Mozilla/5.0"]
        session = URLSession(configuration: config)
    }

    /// First host that answers 200 with a JSON object wins; a POST is sent when `body` is given.
    func get(hosts: [String], path: String, query: [URLQueryItem] = [], body: Data? = nil,
             headers: [String: String] = [:]) async -> [String: Any]? {
        for host in hosts {
            var components = URLComponents()
            components.scheme = "https"
            components.host = host
            components.path = path
            if !query.isEmpty { components.queryItems = query }
            guard let url = components.url else { continue }
            var request = URLRequest(url: url)
            if let body {
                request.httpMethod = "POST"
                request.httpBody = body
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            }
            for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
            guard let (data, response) = try? await session.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            else { continue }
            return json
        }
        return nil
    }
}
