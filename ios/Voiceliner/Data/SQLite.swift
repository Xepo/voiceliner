import Foundation
import SQLite3

/// Minimal synchronous SQLite wrapper. All access happens on the main actor; the dataset is small
/// (hundreds to low thousands of rows), so statements run in microseconds.
struct SQLiteError: Error, CustomStringConvertible {
  let message: String
  var description: String { message }
}

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

struct SQLRow {
  fileprivate var values: [String: Any]

  func string(_ key: String) -> String? { values[key] as? String }
  func int(_ key: String) -> Int? {
    if let v = values[key] as? Int64 { return Int(v) }
    if let v = values[key] as? Double { return Int(v) }
    return nil
  }
  func double(_ key: String) -> Double? {
    if let v = values[key] as? Double { return v }
    if let v = values[key] as? Int64 { return Double(v) }
    return nil
  }
  func bool(_ key: String) -> Bool { (int(key) ?? 0) != 0 }
}

final class SQLiteDB {
  private var handle: OpaquePointer?

  init(path: String) throws {
    let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
    if sqlite3_open_v2(path, &handle, flags, nil) != SQLITE_OK {
      let msg = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "unknown"
      sqlite3_close(handle)
      throw SQLiteError(message: "open \(path): \(msg)")
    }
  }

  deinit { sqlite3_close(handle) }

  private func lastError(_ context: String) -> SQLiteError {
    SQLiteError(message: "\(context): \(String(cString: sqlite3_errmsg(handle)))")
  }

  private func prepare(_ sql: String, _ args: [Any?]) throws -> OpaquePointer {
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(handle, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
      throw lastError("prepare \(sql)")
    }
    for (i, arg) in args.enumerated() {
      let idx = Int32(i + 1)
      let rc: Int32
      switch arg {
      case nil:
        rc = sqlite3_bind_null(stmt, idx)
      case let v as String:
        rc = sqlite3_bind_text(stmt, idx, v, -1, SQLITE_TRANSIENT)
      case let v as Int:
        rc = sqlite3_bind_int64(stmt, idx, Int64(v))
      case let v as Int64:
        rc = sqlite3_bind_int64(stmt, idx, v)
      case let v as Bool:
        rc = sqlite3_bind_int64(stmt, idx, v ? 1 : 0)
      case let v as Double:
        rc = sqlite3_bind_double(stmt, idx, v)
      default:
        sqlite3_finalize(stmt)
        throw SQLiteError(message: "unsupported bind type \(type(of: arg!))")
      }
      if rc != SQLITE_OK {
        sqlite3_finalize(stmt)
        throw lastError("bind \(sql)")
      }
    }
    return stmt
  }

  func execute(_ sql: String, _ args: [Any?] = []) throws {
    let stmt = try prepare(sql, args)
    defer { sqlite3_finalize(stmt) }
    var rc = sqlite3_step(stmt)
    while rc == SQLITE_ROW { rc = sqlite3_step(stmt) }
    if rc != SQLITE_DONE { throw lastError("step \(sql)") }
  }

  /// Runs several semicolon-separated statements without arguments.
  func executeScript(_ sql: String) throws {
    if sqlite3_exec(handle, sql, nil, nil, nil) != SQLITE_OK { throw lastError("exec") }
  }

  func query(_ sql: String, _ args: [Any?] = []) throws -> [SQLRow] {
    let stmt = try prepare(sql, args)
    defer { sqlite3_finalize(stmt) }
    var rows: [SQLRow] = []
    let count = sqlite3_column_count(stmt)
    var rc = sqlite3_step(stmt)
    while rc == SQLITE_ROW {
      var values: [String: Any] = [:]
      for c in 0..<count {
        let name = String(cString: sqlite3_column_name(stmt, c))
        switch sqlite3_column_type(stmt, c) {
        case SQLITE_INTEGER: values[name] = sqlite3_column_int64(stmt, c)
        case SQLITE_FLOAT: values[name] = sqlite3_column_double(stmt, c)
        case SQLITE_TEXT:
          if let p = sqlite3_column_text(stmt, c) { values[name] = String(cString: p) }
        default: break
        }
      }
      rows.append(SQLRow(values: values))
      rc = sqlite3_step(stmt)
    }
    if rc != SQLITE_DONE { throw lastError("step \(sql)") }
    return rows
  }

  func transaction(_ body: () throws -> Void) throws {
    try executeScript("BEGIN IMMEDIATE")
    do {
      try body()
      try executeScript("COMMIT")
    } catch {
      try? executeScript("ROLLBACK")
      throw error
    }
  }

  var userVersion: Int {
    get { (try? query("PRAGMA user_version").first?.int("user_version")) ?? 0 }
    set { try? executeScript("PRAGMA user_version = \(newValue)") }
  }

  func tableExists(_ name: String) -> Bool {
    let rows = try? query("SELECT name FROM sqlite_master WHERE type='table' AND name=?", [name])
    return !(rows ?? []).isEmpty
  }
}
