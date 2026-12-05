import Foundation
import SQLite3

public struct SQLiteSummary: Sendable, Equatable {
  public let pageSize: Int
  public let pageCount: Int
  public let freelistCount: Int
  public let encoding: String
  public let journalMode: String
  public let userVersion: Int
  public let schemaVersion: Int
  public let tables: [SQLiteObject]
  public let views: [SQLiteObject]
  public let indexes: [SQLiteSchemaItem]
  public let triggers: [SQLiteSchemaItem]
  public let fullSchemaSQL: String

  public var allObjects: [SQLiteObject] { tables + views }

  public var totalTableRows: Int? {
    guard !tables.isEmpty else { return 0 }
    var total = 0
    for table in tables {
      guard let count = table.rowCount else { return nil }
      total += count
    }
    return total
  }
}

public struct SQLiteObject: Sendable, Equatable, Identifiable {
  public enum Kind: String, Sendable, Equatable {
    case table
    case view
  }

  public var id: String { "\(kind.rawValue):\(name)" }
  public let kind: Kind
  public let name: String
  public let columns: [SQLiteColumn]
  public let rowCount: Int?
  public let sql: String?
}

public struct SQLiteColumn: Sendable, Equatable, Identifiable {
  public var id: Int { cid }
  public let cid: Int
  public let name: String
  public let type: String
  public let notNull: Bool
  public let defaultValue: String?
  public let primaryKey: Int
}

public struct SQLiteSchemaItem: Sendable, Equatable, Identifiable {
  public var id: String { "\(kind):\(name)" }
  public let kind: String
  public let name: String
  public let tableName: String
  public let sql: String?
}

public enum SQLiteCell: Sendable, Equatable {
  case null
  case integer(Int64)
  case real(Double)
  case text(String, truncated: Bool)
  case blob(byteCount: Int, preview: Data)

  public var displayText: String {
    switch self {
    case .null:
      return "NULL"
    case .integer(let value):
      return String(value)
    case .real(let value):
      if value.isFinite, value.rounded() == value, abs(value) < 1e15 {
        return String(format: "%.1f", value)
      }
      return String(value)
    case .text(let value, let truncated):
      let singleLine = value
        .replacingOccurrences(of: "\r\n", with: " ")
        .replacingOccurrences(of: "\n", with: " ")
        .replacingOccurrences(of: "\r", with: " ")
      return truncated ? singleLine + "…" : singleLine
    case .blob(let byteCount, let preview):
      if byteCount == 0 { return "BLOB (0 B)" }
      if byteCount <= 8 && !preview.isEmpty {
        let hex = preview.map { String(format: "%02x", $0) }.joined()
        return "0x\(hex)"
      }
      let size = ByteCountFormatter.string(fromByteCount: Int64(byteCount), countStyle: .file)
      return "BLOB (\(size))"
    }
  }

  public var copyText: String {
    switch self {
    case .null:
      return "NULL"
    case .integer(let value):
      return String(value)
    case .real(let value):
      return String(value)
    case .text(let value, _):
      return value
    case .blob(let byteCount, let preview):
      if preview.isEmpty { return "BLOB (\(byteCount) bytes)" }
      return "0x" + preview.map { String(format: "%02x", $0) }.joined()
    }
  }
}

public struct SQLiteTablePage: Sendable, Equatable {
  public let objectName: String
  public let columns: [String]
  public let rows: [[SQLiteCell]]
  public let offset: Int
  public let limit: Int
  public let hasMore: Bool
}

public enum SQLiteInspector {
  private static let headerMagic = Data("SQLite format 3\0".utf8)
  private static let maxCellTextBytes = 8 * 1024

  public static func isSQLiteFile(at url: URL) -> Bool {
    guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
    defer { try? handle.close() }
    guard let header = try? handle.read(upToCount: headerMagic.count) else { return false }
    return header == headerMagic
  }

  public static func inspect(_ url: URL) throws -> SQLiteSummary {
    try withReadOnlyDatabase(at: url) { db in
      let pageSize = queryInt(db, "PRAGMA page_size;") ?? 0
      let pageCount = queryInt(db, "PRAGMA page_count;") ?? 0
      let freelistCount = queryInt(db, "PRAGMA freelist_count;") ?? 0
      let encoding = queryString(db, "PRAGMA encoding;") ?? "UTF-8"
      let journalMode = (queryString(db, "PRAGMA journal_mode;") ?? "delete").uppercased()
      let userVersion = queryInt(db, "PRAGMA user_version;") ?? 0
      let schemaVersion = queryInt(db, "PRAGMA schema_version;") ?? 0

      let masterSQL = """
        SELECT type, name, tbl_name, sql
        FROM sqlite_master
        WHERE name NOT LIKE 'sqlite_%'
        ORDER BY CASE type
          WHEN 'table' THEN 0
          WHEN 'view' THEN 1
          WHEN 'index' THEN 2
          WHEN 'trigger' THEN 3
          ELSE 4
        END, name COLLATE NOCASE;
        """

      var stmt: OpaquePointer?
      guard sqlite3_prepare_v2(db, masterSQL, -1, &stmt, nil) == SQLITE_OK else {
        throw sqliteError(db, fallback: "Couldn’t read database schema.")
      }
      defer { sqlite3_finalize(stmt) }

      struct RawItem {
        let type: String
        let name: String
        let tableName: String
        let sql: String?
      }

      var rawItems: [RawItem] = []
      while sqlite3_step(stmt) == SQLITE_ROW {
        try Task.checkCancellation()
        let type = columnText(stmt, 0) ?? ""
        let name = columnText(stmt, 1) ?? ""
        let tableName = columnText(stmt, 2) ?? ""
        let sql = columnText(stmt, 3)
        rawItems.append(RawItem(type: type, name: name, tableName: tableName, sql: sql))
      }

      var tables: [SQLiteObject] = []
      var views: [SQLiteObject] = []
      var indexes: [SQLiteSchemaItem] = []
      var triggers: [SQLiteSchemaItem] = []
      var schemaStatements: [String] = []

      for item in rawItems {
        try Task.checkCancellation()
        if let sql = item.sql?.trimmingCharacters(in: .whitespacesAndNewlines), !sql.isEmpty {
          schemaStatements.append(sql.hasSuffix(";") ? sql : sql + ";")
        }
        switch item.type {
        case "table":
          let columns = readColumns(db, objectName: item.name)
          let count = readRowCount(db, objectName: item.name, timeout: 0.15)
          tables.append(SQLiteObject(
            kind: .table, name: item.name, columns: columns, rowCount: count, sql: item.sql))
        case "view":
          let columns = readColumns(db, objectName: item.name)
          let count = readRowCount(db, objectName: item.name, timeout: 0.1)
          views.append(SQLiteObject(
            kind: .view, name: item.name, columns: columns, rowCount: count, sql: item.sql))
        case "index":
          indexes.append(SQLiteSchemaItem(
            kind: "index", name: item.name, tableName: item.tableName, sql: item.sql))
        case "trigger":
          triggers.append(SQLiteSchemaItem(
            kind: "trigger", name: item.name, tableName: item.tableName, sql: item.sql))
        default:
          break
        }
      }

      return SQLiteSummary(
        pageSize: pageSize,
        pageCount: pageCount,
        freelistCount: freelistCount,
        encoding: encoding,
        journalMode: journalMode,
        userVersion: userVersion,
        schemaVersion: schemaVersion,
        tables: tables,
        views: views,
        indexes: indexes,
        triggers: triggers,
        fullSchemaSQL: schemaStatements.joined(separator: "\n\n")
      )
    }
  }

  public static func readPage(
    _ url: URL,
    objectName: String,
    offset: Int = 0,
    limit: Int = 100,
    filter: String? = nil
  ) throws -> SQLiteTablePage {
    let clampedOffset = max(0, offset)
    let clampedLimit = max(1, min(limit, 500))
    let trimmedFilter = filter?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

    return try withReadOnlyDatabase(at: url) { db in
      let quoted = quoteIdentifier(objectName)
      let sql: String
      var filterPattern: String?

      if !trimmedFilter.isEmpty {
        let columns = readColumns(db, objectName: objectName).map(\.name)
        if !columns.isEmpty {
          let predicates = columns.map { "CAST(\(quoteIdentifier($0)) AS TEXT) LIKE ? ESCAPE '\\'" }
          sql = "SELECT * FROM \(quoted) WHERE \(predicates.joined(separator: " OR ")) LIMIT ? OFFSET ?;"
          let escaped = trimmedFilter
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
          filterPattern = "%\(escaped)%"
        } else {
          sql = "SELECT * FROM \(quoted) LIMIT ? OFFSET ?;"
        }
      } else {
        sql = "SELECT * FROM \(quoted) LIMIT ? OFFSET ?;"
      }

      return try withTimeout(db, seconds: 2.0) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
          throw sqliteError(db, fallback: "Couldn’t query \(objectName).")
        }
        defer { sqlite3_finalize(stmt) }

        var bindIndex: Int32 = 1
        if let pattern = filterPattern {
          let totalParams = sqlite3_bind_parameter_count(stmt)
          let filterParamCount = max(0, totalParams - 2)
          for _ in 0..<filterParamCount {
            sqlite3_bind_text(stmt, bindIndex, pattern, -1, sqliteTransient)
            bindIndex += 1
          }
        }
        sqlite3_bind_int64(stmt, bindIndex, Int64(clampedLimit + 1))
        sqlite3_bind_int64(stmt, bindIndex + 1, Int64(clampedOffset))

        let columnCount = Int(sqlite3_column_count(stmt))
        let columnNames = (0..<columnCount).map { index -> String in
          guard let raw = sqlite3_column_name(stmt, Int32(index)) else { return "col_\(index)" }
          return String(cString: raw)
        }

        var rows: [[SQLiteCell]] = []
        rows.reserveCapacity(min(clampedLimit + 1, 101))
        while true {
          let rc = sqlite3_step(stmt)
          if rc == SQLITE_ROW {
            var row: [SQLiteCell] = []
            row.reserveCapacity(columnCount)
            for col in 0..<columnCount {
              row.append(readCell(stmt, Int32(col)))
            }
            rows.append(row)
          } else if rc == SQLITE_DONE {
            break
          } else if rc == SQLITE_INTERRUPT {
            throw problem("Query timed out while reading \(objectName).")
          } else {
            throw sqliteError(db, fallback: "Couldn’t read rows from \(objectName).")
          }
        }

        let hasMore = rows.count > clampedLimit
        if hasMore { rows.removeLast() }

        return SQLiteTablePage(
          objectName: objectName,
          columns: columnNames,
          rows: rows,
          offset: clampedOffset,
          limit: clampedLimit,
          hasMore: hasMore
        )
      }
    }
  }

  // MARK: - Private helpers

  private static let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

  private static func quoteIdentifier(_ name: String) -> String {
    "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\""
  }

  static func sqliteURI(for url: URL, query: String) -> String {
    var encoded = ""
    encoded.reserveCapacity(url.path.utf8.count + 16)
    for scalar in url.path.unicodeScalars {
      switch scalar {
      case "%": encoded += "%25"
      case "?": encoded += "%3F"
      case "#": encoded += "%23"
      case " ": encoded += "%20"
      default: encoded.unicodeScalars.append(scalar)
      }
    }
    return "file:\(encoded)?\(query)"
  }

  private static func withReadOnlyDatabase<T>(
    at url: URL,
    _ body: (OpaquePointer) throws -> T
  ) throws -> T {
    do {
      return try openAndRun(uri: sqliteURI(for: url, query: "mode=ro"), body)
    } catch let error as CancellationError {
      throw error
    } catch {
      return try openAndRun(uri: sqliteURI(for: url, query: "immutable=1"), body)
    }
  }

  private static func openAndRun<T>(
    uri: String,
    _ body: (OpaquePointer) throws -> T
  ) throws -> T {
    var db: OpaquePointer?
    let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX
    let rc = sqlite3_open_v2(uri, &db, flags, nil)
    guard rc == SQLITE_OK, let handle = db else {
      let message = db.flatMap { sqlite3_errmsg($0).map { String(cString: $0) } }
        ?? "Couldn’t open SQLite database."
      if let db { sqlite3_close_v2(db) }
      throw problem(message)
    }
    defer { sqlite3_close_v2(handle) }
    sqlite3_busy_timeout(handle, 250)
    _ = sqlite3_exec(handle, "PRAGMA query_only = ON;", nil, nil, nil)
    return try body(handle)
  }

  private final class TimeoutContext {
    let deadline: CFAbsoluteTime
    init(seconds: TimeInterval) {
      deadline = CFAbsoluteTimeGetCurrent() + seconds
    }
  }

  private static func withTimeout<T>(
    _ db: OpaquePointer,
    seconds: TimeInterval,
    _ body: () throws -> T
  ) rethrows -> T {
    let context = TimeoutContext(seconds: seconds)
    let raw = Unmanaged.passUnretained(context).toOpaque()
    sqlite3_progress_handler(
      db, 1000,
      { pointer in
        guard let pointer else { return 0 }
        let box = Unmanaged<TimeoutContext>.fromOpaque(pointer).takeUnretainedValue()
        return CFAbsoluteTimeGetCurrent() > box.deadline ? 1 : 0
      }, raw)
    defer { sqlite3_progress_handler(db, 0, nil, nil) }
    return try body()
  }

  private static func readColumns(_ db: OpaquePointer, objectName: String) -> [SQLiteColumn] {
    var stmt: OpaquePointer?
    let sql = "PRAGMA table_info(\(quoteIdentifier(objectName)));"
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
    defer { sqlite3_finalize(stmt) }
    var columns: [SQLiteColumn] = []
    while sqlite3_step(stmt) == SQLITE_ROW {
      let cid = Int(sqlite3_column_int(stmt, 0))
      let name = columnText(stmt, 1) ?? ""
      let type = columnText(stmt, 2) ?? ""
      let notNull = sqlite3_column_int(stmt, 3) != 0
      let defaultValue = columnText(stmt, 4)
      let pk = Int(sqlite3_column_int(stmt, 5))
      columns.append(SQLiteColumn(
        cid: cid, name: name, type: type, notNull: notNull, defaultValue: defaultValue,
        primaryKey: pk))
    }
    return columns
  }

  private static func readRowCount(
    _ db: OpaquePointer,
    objectName: String,
    timeout: TimeInterval
  ) -> Int? {
    withTimeout(db, seconds: timeout) {
      var stmt: OpaquePointer?
      let sql = "SELECT COUNT(*) FROM \(quoteIdentifier(objectName));"
      guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
      defer { sqlite3_finalize(stmt) }
      guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
      return Int(sqlite3_column_int64(stmt, 0))
    }
  }

  private static func readCell(_ stmt: OpaquePointer?, _ index: Int32) -> SQLiteCell {
    switch sqlite3_column_type(stmt, index) {
    case SQLITE_NULL:
      return .null
    case SQLITE_INTEGER:
      return .integer(sqlite3_column_int64(stmt, index))
    case SQLITE_FLOAT:
      return .real(sqlite3_column_double(stmt, index))
    case SQLITE_TEXT:
      let byteCount = Int(sqlite3_column_bytes(stmt, index))
      guard byteCount > 0, let raw = sqlite3_column_text(stmt, index) else {
        return .text("", truncated: false)
      }
      let truncated = byteCount > maxCellTextBytes
      let length = min(byteCount, maxCellTextBytes)
      let data = Data(bytes: raw, count: length)
      let text = (0...(truncated ? 3 : 0)).lazy.compactMap {
        String(data: data.dropLast($0), encoding: .utf8)
      }.first ?? String(decoding: data, as: UTF8.self)
      return .text(text, truncated: truncated)
    case SQLITE_BLOB:
      let byteCount = Int(sqlite3_column_bytes(stmt, index))
      let previewLength = min(byteCount, 16)
      let preview: Data
      if previewLength > 0, let raw = sqlite3_column_blob(stmt, index) {
        preview = Data(bytes: raw, count: previewLength)
      } else {
        preview = Data()
      }
      return .blob(byteCount: byteCount, preview: preview)
    default:
      return .null
    }
  }

  private static func queryInt(_ db: OpaquePointer, _ sql: String) -> Int? {
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
    defer { sqlite3_finalize(stmt) }
    guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
    return Int(sqlite3_column_int64(stmt, 0))
  }

  private static func queryString(_ db: OpaquePointer, _ sql: String) -> String? {
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
    defer { sqlite3_finalize(stmt) }
    guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
    return columnText(stmt, 0)
  }

  private static func columnText(_ stmt: OpaquePointer?, _ index: Int32) -> String? {
    guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
      let raw = sqlite3_column_text(stmt, index)
    else { return nil }
    let byteCount = Int(sqlite3_column_bytes(stmt, index))
    return String(decoding: UnsafeBufferPointer(start: raw, count: byteCount), as: UTF8.self)
  }

  private static func sqliteError(_ db: OpaquePointer, fallback: String) -> NSError {
    let message = sqlite3_errmsg(db).map { String(cString: $0) } ?? fallback
    return problem(message)
  }
}
