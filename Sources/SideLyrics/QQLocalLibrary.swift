import Foundation
import SQLite3

/// QQ Music's own song library, read to learn the songmid of the track being played.
///
/// The client records every song it has played or collected, songmid included, in a SQLite
/// file inside its container. A hit replaces the online search — and its risk of picking
/// another version of the song — with the exact id the client itself uses. Reading another
/// app's container needs the user's consent (the "access data from other apps" prompt, or
/// Full Disk Access); without it, or if the schema ever changes, lookups just miss.
/// The `SONGS` table keeps the songmid in K_SONG_RESERVE1 and the duration in milliseconds
/// in K_SONG_RESERVE12 (documented by the Lyrimuse project and confirmed against a real library).
final class QQLocalLibrary {
    enum Access { case unknown, readable, denied, unavailable }

    private let path: String
    private let lock = NSLock()
    private var currentAccess = Access.unknown

    var access: Access {
        lock.lock()
        defer { lock.unlock() }
        return currentAccess
    }

    init(path: String = NSHomeDirectory() + "/Library/Containers/com.tencent.QQMusicMac/Data/Library/Application Support/QQMusicMac/qqmusic.sqlite") {
        self.path = path
    }

    func songMID(for track: Track) -> String? {
        guard let rows = readSongs() else { return nil }
        let title = track.title.matchKey, plainTitle = track.title.withoutVersionSuffix.matchKey
        let artist = track.artist.matchKey
        var best: (mid: String, exact: Bool, delta: Double)?
        for row in rows {
            let exact = row.name.matchKey == title
            guard exact || row.name.withoutVersionSuffix.matchKey == plainTitle else { continue }
            // Same title is not enough: live cuts, remixes and covers share it.
            let hasDuration = track.duration > 0 && row.seconds > 0
            let delta = hasDuration ? abs(row.seconds - track.duration) : 0
            guard !hasDuration || delta <= 2 else { continue }
            if artist.isEmpty {
                guard exact, hasDuration else { continue }
            } else {
                guard Self.sameArtist(artist, row.singer.matchKey) else { continue }
            }
            if let current = best, (current.exact && !exact) || (current.exact == exact && current.delta <= delta) { continue }
            best = (row.mid, exact, delta)
        }
        NSLog("SideLyrics: QQ Music library lookup %@ (%d songs)", best == nil ? "missed" : "hit", rows.count)
        return best?.mid
    }

    // MARK: - Reading

    private struct Row { let mid: String; let name: String; let singer: String; let seconds: Double }
    /// Far more than a personal library holds; only a guard against reading without bound.
    private static let maximumRows = 50_000

    private func readSongs() -> [Row]? {
        var info = stat()
        guard stat(path, &info) == 0 else {
            update(errno == EPERM || errno == EACCES ? .denied : .unavailable)
            return nil
        }
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            update(.denied)
            return nil
        }
        sqlite3_busy_timeout(db, 500)
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(db, "SELECT name, singer, K_SONG_RESERVE1, K_SONG_RESERVE12 FROM SONGS", -1, &statement, nil) == SQLITE_OK else {
            // Unreadable file or a schema we do not know.
            update(sqlite3_errcode(db) == SQLITE_AUTH || sqlite3_errcode(db) == SQLITE_CANTOPEN ? .denied : .unavailable)
            return nil
        }
        var rows = [Row]()
        var result = sqlite3_step(statement)
        while result == SQLITE_ROW, rows.count < Self.maximumRows {
            func text(_ column: Int32) -> String { sqlite3_column_text(statement, column).map { String(cString: $0) } ?? "" }
            let row = Row(mid: text(2), name: text(0), singer: text(1), seconds: sqlite3_column_double(statement, 3) / 1000)
            if !row.mid.isEmpty, !row.name.isEmpty { rows.append(row) }
            result = sqlite3_step(statement)
        }
        if result == SQLITE_ROW { result = SQLITE_DONE }
        // A busy database (the client writes it on every track change) is a miss, not a state.
        guard result == SQLITE_DONE else { return nil }
        update(.readable)
        return rows
    }

    private func update(_ access: Access) {
        lock.lock()
        let changed = currentAccess != access
        currentAccess = access
        lock.unlock()
        if changed { NSLog("SideLyrics: QQ Music library is \(access)") }
    }

    // MARK: - Matching

    private static func sameArtist(_ a: String, _ b: String) -> Bool {
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a.contains(b) || b.contains(a) { return true }
        let separators = CharacterSet(charactersIn: "/、&,;，；")
        let names = Set(a.components(separatedBy: separators).filter { !$0.isEmpty })
        return b.components(separatedBy: separators).contains { names.contains($0) }
    }
}
