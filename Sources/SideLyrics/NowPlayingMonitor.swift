import AppKit

/// Tracks the playback position between the sparse reports a player publishes.
///
/// NetEase Cloud Music publishes exact positions, which are taken as they are; only a track
/// start needs care, because the "0" arrives some 0.4 s after the song began (measured here;
/// the song starts at the play signal, as Lyrimuse also found).
///
/// QQ Music publishes `elapsed` only around a few events and always as a whole number of
/// seconds, so a report cannot be taken at face value (lyrics would run up to a second late).
/// The clock keeps bounds on the true position and reads each report by what caused it.
/// The seek truncation was measured here; the other figures are from Lyrimuse's measurements
/// against QQ Music's own desktop lyrics (github.com/Yudaotor/lyrimuse, LocalPlaybackSource):
///
/// - Seek, or the paused report sent on resume: truncated, so the truth is in [E, E + 1).
/// - Track start ("0"): published about 0.12 s into the song when it trails the play signal.
/// - A report during steady playback: sent as the playhead crosses a whole second, so the
///   truth is exactly E (occasionally E + 1). QQ Music sends one right after a resume.
/// - Resume: sound starts about 0.12 s after the play signal.
final class PlaybackClock {
    private var low = 0.0
    private var high = 0.0
    private var baseTime = 0.0
    private var running = false
    private var playingSince: Double?
    private var lastReport: (elapsed: Double?, timestamp: Double?) = (nil, nil)
    private var duration = 0.0

    /// Tolerance for the delay between a play/pause and us noticing it.
    private let slack = 0.15
    /// How far off we may be for a report to still count as a whole-second crossing, not a seek.
    private let tickTolerance = 0.6
    private let lateStartLead = 0.12
    private let lateStartMinGap = 0.15
    /// How long after the play signal a precise player's track-start report may arrive and
    /// still mean "started at the play signal"; later than that it is something else.
    private let lateStartGapRange = 0.15...0.8
    /// Assumed lateness of a precise player's track-start report when the play signal was
    /// not seen (we launched mid-song); the two measured here were 0.24 s and 0.48 s late.
    private let unseenStartLead = 0.3
    private let startSpread = 0.07
    private let resumeAudioLag = 0.12

    func position(at now: Double = Date().timeIntervalSince1970) -> Double {
        let position = (low + high) / 2 + (running ? now - baseTime : 0)
        return duration > 0 ? min(max(position, 0), duration + 1) : max(position, 0)
    }

    /// - Parameter wholeSeconds: the player truncates its reports to whole seconds (QQ Music).
    func update(elapsed: Double?, timestamp: Double?, rate: Double?, playing: Bool, duration: Double, now: Double, reset: Bool,
                wholeSeconds: Bool = true) {
        let previousDuration = self.duration
        self.duration = duration
        let advance = running ? now - baseTime : 0
        var bounds = (low: low + advance, high: high + advance)
        let resumed = playing && !running
        // The first update is us launching, not a play signal.
        if resumed { playingSince = baseTime > 0 ? now : nil }

        if reset || elapsed != lastReport.elapsed || timestamp != lastReport.timestamp {
            lastReport = (elapsed, timestamp)
            let value = elapsed ?? 0
            let moving = (rate ?? 0) > 0
            let sinceReport = moving ? max(now - (timestamp ?? now), 0) : 0
            guard wholeSeconds else {
                var position = value + sinceReport
                if value == 0, moving {
                    if let playingSince {
                        if lateStartGapRange.contains((timestamp ?? now) - playingSince) { position = now - playingSince }
                    } else {
                        position += unseenStartLead
                    }
                }
                (low, high) = (position, position)
                baseTime = now
                running = playing
                return
            }
            let floored = (low: value + sinceReport, high: value + 1 + sinceReport)
            let consistent = !reset && floored.low <= bounds.high + slack && bounds.low <= floored.high + slack
            let wrapped = !reset && previousDuration > 0 && bounds.high >= previousDuration - 2

            // Whole-second crossing: exactly E or E + 1, whichever we were closer to.
            let middle = (bounds.low + bounds.high) / 2
            let crossing = abs(floored.low - middle) <= abs(floored.high - middle) ? floored.low : floored.high

            if value != value.rounded(.down) {
                bounds = (floored.low, floored.low)
            } else if !reset, moving, playing, abs(crossing - middle) <= tickTolerance {
                bounds = (crossing, crossing)
            } else if consistent {
                let low = max(bounds.low, floored.low), high = min(bounds.high, floored.high)
                // Within the slack the two can miss each other slightly; settle in between.
                bounds = low <= high ? (low, high) : ((low + high) / 2, (low + high) / 2)
            } else if value == 0 {
                // Without a recent play signal (we just launched) assume the usual late report.
                let gap = playingSince.map { (timestamp ?? now) - $0 } ?? -1
                let lead = (0..<lateStartMinGap).contains(gap) ? 0 : lateStartLead
                bounds = (max(lead - startSpread, 0) + sinceReport, lead + startSpread + sinceReport)
            } else if value == 1, wrapped {
                // Single-track repeat restarts with a "1" sent as the playhead reaches 1.0.
                bounds = (floored.low, floored.low)
            } else {
                bounds = floored
            }
        } else if resumed, !reset, wholeSeconds {
            bounds = (bounds.low - resumeAudioLag, bounds.high - resumeAudioLag)
        }
        (low, high) = bounds
        baseTime = now
        running = playing
    }
}

/// Follows the supported players through the system now-playing service (MediaRemote).
///
/// The helper reports every app with a now-playing session. Among the supported players the
/// one that is playing is followed; if several play at once, the one the system itself treats
/// as now playing (the last to start).
///
/// Since macOS 15.4 only Apple-signed processes may read MediaRemote, so the queries run in a
/// helper dylib hosted by /usr/bin/perl, which talks to us over pipes.
final class NowPlayingMonitor {
    private(set) var track: Track?
    private(set) var isPlaying = false
    var onChange: (() -> Void)?
    var position: Double { clock.position() }

    private let clock = PlaybackClock()
    private var process: Process?
    private var input: FileHandle?
    private var buffer = Data()
    private var startedPlaying = [Player: Double]()

    private static let perlScript = """
        my $lib = DynaLoader::dl_load_file($ARGV[0], 0) or die DynaLoader::dl_error();
        my $sym = DynaLoader::dl_find_symbol($lib, "np_run") or die "np_run not found";
        DynaLoader::dl_install_xsub("main::np_run", $sym);
        &main::np_run();
        """

    func start() {
        guard let helper = helperURL else {
            NSLog("SideLyrics: libnpbridge.dylib not found")
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        process.arguments = ["-MDynaLoader", "-e", Self.perlScript, helper.path]
        let stdin = Pipe(), stdout = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        stdout.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { handle.readabilityHandler = nil; return }
            DispatchQueue.main.async { self?.consume(data) }
        }
        process.terminationHandler = { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { self?.start() }
        }
        do {
            try process.run()
            self.process = process
            input = stdin.fileHandleForWriting
        } catch {
            NSLog("SideLyrics: failed to start helper: \(error)")
        }
    }

    func stop() {
        process?.terminationHandler = nil
        process?.terminate()
    }

    /// `toggle`, `next` or `prev`, addressed to the player being followed.
    func send(_ command: String) {
        let line = track.map { "\(command) \($0.player.bundleID)" } ?? command
        try? input?.write(contentsOf: Data((line + "\n").utf8))
    }

    private var helperURL: URL? {
        let candidates = [Bundle.main.url(forResource: "libnpbridge", withExtension: "dylib"),
                          Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("libnpbridge.dylib")]
        guard let url = candidates.compactMap({ $0 }).first(where: { FileManager.default.fileExists(atPath: $0.path) })
        else { return nil }
        return Self.unquarantined(url)
    }

    /// A downloaded app keeps the quarantine attribute on its files even after the user lets
    /// it open, and the system then refuses to load the helper into perl ("library load
    /// disallowed by system policy"). The bundle may be translocated to a read-only mount, so
    /// rather than clearing the attribute, load a byte copy (written without it) from Caches.
    private static func unquarantined(_ url: URL) -> URL {
        guard getxattr(url.path, "com.apple.quarantine", nil, 0, 0, 0) >= 0,
              let data = try? Data(contentsOf: url),
              let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        else { return url }
        let dir = caches.appendingPathComponent(Bundle.main.bundleIdentifier ?? "SideLyrics")
        let copy = dir.appendingPathComponent(url.lastPathComponent)
        if (try? Data(contentsOf: copy)) != data {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            guard (try? data.write(to: copy)) != nil else { return url }
        }
        return copy
    }

    private func consume(_ data: Data) {
        buffer.append(data)
        while let newline = buffer.firstIndex(of: 0x0a) {
            let line = buffer[buffer.startIndex..<newline]
            buffer.removeSubrange(buffer.startIndex...newline)
            if let json = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] { apply(json) }
        }
    }

    private struct Session {
        let player: Player
        let pid: Int32
        let playing: Bool
        let info: [String: Any]
    }

    private func apply(_ json: [String: Any]) {
        let now = (json["now"] as? NSNumber)?.doubleValue ?? Date().timeIntervalSince1970
        let sessions = (json["clients"] as? [[String: Any]] ?? []).compactMap { client -> Session? in
            let pid = (client["pid"] as? NSNumber)?.int32Value ?? 0
            // Older systems report only the pid of the one app they expose.
            let bundle = client["bundle"] as? String ?? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
            guard let player = Player(bundleID: bundle), let title = client["title"] as? String, !title.isEmpty else { return nil }
            return Session(player: player, pid: pid, playing: (client["playing"] as? NSNumber)?.boolValue ?? false, info: client)
        }
        for player in Player.allCases {
            if sessions.contains(where: { $0.player == player && $0.playing }) {
                if startedPlaying[player] == nil { startedPlaying[player] = now }
            } else {
                startedPlaying[player] = nil
            }
        }
        let session = followed(among: sessions, focus: (json["focus"] as? NSNumber)?.int32Value ?? 0)

        func number(_ key: String) -> Double? { (session?.info[key] as? NSNumber)?.doubleValue }
        let newTrack = session.map {
            Track(title: $0.info["title"] as? String ?? "", artist: $0.info["artist"] as? String ?? "",
                  album: $0.info["album"] as? String ?? "", duration: number("duration") ?? 0, player: $0.player)
        }
        let changed = newTrack != track
        track = newTrack
        isPlaying = session?.playing ?? false
        clock.update(elapsed: number("elapsed"), timestamp: number("timestamp"), rate: number("rate"),
                     playing: isPlaying, duration: newTrack?.duration ?? 0, now: now, reset: changed,
                     wholeSeconds: newTrack?.player.reportsWholeSeconds ?? true)
        onChange?()
    }

    private func followed(among sessions: [Session], focus: Int32) -> Session? {
        let playing = sessions.filter(\.playing)
        if playing.count == 1 { return playing[0] }
        if playing.count > 1 {
            return playing.first { $0.pid == focus } ?? playing.max { (startedPlaying[$0.player] ?? 0) < (startedPlaying[$1.player] ?? 0) }
        }
        // Nothing is playing: stay with the player we were following.
        return sessions.first { $0.player == track?.player } ?? sessions.first { $0.pid == focus } ?? sessions.first
    }
}
