import Foundation
import SQLite3

/// The SQLite database of one conversion session. Not thread-safe.
final class SessionDatabase {
    struct Track {
        let id: Int64
        let source: Int
        let start: Double
        let end: Double
    }

    /// A track as stored, for reading the results.
    struct Entry {
        let source: Int
        let position: Int
        let start: Double
        let end: Double
        let file: String?
        let original: (source: Int, position: Int)?
    }

    private enum Value {
        case int(Int64), real(Double), text(String), blob(Data)
    }

    private var handle: OpaquePointer?

    /// Creates an empty database; the one of the previous session is removed.
    init(url: URL) throws {
        for suffix in ["", "-journal"] {
            let file = URL(filePath: url.path(percentEncoded: false) + suffix)
            if FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) {
                try FileManager.default.removeItem(at: file)
            }
        }
        guard sqlite3_open(url.path(percentEncoded: false), &handle) == SQLITE_OK else { throw failure() }
        try run("""
            CREATE TABLE session (started_at REAL NOT NULL, finished_at REAL, layout TEXT NOT NULL,
                name TEXT NOT NULL, skip_duplicates INTEGER NOT NULL, output TEXT NOT NULL)
            """)
        try run("""
            CREATE TABLE source (id INTEGER PRIMARY KEY, path TEXT NOT NULL, duration REAL, error TEXT)
            """)
        try run("""
            CREATE TABLE track (id INTEGER PRIMARY KEY, source_id INTEGER NOT NULL REFERENCES source,
                position INTEGER NOT NULL, start REAL NOT NULL, end REAL NOT NULL, curve BLOB NOT NULL,
                duplicate_of INTEGER REFERENCES track, file TEXT, UNIQUE (source_id, position))
            """)
    }

    /// Opens the database of the last session for reading.
    init(existing url: URL) throws {
        guard sqlite3_open_v2(url.path(percentEncoded: false), &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            throw failure()
        }
    }

    deinit {
        sqlite3_close(handle)
    }

    func start(_ options: SplitOptions, sources: [URL]) throws {
        try transaction {
            try run("INSERT INTO session VALUES (?, NULL, ?, ?, ?, ?)", [
                .real(Date.now.timeIntervalSince1970), .text(options.layout.rawValue), .text(options.name),
                .int(options.skipDuplicates ? 1 : 0), .text(options.output.path(percentEncoded: false))])
            for (index, url) in sources.enumerated() {
                try run("INSERT INTO source (id, path) VALUES (?, ?)",
                        [.int(Int64(index)), .text(url.path(percentEncoded: false))])
            }
        }
    }

    func finish() throws {
        try run("UPDATE session SET finished_at = ?", [.real(Date.now.timeIntervalSince1970)])
    }

    func setError(_ message: String, source: Int) throws {
        try run("UPDATE source SET error = ? WHERE id = ?", [.text(message), .int(Int64(source))])
    }

    func add(_ analysis: MixAnalysis, source: Int) throws {
        try transaction {
            try run("UPDATE source SET duration = ? WHERE id = ?", [.real(analysis.duration), .int(Int64(source))])
            for (position, track) in analysis.tracks.enumerated() {
                try run("INSERT INTO track (source_id, position, start, end, curve) VALUES (?, ?, ?, ?, ?)", [
                    .int(Int64(source)), .int(Int64(position)), .real(track.start), .real(track.end),
                    .blob(track.curve.withUnsafeBytes { Data($0) })])
            }
        }
    }

    /// Finds the repeated tracks of the session; the first copy stays.
    func markDuplicates() throws {
        var ids: [Int64] = [], curves: [[Float]] = []
        try query("SELECT id, curve FROM track ORDER BY source_id, position") { row in
            ids.append(sqlite3_column_int64(row, 0))
            let count = Int(sqlite3_column_bytes(row, 1)) / MemoryLayout<Float>.size
            curves.append([Float](unsafeUninitializedCapacity: count) { buffer, used in
                if count > 0 { memcpy(buffer.baseAddress!, sqlite3_column_blob(row, 1), count * MemoryLayout<Float>.size) }
                used = count
            })
        }
        let originals = DuplicateFinder.duplicates(in: curves)
        try transaction {
            for case let (id, original?) in zip(ids, originals) {
                try run("UPDATE track SET duplicate_of = ? WHERE id = ?", [.int(ids[original]), .int(id)])
            }
        }
    }

    /// The tracks to write, in order.
    func tracksToExport() throws -> [Track] {
        var tracks: [Track] = []
        try query("""
            SELECT id, source_id, start, end FROM track WHERE duplicate_of IS NULL ORDER BY source_id, position
            """) { row in
            tracks.append(Track(id: sqlite3_column_int64(row, 0), source: Int(sqlite3_column_int64(row, 1)),
                                start: sqlite3_column_double(row, 2), end: sqlite3_column_double(row, 3)))
        }
        return tracks
    }

    func entries() throws -> [Entry] {
        var entries: [Entry] = []
        try query("""
            SELECT t.source_id, t.position, t.start, t.end, t.file, o.source_id, o.position
            FROM track t LEFT JOIN track o ON t.duplicate_of = o.id ORDER BY t.source_id, t.position
            """) { row in
            let isDuplicate = sqlite3_column_type(row, 5) != SQLITE_NULL
            entries.append(Entry(
                source: Int(sqlite3_column_int64(row, 0)), position: Int(sqlite3_column_int64(row, 1)),
                start: sqlite3_column_double(row, 2), end: sqlite3_column_double(row, 3),
                file: sqlite3_column_text(row, 4).map { String(cString: $0) },
                original: isDuplicate ? (Int(sqlite3_column_int64(row, 5)), Int(sqlite3_column_int64(row, 6))) : nil))
        }
        return entries
    }

    /// The number of skipped tracks of each source.
    func duplicateCounts() throws -> [Int: Int] {
        var counts: [Int: Int] = [:]
        try query("SELECT source_id, COUNT(duplicate_of) FROM track GROUP BY source_id") { row in
            counts[Int(sqlite3_column_int64(row, 0))] = Int(sqlite3_column_int64(row, 1))
        }
        return counts
    }

    func setFile(_ url: URL, track: Int64) throws {
        try run("UPDATE track SET file = ? WHERE id = ?", [.text(url.path(percentEncoded: false)), .int(track)])
    }

    private func transaction(_ body: () throws -> Void) throws {
        try run("BEGIN")
        do {
            try body()
            try run("COMMIT")
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    private func run(_ sql: String, _ values: [Value] = []) throws {
        try query(sql, values) { _ in }
    }

    private func query(_ sql: String, _ values: [Value] = [], row: (OpaquePointer) -> Void) throws {
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &prepared, nil) == SQLITE_OK, let statement = prepared else {
            throw failure()
        }
        defer { sqlite3_finalize(statement) }
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (index, value) in values.enumerated() {
            let i = Int32(index + 1)
            let status = switch value {
            case .int(let value): sqlite3_bind_int64(statement, i, value)
            case .real(let value): sqlite3_bind_double(statement, i, value)
            case .text(let value): sqlite3_bind_text(statement, i, value, -1, copy)
            case .blob(let value): value.withUnsafeBytes {
                sqlite3_bind_blob(statement, i, $0.baseAddress, Int32($0.count), copy)
            }
            }
            guard status == SQLITE_OK else { throw failure() }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: row(statement)
            case SQLITE_DONE: return
            default: throw failure()
            }
        }
    }

    private func failure() -> SplitError {
        SplitError("Session database: \(String(cString: sqlite3_errmsg(handle)))")
    }
}
