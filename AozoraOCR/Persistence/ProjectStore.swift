import Foundation
import SQLite3

/// Stores the complete project as a single transactional snapshot inside a package.
final class ProjectStore {
    enum StoreError: LocalizedError {
        case sqlite(String)
        case missingSnapshot
        var errorDescription: String? {
            switch self {
            case .sqlite(let message): return "プロジェクトの保存に失敗しました: \(message)"
            case .missingSnapshot: return "プロジェクトのデータが見つかりません。"
            }
        }
    }
    let packageURL: URL
    private var database: OpaquePointer?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(url: URL, create: Bool = false) throws {
        packageURL = url
        if create {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            for name in ["Thumbnails", "Cache"] {
                try FileManager.default.createDirectory(at: url.appendingPathComponent(name), withIntermediateDirectories: true)
            }
        }
        let path = url.appendingPathComponent("project.sqlite").path
        guard create || FileManager.default.fileExists(atPath: path) else { throw StoreError.missingSnapshot }
        guard sqlite3_open(path, &database) == SQLITE_OK else { throw error() }
        try execute("PRAGMA journal_mode=WAL")
        try execute("CREATE TABLE IF NOT EXISTS snapshot (id INTEGER PRIMARY KEY CHECK(id = 1), data BLOB NOT NULL)")
    }
    deinit { sqlite3_close(database) }

    func save<T: Encodable>(_ value: T) throws {
        let data = try JSONEncoder().encode(value)
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "INSERT OR REPLACE INTO snapshot (id, data) VALUES (1, ?)", -1, &statement, nil) == SQLITE_OK else { throw error() }
        defer { sqlite3_finalize(statement) }
        let status = data.withUnsafeBytes { bytes in
            sqlite3_bind_blob(statement, 1, bytes.baseAddress, Int32(bytes.count), Self.transient)
        }
        guard status == SQLITE_OK, sqlite3_step(statement) == SQLITE_DONE else { throw error() }
    }
    func load<T: Decodable>(_ type: T.Type) throws -> T {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "SELECT data FROM snapshot WHERE id = 1", -1, &statement, nil) == SQLITE_OK else { throw error() }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW, let bytes = sqlite3_column_blob(statement, 0) else { throw StoreError.missingSnapshot }
        return try JSONDecoder().decode(type, from: Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0))))
    }
    private func execute(_ sql: String) throws {
        guard sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK else { throw error() }
    }
    private func error() -> StoreError { .sqlite(database.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLiteを開けません") }
}

enum SourceBookmark {
    static func make(for url: URL) throws -> Data {
        try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
    }
    static func resolve(_ data: Data) throws -> (url: URL, stale: Bool) {
        var stale = false
        let url = try URL(resolvingBookmarkData: data, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &stale)
        return (url, stale)
    }
}
