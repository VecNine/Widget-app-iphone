import Foundation
import SQLite3

/// Parameter value bound into a read-only SQLite prepared statement.
public enum SQLiteBindValue: Sendable {
    case int(Int64)
    case text(String)
}

/// Thin, zero-dependency, thread-safe wrapper around Apple's built-in `SQLite3` C API
/// configured specifically for read-only, low-RAM WidgetKit queries.
public final class SQLiteReadOnlyDatabase: @unchecked Sendable {
    private var handle: OpaquePointer?
    private let lock = NSLock()
    private static let transientDestructor = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(path: String) throws {
        guard FileManager.default.fileExists(atPath: path) else {
            throw KrakowTransitError.databaseNotFound(path)
        }
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        let rc = sqlite3_open_v2(path, &db, flags, nil)
        guard rc == SQLITE_OK, let opened = db else {
            let msg = db.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "code \(rc)"
            if let db { sqlite3_close(db) }
            throw KrakowTransitError.sqliteOpenFailed(msg)
        }
        // Keep SQLite page cache tiny (~1 MB) so Widget Extension stays far below its 30 MB limit.
        sqlite3_exec(opened, "PRAGMA cache_size = -1024; PRAGMA query_only = ON;", nil, nil, nil)
        self.handle = opened
    }

    deinit {
        if let handle {
            sqlite3_close_v2(handle)
        }
    }

    /// Executes a read-only SQL query and maps each stepped row through `transform`.
    public func query<Row>(
        _ sql: String,
        bindings: [SQLiteBindValue] = [],
        mapRow: (SQLiteRow) throws -> Row
    ) throws -> [Row] {
        try lock.withLock {
            guard let handle else {
                throw KrakowTransitError.sqliteQueryFailed("Database closed")
            }

            var statement: OpaquePointer?
            let prepareRC = sqlite3_prepare_v2(handle, sql, -1, &statement, nil)
            guard prepareRC == SQLITE_OK, let stmt = statement else {
                let msg = String(cString: sqlite3_errmsg(handle))
                throw KrakowTransitError.sqliteQueryFailed(msg)
            }
            defer { sqlite3_finalize(stmt) }

            for (index, value) in bindings.enumerated() {
                let paramIndex = Int32(index + 1)
                let bindRC: Int32
                switch value {
                case .int(let intValue):
                    bindRC = sqlite3_bind_int64(stmt, paramIndex, intValue)
                case .text(let stringValue):
                    bindRC = stringValue.withCString { cStr in
                        sqlite3_bind_text(stmt, paramIndex, cStr, -1, Self.transientDestructor)
                    }
                }
                guard bindRC == SQLITE_OK else {
                    let msg = String(cString: sqlite3_errmsg(handle))
                    throw KrakowTransitError.sqliteQueryFailed(msg)
                }
            }

            var rows: [Row] = []
            let rowWrapper = SQLiteRow(statement: stmt)
            while true {
                let stepRC = sqlite3_step(stmt)
                if stepRC == SQLITE_ROW {
                    rows.append(try mapRow(rowWrapper))
                } else if stepRC == SQLITE_DONE {
                    break
                } else {
                    let msg = String(cString: sqlite3_errmsg(handle))
                    throw KrakowTransitError.sqliteQueryFailed(msg)
                }
            }
            return rows
        }
    }
}

/// Safe column accessor for an active SQLite row.
public struct SQLiteRow {
    private let statement: OpaquePointer

    init(statement: OpaquePointer) {
        self.statement = statement
    }

    public func int(_ column: Int32) -> Int {
        Int(sqlite3_column_int64(statement, column))
    }

    public func int64(_ column: Int32) -> Int64 {
        sqlite3_column_int64(statement, column)
    }

    public func string(_ column: Int32) -> String {
        guard let cString = sqlite3_column_text(statement, column) else {
            return ""
        }
        return String(cString: cString)
    }

    public func optionalInt(_ column: Int32) -> Int? {
        guard sqlite3_column_type(statement, column) != SQLITE_NULL else {
            return nil
        }
        return Int(sqlite3_column_int64(statement, column))
    }

    public func optionalDouble(_ column: Int32) -> Double? {
        guard sqlite3_column_type(statement, column) != SQLITE_NULL else {
            return nil
        }
        return sqlite3_column_double(statement, column)
    }
}
