import FolioCore
import SwiftUI

struct ArchiveBrowser: View {
  let url: URL
  let members: [Archive.Member]
  let evidence: FileEvidence
  var extract: ((TransferItem) -> Void)?
  @State private var folder: [String] = []
  @State private var selection: Set<RowID> = []
  @State private var preview: Archive.Member?

  private enum RowID: Hashable {
    case folder(String)
    case member(Int)
  }

  private struct Row: Identifiable {
    let id: RowID
    let name: String
    var member: Archive.Member?
  }

  private var children: [Row] {
    var folders = Set<String>()
    var files: [Row] = []
    for member in members where member.path.starts(with: folder) && member.path.count > folder.count {
      if member.folder || member.path.count > folder.count + 1 {
        folders.insert(member.path[folder.count])
      } else {
        files.append(Row(id: .member(member.id), name: member.name, member: member))
      }
    }
    return folders.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
      .map { Row(id: .folder($0), name: $0) } + files.sorted {
        $0.name.localizedStandardCompare($1.name) == .orderedAscending
      }
  }

  private var extractable: [Archive.Member] { members.filter { $0.folder || $0.extractable } }

  private func selectedMembers(_ ids: Set<RowID>) -> [Archive.Member] {
    let selectedFolders = ids.compactMap { id -> [String]? in
      if case .folder(let name) = id { return folder + [name] }
      return nil
    }
    return extractable.filter { member in
      ids.contains(.member(member.id)) || selectedFolders.contains { member.path.starts(with: $0) }
    }
  }

  var body: some View {
    let items = children
    let picked = selectedMembers(selection)
    let skipped = members.count - extractable.count
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Button {
          folder.removeLast()
          selection = []
        } label: {
          Label("Parent Folder", systemImage: "arrow.up").labelStyle(.iconOnly)
        }.disabled(folder.isEmpty)
        Text(folder.isEmpty ? "Archive Contents" : folder.joined(separator: "/"))
          .font(.headline).lineLimit(1).truncationMode(.head).layoutPriority(1)
          .accessibilityAddTraits(.isHeader)
        Spacer(minLength: 0)
        Menu("Extract") {
          Button("Extract Selection…") { chooseDestination(picked, asFolder: picked.count != 1 || picked.first?.folder == true || containsFolder(selection)) }
            .disabled(picked.isEmpty)
          Button("Extract All…") { chooseDestination(extractable, asFolder: true) }
            .disabled(extractable.isEmpty)
        }.menuStyle(.borderlessButton).fixedSize().disabled(extractable.isEmpty)
      }.padding(10)
      Divider()
      if items.isEmpty {
        ContentUnavailableView("Empty Folder", systemImage: "folder")
      } else {
        List(items, selection: $selection) { row in
          HStack(spacing: 8) {
            Label(row.name, systemImage: row.member.map { $0.extractable ? "doc" : "link" } ?? "folder")
              .lineLimit(1).truncationMode(.middle).help(row.name)
            Spacer()
            if let member = row.member, member.extractable {
              Text(ByteCountFormatter.string(fromByteCount: member.size, countStyle: .file))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            } else if row.member == nil {
              Button { open(row.id) } label: {
                Label("Open Folder", systemImage: "chevron.right").labelStyle(.iconOnly)
              }.buttonStyle(.borderless)
            }
          }.tag(row.id)
        }.listStyle(.plain)
          .contextMenu(forSelectionType: RowID.self) { ids in
            if ids.count == 1, let id = ids.first {
              Button(items.first(where: { $0.id == id })?.member == nil ? "Open Folder" : "Preview") { open(id) }
                .disabled(items.first(where: { $0.id == id })?.member?.extractable == false)
            }
            let selected = selectedMembers(ids)
            Button("Extract Selection…") {
              chooseDestination(selected, asFolder: selected.count != 1 || containsFolder(ids))
            }.disabled(selected.isEmpty)
          } primaryAction: { ids in
            if ids.count == 1, let id = ids.first { open(id) }
          }
      }
      if skipped > 0 {
        Divider()
        Text("\(skipped.formatted()) entries cannot be extracted")
          .font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(8)
      }
    }.sheet(item: $preview) { ArchiveMemberPreview(archive: url, member: $0, evidence: evidence) }
  }

  private func open(_ id: RowID) {
    switch id {
    case .folder(let name):
      folder.append(name)
      selection = []
    case .member(let id):
      preview = members.first { $0.id == id && $0.extractable }
    }
  }

  private func chooseDestination(_ selected: [Archive.Member], asFolder: Bool) {
    guard let first = selected.first else { return }
    let panel = NSOpenPanel()
    panel.title = asFolder ? "Extract Archive Contents" : "Extract \(first.name)"
    panel.message = asFolder ? "Folio will create a folder in the selected destination." : nil
    panel.prompt = "Choose Destination"
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.canCreateDirectories = true
    panel.directoryURL = url.deletingLastPathComponent()
    guard panel.runModal() == .OK, let destination = panel.url else { return }
    let item = asFolder ? TransferItem(extracting: selected, from: url, to: destination, evidence: evidence)
      : TransferItem(extracting: first, from: url, to: destination, evidence: evidence)
    if let extract { extract(item) }
    else { TransferQueue.shared.submit("Extract from Archive", [item]) }
  }

  private func containsFolder(_ ids: Set<RowID>) -> Bool {
    ids.contains { id in if case .folder = id { true } else { false } }
  }
}

private struct ArchiveMemberPreview: View {
  let archive: URL
  let member: Archive.Member
  let evidence: FileEvidence
  @Environment(\.dismiss) private var dismiss
  @State private var file: URL?
  @State private var failure: String?

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Label(member.name, systemImage: "doc").font(.headline).lineLimit(1).truncationMode(.middle)
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
      }.padding(12)
      Divider()
      Group {
        if let file { EmbeddedQuickLook(url: file) }
        else if let failure {
          ContentUnavailableView("Preview Unavailable", systemImage: "doc.questionmark", description: Text(failure))
        } else { ProgressView("Preparing preview…") }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }.frame(minWidth: 460, idealWidth: 640, minHeight: 320, idealHeight: 440)
      .task {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("folio-preview-" + UUID().uuidString)
        do {
          try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700])
          defer { try? FileManager.default.removeItem(at: folder) }
          let output = folder.appendingPathComponent(member.name)
          try await Archive.preview(member, from: archive, at: output, evidence: evidence)
          try Task.checkCancellation()
          file = output
          // Keep the member alive for Quick Look until the sheet task is cancelled.
          while !Task.isCancelled { try await Task.sleep(for: .seconds(3600)) }
        } catch {
          if !Task.isCancelled { failure = error.localizedDescription }
        }
      }
  }
}
