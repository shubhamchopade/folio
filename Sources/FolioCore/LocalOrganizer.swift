import Foundation
import UniformTypeIdentifiers

public enum LocalOrganizer: String, CaseIterable, Identifiable, Sendable {
  case organize = "Group Loose Files by Type"
  case screenshots = "Rename Screenshots"
  case receipts = "Group Receipts by Month"

  public var id: Self { self }

  public func plan(in context: AgentContext) throws -> AgentResult {
    let folder = context.folder.standardizedFileURL
    let allowed = Set(context.selection.map { $0.standardizedFileURL.path })
    let entries = try list(folder, hidden: context.showHidden).filter {
      !$0.folder && !$0.offline && (allowed.isEmpty || allowed.contains($0.url.standardizedFileURL.path))
    }
    var folders: [URL: AgentPlannedAction] = [:]
    var changes: [AgentPlannedAction] = []
    var proposed = Set<String>()
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.dateFormat = self == .receipts ? "yyyy-MM" : "yyyy-MM-dd HH.mm.ss"

    for entry in entries {
      try Task.checkCancellation()
      let url = entry.url
      let values = try url.resourceValues(forKeys: [.contentTypeKey, .isRegularFileKey, .creationDateKey])
      guard values.isRegularFile == true else { continue }
      let type = values.contentType
      let name = url.lastPathComponent.lowercased()
      let group: URL
      let newName: String
      switch self {
      case .organize:
        group = folder.appending(path: category(type), directoryHint: .isDirectory)
        newName = url.lastPathComponent
      case .screenshots:
        guard type?.conforms(to: .image) == true,
          ["screenshot", "screen shot", "cleanshot", "screen capture"].contains(where: { name.hasPrefix($0) }),
          let date = values.creationDate ?? entry.modified else { continue }
        group = folder
        newName = "Screenshot " + formatter.string(from: date) + (url.pathExtension.isEmpty ? "" : "." + url.pathExtension)
      case .receipts:
        guard type?.conforms(to: .content) == true,
          (!allowed.isEmpty || ["receipt", "invoice"].contains(where: { name.contains($0) })),
          let date = entry.modified ?? values.creationDate else { continue }
        group = folder.appending(path: formatter.string(from: date), directoryHint: .isDirectory)
        newName = url.lastPathComponent
      }
      if group != folder {
        if let evidence = try FileEvidence.existing(group), !evidence.directory { continue }
        if try FileEvidence.existing(group) == nil {
          folders[group] = AgentPlannedAction(kind: .createFolder, source: group)
        }
      }
      var target = group.appendingPathComponent(newName)
      guard target.path != url.path else { continue }
      let stem = target.deletingPathExtension().lastPathComponent
      let ext = target.pathExtension
      var suffix = 2
      while proposed.contains(target.path.lowercased()) || FileManager.default.fileExists(atPath: target.path) {
        target = group.appendingPathComponent(stem + " \(suffix)" + (ext.isEmpty ? "" : "." + ext))
        suffix += 1
      }
      proposed.insert(target.path.lowercased())
      changes.append(AgentPlannedAction(kind: .move, source: url, destination: target))
    }
    let actions = folders.values.sorted { $0.source.path < $1.source.path } + changes
    let explanation: String
    if actions.isEmpty {
      explanation = "No matching files need changes in this folder."
    } else if self == .receipts {
      explanation = "Grouped \(changes.count) receipt files by their modification month. Review the destinations before applying."
    } else {
      explanation = "Prepared changes for \(changes.count) files. Review the destinations before applying."
    }
    return AgentResult(answer: explanation, plannedActions: actions)
  }

  private func category(_ type: UTType?) -> String {
    guard let type else { return "Other Files" }
    if type.conforms(to: .image) { return "Images" }
    if type.conforms(to: .movie) { return "Videos" }
    if type.conforms(to: .audio) { return "Audio" }
    if type.conforms(to: .archive) { return "Archives" }
    if type.conforms(to: .sourceCode) { return "Code" }
    if type.conforms(to: .content) { return "Documents" }
    return "Other Files"
  }
}
