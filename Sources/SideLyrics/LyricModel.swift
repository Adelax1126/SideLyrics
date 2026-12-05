import Foundation

struct LyricWord {
    let start: Double
    let duration: Double
    /// UTF-16 range inside the owning line's text.
    let range: NSRange
}

struct LyricLine {
    let start: Double
    let duration: Double
    let text: String
    let words: [LyricWord]

    /// Fractional UTF-16 index up to which the line is "sung" at time `t`.
    func fillIndex(at t: Double) -> Double {
        let length = Double((text as NSString).length)
        guard !words.isEmpty else {
            guard duration > 0 else { return t >= start ? length : 0 }
            return min(max((t - start) / duration, 0), 1) * length
        }
        for word in words {
            if t < word.start { return Double(word.range.location) }
            if t < word.start + word.duration {
                return Double(word.range.location) + Double(word.range.length) * (t - word.start) / word.duration
            }
        }
        return length
    }
}

struct Lyrics {
    let lines: [LyricLine]

    /// Index of the line being sung at `t` (the first line before the song reaches it).
    func currentIndex(at t: Double) -> Int {
        var low = 0, high = lines.count - 1, result = 0
        while low <= high {
            let mid = (low + high) / 2
            if lines[mid].start <= t { result = mid; low = mid + 1 } else { high = mid - 1 }
        }
        return result
    }

    // MARK: - QRC (word-level)

    private static let qrcContent = try! NSRegularExpression(pattern: "LyricContent=\"(.*?)\"\\s*/>", options: .dotMatchesLineSeparators)
    private static let qrcLine = try! NSRegularExpression(pattern: "^\\[(\\d+),(\\d+)\\](.*)$")
    private static let qrcWord = try! NSRegularExpression(pattern: "(.*?)\\((\\d+),(\\d+)\\)")

    static func parse(qrc xml: String) -> Lyrics? {
        let ns = xml as NSString
        let content: String
        if let match = qrcContent.firstMatch(in: xml, range: NSRange(location: 0, length: ns.length)) {
            content = unescape(ns.substring(with: match.range(at: 1)))
        } else {
            content = xml
        }
        var lines = [LyricLine]()
        for raw in content.components(separatedBy: .newlines) {
            let rawNS = raw as NSString
            guard let m = qrcLine.firstMatch(in: raw, range: NSRange(location: 0, length: rawNS.length)) else { continue }
            let start = Double(rawNS.substring(with: m.range(at: 1)))! / 1000
            let duration = Double(rawNS.substring(with: m.range(at: 2)))! / 1000
            let body = rawNS.substring(with: m.range(at: 3))
            let bodyNS = body as NSString
            var text = ""
            var words = [LyricWord]()
            for w in qrcWord.matches(in: body, range: NSRange(location: 0, length: bodyNS.length)) {
                let piece = bodyNS.substring(with: w.range(at: 1))
                let location = (text as NSString).length
                text += piece
                words.append(LyricWord(start: Double(bodyNS.substring(with: w.range(at: 2)))! / 1000,
                                       duration: max(Double(bodyNS.substring(with: w.range(at: 3)))! / 1000, 0.001),
                                       range: NSRange(location: location, length: (piece as NSString).length)))
            }
            if words.isEmpty { text = body }
            // Trim surrounding whitespace while keeping the word ranges aligned.
            let leading = text.prefix { $0 == " " || $0 == "\u{3000}" }.utf16.count
            let trimmed = text.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            let trimmedLength = (trimmed as NSString).length
            let shifted = words.compactMap { word -> LyricWord? in
                let lower = max(word.range.location - leading, 0)
                let upper = min(word.range.location + word.range.length - leading, trimmedLength)
                guard upper > lower else { return nil }
                return LyricWord(start: word.start, duration: word.duration, range: NSRange(location: lower, length: upper - lower))
            }
            lines.append(LyricLine(start: start, duration: duration, text: trimmed, words: shifted))
        }
        return lines.isEmpty ? nil : Lyrics(lines: lines.sorted { $0.start < $1.start })
    }

    // MARK: - LRC (line-level)

    private static let lrcTag = try! NSRegularExpression(pattern: "\\[(\\d+):(\\d+(?:[.:]\\d+)?)\\]")

    static func parse(lrc: String) -> Lyrics? {
        var entries = [(Double, String)]()
        for raw in unescape(lrc).components(separatedBy: .newlines) {
            let ns = raw as NSString
            let tags = lrcTag.matches(in: raw, range: NSRange(location: 0, length: ns.length))
            guard let last = tags.last else { continue }
            let text = ns.substring(from: last.range.location + last.range.length).trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            for tag in tags {
                let minutes = Double(ns.substring(with: tag.range(at: 1))) ?? 0
                let seconds = Double(ns.substring(with: tag.range(at: 2)).replacingOccurrences(of: ":", with: ".")) ?? 0
                entries.append((minutes * 60 + seconds, text))
            }
        }
        guard !entries.isEmpty else { return nil }
        entries.sort { $0.0 < $1.0 }
        var lines = [LyricLine]()
        for (i, entry) in entries.enumerated() {
            // Without word timing the fill is linear; cap it so interludes don't make it crawl.
            let natural = max(3, Double(entry.1.count) * 0.5)
            let gap = i + 1 < entries.count ? entries[i + 1].0 - entry.0 : natural
            lines.append(LyricLine(start: entry.0, duration: min(gap, natural), text: entry.1, words: []))
        }
        return Lyrics(lines: lines)
    }

    private static func unescape(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var out = s
        for (entity, value) in [("&quot;", "\""), ("&apos;", "'"), ("&#39;", "'"), ("&#10;", "\n"), ("&#13;", ""),
                                ("&#32;", " "), ("&#40;", "("), ("&#41;", ")"), ("&#45;", "-"), ("&#46;", "."),
                                ("&#58;", ":"), ("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
            out = out.replacingOccurrences(of: entity, with: value)
        }
        return out
    }
}
