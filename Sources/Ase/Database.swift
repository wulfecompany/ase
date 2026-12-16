// Copyright (c) 2026 Wülfe Company. MIT License.
import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// One result row. Values are Int64, Double, String or nil.
struct Row {
    let columns: [String: Int]
    let values: [Any?]

    subscript(_ name: String) -> Any? {
        guard let i = columns[name] else { return nil }
        return values[i]
    }

    func int(_ name: String) -> Int64 {
        switch self[name] {
        case let v as Int64: return v
        case let v as Double: return Int64(v)
        default: return 0
        }
    }

    func optDouble(_ name: String) -> Double? {
        switch self[name] {
        case let v as Double: return v
        case let v as Int64: return Double(v)
        default: return nil
        }
    }

    func double(_ name: String) -> Double { optDouble(name) ?? 0 }
    func string(_ name: String) -> String { (self[name] as? String) ?? "" }
    func optString(_ name: String) -> String? { self[name] as? String }
    func bool(_ name: String) -> Bool { int(name) != 0 }
    func date(_ name: String) -> Date { Date(timeIntervalSince1970: double(name)) }
    func optDate(_ name: String) -> Date? { optDouble(name).map { Date(timeIntervalSince1970: $0) } }
}

/// A small wrapper over the system SQLite library. Dates are stored as seconds since 1970.
final class Database {
    private var handle: OpaquePointer?
    /// Serialises use of the connection: one statement at a time, from any thread.
    fileprivate let lock = NSRecursiveLock()

    init(url: URL, readOnly: Bool = false) throws {
        // FULLMUTEX: the connection is shared between the UI and background tasks.
        let flags = (readOnly ? SQLITE_OPEN_READONLY : (SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE)) | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK else {
            let message = lastError
            sqlite3_close(handle)
            handle = nil
            throw NSError(domain: "Ase.Database", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Couldn't open the database: \(message)"])
        }
        sqlite3_busy_timeout(handle, 60_000)
        if !readOnly { script("PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON; PRAGMA synchronous=NORMAL;") }
    }

    deinit { sqlite3_close(handle) }

    var lastError: String { handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown error" }
    var lastInsertId: Int64 { sqlite3_last_insert_rowid(handle) }

    /// Runs one or more statements with no parameters.
    @discardableResult
    func script(_ sql: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        let ok = sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK
        if !ok { NSLog("Ase DB script failed: %@", lastError) }
        return ok
    }

    @discardableResult
    func execute(_ sql: String, _ args: Any?...) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let stmt = prepare(sql, args) else { return false }
        defer { sqlite3_finalize(stmt) }
        let rc = sqlite3_step(stmt)
        if rc != SQLITE_DONE && rc != SQLITE_ROW {
            NSLog("Ase DB step failed: %@ (%@)", lastError, sql)
            return false
        }
        return true
    }

    @discardableResult
    func execute(_ sql: String, arguments args: [Any?]) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let stmt = prepare(sql, args) else { return false }
        defer { sqlite3_finalize(stmt) }
        let rc = sqlite3_step(stmt)
        if rc != SQLITE_DONE && rc != SQLITE_ROW {
            NSLog("Ase DB step failed: %@ (%@)", lastError, sql)
            return false
        }
        return true
    }

    func query(_ sql: String, _ args: Any?...) -> [Row] { query(sql, arguments: args) }

    func query(_ sql: String, arguments args: [Any?]) -> [Row] {
        lock.lock(); defer { lock.unlock() }
        guard let stmt = prepare(sql, args) else { return [] }
        defer { sqlite3_finalize(stmt) }
        let count = sqlite3_column_count(stmt)
        var columns: [String: Int] = [:]
        for i in 0..<count {
            columns[String(cString: sqlite3_column_name(stmt, i))] = Int(i)
        }
        var rows: [Row] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            var values: [Any?] = []
            values.reserveCapacity(Int(count))
            for i in 0..<count {
                switch sqlite3_column_type(stmt, i) {
                case SQLITE_INTEGER: values.append(sqlite3_column_int64(stmt, i))
                case SQLITE_FLOAT: values.append(sqlite3_column_double(stmt, i))
                case SQLITE_TEXT: values.append(String(cString: sqlite3_column_text(stmt, i)))
                default: values.append(nil)
                }
            }
            rows.append(Row(columns: columns, values: values))
        }
        return rows
    }

    func transaction<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        script("BEGIN IMMEDIATE")
        defer { script("COMMIT") }
        return try body()
    }

    var changes: Int { Int(sqlite3_changes(handle)) }

    /// Runs several calls with no other thread's statements in between (e.g. insert + lastInsertId).
    func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        return try body()
    }

    private func prepare(_ sql: String, _ args: [Any?]) -> OpaquePointer? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else {
            NSLog("Ase DB prepare failed: %@ (%@)", lastError, sql)
            return nil
        }
        Self.bind(stmt, args)
        return stmt
    }

    fileprivate static func bind(_ stmt: OpaquePointer?, _ args: [Any?]) {
        for (i, arg) in args.enumerated() {
            let index = Int32(i + 1)
            guard let arg else { sqlite3_bind_null(stmt, index); continue }
            switch arg {
            case let v as Bool: sqlite3_bind_int64(stmt, index, v ? 1 : 0)
            case let v as Int: sqlite3_bind_int64(stmt, index, Int64(v))
            case let v as Int64: sqlite3_bind_int64(stmt, index, v)
            case let v as Double: sqlite3_bind_double(stmt, index, v)
            case let v as Date: sqlite3_bind_double(stmt, index, v.timeIntervalSince1970)
            case let v as String: sqlite3_bind_text(stmt, index, v, -1, SQLITE_TRANSIENT)
            default: sqlite3_bind_null(stmt, index)
            }
        }
    }

    /// A statement compiled once and run many times (for bulk imports).
    func statement(_ sql: String) -> Statement? {
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK else {
            NSLog("Ase DB prepare failed: %@ (%@)", lastError, sql)
            return nil
        }
        return Statement(stmt, lock: lock)
    }
}

final class Statement {
    private let stmt: OpaquePointer?
    private let lock: NSRecursiveLock
    fileprivate init(_ stmt: OpaquePointer?, lock: NSRecursiveLock) { self.stmt = stmt; self.lock = lock }
    deinit { sqlite3_finalize(stmt) }

    @discardableResult
    func run(_ args: Any?...) -> Bool { run(arguments: args) }

    @discardableResult
    func run(arguments args: [Any?]) -> Bool {
        lock.lock(); defer { lock.unlock() }
        sqlite3_reset(stmt)
        sqlite3_clear_bindings(stmt)
        Database.bind(stmt, args)
        let rc = sqlite3_step(stmt)
        return rc == SQLITE_DONE || rc == SQLITE_ROW
    }
}
