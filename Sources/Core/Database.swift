import Foundation
import SQLite3

public struct DatabaseError: Error, CustomStringConvertible, Sendable {
    public let code: Int32
    public let message: String
    public let sql: String?
    public var description: String { "SQLite error \(code): \(message)" + (sql.map { " [\($0.prefix(120))]" } ?? "") }
}

/// A value bound to or read from a statement.
public enum SQLValue: Sendable, Equatable {
    case null
    case int(Int64)
    case double(Double)
    case text(String)

    public var string: String? { if case .text(let s) = self { return s }; return nil }
    public var int: Int? {
        switch self {
        case .int(let i): Int(i)
        case .double(let d): Int(d)
        default: nil
        }
    }
    public var double: Double? {
        switch self {
        case .double(let d): d
        case .int(let i): Double(i)
        default: nil
        }
    }
    public var bool: Bool { (int ?? 0) != 0 }
    public var date: Date? { double.map { Date(timeIntervalSince1970: $0) } }
}

public protocol SQLConvertible { var sqlValue: SQLValue { get } }
extension String: SQLConvertible { public var sqlValue: SQLValue { .text(self) } }
extension Int: SQLConvertible { public var sqlValue: SQLValue { .int(Int64(self)) } }
extension Int64: SQLConvertible { public var sqlValue: SQLValue { .int(self) } }
extension Double: SQLConvertible { public var sqlValue: SQLValue { .double(self) } }
extension Bool: SQLConvertible { public var sqlValue: SQLValue { .int(self ? 1 : 0) } }
extension Date: SQLConvertible { public var sqlValue: SQLValue { .double(timeIntervalSince1970) } }
extension SQLValue: SQLConvertible { public var sqlValue: SQLValue { self } }
extension Optional: SQLConvertible where Wrapped: SQLConvertible {
    public var sqlValue: SQLValue { self?.sqlValue ?? .null }
}

public struct Row: Sendable {
    public let columns: [String: SQLValue]
    public subscript(_ k: String) -> SQLValue { columns[k] ?? .null }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Minimal SQLite wrapper. Not thread-safe by itself; `TaskStore` serialises access.
public final class Database: @unchecked Sendable {
    private var db: OpaquePointer?
    private var cache: [String: OpaquePointer] = [:]
    public let path: String

    public init(path: String) throws {
        self.path = path
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let rc = sqlite3_open_v2(path, &db, flags, nil)
        guard rc == SQLITE_OK else {
            let msg = db.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
            sqlite3_close(db)
            throw DatabaseError(code: rc, message: msg, sql: nil)
        }
        sqlite3_busy_timeout(db, 5000)
        if path != ":memory:" {
            try exec("PRAGMA journal_mode=WAL")
            chmod(path, 0o600)
        }
        try exec("PRAGMA foreign_keys=ON")
        try exec("PRAGMA synchronous=NORMAL")
    }

    deinit {
        for (_, s) in cache { sqlite3_finalize(s) }
        sqlite3_close(db)
    }

    private func error(_ rc: Int32, _ sql: String?) -> DatabaseError {
        DatabaseError(code: rc, message: String(cString: sqlite3_errmsg(db)), sql: sql)
    }

    public func exec(_ sql: String) throws {
        var err: UnsafeMutablePointer<CChar>?
        let rc = sqlite3_exec(db, sql, nil, nil, &err)
        if rc != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "exec failed"
            sqlite3_free(err)
            throw DatabaseError(code: rc, message: msg, sql: sql)
        }
    }

    private func prepare(_ sql: String) throws -> OpaquePointer {
        if let s = cache[sql] {
            sqlite3_reset(s)
            sqlite3_clear_bindings(s)
            return s
        }
        var stmt: OpaquePointer?
        let rc = sqlite3_prepare_v2(db, sql, -1, &stmt, nil)
        guard rc == SQLITE_OK, let stmt else { throw error(rc, sql) }
        cache[sql] = stmt
        return stmt
    }

    private func bind(_ stmt: OpaquePointer, _ args: [SQLConvertible]) throws {
        for (i, a) in args.enumerated() {
            let idx = Int32(i + 1)
            let rc: Int32
            switch a.sqlValue {
            case .null: rc = sqlite3_bind_null(stmt, idx)
            case .int(let v): rc = sqlite3_bind_int64(stmt, idx, v)
            case .double(let v): rc = sqlite3_bind_double(stmt, idx, v)
            case .text(let v): rc = sqlite3_bind_text(stmt, idx, v, -1, SQLITE_TRANSIENT)
            }
            if rc != SQLITE_OK { throw error(rc, nil) }
        }
    }

    @discardableResult
    public func run(_ sql: String, _ args: SQLConvertible...) throws -> Int {
        try run(sql, args)
    }

    @discardableResult
    public func run(_ sql: String, _ args: [SQLConvertible]) throws -> Int {
        let stmt = try prepare(sql)
        defer { sqlite3_reset(stmt) }
        try bind(stmt, args)
        var rc = sqlite3_step(stmt)
        while rc == SQLITE_ROW { rc = sqlite3_step(stmt) }
        guard rc == SQLITE_DONE else { throw error(rc, sql) }
        return Int(sqlite3_changes(db))
    }

    public func query(_ sql: String, _ args: SQLConvertible...) throws -> [Row] {
        try query(sql, args)
    }

    public func query(_ sql: String, _ args: [SQLConvertible]) throws -> [Row] {
        let stmt = try prepare(sql)
        defer { sqlite3_reset(stmt) }
        try bind(stmt, args)
        var rows: [Row] = []
        let n = sqlite3_column_count(stmt)
        let names = (0..<n).map { String(cString: sqlite3_column_name(stmt, $0)) }
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw error(rc, sql) }
            var cols: [String: SQLValue] = [:]
            for i in 0..<n {
                let v: SQLValue
                switch sqlite3_column_type(stmt, i) {
                case SQLITE_INTEGER: v = .int(sqlite3_column_int64(stmt, i))
                case SQLITE_FLOAT: v = .double(sqlite3_column_double(stmt, i))
                case SQLITE_TEXT: v = .text(String(cString: sqlite3_column_text(stmt, i)))
                default: v = .null
                }
                cols[names[Int(i)]] = v
            }
            rows.append(Row(columns: cols))
        }
        return rows
    }

    public var lastInsertRowID: Int64 { sqlite3_last_insert_rowid(db) }

    public var userVersion: Int {
        ((try? query("PRAGMA user_version"))?.first?["user_version"].int) ?? 0
    }

    public func setUserVersion(_ v: Int) throws { try exec("PRAGMA user_version = \(v)") }

    private var txDepth = 0

    /// Nested calls become savepoints.
    public func transaction<T>(_ body: () throws -> T) throws -> T {
        let name = "sp\(txDepth)"
        if txDepth == 0 { try exec("BEGIN IMMEDIATE") } else { try exec("SAVEPOINT \(name)") }
        txDepth += 1
        do {
            let r = try body()
            txDepth -= 1
            if txDepth == 0 { try exec("COMMIT") } else { try exec("RELEASE \(name)") }
            return r
        } catch {
            txDepth -= 1
            if txDepth == 0 { try? exec("ROLLBACK") } else { try? exec("ROLLBACK TO \(name)"); try? exec("RELEASE \(name)") }
            throw error
        }
    }
}
