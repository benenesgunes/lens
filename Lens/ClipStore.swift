import Foundation
import SQLite3

struct Clip {
    let id: Int64
    let text: String
    let pinned: Bool
    let date: Date
}

final class ClipStore {
    private var database: OpaquePointer?
    private enum Failure: Error { case database }

    init(directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                 attributes: [.posixPermissions: 0o700])
        let file = directory.appendingPathComponent("Clipboard.sqlite")
        guard sqlite3_open(file.path, &database) == SQLITE_OK else { throw Failure.database }
        try run("PRAGMA secure_delete = ON")
        try run("""
            CREATE TABLE IF NOT EXISTS clips (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                text TEXT NOT NULL UNIQUE,
                copied REAL NOT NULL,
                pinned INTEGER NOT NULL DEFAULT 0
            )
            """)
        for (name, event) in [("limit_history", "INSERT"), ("limit_after_unpin", "UPDATE OF pinned")] {
            try run("""
                CREATE TRIGGER IF NOT EXISTS \(name) AFTER \(event) ON clips WHEN NEW.pinned = 0
                BEGIN
                    DELETE FROM clips WHERE id IN (
                        SELECT id FROM clips WHERE pinned = 0 ORDER BY copied DESC, id DESC LIMIT -1 OFFSET 100
                    );
                END
                """)
        }
    }

    deinit { sqlite3_close(database) }

    func record(_ text: String, now: Date = Date()) throws {
        try run("""
            INSERT INTO clips(text, copied) VALUES (?, ?)
            ON CONFLICT(text) DO UPDATE SET copied = excluded.copied
            """) { statement in
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            guard sqlite3_bind_text(statement, 1, text, Int32(text.utf8.count), transient) == SQLITE_OK,
                  sqlite3_bind_double(statement, 2, now.timeIntervalSince1970) == SQLITE_OK
            else { throw Failure.database }
        }
    }

    func expire(now: Date = Date()) throws {
        let cutoff = now.addingTimeInterval(-7 * 86400).timeIntervalSince1970
        try run("DELETE FROM clips WHERE pinned = 0 AND copied < ?") { statement in
            sqlite3_bind_double(statement, 1, cutoff)
        }
    }

    func clips() throws -> [Clip] {
        let query = "SELECT id, text, pinned, copied FROM clips ORDER BY pinned DESC, copied DESC, id DESC"
        return try prepared(query) { statement in
            var results: [Clip] = []
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_ROW:
                    guard let bytes = sqlite3_column_text(statement, 1) else { throw Failure.database }
                    let count = Int(sqlite3_column_bytes(statement, 1))
                    let text = String(decoding: UnsafeBufferPointer(start: bytes, count: count), as: UTF8.self)
                    results.append(Clip(id: sqlite3_column_int64(statement, 0), text: text,
                                        pinned: sqlite3_column_int(statement, 2) != 0,
                                        date: Date(timeIntervalSince1970: sqlite3_column_double(statement, 3))))
                case SQLITE_DONE: return results
                default: throw Failure.database
                }
            }
        }
    }

    func togglePin(_ id: Int64) throws {
        try run("UPDATE clips SET pinned = 1 - pinned WHERE id = ?") { statement in
            sqlite3_bind_int64(statement, 1, id)
        }
    }

    func remove(_ id: Int64) throws {
        try run("DELETE FROM clips WHERE id = ?") { statement in
            sqlite3_bind_int64(statement, 1, id)
        }
    }

    func clear(includingPins: Bool) throws {
        try run(includingPins ? "DELETE FROM clips" : "DELETE FROM clips WHERE pinned = 0")
    }

    private func run(_ sql: String, bind: (OpaquePointer) throws -> Void = { _ in }) throws {
        try prepared(sql) { statement in
            try bind(statement)
            var result = sqlite3_step(statement)
            while result == SQLITE_ROW { result = sqlite3_step(statement) }
            guard result == SQLITE_DONE else { throw Failure.database }
        }
    }

    private func prepared<T>(_ sql: String, execute: (OpaquePointer) throws -> T) throws -> T {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
            throw Failure.database
        }
        defer { sqlite3_finalize(statement) }
        return try execute(statement)
    }
}
