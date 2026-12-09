import Foundation
#if canImport(FoundationModels)
import FoundationModels
#endif

public enum SiriAIAvailability: Equatable, Sendable {
  case available
  case unavailable(String)

  public var isAvailable: Bool {
    if case .available = self { return true }
    return false
  }

  public var label: String {
    switch self {
    case .available: "Apple Intelligence Ready"
    case .unavailable(let reason): reason
    }
  }
}

public struct AgentContext: Sendable, Equatable {
  public let folder: URL
  public let selection: [URL]
  public let targetFolder: URL?
  public let showHidden: Bool

  public init(
    folder: URL,
    selection: [URL] = [],
    targetFolder: URL? = nil,
    showHidden: Bool = false
  ) {
    self.folder = folder
    self.selection = selection
    self.targetFolder = targetFolder
    self.showHidden = showHidden
  }
}

public struct AgentPlannedAction: Identifiable, Sendable, Equatable {
  public enum Kind: String, Sendable, Equatable {
    case move = "Move"
    case copy = "Copy"
    case createFolder = "New Folder"
    case trash = "Trash"
  }

  public let id: UUID
  public let kind: Kind
  public let source: URL
  public let destination: URL?
  public let reason: String?

  public init(
    id: UUID = UUID(),
    kind: Kind,
    source: URL,
    destination: URL? = nil,
    reason: String? = nil
  ) {
    self.id = id
    self.kind = kind
    self.source = source
    self.destination = destination
    self.reason = reason
  }

  public func toTransferItem() -> TransferItem {
    switch kind {
    case .move:
      TransferItem(.move, source, to: destination, exact: true)
    case .copy:
      TransferItem(.copy, source, to: destination, exact: true)
    case .createFolder:
      TransferItem(.folder, source)
    case .trash:
      TransferItem(.trash, source)
    }
  }

  public var summary: String {
    switch kind {
    case .move:
      let target = destination?.lastPathComponent ?? ""
      if let destination, destination.deletingLastPathComponent() == source.deletingLastPathComponent() {
        return "Rename \(source.lastPathComponent) → \(target)"
      }
      return "Move \(source.lastPathComponent) → \(destination?.path ?? target)"
    case .copy:
      return "Copy \(source.lastPathComponent) → \(destination?.path ?? "")"
    case .createFolder:
      return "Create folder \(source.lastPathComponent)"
    case .trash:
      return "Move to Trash: \(source.lastPathComponent)"
    }
  }
}

public struct AgentResult: Sendable, Equatable {
  public let answer: String
  public let plannedActions: [AgentPlannedAction]
  public let highlightedURLs: [URL]
  public let toolLog: [String]

  public init(
    answer: String,
    plannedActions: [AgentPlannedAction] = [],
    highlightedURLs: [URL] = [],
    toolLog: [String] = []
  ) {
    self.answer = answer
    self.plannedActions = plannedActions
    self.highlightedURLs = highlightedURLs
    self.toolLog = toolLog
  }
}

public actor AgentPlanStore {
  private(set) var actions: [AgentPlannedAction] = []
  private(set) var highlighted: [URL] = []
  private(set) var log: [String] = []

  public init() {}

  public func addAction(_ action: AgentPlannedAction) {
    actions.append(action)
  }

  public func highlight(_ urls: [URL]) {
    for url in urls where !highlighted.contains(url) {
      highlighted.append(url)
    }
  }

  public func record(_ message: String) {
    log.append(message)
  }

  public func snapshot() -> (actions: [AgentPlannedAction], highlighted: [URL], log: [String]) {
    (actions, highlighted, log)
  }
}

public enum SiriAgentError: LocalizedError, Sendable {
  case unavailable(String)

  public var errorDescription: String? {
    switch self {
    case .unavailable(let reason): reason
    }
  }
}

public enum SiriAgent {
  public static func resolvePath(_ raw: String, relativeTo base: URL) -> URL {
    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty || trimmed == "." {
      return base.standardizedFileURL
    }
    if trimmed.hasPrefix("~/") {
      let expanded = (trimmed as NSString).expandingTildeInPath
      return URL(fileURLWithPath: expanded).standardizedFileURL
    }
    if trimmed.hasPrefix("/") {
      return URL(fileURLWithPath: trimmed).standardizedFileURL
    }
    return base.appendingPathComponent(trimmed).standardizedFileURL
  }

  public static func availability() -> SiriAIAvailability {
    #if canImport(FoundationModels)
    if #available(macOS 26.0, *) {
      switch SystemLanguageModel.default.availability {
      case .available:
        return .available
      case .unavailable(.deviceNotEligible):
        return .unavailable("This Mac does not support Apple Intelligence.")
      case .unavailable(.appleIntelligenceNotEnabled):
        return .unavailable("Turn on Apple Intelligence in System Settings.")
      case .unavailable(.modelNotReady):
        return .unavailable("Apple Intelligence model is still downloading.")
      case .unavailable:
        return .unavailable("Apple Intelligence is currently unavailable.")
      }
    }
    #endif
    return .unavailable("Apple Intelligence requires macOS 26 or later.")
  }

  public static func run(prompt: String, context: AgentContext) async throws -> AgentResult {
    let status = availability()
    guard status.isAvailable else {
      throw SiriAgentError.unavailable(status.label)
    }
    #if canImport(FoundationModels)
    if #available(macOS 26.0, *) {
      return try await runOnDevice(prompt: prompt, context: context)
    }
    #endif
    throw SiriAgentError.unavailable("Apple Intelligence requires macOS 26 or later.")
  }

  #if canImport(FoundationModels)
  @available(macOS 26.0, *)
  private static func runOnDevice(prompt: String, context: AgentContext) async throws -> AgentResult {
    let store = AgentPlanStore()
    let tools: [any Tool] = [
      ListFolderTool(context: context, store: store),
      SearchFilesTool(context: context, store: store),
      ReadTextFileTool(context: context, store: store),
      InspectSQLiteTool(context: context, store: store),
      PlanMoveOrRenameTool(context: context, store: store),
      PlanCopyTool(context: context, store: store),
      PlanCreateFolderTool(context: context, store: store),
      PlanTrashTool(context: context, store: store),
      SelectFilesTool(context: context, store: store),
    ]

    let instructions = """
      You are Folio's on-device file assistant running via Apple Intelligence.
      Always inspect the relevant folder or files with tools before planning changes.
      A request to rename, move, copy, organize, or trash files asks you to prepare a reviewable plan now.
      For every concrete change you propose, call the matching plan_* tool before you reply.
      These tools only add rows to a plan. Folio asks for confirmation separately before it writes anything.
      Never ask for permission to build a plan. Ask a clarifying question only when you cannot identify a required file or destination.
      Use select_files when the user wants to find or highlight specific files in the current pane.
      Paths may be relative to the current folder or absolute. Explain the resulting plan briefly.
      """

    let session = LanguageModelSession(
      model: .default,
      tools: tools,
      instructions: instructions
    )

    var contextLines = ["Current folder: \(context.folder.path)"]
    if !context.selection.isEmpty {
      let names = context.selection.prefix(20).map(\.lastPathComponent).joined(separator: ", ")
      let extra = context.selection.count > 20 ? " (+\(context.selection.count - 20) more)" : ""
      contextLines.append("Selected (\(context.selection.count)): \(names)\(extra)")
    }
    if let target = context.targetFolder, target != context.folder {
      contextLines.append("Other pane folder: \(target.path)")
    }

    let fullPrompt = """
      \(contextLines.joined(separator: "\n"))

      User request: \(prompt)
      """

    let response = try await session.respond(to: fullPrompt)
    let snapshot = await store.snapshot()
    return AgentResult(
      answer: response.content,
      plannedActions: snapshot.actions,
      highlightedURLs: snapshot.highlighted,
      toolLog: snapshot.log
    )
  }
  #endif
}

#if canImport(FoundationModels)
@available(macOS 26.0, *)
private func toolSchema(
  name: String,
  properties: [(name: String, description: String, isArray: Bool)]
) -> GenerationSchema {
  let props = properties.map { prop in
    let schema = prop.isArray
      ? DynamicGenerationSchema(arrayOf: DynamicGenerationSchema(type: String.self))
      : DynamicGenerationSchema(type: String.self)
    return DynamicGenerationSchema.Property(
      name: prop.name,
      description: prop.description,
      schema: schema
    )
  }
  return try! GenerationSchema(
    root: DynamicGenerationSchema(name: name, properties: props),
    dependencies: []
  )
}

@available(macOS 26.0, *)
private struct ListFolderTool: Tool {
  typealias Arguments = GeneratedContent
  let name = "list_folder"
  let description = "List files and subfolders in a directory with sizes and modified dates."
  let parameters = toolSchema(
    name: "ListFolderArguments",
    properties: [
      ("path", "Directory path, relative to current folder or absolute. Use '.' for current folder.", false)
    ]
  )
  let context: AgentContext
  let store: AgentPlanStore

  func call(arguments: GeneratedContent) async throws -> String {
    let path: String = try arguments.value(forProperty: "path")
    let url = SiriAgent.resolvePath(path, relativeTo: context.folder)
    let entries = try list(url, hidden: context.showHidden)
    await store.record("Listed \(url.lastPathComponent) (\(entries.count) items)")
    if entries.isEmpty { return "Folder is empty: \(url.path)" }

    let formatter = ByteCountFormatter()
    formatter.countStyle = .file
    let dateFormatter = ISO8601DateFormatter()
    dateFormatter.formatOptions = [.withFullDate]

    let lines = entries.prefix(80).map { entry -> String in
      let kind = entry.folder ? "DIR " : "FILE"
      let size = entry.folder ? "-" : formatter.string(fromByteCount: Int64(entry.size ?? 0))
      let date = entry.modified.map { dateFormatter.string(from: $0) } ?? "-"
      return "\(kind) | \(entry.url.lastPathComponent) | \(size) | \(date)"
    }
    let suffix = entries.count > 80 ? "\n... (\(entries.count - 80) more items omitted)" : ""
    return "Path: \(url.path)\n" + lines.joined(separator: "\n") + suffix
  }
}

@available(macOS 26.0, *)
private struct SearchFilesTool: Tool {
  typealias Arguments = GeneratedContent
  let name = "search_files"
  let description = "Recursively search for files or folders whose name contains a query string."
  let parameters = toolSchema(
    name: "SearchFilesArguments",
    properties: [
      ("query", "Case-insensitive filename substring to match.", false),
      ("path", "Root folder to search, relative or absolute. Use '.' for current folder.", false),
    ]
  )
  let context: AgentContext
  let store: AgentPlanStore

  func call(arguments: GeneratedContent) async throws -> String {
    let query: String = try arguments.value(forProperty: "query")
    let path: String = try arguments.value(forProperty: "path")
    let root = SiriAgent.resolvePath(path, relativeTo: context.folder)
    let matches = try FolderScan.search(query, in: root, hidden: context.showHidden)
    await store.record("Searched '\(query)' (\(matches.count) matches)")
    if matches.isEmpty { return "No matches for '\(query)' in \(root.path)." }
    let lines = matches.prefix(50).map { entry -> String in
      let rel = entry.url.path.replacingOccurrences(of: root.path + "/", with: "")
      return (entry.folder ? "[DIR] " : "") + rel
    }
    let suffix = matches.count > 50 ? "\n... (\(matches.count - 50) more matches omitted)" : ""
    return lines.joined(separator: "\n") + suffix
  }
}

@available(macOS 26.0, *)
private struct ReadTextFileTool: Tool {
  typealias Arguments = GeneratedContent
  let name = "read_text_file"
  let description = "Read the beginning of a plain text or source code file (up to 3 KB)."
  let parameters = toolSchema(
    name: "ReadTextFileArguments",
    properties: [
      ("path", "Path to the file, relative to current folder or absolute.", false)
    ]
  )
  let context: AgentContext
  let store: AgentPlanStore

  func call(arguments: GeneratedContent) async throws -> String {
    let path: String = try arguments.value(forProperty: "path")
    let url = SiriAgent.resolvePath(path, relativeTo: context.folder)
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    let data = try handle.read(upToCount: 3072) ?? Data()
    await store.record("Read \(url.lastPathComponent)")
    guard let text = String(data: data, encoding: .utf8) else {
      return "File is not UTF-8 text (\(data.count) bytes read)."
    }
    return text.isEmpty ? "(empty file)" : text
  }
}

@available(macOS 26.0, *)
private struct InspectSQLiteTool: Tool {
  typealias Arguments = GeneratedContent
  let name = "inspect_sqlite"
  let description = "Inspect a SQLite database file to view its tables, views, and row counts."
  let parameters = toolSchema(
    name: "InspectSQLiteArguments",
    properties: [
      ("path", "Path to the SQLite database file.", false)
    ]
  )
  let context: AgentContext
  let store: AgentPlanStore

  func call(arguments: GeneratedContent) async throws -> String {
    let path: String = try arguments.value(forProperty: "path")
    let url = SiriAgent.resolvePath(path, relativeTo: context.folder)
    guard SQLiteInspector.isSQLiteFile(at: url) else {
      return "\(url.lastPathComponent) is not a SQLite database."
    }
    let summary = try SQLiteInspector.inspect(url)
    await store.record("Inspected SQLite \(url.lastPathComponent)")
    let tableLines = summary.tables.prefix(40).map { table in
      let rows = table.rowCount.map { "\($0) rows" } ?? "unknown rows"
      return "- \(table.name) (\(rows))"
    }
    return """
      SQLite: \(url.lastPathComponent)
      Tables (\(summary.tables.count)):
      \(tableLines.joined(separator: "\n"))
      Views: \(summary.views.count), Indexes: \(summary.indexes.count)
      """
  }
}

@available(macOS 26.0, *)
private struct PlanMoveOrRenameTool: Tool {
  typealias Arguments = GeneratedContent
  let name = "plan_move"
  let description = "Stage a file or folder move or rename for user confirmation. Does not modify disk immediately."
  let parameters = toolSchema(
    name: "PlanMoveArguments",
    properties: [
      ("source", "Existing file or folder path (relative to current folder or absolute).", false),
      ("destination", "New full destination path including filename (relative to current folder or absolute).", false),
      ("reason", "Short reason for this move or rename.", false),
    ]
  )
  let context: AgentContext
  let store: AgentPlanStore

  func call(arguments: GeneratedContent) async throws -> String {
    let source: String = try arguments.value(forProperty: "source")
    let destination: String = try arguments.value(forProperty: "destination")
    let reason: String = try arguments.value(forProperty: "reason")
    let src = SiriAgent.resolvePath(source, relativeTo: context.folder)
    let dst = SiriAgent.resolvePath(destination, relativeTo: context.folder)
    guard FileManager.default.fileExists(atPath: src.path) else {
      return "Error: source does not exist at \(src.path)."
    }
    let action = AgentPlannedAction(kind: .move, source: src, destination: dst, reason: reason)
    await store.addAction(action)
    await store.record("Planned: \(action.summary)")
    return "Staged: \(action.summary)"
  }
}

@available(macOS 26.0, *)
private struct PlanCopyTool: Tool {
  typealias Arguments = GeneratedContent
  let name = "plan_copy"
  let description = "Stage copying a file or folder to a destination path for user confirmation."
  let parameters = toolSchema(
    name: "PlanCopyArguments",
    properties: [
      ("source", "Existing source path.", false),
      ("destination", "Destination path including filename.", false),
      ("reason", "Short reason for this copy.", false),
    ]
  )
  let context: AgentContext
  let store: AgentPlanStore

  func call(arguments: GeneratedContent) async throws -> String {
    let source: String = try arguments.value(forProperty: "source")
    let destination: String = try arguments.value(forProperty: "destination")
    let reason: String = try arguments.value(forProperty: "reason")
    let src = SiriAgent.resolvePath(source, relativeTo: context.folder)
    let dst = SiriAgent.resolvePath(destination, relativeTo: context.folder)
    guard FileManager.default.fileExists(atPath: src.path) else {
      return "Error: source does not exist at \(src.path)."
    }
    let action = AgentPlannedAction(kind: .copy, source: src, destination: dst, reason: reason)
    await store.addAction(action)
    await store.record("Planned: \(action.summary)")
    return "Staged: \(action.summary)"
  }
}

@available(macOS 26.0, *)
private struct PlanCreateFolderTool: Tool {
  typealias Arguments = GeneratedContent
  let name = "plan_create_folder"
  let description = "Stage creating a new folder for user confirmation."
  let parameters = toolSchema(
    name: "PlanCreateFolderArguments",
    properties: [
      ("path", "Path of the new folder to create.", false),
      ("reason", "Short reason for creating this folder.", false),
    ]
  )
  let context: AgentContext
  let store: AgentPlanStore

  func call(arguments: GeneratedContent) async throws -> String {
    let path: String = try arguments.value(forProperty: "path")
    let reason: String = try arguments.value(forProperty: "reason")
    let url = SiriAgent.resolvePath(path, relativeTo: context.folder)
    let action = AgentPlannedAction(kind: .createFolder, source: url, reason: reason)
    await store.addAction(action)
    await store.record("Planned: \(action.summary)")
    return "Staged: \(action.summary)"
  }
}

@available(macOS 26.0, *)
private struct PlanTrashTool: Tool {
  typealias Arguments = GeneratedContent
  let name = "plan_trash"
  let description = "Stage moving a file or folder to the Trash for user confirmation."
  let parameters = toolSchema(
    name: "PlanTrashArguments",
    properties: [
      ("path", "Path of the item to move to Trash.", false),
      ("reason", "Short reason for trashing this item.", false),
    ]
  )
  let context: AgentContext
  let store: AgentPlanStore

  func call(arguments: GeneratedContent) async throws -> String {
    let path: String = try arguments.value(forProperty: "path")
    let reason: String = try arguments.value(forProperty: "reason")
    let url = SiriAgent.resolvePath(path, relativeTo: context.folder)
    guard FileManager.default.fileExists(atPath: url.path) else {
      return "Error: item does not exist at \(url.path)."
    }
    let action = AgentPlannedAction(kind: .trash, source: url, reason: reason)
    await store.addAction(action)
    await store.record("Planned: \(action.summary)")
    return "Staged: \(action.summary)"
  }
}

@available(macOS 26.0, *)
private struct SelectFilesTool: Tool {
  typealias Arguments = GeneratedContent
  let name = "select_files"
  let description = "Mark one or more files to highlight and select in Folio's active pane."
  let parameters = toolSchema(
    name: "SelectFilesArguments",
    properties: [
      ("paths", "List of file paths to select in Folio.", true)
    ]
  )
  let context: AgentContext
  let store: AgentPlanStore

  func call(arguments: GeneratedContent) async throws -> String {
    let paths: [String] = try arguments.value(forProperty: "paths")
    let urls = paths
      .map { SiriAgent.resolvePath($0, relativeTo: context.folder) }
      .filter { FileManager.default.fileExists(atPath: $0.path) }
    await store.highlight(urls)
    await store.record("Highlighted \(urls.count) item(s)")
    return "Highlighted \(urls.count) existing item(s)."
  }
}
#endif
