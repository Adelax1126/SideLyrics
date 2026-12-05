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

    /// The same lyrics on a time axis moved by `offset` seconds.
    func shifted(by offset: Double) -> Lyrics {
        guard offset != 0 else { return self }
        return Lyrics(lines: lines.map { line in
            LyricLine(start: line.start + offset, duration: line.duration, text: line.text,
                      words: line.words.map { LyricWord(start: $0.start + offset, duration: $0.duration, range: $0.range) })
        })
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
            let pieces = qrcWord.matches(in: body, range: NSRange(location: 0, length: bodyNS.length)).map { w in
                (bodyNS.substring(with: w.range(at: 1)), Double(bodyNS.substring(with: w.range(at: 2)))! / 1000,
                 Double(bodyNS.substring(with: w.range(at: 3)))! / 1000)
            }
            if let line = wordTimedLine(start: start, duration: duration, pieces: pieces, fallback: body) { lines.append(line) }
        }
        return lines.isEmpty ? nil : Lyrics(lines: lines.sorted { $0.start < $1.start })
    }

    /// A line assembled from timed pieces, trimmed of surrounding whitespace with the word
    /// ranges kept aligned. `fallback` is the text of a line that carries no word timing.
    private static func wordTimedLine(start: Double, duration: Double, pieces: [(text: String, start: Double, duration: Double)],
                                      fallback: String) -> LyricLine? {
        var text = ""
        var words = [LyricWord]()
        for piece in pieces {
            let location = (text as NSString).length
            text += piece.text
            words.append(LyricWord(start: piece.start, duration: max(piece.duration, 0.001),
                                   range: NSRange(location: location, length: (piece.text as NSString).length)))
        }
        if words.isEmpty { text = fallback }
        let leading = text.prefix { $0 == " " || $0 == "\u{3000}" }.utf16.count
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return nil }
        let trimmedLength = (trimmed as NSString).length
        let shifted = words.compactMap { word -> LyricWord? in
            let lower = max(word.range.location - leading, 0)
            let upper = min(word.range.location + word.range.length - leading, trimmedLength)
            guard upper > lower else { return nil }
            return LyricWord(start: word.start, duration: word.duration, range: NSRange(location: lower, length: upper - lower))
        }
        return LyricLine(start: start, duration: duration, text: trimmed, words: shifted)
    }

    // MARK: - YRC (NetEase, word-level)

    private static let yrcLine = try! NSRegularExpression(pattern: "^\\[(\\d+),(\\d+)\\](.*)$")
    private static let yrcTag = try! NSRegularExpression(pattern: "\\((\\d+),(\\d+),-?\\d+\\)")

    /// NetEase's word-timed format: `[start,duration](start,duration,0)word(start,duration,0)word…`
    /// with the tag before each word, times in milliseconds.
    static func parse(yrc: String) -> Lyrics? {
        var lines = [LyricLine]()
        for raw in yrc.components(separatedBy: .newlines) {
            if let credit = creditLine(raw) {
                lines.append(LyricLine(start: credit.start, duration: 0, text: credit.text, words: []))
                continue
            }
            let rawNS = raw as NSString
            guard let m = yrcLine.firstMatch(in: raw, range: NSRange(location: 0, length: rawNS.length)) else { continue }
            let body = rawNS.substring(with: m.range(at: 3)) as NSString
            let tags = yrcTag.matches(in: body as String, range: NSRange(location: 0, length: body.length))
            let pieces = tags.enumerated().map { index, tag -> (String, Double, Double) in
                let textStart = tag.range.location + tag.range.length
                let textEnd = index + 1 < tags.count ? tags[index + 1].range.location : body.length
                return (body.substring(with: NSRange(location: textStart, length: textEnd - textStart)),
                        Double(body.substring(with: tag.range(at: 1)))! / 1000, Double(body.substring(with: tag.range(at: 2)))! / 1000)
            }
            if let line = wordTimedLine(start: Double(rawNS.substring(with: m.range(at: 1)))! / 1000,
                                        duration: Double(rawNS.substring(with: m.range(at: 2)))! / 1000,
                                        pieces: pieces, fallback: body as String) {
                lines.append(line)
            }
        }
        return lines.isEmpty ? nil : Lyrics(lines: withLinearDurations(lines.sorted { $0.start < $1.start }))
    }

    /// NetEase puts credits ("作词: …") in JSON lines: `{"t": ms, "c": [{"tx": "…"}, …]}`.
    private static func creditLine(_ raw: String) -> (start: Double, text: String)? {
        guard raw.hasPrefix("{"), let object = (try? JSONSerialization.jsonObject(with: Data(raw.utf8))) as? [String: Any],
              let parts = object["c"] as? [[String: Any]] else { return nil }
        let text = parts.compactMap { $0["tx"] as? String }.joined().trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : (((object["t"] as? NSNumber)?.doubleValue ?? 0) / 1000, text)
    }

    /// Gives lines without word timing a duration for their linear fill: up to the next line,
    /// capped so that interludes do not make it crawl.
    private static func withLinearDurations(_ lines: [LyricLine]) -> [LyricLine] {
        lines.enumerated().map { index, line in
            guard line.words.isEmpty, line.duration <= 0 else { return line }
            let natural = max(3, Double(line.text.count) * 0.5)
            let gap = index + 1 < lines.count ? lines[index + 1].start - line.start : natural
            return LyricLine(start: line.start, duration: min(gap, natural), text: line.text, words: [])
        }
    }

    // MARK: - LRC (line-level)

    private static let lrcTag = try! NSRegularExpression(pattern: "\\[(\\d+):(\\d+(?:[.:]\\d+)?)\\]")

    static func parse(lrc: String) -> Lyrics? {
        var lines = [LyricLine]()
        for raw in unescape(lrc).components(separatedBy: .newlines) {
            if let credit = creditLine(raw) {
                lines.append(LyricLine(start: credit.start, duration: 0, text: credit.text, words: []))
                continue
            }
            let ns = raw as NSString
            let tags = lrcTag.matches(in: raw, range: NSRange(location: 0, length: ns.length))
            guard let last = tags.last else { continue }
            let text = ns.substring(from: last.range.location + last.range.length).trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { continue }
            for tag in tags {
                let minutes = Double(ns.substring(with: tag.range(at: 1))) ?? 0
                let seconds = Double(ns.substring(with: tag.range(at: 2)).replacingOccurrences(of: ":", with: ".")) ?? 0
                lines.append(LyricLine(start: minutes * 60 + seconds, duration: 0, text: text, words: []))
            }
        }
        return lines.isEmpty ? nil : Lyrics(lines: withLinearDurations(lines.sorted { $0.start < $1.start }))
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
