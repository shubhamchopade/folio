import Foundation

public struct Project: Identifiable, Sendable {
  public var id: URL { root }
  public let root: URL
  public let repository: URL?
  public let name: String
  public let sources: [ProjectSource]
  public let aliases: [String]
  public let sessions: [ProjectSession]
  public let scripts: [String]
  public let available: Bool
  public let isGit: Bool
  public let branch: String
  public let status: String
  fileprivate let gitChanges: [Projects.Change]
  public let activity: Date?
}

public struct ProjectDetail: Identifiable, Sendable {
  public var id: String { title }
  public let title: String
  public var rows: [String] = []
  public var text: String? = nil
  public var expanded = true
}

public enum Projects {
  public struct Change: Identifiable, Sendable {
    public var id: String { path }
    public let path: String
    public let previousPath: String?
    public let index: Character
    public let worktree: Character

    public var isUntracked: Bool { index == "?" && worktree == "?" }
    public var isStaged: Bool { index != " " && !isUntracked }
    public var isUnstaged: Bool { worktree != " " && !isUntracked }
    public var badge: String { String(index == " " ? worktree : index) }

    public func url(in project: Project) -> URL {
      project.root.appendingPathComponent(path)
    }

    fileprivate var summary: String {
      let name = path.contains(where: \.isNewline) ? String(reflecting: path) : path
      let location = previousPath.map { $0 + " → " + name } ?? name
      return String([index, worktree]) + " " + location
    }
  }

  public static func changes(in project: Project) -> [Change] { project.gitChanges }

  private static func run(
    _ executable: String, _ args: [String], at folder: URL, accepted: Set<Int32> = [0]
  ) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.currentDirectoryURL = folder
    process.arguments = args
    process.standardError = FileHandle.nullDevice
    let output = Pipe()
    let exited = DispatchSemaphore(value: 0)
    process.standardOutput = output
    process.terminationHandler = { _ in exited.signal() }
    try process.run()
    let bytes = output.fileHandleForReading.readDataToEndOfFile()
    exited.wait()
    guard accepted.contains(process.terminationStatus) else {
      throw NSError(
        domain: "Folio", code: Int(process.terminationStatus),
        userInfo: [
          NSLocalizedDescriptionKey:
            "\(process.executableURL!.lastPathComponent) failed in \(folder.path)."
        ])
    }
    return String(decoding: bytes, as: UTF8.self)
  }
  private static func git(_ args: [String], _ root: URL, accepted: Set<Int32> = [0]) throws
    -> String
  {
    try run(
      "/usr/bin/git",
      [
        "--no-optional-locks", "--literal-pathspecs", "-c", "core.fsmonitor=false", "-c",
        "core.untrackedCache=false",
      ] + args, at: root, accepted: accepted)
  }

  public static func discover(_ root: URL) throws -> [Project] {
    try catalog(try scan(root), home: nil).sorted { $0.root.path < $1.root.path }
  }

  public static func discoverAutomatically(
    home: URL = FileManager.default.homeDirectoryForCurrentUser, additionalFolder: URL? = nil,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) throws -> ProjectDiscoveryResult {
    var result = try ProjectDiscovery.locations(home: home, environment: environment)
    for path in ["Code", "Developer", "Development", "Projects", "repos", "src"] {
      try Task.checkCancellation()
      let root = home.appendingPathComponent(path, isDirectory: true)
      guard FileManager.default.fileExists(atPath: root.path) else { continue }
      if let checkouts = try? scan(root, source: .git, depthLimit: 3) {
        result.locations += checkouts
      }
    }
    if let additionalFolder {
      do {
        result.locations += try scan(additionalFolder)
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        result.issues.append("Couldn’t scan " + additionalFolder.path + ".")
      }
    }
    let projects = try catalog(result.locations, home: canonical(home).path).sorted { a, b in
      let left = a.activity ?? .distantPast
      let right = b.activity ?? .distantPast
      if a.available != b.available { return a.available }
      if left != right { return left > right }
      let order = a.name.localizedStandardCompare(b.name)
      return order == .orderedSame ? a.root.path < b.root.path : order == .orderedAscending
    }
    return ProjectDiscoveryResult(projects: projects, issues: result.issues)
  }

  private static func canonical(_ url: URL) -> URL {
    URL(fileURLWithPath: url.standardizedFileURL.resolvingSymlinksInPath().path, isDirectory: true)
  }

  private static func hasGit(_ root: URL) -> Bool {
    FileManager.default.fileExists(atPath: root.appendingPathComponent(".git").path)
  }

  private static func scan(_ root: URL, source: ProjectSource = .folder, depthLimit: Int? = nil)
    throws -> [ProjectLocation]
  {
    let start = root.standardizedFileURL
    var locations: [ProjectLocation] = []
    var folders = [(start, 0)]
    while let (folder, depth) = folders.popLast() {
      try Task.checkCancellation()
      if hasGit(folder) {
        locations.append(ProjectLocation(path: folder.path, source: source))
        continue
      }
      if let depthLimit, depth >= depthLimit { continue }
      let entries = folder == start ? try list(folder, hidden: false)
        : (try? list(folder, hidden: false)) ?? []
      for entry in entries where entry.folder && !entry.offline {
        if ["node_modules", "target", "build", "vendor", "dist"].contains(entry.url.lastPathComponent) {
          continue
        }
        if (try? entry.url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false {
          folders.append((entry.url, depth + 1))
        }
      }
    }
    if locations.isEmpty && source == .folder {
      locations.append(ProjectLocation(path: root.path, source: .folder))
    }
    return locations
  }

  private static func catalog(_ locations: [ProjectLocation], home: String?) throws -> [Project] {
    var groups: [URL: [ProjectLocation]] = [:]
    var paths: [String: URL] = [:]
    for location in locations where location.session == nil && location.path.hasPrefix("/") {
      let key = canonical(URL(fileURLWithPath: location.path, isDirectory: true))
      guard location.source == .folder || (key.path != "/" && key.path != home) else { continue }
      groups[key, default: []].append(location)
      paths[location.path] = key
    }
    let registered = Set(groups.keys)
    for location in locations where location.session != nil && location.path.hasPrefix("/") {
      try Task.checkCancellation()
      if let key = paths[location.path] {
        groups[key, default: []].append(location)
        continue
      }
      let original = canonical(URL(fileURLWithPath: location.path, isDirectory: true))
      guard original.path != "/", original.path != home else { continue }
      var key = original
      while key.path != "/", key.path != home {
        if registered.contains(key) || hasGit(key) { break }
        key = key.deletingLastPathComponent()
      }
      if key.path == "/" || key.path == home { key = original }
      paths[location.path] = key
      groups[key, default: []].append(location)
    }

    var checkedWorktrees: [URL: URL] = [:]
    for root in Array(groups.keys) where checkedWorktrees[root] == nil {
      try Task.checkCancellation()
      var gitDirectory: ObjCBool = false
      let marker = root.appendingPathComponent(".git")
      guard FileManager.default.fileExists(atPath: marker.path, isDirectory: &gitDirectory),
        !gitDirectory.boolValue || FileManager.default.fileExists(atPath: marker.appendingPathComponent("worktrees").path)
      else { continue }
      guard let output = try? git(["worktree", "list", "--porcelain", "-z"], root) else { continue }
      let checkouts = output.split(separator: "\0").compactMap { field -> URL? in
        guard field.hasPrefix("worktree ") else { return nil }
        let worktree = canonical(URL(fileURLWithPath: String(field.dropFirst(9)), isDirectory: true))
        return hasGit(worktree) ? worktree : nil
      }
      let repository = checkouts.first ?? root
      for checkout in checkouts { checkedWorktrees[checkout] = repository }
      for worktree in checkouts where groups[worktree] == nil { groups[worktree] = [] }
    }

    return try groups.map { root, records in
      try Task.checkCancellation()
      let values = try? root.resourceValues(forKeys: [.isDirectoryKey, .ubiquitousItemDownloadingStatusKey])
      let available = values?.isDirectory == true && !isOffline(root, values: values)
      let status = available && hasGit(root)
        ? try? git(["status", "--porcelain=v1", "-z", "--branch", "--untracked-files=all"], root) : nil
      var fields = (status ?? "").split(separator: "\0").makeIterator()
      let branch = fields.next().map { String($0.dropFirst(3)) } ?? ""
      var changes: [Change] = []
      while let field = fields.next(), field.count > 3 {
        let index = field[field.startIndex]
        let worktree = field[field.index(after: field.startIndex)]
        let renamed = index == "R" || index == "C" || worktree == "R" || worktree == "C"
        let previous = renamed ? fields.next().map(String.init) : nil
        changes.append(Change(path: String(field.dropFirst(3)), previousPath: previous,
          index: index, worktree: worktree))
      }
      let timestamp = status.flatMap { _ in try? git(["log", "-1", "--format=%ct"], root) }
      let commitDate = timestamp.flatMap { Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        .map(Date.init(timeIntervalSince1970:))
      let sources = Set(records.map(\.source).filter { $0 != .git } + (status == nil ? [] : [.git]))
      let titles = records.compactMap(\.title).filter { !$0.isEmpty }
      var seen = Set<String>()
      let sessions = records.compactMap(\.session).sorted {
        ($0.activity ?? .distantPast) > ($1.activity ?? .distantPast)
      }.filter { seen.insert($0.id).inserted }
      return Project(
        root: root, repository: status == nil ? nil : checkedWorktrees[root] ?? root, name: titles.first ?? root.lastPathComponent,
        sources: ProjectSource.allCases.filter { sources.contains($0) },
        aliases: Array(Set(titles)).sorted(), sessions: sessions,
        scripts: Array(Set(records.flatMap(\.scripts))).sorted(), available: available,
        isGit: status != nil, branch: branch,
        status: changes.map(\.summary).joined(separator: "\n"), gitChanges: changes,
        activity: (records.compactMap(\.activity) + [commitDate].compactMap { $0 }).max())
    }
  }

  public static func overview(_ project: Project) throws -> String {
    let details = try details(project)
    return details.map { [$0.title] + $0.rows + [$0.text].compactMap { $0 } }
      .map { $0.joined(separator: "\n") }.joined(separator: "\n\n")
  }

  public static func details(_ project: Project) throws -> [ProjectDetail] {
    var facts = ["Path  " + project.root.path]
    if !project.sources.isEmpty {
      facts.append("Sources  " + project.sources.map(\.rawValue).joined(separator: ", "))
    }
    if !project.aliases.isEmpty { facts.append("Registered names  " + project.aliases.joined(separator: ", ")) }
    if let date = project.activity {
      facts.append("Last activity  " + date.formatted(date: .abbreviated, time: .shortened))
    }
    let location = project.available ? "Available locally" : "Folder unavailable"
    facts.append(location)
    var result = [ProjectDetail(title: "Project", rows: facts)]
    if !project.scripts.isEmpty {
      result.append(ProjectDetail(title: "T3 Code Scripts", rows: project.scripts, expanded: false))
    }
    if !project.available { return result }

    let entries: [Entry]
    do {
      entries = try list(project.root, hidden: true)
    } catch {
      result.append(ProjectDetail(title: "Project Files", text: error.localizedDescription))
      return result
    }
    if project.isGit {
      var gitFacts = [project.branch]
      if let commit = try? git(["log", "-1", "--format=%h %s%n%an · %ad", "--date=short"], project.root) {
        gitFacts.append(commit.trimmingCharacters(in: .newlines))
      }
      if let remotes = try? git(["remote", "-v"], project.root) {
        let rows = remotes.split(separator: "\n").map { line -> String in
          let parts = line.split(whereSeparator: \.isWhitespace)
          guard parts.count >= 2 else { return String(line) }
          let remote = String(parts[1])
          var value = remote
          if var url = URLComponents(string: remote), url.host != nil {
            url.user = nil
            url.password = nil
            url.query = nil
            url.fragment = nil
            value = url.string ?? remote
          }
          return ([String(parts[0]), value] + parts.dropFirst(2).map(String.init)).joined(separator: "  ")
        }
        gitFacts += Array(Set(rows)).sorted()
      }
      if let worktrees = try? git(["worktree", "list", "--porcelain", "-z"], project.root) {
        for line in worktrees.split(separator: "\0") where line.hasPrefix("worktree ") {
          gitFacts.append("Worktree  " + line.dropFirst(9))
        }
      }
      result.append(ProjectDetail(title: "Git", rows: gitFacts))
      result.append(ProjectDetail(title: "Working Tree",
        text: project.status.isEmpty ? "Clean working tree" : project.status))
    }

    let manifests = entries.filter { !$0.offline && isManifest($0.url.lastPathComponent) }
    if !manifests.isEmpty {
      var rows = manifests.map { $0.url.lastPathComponent }
      if let file = manifests.first(where: { $0.url.lastPathComponent == "package.json" }),
        let size = file.size, size < 2_000_000,
        let package = (try? JSONSerialization.jsonObject(with: Data(contentsOf: file.url))) as? [String: Any]
      {
        for (key, label) in [("name", "Name"), ("version", "Version"), ("description", "Description"),
          ("packageManager", "Package manager")]
        {
          if let value = package[key] as? String { rows.append(label + "  " + value) }
        }
        for (key, label) in [("dependencies", "Dependencies"), ("devDependencies", "Dev Dependencies"),
          ("peerDependencies", "Peer Dependencies")]
        {
          guard let dependencies = package[key] as? [String: String], !dependencies.isEmpty else { continue }
          rows.append("\(dependencies.count) " + label.lowercased())
          result.append(ProjectDetail(title: label,
            rows: dependencies.keys.sorted().map { $0 + "  " + (dependencies[$0] ?? "") }, expanded: false))
        }
        if let scripts = package["scripts"] as? [String: String], !scripts.isEmpty {
          let commands = scripts.keys.sorted().map { $0 + "\n" + (scripts[$0] ?? "") }
          result.append(ProjectDetail(title: "Package Scripts", rows: commands, expanded: false))
        }
      }
      result.insert(ProjectDetail(title: "Project Files", rows: rows), at: 1)
    }
    if let readme = entries.first(where: {
      !$0.offline && !$0.folder && $0.url.lastPathComponent.lowercased().hasPrefix("readme")
    }), let handle = try? FileHandle(forReadingFrom: readme.url) {
      defer { try? handle.close() }
      if let bytes = try? handle.read(upToCount: 32769) {
        let note = bytes.count > 32768 ? "\n… Preview limited to 32 KB" : ""
        result.append(ProjectDetail(title: readme.url.lastPathComponent,
          text: String(decoding: bytes.prefix(32768), as: UTF8.self) + note, expanded: false))
      }
    }
    if project.isGit {
      for (title, args) in [("Staged Diff", ["--cached"]), ("Unstaged Diff", [])] {
        try Task.checkCancellation()
        if let diff = try? git(["diff", "--no-ext-diff", "--no-textconv"] + args, project.root),
          !diff.isEmpty
        {
          let note = diff.count > 100000 ? "\n… Preview limited to 100,000 characters" : ""
          result.append(ProjectDetail(title: title, text: String(diff.prefix(100000)) + note, expanded: false))
        }
      }
    }
    return result
  }

  private static func isManifest(_ name: String) -> Bool {
    let names: Set<String> = [
      "package.json", "pnpm-workspace.yaml", "bun.lock", "pnpm-lock.yaml", "yarn.lock", "package-lock.json",
      "Package.swift", "Cargo.toml", "Cargo.lock", "pyproject.toml", "requirements.txt", "uv.lock",
      "Pipfile", "go.mod", "go.work", "Gemfile", "pom.xml", "build.gradle", "build.gradle.kts",
      "settings.gradle", "composer.json", "mix.exs", "pubspec.yaml", "Dockerfile", "compose.yaml",
      "docker-compose.yml", "Makefile", "CMakeLists.txt", "justfile", "AGENTS.md", "CLAUDE.md", "GEMINI.md",
      ".mcp.json", "opencode.json", "opencode.jsonc", ".gitignore", ".gitmodules",
    ]
    return names.contains(name) || [".sln", ".csproj", ".xcodeproj", ".xcworkspace"].contains {
      name.hasSuffix($0)
    }
  }
  public static func search(_ query: String, projects: [Project], contents: Bool, ignored: Bool)
    throws -> [URL]
  {
    var results: [URL] = []
    var seen = Set<URL>()
    for project in projects where project.available {
      try Task.checkCancellation()
      let matches: [URL]
      if project.isGit {
        let args: [String]
        if contents {
          args =
            ["grep", "--untracked"] + (ignored ? ["--no-exclude-standard"] : []) + [
              "-I", "-i", "-l", "-z", "-F", "-e", query, "--",
            ]
        } else {
          args = ["ls-files", "-z", "--cached", "--others"] + (ignored ? [] : ["--exclude-standard"])
        }
        guard let output = try? git(args, project.root, accepted: [0, 1]) else { continue }
        matches = output.split(separator: "\0").compactMap { field in
          let path = String(field)
          return contents || path.localizedCaseInsensitiveContains(query)
            ? project.root.appendingPathComponent(path) : nil
        }
      } else {
        matches = try searchFolder(project.root, query: query, contents: contents, ignored: ignored,
          limit: 1000 - results.count, excluding: seen)
      }
      for url in matches where seen.insert(url).inserted {
        results.append(url)
        if results.count >= 1000 { return results }
      }
    }
    return results
  }

  private static func searchFolder(
    _ root: URL, query: String, contents: Bool, ignored: Bool, limit: Int, excluding: Set<URL>
  ) throws -> [URL] {
    let skipped: Set<String> = ["node_modules", ".build", "dist", "build", "target", "vendor", ".venv", ".cache"]
    let keys: [URLResourceKey] = [.isDirectoryKey, .isRegularFileKey, .fileSizeKey, .ubiquitousItemDownloadingStatusKey]
    guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
      options: [.skipsPackageDescendants]) else { return [] }
    var matches: [URL] = []
    for case let url as URL in files {
      try Task.checkCancellation()
      guard let values = try? url.resourceValues(forKeys: Set(keys)), !isOffline(url, values: values) else {
        files.skipDescendants()
        continue
      }
      if values.isDirectory == true {
        if url.lastPathComponent == ".git" || (!ignored && skipped.contains(url.lastPathComponent)) {
          files.skipDescendants()
        }
        continue
      }
      guard values.isRegularFile == true, !excluding.contains(url), url.lastPathComponent != ".git" else { continue }
      if contents {
        guard let size = values.fileSize, size <= 1_000_000,
          let data = try? Data(contentsOf: url), !data.contains(0),
          let text = String(data: data, encoding: .utf8), text.localizedCaseInsensitiveContains(query)
        else { continue }
      } else if !String(url.path.dropFirst(root.path.count + 1)).localizedCaseInsensitiveContains(query) {
        continue
      }
      matches.append(url)
      if matches.count == limit { break }
    }
    return matches
  }

  public static func repository(containing folder: URL) -> URL? {
    var candidate = folder.standardizedFileURL
    while candidate.path != "/" {
      if hasGit(candidate) { return candidate }
      candidate.deleteLastPathComponent()
    }
    return nil
  }

  public static func badges(in folder: URL) throws -> [String: String] {
    guard let root = repository(containing: folder) else { return [:] }
    let relative = folder.path == root.path ? "." : String(folder.path.dropFirst(root.path.count + 1))
    let status = try git(["status", "--porcelain=v1", "-z", "--untracked-files=all", "--", relative], root)
    var badges: [String: String] = [:]
    var fields = status.split(separator: "\0").makeIterator()
    while let field = fields.next(), field.count > 3 {
      let index = field[field.startIndex]
      let worktree = field[field.index(after: field.startIndex)]
      if index == "R" || index == "C" || worktree == "R" || worktree == "C" { _ = fields.next() }
      let file = root.appendingPathComponent(String(field.dropFirst(3))).standardizedFileURL
      let badge = String(index == " " ? worktree : index)
      badges[file.path] = badge
      var parent = file.deletingLastPathComponent()
      while parent.path != folder.path, parent.path.hasPrefix(folder.path + "/") {
        if badges[parent.path] == nil || (badges[parent.path] == "?" && badge != "?") {
          badges[parent.path] = badge == "?" ? "?" : "M"
        }
        parent.deleteLastPathComponent()
      }
    }
    return badges
  }

  public static func diff(_ file: URL) throws -> String {
    guard let root = repository(containing: file.deletingLastPathComponent()) else {
      return "No Git Changes · This file is outside a Git working tree."
    }
    return try diff(file, root: root)
  }

  public static func diff(_ file: URL, in project: Project) throws -> String {
    try diff(file, root: project.root)
  }

  private static func diff(_ file: URL, root projectRoot: URL) throws -> String {
    let root = projectRoot.path + "/"
    guard file.path.hasPrefix(root) else { throw CocoaError(.fileReadInvalidFileName) }
    let path = String(file.path.dropFirst(root.count))
    let args = ["--no-ext-diff", "--no-textconv", "--", path]
    let staged = try git(["diff", "--cached"] + args, projectRoot)
    let unstaged = try git(["diff"] + args, projectRoot)
    let parts = [staged, unstaged].filter { !$0.isEmpty }
    if !parts.isEmpty {
      return String(parts.joined(separator: "\n").prefix(100000))
    }
    let untracked = try git(
      ["ls-files", "--others", "--exclude-standard", "--", path], projectRoot)
    if !untracked.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      let handle = try? FileHandle(forReadingFrom: file)
    {
      defer { try? handle.close() }
      if let data = try? handle.read(upToCount: 100_000),
        let content = String(data: data, encoding: .utf8),
        !content.unicodeScalars.contains(where: { $0.value < 32 && ![9, 10, 12, 13].contains($0.value) })
      {
        let lines = content.components(separatedBy: "\n")
        let header = "diff --git a/\(path) b/\(path)\nnew file (untracked)\n--- /dev/null\n+++ b/\(path)\n@@ -0,0 +1,\(lines.count) @@\n"
        return header + lines.map { "+" + $0 }.joined(separator: "\n")
      }
    }
    return "No tracked changes in " + path
  }
  public struct Listener: Identifiable, Sendable {
    public var id: Int { pid }
    public let pid: Int
    public let name: String
    public let directory: URL?
  }
  public struct ProjectPort: Identifiable, Sendable {
    public var id: String { "\(pid):\(port)" }
    public let pid: Int
    public let port: Int
    public let name: String
    public let directory: URL
    public let project: URL
  }

  public static func activePorts(in roots: [URL]) throws -> [ProjectPort] {
    guard !roots.isEmpty else { return [] }
    let system = URL(fileURLWithPath: "/")
    let output = try run("/usr/sbin/lsof", ["-nP", "-iTCP", "-sTCP:LISTEN", "-F0pcn"], at: system,
      accepted: [0, 1])
    var listeners: [Int: (name: String, ports: Set<Int>)] = [:]
    var pid: Int?
    for token in output.split(separator: "\0") {
      let field = token.drop(while: { $0 == "\n" })
      switch field.first {
      case "p": pid = Int(field.dropFirst())
      case "c":
        if let pid { listeners[pid] = (String(field.dropFirst()), []) }
      case "n":
        if let pid, let last = field.split(separator: ":").last, let port = Int(last) {
          listeners[pid]?.ports.insert(port)
        }
      default: break
      }
    }
    let prefixes = roots.map { (url: $0, path: $0.resolvingSymlinksInPath().standardizedFileURL.path) }
      .sorted { $0.path.count > $1.path.count }
    var results: [ProjectPort] = []
    for (pid, listener) in listeners where !listener.ports.isEmpty {
      try Task.checkCancellation()
      let cwd = try run("/usr/sbin/lsof", ["-a", "-p", String(pid), "-d", "cwd", "-F0n"], at: system,
        accepted: [0, 1])
      guard let value = cwd.split(separator: "\0").map({ $0.drop(while: { $0 == "\n" }) })
        .first(where: { $0.hasPrefix("n/") }) else { continue }
      let directory = URL(fileURLWithPath: String(value.dropFirst()), isDirectory: true)
      let path = directory.resolvingSymlinksInPath().standardizedFileURL.path
      guard let root = prefixes.first(where: { path == $0.path || path.hasPrefix($0.path + "/") }) else { continue }
      for port in listener.ports {
        results.append(ProjectPort(pid: pid, port: port, name: listener.name, directory: directory, project: root.url))
      }
    }
    return results.sorted { ($0.port, $0.pid) < ($1.port, $1.pid) }
  }

  public static func listeners(_ port: Int) throws -> [Listener] {
    guard (1...65535).contains(port) else {
      throw NSError(
        domain: "Folio", code: 3,
        userInfo: [NSLocalizedDescriptionKey: "Enter a port from 1 to 65535."])
    }
    let root = URL(fileURLWithPath: "/")
    let listing = try run(
      "/usr/sbin/lsof", ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-Fpc"], at: root,
      accepted: [0, 1])
    var processes: [Listener] = []
    var pid: Int?
    for field in listing.split(separator: "\n") {
      if field.first == "p" { pid = Int(field.dropFirst()) }
      if field.first == "c", let pid {
        let output = try run(
          "/usr/sbin/lsof", ["-a", "-p", String(pid), "-d", "cwd", "-Fn"], at: root,
          accepted: [0, 1])
        let path = output.split(separator: "\n").first(where: { $0.hasPrefix("n/") })
        processes.append(
          Listener(
            pid: pid, name: String(field.dropFirst()),
            directory: path.map { URL(fileURLWithPath: String($0.dropFirst())) }))
      }
    }
    return processes
  }
}
