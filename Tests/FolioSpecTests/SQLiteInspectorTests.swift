import FolioCore
import Foundation
import SQLite3
import Testing

private func makeTempDir() throws -> URL {
  let dir = FileManager.default.temporaryDirectory
    .appendingPathComponent("folio-sqlite-" + UUID().uuidString, isDirectory: true)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  return dir
}

private func createDatabase(at url: URL, sql: String) throws {
  var db: OpaquePointer?
  defer { sqlite3_close(db) }
  try #require(sqlite3_open(url.path, &db) == SQLITE_OK)
  try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
}

@Test func detectsSQLiteFilesByMagicHeader() throws {
  let dir = try makeTempDir()
  defer { try? FileManager.default.removeItem(at: dir) }

  let dbURL = dir.appendingPathComponent("sample.sqlite")
  try createDatabase(at: dbURL, sql: "CREATE TABLE items (id INTEGER PRIMARY KEY);")
  #expect(SQLiteInspector.isSQLiteFile(at: dbURL))

  let textURL = dir.appendingPathComponent("fake.sqlite")
  try Data("not a database".utf8).write(to: textURL)
  #expect(!SQLiteInspector.isSQLiteFile(at: textURL))

  let emptyURL = dir.appendingPathComponent("empty.sqlite")
  try Data().write(to: emptyURL)
  #expect(!SQLiteInspector.isSQLiteFile(at: emptyURL))
}

@Test func inspectsSchemaMetadataAndRowCounts() throws {
  let dir = try makeTempDir()
  defer { try? FileManager.default.removeItem(at: dir) }

  let dbURL = dir.appendingPathComponent("My Finance #1 %20?.sqlite")
  try createDatabase(
    at: dbURL,
    sql: """
      PRAGMA user_version = 7;
      CREATE TABLE accounts (
        id INTEGER PRIMARY KEY,
        name TEXT NOT NULL,
        balance REAL DEFAULT 0.0
      );
      CREATE TABLE "order items" (
        id INTEGER PRIMARY KEY,
        note TEXT,
        payload BLOB
      );
      CREATE INDEX idx_accounts_name ON accounts(name);
      CREATE VIEW rich_accounts AS SELECT id, name, balance FROM accounts WHERE balance > 100;
      CREATE TRIGGER trg_accounts AFTER INSERT ON accounts BEGIN SELECT 1; END;
      INSERT INTO accounts (name, balance) VALUES ('Checking', 250.5), ('Savings', 50.0), ('Brokerage', 1000.0);
      INSERT INTO "order items" (note, payload) VALUES ('hello', X'DEADBEEF'), (NULL, X'');
      """
  )

  #expect(SQLiteInspector.isSQLiteFile(at: dbURL))
  let summary = try SQLiteInspector.inspect(dbURL)

  #expect(summary.pageSize > 0)
  #expect(summary.pageCount > 0)
  #expect(summary.userVersion == 7)
  #expect(summary.encoding == "UTF-8")
  #expect(summary.tables.count == 2)
  #expect(summary.views.count == 1)
  #expect(summary.indexes.count == 1)
  #expect(summary.triggers.count == 1)
  #expect(summary.totalTableRows == 5)

  let accounts = try #require(summary.tables.first { $0.name == "accounts" })
  #expect(accounts.rowCount == 3)
  #expect(accounts.columns.map(\.name) == ["id", "name", "balance"])
  #expect(accounts.columns[0].primaryKey == 1)
  #expect(accounts.columns[1].notNull == true)
  #expect(accounts.columns[2].defaultValue == "0.0")

  let orderItems = try #require(summary.tables.first { $0.name == "order items" })
  #expect(orderItems.rowCount == 2)

  let view = try #require(summary.views.first)
  #expect(view.name == "rich_accounts")
  #expect(view.rowCount == 2)

  #expect(summary.indexes.first?.name == "idx_accounts_name")
  #expect(summary.indexes.first?.tableName == "accounts")
  #expect(summary.triggers.first?.name == "trg_accounts")
  #expect(summary.fullSchemaSQL.contains("CREATE TABLE accounts"))
  #expect(summary.fullSchemaSQL.contains("CREATE VIEW rich_accounts"))
}

@Test func readsPaginatedRowsCellTypesAndFilters() throws {
  let dir = try makeTempDir()
  defer { try? FileManager.default.removeItem(at: dir) }

  let dbURL = dir.appendingPathComponent("data.sqlite")
  try createDatabase(
    at: dbURL,
    sql: """
      CREATE TABLE records (id INTEGER PRIMARY KEY, label TEXT, amount REAL, raw BLOB);
      INSERT INTO records VALUES (1, 'alpha', 1.25, X'01020304');
      INSERT INTO records VALUES (2, 'beta', 2.0, NULL);
      INSERT INTO records VALUES (3, 'gamma', NULL, X'AABBCCDD001122334455');
      """
  )

  let firstPage = try SQLiteInspector.readPage(dbURL, objectName: "records", offset: 0, limit: 2)
  #expect(firstPage.columns == ["id", "label", "amount", "raw"])
  #expect(firstPage.rows.count == 2)
  #expect(firstPage.hasMore == true)
  #expect(firstPage.rows[0] == [
    .integer(1),
    .text("alpha", truncated: false),
    .real(1.25),
    .blob(byteCount: 4, preview: Data([0x01, 0x02, 0x03, 0x04])),
  ])
  #expect(firstPage.rows[1][3] == .null)
  #expect(firstPage.rows[0][3].displayText == "0x01020304")
  #expect(firstPage.rows[1][3].displayText == "NULL")

  let secondPage = try SQLiteInspector.readPage(dbURL, objectName: "records", offset: 2, limit: 2)
  #expect(secondPage.rows.count == 1)
  #expect(secondPage.hasMore == false)
  #expect(secondPage.rows[0][1] == .text("gamma", truncated: false))
  #expect(secondPage.rows[0][3].displayText.hasPrefix("BLOB ("))

  let filtered = try SQLiteInspector.readPage(
    dbURL, objectName: "records", offset: 0, limit: 10, filter: "bet")
  #expect(filtered.rows.count == 1)
  #expect(filtered.rows[0][0] == .integer(2))
}

@Test func inspectsReadOnlyAndWalDatabasesWithoutModifyingFile() throws {
  let dir = try makeTempDir()
  defer {
    try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
    try? FileManager.default.removeItem(at: dir)
  }

  let dbURL = dir.appendingPathComponent("readonly.sqlite")
  try createDatabase(
    at: dbURL,
    sql: """
      PRAGMA journal_mode = WAL;
      CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT);
      INSERT INTO notes (body) VALUES ('immutable test');
      """
  )
  let before = try FileEvidence(dbURL)
  try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: dbURL.path)
  try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)

  let summary = try SQLiteInspector.inspect(dbURL)
  #expect(summary.tables.first?.rowCount == 1)

  let page = try SQLiteInspector.readPage(dbURL, objectName: "notes")
  #expect(page.rows.count == 1)
  #expect(page.rows[0][1] == .text("immutable test", truncated: false))

  let after = try FileEvidence(dbURL)
  #expect(after.size == before.size)
  #expect(after.seconds == before.seconds)
  #expect(after.nanos == before.nanos)
}
