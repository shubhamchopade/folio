import Foundation
import SQLite3

public enum ProjectSource: String, CaseIterable, Sendable {
  case t3 = "T3 Code", codex = "Codex", claude = "Claude Code", openCode = "OpenCode"
  case copilot = "Copilot CLI", gemini = "Gemini CLI"
  case vsCode = "VS Code", vsCodeInsiders = "VS Code Insiders", cursor = "Cursor"
  case windsurf = "Windsurf", vsCodium = "VSCodium"
  case git = "Git", folder = "Projects Folder"
}

public struct ProjectSession: Identifiable, Sendable {
  public var id: String { source.rawValue + "/" + identifier }
  public let source: ProjectSource
  public let identifier: String
  public let title: String?
  public let activity: Date?
  public let branch: String?
  public let model: String?
  public let archived: Bool
  public let directory: URL
}

public struct ProjectDiscoveryResult: Sendable {
  public let projects: [Project]
  public let issues: [String]
}

struct ProjectLocation {
  let path: String
  let source: ProjectSource
  var title: String? = nil
  var activity: Date? = nil
  var scripts: [String] = []
  var session: ProjectSession? = nil
}

enum ProjectDiscovery {
  static func locations(home: URL, environment: [String: String]) throws
    -> (locations: [ProjectLocation], issues: [String])
  {
    var records: [ProjectLocation] = []
    var issues: [String] = []
    func read(_ source: ProjectSource, _ provider: () throws -> [ProjectLocation]) throws {
      do {
        records += try provider()
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        issues.append("Couldn’t read \(source.rawValue) project records.")
      }
    }

    let t3Home = home.appendingPathComponent(".t3", isDirectory: true)
    try read(.t3) {
      try children(t3Home.appendingPathComponent("projects", isDirectory: true))
        .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        .map { ProjectLocation(path: $0.path, source: .t3) }
    }
    try read(.t3) { try t3(t3Home.appendingPathComponent("userdata/statev2.sqlite")) }
    let codexHome = directory("CODEX_HOME", fallback: ".codex", home: home, environment: environment)
    try read(.codex) { try codexWorkspaces(codexHome) }
    try read(.codex) {
      if let sessions = try codexSessions(codexHome) { return sessions }
      return try codexRollouts(codexHome)
    }
    let claudeHome = directory("CLAUDE_CONFIG_DIR", fallback: ".claude", home: home, environment: environment)
    try read(.claude) {
      let location = environment["CLAUDE_CONFIG_DIR"]?.hasPrefix("/") == true ? claudeHome : home
      let projects = try jsonIfPresent(location.appendingPathComponent(".claude.json"))?["projects"]
        as? [String: Any] ?? [:]
      return projects.keys.map { ProjectLocation(path: $0, source: .claude) }
    }
    try read(.claude) { try claude(claudeHome.appendingPathComponent("projects", isDirectory: true)) }
    try read(.openCode) {
      try openCode(directory("XDG_DATA_HOME", fallback: ".local/share", home: home,
        environment: environment).appendingPathComponent("opencode/opencode.db"))
    }
    try read(.copilot) {
      try copilot(directory("COPILOT_HOME", fallback: ".copilot", home: home,
        environment: environment).appendingPathComponent("session-state", isDirectory: true))
    }
    try read(.gemini) {
      let root = directory("GEMINI_CLI_HOME", fallback: "", home: home, environment: environment)
        .appendingPathComponent(".gemini", isDirectory: true)
      return try gemini(root)
    }
    for (source, name): (ProjectSource, String) in [
      (.vsCode, "Code"), (.vsCodeInsiders, "Code - Insiders"), (.cursor, "Cursor"),
      (.windsurf, "Windsurf"), (.vsCodium, "VSCodium"),
    ] {
      try read(source) {
        try editor(home.appendingPathComponent("Library/Application Support/\(name)/User/workspaceStorage"),
          source: source)
      }
    }
    var seen = Set<String>()
    return (records, issues.filter { seen.insert($0).inserted })
  }

  private static func directory(
    _ variable: String, fallback: String, home: URL, environment: [String: String]
  ) -> URL {
    if let path = environment[variable], path.hasPrefix("/") {
      return URL(fileURLWithPath: path, isDirectory: true)
    }
    return fallback.isEmpty ? home : home.appendingPathComponent(fallback, isDirectory: true)
  }

  private static func children(_ url: URL) throws -> [URL] {
    do {
      return try FileManager.default.contentsOfDirectory(
        at: url, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey],
        options: [.skipsHiddenFiles])
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
      return []
    }
  }

  private static func json(_ text: String?) -> [String: Any]? {
    guard let text else { return nil }
    return (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
  }

  private static func jsonIfPresent(_ file: URL) throws -> [String: Any]? {
    do {
      return try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
      return nil
    }
  }

  private static func date(_ value: String?) -> Date? {
    guard let value else { return nil }
    if let number = Double(value) {
      return Date(timeIntervalSince1970: number / (number > 10_000_000_000 ? 1000 : 1))
    }
    return (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value))
      ?? (try? Date.ISO8601FormatStyle().parse(value))
  }

  private static func database(
    _ file: URL, read: (OpaquePointer) throws -> [ProjectLocation]
  ) throws -> [ProjectLocation] {
    guard FileManager.default.fileExists(atPath: file.path) else { return [] }
    var db: OpaquePointer?
    let status = sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READONLY, nil)
    defer { sqlite3_close(db) }
    guard status == SQLITE_OK, let db else { throw CocoaError(.fileReadUnknown) }
    sqlite3_busy_timeout(db, 300)
    return try read(db)
  }

  private static func rows(_ db: OpaquePointer, _ sql: String) throws -> [[String?]] {
    var statement: OpaquePointer?
    defer { sqlite3_finalize(statement) }
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
      throw CocoaError(.fileReadCorruptFile)
    }
    var rows: [[String?]] = []
    var status = sqlite3_step(statement)
    while status == SQLITE_ROW {
      try Task.checkCancellation()
      rows.append((0..<sqlite3_column_count(statement)).map { column in
        sqlite3_column_text(statement, column).map { String(cString: $0) }
      })
      status = sqlite3_step(statement)
    }
    guard status == SQLITE_DONE else { throw CocoaError(.fileReadUnknown) }
    return rows
  }

  private static func t3(_ file: URL) throws -> [ProjectLocation] {
    try database(file) { db in
      let projects = try rows(db, """
        SELECT workspace_root, title, updated_at, scripts_json
        FROM projection_projects WHERE deleted_at IS NULL
        """).compactMap { row -> ProjectLocation? in
          guard let path = row[0] else { return nil }
          let scripts: [String] = row[3].flatMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [[String: Any]]
          }?.compactMap { script in
            guard let name = script["name"] as? String else { return nil }
            guard let command = script["command"] as? String, !command.isEmpty else { return name }
            return name + "\n" + command
          } ?? []
          return ProjectLocation(path: path, source: .t3, title: row[1], activity: date(row[2]),
            scripts: scripts)
        }
      let tables = try rows(db, "SELECT name FROM sqlite_master WHERE type = 'table'").compactMap { $0[0] }
      let legacy = tables.contains("projection_threads") ? try rows(db, """
        SELECT t.thread_id, t.title, t.updated_at, t.branch, t.model_selection_json,
               t.archived_at, t.worktree_path, p.workspace_root
        FROM projection_threads t JOIN projection_projects p USING (project_id)
        WHERE t.deleted_at IS NULL AND p.deleted_at IS NULL
        """) : []
      let current = tables.contains("orchestration_v2_projection_threads") ? try rows(db, """
        SELECT t.thread_id, t.title, t.updated_at, t.payload_json, t.default_provider,
               t.archived_at, p.workspace_root
        FROM orchestration_v2_projection_threads t JOIN projection_projects p USING (project_id)
        WHERE t.deleted_at IS NULL AND p.deleted_at IS NULL
        """) : []
      let currentIDs = Set(current.compactMap { $0[0] })
      let previous = legacy.filter { !currentIDs.contains($0[0] ?? "") }.compactMap { row in
        session(.t3, path: row[6] ?? row[7], id: row[0], title: row[1], activity: date(row[2]),
          branch: row[3], model: json(row[4])?["model"] as? String, archived: row[5] != nil)
      }
      return projects + previous + current.compactMap { row in
        let payload = json(row[3])
        let model = (payload?["modelSelection"] as? [String: Any])?["model"] as? String
        return session(.t3, path: (payload?["worktreePath"] as? String) ?? row[6],
          id: row[0], title: row[1], activity: date(row[2]),
          branch: payload?["branch"] as? String, model: model ?? row[4], archived: row[5] != nil)
      }
    }
  }

  private static func codexWorkspaces(_ root: URL) throws -> [ProjectLocation] {
    let state = try jsonIfPresent(root.appendingPathComponent(".codex-global-state.json")) ?? [:]
    let projects = (state["local-projects"] as? [String: [String: Any]] ?? [:]).values
    var records = projects.flatMap { project in
      (project["rootPaths"] as? [String] ?? []).map {
        ProjectLocation(path: $0, source: .codex, title: project["name"] as? String,
          activity: date((project["updatedAt"] as? NSNumber)?.stringValue))
      }
    }
    for (key, value) in state where key == "electron-saved-workspace-roots"
      || key.hasPrefix("electron-owner-value:electron-saved-workspace-roots:")
    {
      records += (value as? [String] ?? []).map { ProjectLocation(path: $0, source: .codex) }
    }
    return records
  }

  private static func codexSessions(_ root: URL) throws -> [ProjectLocation]? {
    let states = try children(root).filter {
      $0.lastPathComponent.range(of: #"^state_[0-9]+\.sqlite$"#, options: .regularExpression) != nil
    }.sorted { $0.lastPathComponent.compare($1.lastPathComponent, options: .numeric) == .orderedDescending }
    for file in states {
      do {
        return try database(file) { db in
          let fields = Set(try rows(db, "PRAGMA table_info(threads)").compactMap { $0[1] })
          let model = fields.contains("model") ? "COALESCE(model, model_provider)" : "model_provider"
          let activity = fields.contains("updated_at_ms") ? "COALESCE(updated_at_ms, updated_at)" : "updated_at"
          return try rows(db, """
            SELECT cwd, id, title, \(activity), git_branch, \(model), archived FROM threads
            """).compactMap { row in
              session(.codex, path: row[0], id: row[1], title: row[2], activity: date(row[3]),
                branch: row[4], model: row[5], archived: row[6] == "1")
            }
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        continue
      }
    }
    return nil
  }

  private static func codexRollouts(_ root: URL) throws -> [ProjectLocation] {
    var records: [ProjectLocation] = []
    for name in ["sessions", "archived_sessions"] {
      let directory = root.appendingPathComponent(name, isDirectory: true)
      guard FileManager.default.fileExists(atPath: directory.path),
        let files = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: nil,
          options: [.skipsHiddenFiles]) else { continue }
      for case let file as URL in files where file.pathExtension == "jsonl" {
        try Task.checkCancellation()
        guard let item = jsonHeader(file).first(where: { $0["type"] as? String == "session_meta" }),
          let meta = item["payload"] as? [String: Any] else { continue }
        let git = meta["git"] as? [String: Any]
        if let record = session(.codex, path: meta["cwd"] as? String, id: meta["id"] as? String,
          title: nil, activity: modificationDate(file) ?? date(meta["timestamp"] as? String),
          branch: git?["branch"] as? String, model: meta["model_provider"] as? String,
          archived: name == "archived_sessions")
        {
          records.append(record)
        }
      }
    }
    return records
  }

  private static func modificationDate(_ file: URL) -> Date? {
    try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
  }

  private static func jsonHeader(_ file: URL) -> [[String: Any]] {
    guard !isOffline(file), let handle = try? FileHandle(forReadingFrom: file) else { return [] }
    defer { try? handle.close() }
    guard let bytes = try? handle.read(upToCount: 256 * 1024) else { return [] }
    return bytes.split(separator: 10).compactMap { json(String(decoding: $0, as: UTF8.self)) }
  }

  private static func claude(_ root: URL) throws -> [ProjectLocation] {
    var records: [ProjectLocation] = []
    for folder in try children(root) where (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
      try Task.checkCancellation()
      let index = try? jsonIfPresent(folder.appendingPathComponent("sessions-index.json"))
      var indexed = Set<String>()
      for item in index?["entries"] as? [[String: Any]] ?? [] where item["isSidechain"] as? Bool != true {
        guard let record = session(.claude, path: item["projectPath"] as? String ?? index?["originalPath"] as? String,
          id: item["sessionId"] as? String, title: (item["customTitle"] ?? item["summary"]) as? String,
          activity: date(item["modified"] as? String), branch: item["gitBranch"] as? String)
        else { continue }
        records.append(record)
        if let id = record.session?.identifier { indexed.insert(id) }
      }
      for file in (try? children(folder)) ?? [] where file.pathExtension == "jsonl" {
        try Task.checkCancellation()
        let id = file.deletingPathExtension().lastPathComponent
        guard !indexed.contains(id),
          let item = jsonHeader(file).first(where: {
            $0["cwd"] is String && $0["isSidechain"] as? Bool != true
          }) else { continue }
        if let record = session(.claude, path: item["cwd"] as? String, id: id,
          title: item["customTitle"] as? String, activity: modificationDate(file),
          branch: item["gitBranch"] as? String)
        {
          records.append(record)
        }
      }
    }
    return records
  }

  private static func openCode(_ file: URL) throws -> [ProjectLocation] {
    try database(file) { db in
      let projects = try rows(db, "SELECT worktree, name, time_updated, sandboxes FROM project")
        .flatMap { row -> [ProjectLocation] in
          guard let path = row[0] else { return [] }
          let sandboxes = row[3].flatMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String]
          } ?? []
          return [ProjectLocation(path: path, source: .openCode, title: row[1], activity: date(row[2]))]
            + sandboxes.map { ProjectLocation(path: $0, source: .openCode) }
        }
      let fields = Set(try rows(db, "PRAGMA table_info(session)").compactMap { $0[1] })
      let model = fields.contains("model") ? "model" : "NULL"
      let archived = fields.contains("time_archived") ? "time_archived" : "NULL"
      let sessions = try rows(db, """
        SELECT directory, id, title, time_updated, \(model), \(archived) FROM session WHERE parent_id IS NULL
        """).compactMap { row in
          session(.openCode, path: row[0], id: row[1], title: row[2], activity: date(row[3]),
            model: json(row[4])?["modelID"] as? String ?? row[4], archived: row[5] != nil)
        }
      return projects + sessions
    }
  }

  private static func copilot(_ root: URL) throws -> [ProjectLocation] {
    try children(root).compactMap { folder in
      try Task.checkCancellation()
      let file = folder.appendingPathComponent("workspace.yaml")
      guard !isOffline(file), let handle = try? FileHandle(forReadingFrom: file) else { return nil }
      defer { try? handle.close() }
      guard let bytes = try? handle.read(upToCount: 16 * 1024) else { return nil }
      var fields: [String: String] = [:]
      for line in String(decoding: bytes, as: UTF8.self).split(whereSeparator: \.isNewline) {
        let parts = line.split(separator: ":", maxSplits: 1)
        guard parts.count == 2, ["cwd", "git_root", "branch", "updated_at", "summary"].contains(parts[0])
        else { continue }
        let value = parts[1].trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("\"") {
          fields[String(parts[0])] = try? JSONSerialization.jsonObject(with: Data(value.utf8),
            options: [.fragmentsAllowed]) as? String
        } else if value.hasPrefix("'"), value.hasSuffix("'") {
          fields[String(parts[0])] = value.dropFirst().dropLast().replacingOccurrences(of: "''", with: "'")
        } else {
          fields[String(parts[0])] = value
        }
      }
      return session(.copilot, path: fields["git_root"] ?? fields["cwd"], id: folder.lastPathComponent,
        title: fields["summary"], activity: date(fields["updated_at"]), branch: fields["branch"])
    }
  }

  private static func gemini(_ root: URL) throws -> [ProjectLocation] {
    let projects = try jsonIfPresent(root.appendingPathComponent("projects.json"))?["projects"] as? [String: String] ?? [:]
    var records: [ProjectLocation] = []
    let temporary = root.appendingPathComponent("tmp", isDirectory: true)
    for (path, name) in projects where path.hasPrefix("/") {
      try Task.checkCancellation()
      records.append(ProjectLocation(path: path, source: .gemini, title: name))
      guard !name.isEmpty, name != ".", name != "..", !name.contains("/") else { continue }
      let chats = temporary.appendingPathComponent(name, isDirectory: true).appendingPathComponent("chats", isDirectory: true)
      for file in try children(chats) where file.lastPathComponent.hasPrefix("session-") {
        try Task.checkCancellation()
        let header: [String: Any]?
        if file.pathExtension == "jsonl" {
          header = jsonHeader(file).first { $0["sessionId"] is String }
        } else if file.pathExtension == "json",
          let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 4 * 1024 * 1024 {
          header = try? jsonIfPresent(file)
        } else { continue }
        if let header, let record = session(.gemini, path: path, id: header["sessionId"] as? String,
          title: header["summary"] as? String,
          activity: modificationDate(file) ?? date(header["lastUpdated"] as? String)) {
          records.append(record)
        }
      }
    }
    return records
  }

  private static func composerSessions(_ databaseURL: URL, source: ProjectSource, path: String) throws -> [ProjectLocation] {
    try database(databaseURL) { db in
      let tables = try rows(db, "SELECT name FROM sqlite_master WHERE type = 'table' AND name = 'ItemTable'")
      guard !tables.isEmpty else { return [] }
      return try rows(db, """
        SELECT json_extract(entry.value, '$.composerId'), json_extract(entry.value, '$.name'),
          COALESCE(json_extract(entry.value, '$.lastUpdatedAt'), json_extract(entry.value, '$.createdAt'))
        FROM ItemTable, json_each(CASE WHEN json_valid(ItemTable.value) THEN ItemTable.value ELSE '{}' END,
          '$.allComposers') AS entry
        WHERE ItemTable.key = 'composer.composerData' AND entry.type = 'object'
        LIMIT 2000
        """).compactMap {
          session(source, path: path, id: $0[0], title: $0[1], activity: date($0[2]))
        }
    }
  }

  private static func editor(_ root: URL, source: ProjectSource) throws -> [ProjectLocation] {
    var records: [ProjectLocation] = []
    for folder in try children(root) {
      try Task.checkCancellation()
      let file = folder.appendingPathComponent("workspace.json")
      guard let workspace = try? jsonIfPresent(file) else { continue }
      let activity = modificationDate(file)
      if let path = localFile(workspace["folder"] as? String)?.path {
        records.append(ProjectLocation(path: path, source: source, activity: activity))
        if source == .cursor || source == .windsurf {
          do {
            records += try composerSessions(folder.appendingPathComponent("state.vscdb"), source: source, path: path)
          } catch is CancellationError { throw CancellationError() }
          catch { /* An editor may use a different database schema. Keep its workspace. */ }
        }
      } else if let url = localFile(workspace["workspace"] as? String) {
        let data = try? Data(contentsOf: url)
        let config = data.flatMap { try? JSONSerialization.jsonObject(with: $0, options: [.json5Allowed]) }
          as? [String: Any]
        let folders = config?["folders"] as? [[String: Any]] ?? []
        for item in folders {
          let base = url.deletingLastPathComponent()
          let path = item["path"] as? String
          guard let location = localFile(item["uri"] as? String) ?? path.map({ path in
            URL(fileURLWithPath: path, isDirectory: true, relativeTo: base).absoluteURL
          }) else { continue }
          records.append(ProjectLocation(path: location.path, source: source, activity: activity))
        }
      }
    }
    return records
  }

  private static func localFile(_ path: String?) -> URL? {
    guard let path, let url = URL(string: path), url.isFileURL,
      url.host == nil || url.host == "" || url.host == "localhost" else { return nil }
    return url
  }

  private static func session(
    _ source: ProjectSource, path: String?, id: String?, title: String?, activity: Date?,
    branch: String? = nil, model: String? = nil, archived: Bool = false
  ) -> ProjectLocation? {
    guard let path, let id else { return nil }
    return ProjectLocation(path: path, source: source, activity: activity,
      session: ProjectSession(source: source, identifier: id, title: title, activity: activity,
        branch: branch, model: model, archived: archived, directory: URL(fileURLWithPath: path, isDirectory: true)))
  }
}
