import CSQLite
import Foundation

public struct SQLiteError: Error, CustomStringConvertible {
    public let message: String
    public var description: String { "SQLite: \(message)" }
}

/// A value bound to or read from a statement.
public enum SQLValue: Sendable, Equatable {
    case null
    case int(Int64)
    case double(Double)
    case text(String)

    public var string: String? { if case .text(let s) = self { return s } else { return nil } }
    public var int: Int? {
        switch self {
        case .int(let i): return Int(i)
        case .double(let d): return Int(d)
        case .text(let s): return Int(s)
        case .null: return nil
        }
    }
    public var double: Double? {
        switch self {
        case .int(let i): return Double(i)
        case .double(let d): return d
        case .text(let s): return Double(s)
        case .null: return nil
        }
    }
    public var bool: Bool { (int ?? 0) != 0 }
}

extension SQLValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByNilLiteral {
    public init(stringLiteral value: String) { self = .text(value) }
    public init(integerLiteral value: Int) { self = .int(Int64(value)) }
    public init(nilLiteral: ()) { self = .null }
}

public protocol SQLBindable { var sqlValue: SQLValue { get } }
extension String: SQLBindable { public var sqlValue: SQLValue { .text(self) } }
extension Int: SQLBindable { public var sqlValue: SQLValue { .int(Int64(self)) } }
extension Int64: SQLBindable { public var sqlValue: SQLValue { .int(self) } }
extension Double: SQLBindable { public var sqlValue: SQLValue { .double(self) } }
extension Bool: SQLBindable { public var sqlValue: SQLValue { .int(self ? 1 : 0) } }
extension SQLValue: SQLBindable { public var sqlValue: SQLValue { self } }
extension Optional: SQLBindable where Wrapped: SQLBindable {
    public var sqlValue: SQLValue { self?.sqlValue ?? .null }
}

public typealias SQLRow = [String: SQLValue]

/// One SQLite connection behind a lock. Lander's queries are small and quick, so one connection
/// used in turn is simpler and as fast as a pool at this size. The lock is recursive so a
/// transaction holds it from BEGIN to COMMIT.
public final class SQLiteDatabase: @unchecked Sendable {
    private var handle: OpaquePointer?
    private let lock = NSRecursiveLock()

    // SQLITE_TRANSIENT: SQLite copies bound text before the call returns.
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    public init(path: String) throws {
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK, let db else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "cannot open"
            sqlite3_close(db)
            throw SQLiteError(message: message)
        }
        handle = db
        sqlite3_busy_timeout(db, 5000)
        try execute("PRAGMA journal_mode=WAL")
        try execute("PRAGMA synchronous=NORMAL")
        try execute("PRAGMA foreign_keys=ON")
    }

    deinit {
        sqlite3_close(handle)
    }

    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try body()
    }

    private func error() -> SQLiteError {
        SQLiteError(message: String(cString: sqlite3_errmsg(handle)))
    }

    /// Runs one or more statements with no parameters and no rows.
    public func execute(_ sql: String) throws {
        try locked {
            var message: UnsafeMutablePointer<CChar>?
            if sqlite3_exec(handle, sql, nil, nil, &message) != SQLITE_OK {
                let text = message.map { String(cString: $0) } ?? "failed"
                sqlite3_free(message)
                throw SQLiteError(message: text)
            }
        }
    }

    private func prepare(_ sql: String, _ params: [SQLBindable]) throws -> OpaquePointer {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { throw error() }
        for (i, param) in params.enumerated() {
            let at = Int32(i + 1)
            switch param.sqlValue {
            case .null: sqlite3_bind_null(statement, at)
            case .int(let v): sqlite3_bind_int64(statement, at, v)
            case .double(let v): sqlite3_bind_double(statement, at, v)
            case .text(let v): sqlite3_bind_text(statement, at, v, -1, Self.transient)
            }
        }
        return statement
    }

    /// Runs a statement that changes rows; returns how many it changed.
    @discardableResult
    public func run(_ sql: String, _ params: SQLBindable...) throws -> Int {
        try run(sql, params)
    }

    @discardableResult
    public func run(_ sql: String, _ params: [SQLBindable]) throws -> Int {
        try locked {
            let statement = try prepare(sql, params)
            defer { sqlite3_finalize(statement) }
            let code = sqlite3_step(statement)
            guard code == SQLITE_DONE || code == SQLITE_ROW else { throw error() }
            return Int(sqlite3_changes(handle))
        }
    }

    public func query(_ sql: String, _ params: SQLBindable...) throws -> [SQLRow] {
        try query(sql, params)
    }

    public func query(_ sql: String, _ params: [SQLBindable]) throws -> [SQLRow] {
        try locked {
            let statement = try prepare(sql, params)
            defer { sqlite3_finalize(statement) }
            var rows: [SQLRow] = []
            let columns = sqlite3_column_count(statement)
            let names = (0..<columns).map { String(cString: sqlite3_column_name(statement, $0)) }
            while true {
                let code = sqlite3_step(statement)
                if code == SQLITE_DONE { break }
                guard code == SQLITE_ROW else { throw error() }
                var row: SQLRow = [:]
                for c in 0..<columns {
                    let value: SQLValue
                    switch sqlite3_column_type(statement, c) {
                    case SQLITE_INTEGER: value = .int(sqlite3_column_int64(statement, c))
                    case SQLITE_FLOAT: value = .double(sqlite3_column_double(statement, c))
                    case SQLITE_NULL: value = .null
                    default:
                        if let text = sqlite3_column_text(statement, c) { value = .text(String(cString: text)) } else { value = .null }
                    }
                    row[names[Int(c)]] = value
                }
                rows.append(row)
            }
            return rows
        }
    }

    /// Calls `body` with the first column of each row as text, one row at a time, so a large
    /// table is never held in memory twice.
    public func eachText(_ sql: String, _ body: (String) -> Void) throws {
        try locked {
            let statement = try prepare(sql, [])
            defer { sqlite3_finalize(statement) }
            while true {
                let code = sqlite3_step(statement)
                if code == SQLITE_DONE { break }
                guard code == SQLITE_ROW else { throw error() }
                if let text = sqlite3_column_text(statement, 0) { body(String(cString: text)) }
            }
        }
    }

    /// Several changes as one: all of them or none.
    public func transaction(_ body: () throws -> Void) throws {
        try locked {
            try execute("BEGIN IMMEDIATE")
            do {
                try body()
                try execute("COMMIT")
            } catch {
                try? execute("ROLLBACK")
                throw error
            }
        }
    }
}
