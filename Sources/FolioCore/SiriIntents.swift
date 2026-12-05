import Foundation
#if canImport(AppIntents)
import AppIntents

public struct AskFolioIntent: AppIntent {
  public static let title: LocalizedStringResource = "Ask Folio"
  public static let description = IntentDescription(
    "Ask Folio's on-device Apple Intelligence assistant about a folder or plan file organization."
  )
  public static let openAppWhenRun: Bool = false

  @Parameter(title: "Request", description: "What you want Folio to inspect or organize.")
  public var prompt: String

  @Parameter(title: "Folder Path", description: "Optional folder path. Defaults to your home folder.")
  public var folderPath: String?

  public init() {}

  public init(prompt: String, folderPath: String? = nil) {
    self.prompt = prompt
    self.folderPath = folderPath
  }

  public func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
    let base = FileManager.default.homeDirectoryForCurrentUser
    let folder = folderPath.map { SiriAgent.resolvePath($0, relativeTo: base) } ?? base
    let result = try await SiriAgent.run(
      prompt: prompt,
      context: AgentContext(folder: folder)
    )
    var output = result.answer
    if !result.plannedActions.isEmpty {
      let planLines = result.plannedActions.map { "• \($0.summary)" }.joined(separator: "\n")
      output += "\n\nPlanned changes (\(result.plannedActions.count)):\n\(planLines)"
    }
    return .result(value: output, dialog: IntentDialog(stringLiteral: output))
  }
}

public struct SearchFolderIntent: AppIntent {
  public static let title: LocalizedStringResource = "Search Folder in Folio"
  public static let description = IntentDescription(
    "Recursively search for files by name inside a folder."
  )
  public static let openAppWhenRun: Bool = false

  @Parameter(title: "Query", description: "Filename substring to search for.")
  public var query: String

  @Parameter(title: "Folder Path", description: "Folder to search. Defaults to your home folder.")
  public var folderPath: String?

  public init() {}

  public init(query: String, folderPath: String? = nil) {
    self.query = query
    self.folderPath = folderPath
  }

  public func perform() async throws -> some IntentResult & ReturnsValue<[String]> & ProvidesDialog {
    let base = FileManager.default.homeDirectoryForCurrentUser
    let folder = folderPath.map { SiriAgent.resolvePath($0, relativeTo: base) } ?? base
    let matches = try FolderScan.search(query, in: folder, hidden: false)
    let paths = matches.prefix(50).map(\.url.path)
    let summary = paths.isEmpty
      ? "No files matching '\(query)' in \(folder.lastPathComponent)."
      : "Found \(matches.count) item(s) matching '\(query)' in \(folder.lastPathComponent)."
    return .result(value: Array(paths), dialog: IntentDialog(stringLiteral: summary))
  }
}

public struct FolioAppShortcuts: AppShortcutsProvider {
  public static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: AskFolioIntent(),
      phrases: [
        "Ask \(.applicationName)",
        "Organize files with \(.applicationName)",
      ],
      shortTitle: "Ask Folio",
      systemImageName: "sparkles"
    )
    AppShortcut(
      intent: SearchFolderIntent(),
      phrases: [
        "Search files in \(.applicationName)",
      ],
      shortTitle: "Search Folder",
      systemImageName: "magnifyingglass"
    )
  }
}
#endif
