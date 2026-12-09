import FolioCore
import Foundation
import SQLite3
import Testing

private struct ProjectFixture {
  let home = FileManager.default.temporaryDirectory
    .appendingPathComponent("folio-projects-" + UUID().uuidString, isDirectory: true)

  func folder(_ path: String) throws -> URL {
    let url = home.appendingPathComponent(path, isDirectory: true)
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }

  func write(_ path: String, text: String) throws {
    let url = home.appendingPathComponent(path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(text.utf8).write(to: url)
  }

  func write(_ path: String, json: [String: Any]) throws {
    let data = try JSONSerialization.data(withJSONObject: json)
    try write(path, text: String(decoding: data, as: UTF8.self))
  }

  func database(_ path: String, sql: String) throws {
    let url = home.appendingPathComponent(path)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    var db: OpaquePointer?
    defer { sqlite3_close(db) }
    try #require(sqlite3_open(url.path, &db) == SQLITE_OK)
    try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
  }

  func git(_ args: String..., at root: URL) throws {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.currentDirectoryURL = root
    process.arguments = args
    process.standardOutput = FileHandle.nullDevice
    try process.run()
    process.waitUntilExit()
    try #require(process.terminationStatus == 0)
  }

  func remove() { try? FileManager.default.removeItem(at: home) }
}

@Test func discoversRegisteredProjectsSessionsAndWorktrees() throws {
  let fixture = ProjectFixture()
  defer { fixture.remove() }
  let repo = try fixture.folder("Code/Example App")
  let subfolder = try fixture.folder("Code/Example App/src")
  let nonGit = try fixture.folder("Code/Notes")
  let removed = fixture.home.appendingPathComponent("Code/Removed", isDirectory: true)
  let worktree = fixture.home.appendingPathComponent("worktrees/Example Experiments", isDirectory: true)
  try fixture.git("init", "-q", "-b", "main", at: repo)
  try fixture.write("Code/Example App/README.md", text: "# Example App")
  try fixture.write("Code/Example App/package.json", json: [
    "name": "example", "version": "1.0.0", "scripts": ["test": "node --test"],
    "dependencies": ["example-lib": "^2.0.0"],
  ])
  try fixture.git("add", ".", at: repo)
  try fixture.git("-c", "user.name=Folio", "-c", "user.email=folio@example.com",
    "commit", "-qm", "Initial example", at: repo)
  try fixture.git("remote", "add", "origin", "https://user:fixture-secret@example.com/example?token=fixture",
    at: repo)
  try fixture.git("worktree", "add", "-qb", "experiment", worktree.path, at: repo)
  try fixture.write("Code/Example App/src/changed.txt", text: "workspace needle")
  try fixture.write("Code/Notes/notes.md", text: "workspace needle")
  try fixture.write("Code/Notes/node_modules/ignored.md", text: "workspace needle")
  let alias = fixture.home.appendingPathComponent("RepoAlias")
  try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: repo)

  try fixture.database(".t3/userdata/statev2.sqlite", sql: """
    CREATE TABLE projection_projects (project_id, workspace_root, title, updated_at, scripts_json, deleted_at);
    INSERT INTO projection_projects VALUES ('app', '\(repo.path)', 'Example', '2026-11-01T12:00:00Z',
      '[{"name":"Tests","command":"swift test"}]', NULL);
    CREATE TABLE orchestration_v2_projection_threads
      (thread_id, project_id, title, updated_at, payload_json, default_provider, archived_at, deleted_at);
    INSERT INTO orchestration_v2_projection_threads VALUES
      ('t1', 'app', 'Worktree thread', '2026-11-02T12:00:00.000Z',
        '{"worktreePath":"\(worktree.path)","branch":"experiment","modelSelection":{"model":"dev-model"}}',
        'codex', NULL, NULL);
    """)
  try fixture.write(".codex/.codex-global-state.json", json: [
    "local-projects": [
      "a": ["name": "Codex Example", "rootPaths": [alias.path], "updatedAt": 1_793_600_000_000 as Int64],
      "b": ["name": "Removed Project", "rootPaths": [removed.path]],
    ]
  ])
  try fixture.database(".codex/state_10.sqlite", sql: """
    CREATE TABLE threads (id, cwd, title, updated_at, model_provider, model, git_branch, archived);
    INSERT INTO threads VALUES ('c1', '\(subfolder.path)', 'Codex thread', 1793600000, 'openai', 'dev-model',
      'main', 1);
    """)
  try fixture.write(".claude/projects/ambiguous-directory/claude-session.jsonl", text: """
    {"type":"queue-operation","operation":"enqueue"}
    {"type":"user","cwd":"\(nonGit.path)","gitBranch":"HEAD","message":{"content":"Transcript-only content"}}
    """)
  try fixture.database(".local/share/opencode/opencode.db", sql: """
    CREATE TABLE project (worktree, name, time_updated, sandboxes);
    INSERT INTO project VALUES ('\(nonGit.path)', 'Notes', 1793600000000, '[]');
    CREATE TABLE session (id, parent_id, directory, title, time_updated, model, time_archived);
    INSERT INTO session VALUES ('o1', NULL, '\(nonGit.path)', 'OpenCode thread', 1793600000000,
      '{"modelID":"code-model"}', NULL);
    """)
  try fixture.write(".copilot/session-state/cli-session/workspace.yaml", text: """
    cwd: "\(worktree.path)"
    summary: CLI session
    """)
  try fixture.write(".gemini/projects.json", json: ["projects": [nonGit.path: "notes"]])
  try fixture.write(".gemini/tmp/notes/chats/session-1.jsonl", text: """
    {"sessionId":"gemini-1","summary":"Notes in Gemini","lastUpdated":"2026-11-03T00:00:00Z"}
    {"type":"user","content":"A conversation message"}
    """)
  try fixture.write("Library/Application Support/Cursor/User/workspaceStorage/3/workspace.json",
    json: ["folder": nonGit.absoluteString])
  try fixture.database("Library/Application Support/Cursor/User/workspaceStorage/3/state.vscdb", sql: """
    CREATE TABLE ItemTable (key, value);
    INSERT INTO ItemTable VALUES ('composer.composerData',
      '{"allComposers":[{"composerId":"cursor-1","name":"Notes in Cursor","lastUpdatedAt":1793600000}]}');
    """)
  try fixture.write("Library/Application Support/Code/User/workspaceStorage/1/workspace.json",
    json: ["folder": repo.absoluteString])
  try fixture.write("Code/Examples.code-workspace", text: """
    { "folders": [ { "path": "Notes" } ] }
    """)
  try fixture.write("Library/Application Support/Cursor/User/workspaceStorage/1/workspace.json",
    json: ["workspace": fixture.home.appendingPathComponent("Code/Examples.code-workspace").absoluteString])
  try fixture.write("Library/Application Support/Cursor/User/workspaceStorage/2/workspace.json",
    json: ["folder": "vscode-remote://ssh-remote+example/remote/project"])

  let found = try Projects.discoverAutomatically(home: fixture.home, environment: [:])
  #expect(found.issues.isEmpty)
  #expect(found.projects.count == 4)
  let project = try #require(found.projects.first { $0.isGit && $0.name == "Example" })
  #expect(project.sources == [.t3, .codex, .vsCode, .git])
  #expect(project.aliases == ["Codex Example", "Example"])
  #expect(project.sessions.count == 1)
  #expect(project.sessions.first?.title == "Codex thread")
  #expect(project.sessions.first?.archived == true)
  let checkout = try #require(found.projects.first { $0.root.lastPathComponent == "Example Experiments" })
  #expect(checkout.branch.contains("experiment"))
  #expect(checkout.repository == project.repository)
  #expect(checkout.sessions.first { $0.source == .t3 }?.directory.path == worktree.path)
  #expect(try Projects.badges(in: subfolder)[subfolder.appendingPathComponent("changed.txt").path] == "?")
  #expect(checkout.sessions.first { $0.source == .t3 }?.model == "dev-model")
  #expect(checkout.sessions.first { $0.source == .copilot }?.title == "CLI session")
  let notes = try #require(found.projects.first { $0.root.lastPathComponent == "Notes" })
  #expect(notes.sources == [.claude, .openCode, .gemini, .cursor])
  #expect(notes.sessions.count == 4)
  #expect(notes.sessions.first { $0.source == .gemini }?.identifier == "gemini-1")
  #expect(notes.sessions.first { $0.source == .cursor }?.title == "Notes in Cursor")
  #expect(notes.sessions.first { $0.source == .claude }?.title == nil)
  #expect(notes.sessions.first { $0.source == .openCode }?.model == "code-model")
  let missing = try #require(found.projects.first { $0.name == "Removed Project" })
  #expect(!missing.available)

  let overview = try Projects.overview(project)
  for text in ["Example App", "Initial example", "https://example.com/example", "swift test",
    "node --test", "example-lib", "src/", "Example Experiments"]
  {
    #expect(overview.contains(text))
  }
  #expect(!overview.contains("fixture-secret"))
  #expect(!overview.contains("token=fixture"))

  let matches = try Projects.search("workspace needle", projects: found.projects, contents: true, ignored: false)
  #expect(Set(matches.map(\.lastPathComponent)) == ["changed.txt", "notes.md"])
  let ignored = try Projects.search("workspace needle", projects: [notes], contents: true, ignored: true)
  #expect(Set(ignored.map(\.lastPathComponent)) == ["ignored.md", "notes.md"])
}

@Test func retainsProjectsWhenAProviderIsUnavailable() throws {
  let fixture = ProjectFixture()
  defer { fixture.remove() }
  let root = try fixture.folder("Code/Plain Folder")
  let manual = try fixture.folder("Extra Folder")
  _ = try fixture.folder(".t3/projects/Fallback Folder")
  try fixture.write(".t3/userdata/statev2.sqlite", text: "Unreadable database")
  let codex = try fixture.folder("alternate-codex")
  try fixture.write("alternate-codex/sessions/2026/12/04/legacy.jsonl", json: [
    "type": "session_meta", "payload": [
      "id": "legacy", "cwd": root.path, "timestamp": "2026-12-04T15:00:00Z",
    ],
  ])

  let found = try Projects.discoverAutomatically(home: fixture.home,
    additionalFolder: manual, environment: ["CODEX_HOME": codex.path])
  #expect(found.issues == ["Couldn’t read T3 Code project records."])
  #expect(found.projects.count == 3)
  #expect(found.projects.first { $0.name == "Plain Folder" }?.sessions.first?.identifier == "legacy")
  #expect(found.projects.first { $0.name == "Fallback Folder" }?.sources == [.t3])
  #expect(found.projects.first { $0.name == "Extra Folder" }?.sources == [.folder])
}
