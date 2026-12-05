import Foundation

/// The music apps the overlay can follow.
enum Player: String, CaseIterable {
    case qqMusic, netease

    var bundleID: String {
        switch self {
        case .qqMusic: return "com.tencent.QQMusicMac"
        case .netease: return "com.netease.163music"
        }
    }

    /// QQ Music truncates the positions it reports to whole seconds; NetEase Cloud Music
    /// reports them exactly. The playback clock reads their reports accordingly.
    var reportsWholeSeconds: Bool { self == .qqMusic }

    init?(bundleID: String?) {
        guard let player = Player.allCases.first(where: { $0.bundleID == bundleID }) else { return nil }
        self = player
    }
}

struct Track: Equatable {
    let title: String
    let artist: String
    let album: String
    let duration: Double
    let player: Player

    init(title: String, artist: String, album: String = "", duration: Double, player: Player = .qqMusic) {
        self.title = title
        self.artist = artist
        self.album = album
        self.duration = duration
        self.player = player
    }
}

extension String {
    /// Case- and whitespace-insensitive form for comparing titles and artist names.
    var matchKey: String { lowercased().filter { !$0.isWhitespace } }
    /// "Song (Live)" -> "Song".
    var withoutVersionSuffix: String {
        replacingOccurrences(of: "\\s*[(（\\[].*$", with: "", options: .regularExpression)
    }
}

extension Track {
    /// How well a search result matches this track; anything not above zero is no match.
    func matchScore(name: String, artists: [String], album: String = "", seconds: Double) -> Int {
        var score = 0
        let name = name.matchKey, title = title.matchKey
        if name == title { score += 6 } else if name.hasPrefix(title) || title.hasPrefix(name) { score += 3 } else if name.contains(title) || title.contains(name) { score += 1 }
        let artist = artist.matchKey
        if artists.contains(where: { !$0.isEmpty && artist.contains($0.matchKey) }) { score += 3 }
        if !album.isEmpty, album.matchKey == self.album.matchKey { score += 2 }
        if seconds > 0, duration > 0 {
            let delta = abs(seconds - duration)
            if delta <= 2 { score += 4 } else if delta <= 6 { score += 1 } else { score -= 2 }
        }
        return score
    }
}
