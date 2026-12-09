import FolioCore
import SwiftUI
import UniformTypeIdentifiers

struct FileInformation: View {
  let urls: [URL]
  let changed: () -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var tags = ""
  @State private var mode = TagOperation.replace
  @State private var error: String?

  private enum TagOperation: String, CaseIterable, Identifiable {
    case replace = "Replace", add = "Add", remove = "Remove"
    var id: Self { self }
  }

  var body: some View {
    let url = urls.first
    let values = try? url?.resourceValues(forKeys: [
      .contentTypeKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey,
      .isDirectoryKey, .isWritableKey, .isSymbolicLinkKey, .volumeNameKey,
    ])
    VStack(alignment: .leading, spacing: 12) {
      Text(urls.count == 1 ? url?.lastPathComponent ?? "" : "\(urls.count) Items")
        .font(.headline).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
        .help(urls.count == 1 ? url?.path ?? "" : "")
      if urls.count == 1, let url, let values {
        VStack(alignment: .leading, spacing: 6) {
          PreviewFact(label: "Where", value: url.deletingLastPathComponent().path)
          PreviewFact(label: "Kind", value: values.contentType?.localizedDescription ?? "File")
          if values.isDirectory != true, let size = values.fileSize {
            PreviewFact(label: "Size", value: ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
          }
          if let date = values.creationDate { PreviewFact(label: "Created", value: date.formatted()) }
          if let date = values.contentModificationDate { PreviewFact(label: "Modified", value: date.formatted()) }
          if let volume = values.volumeName { PreviewFact(label: "Volume", value: volume) }
          PreviewFact(label: "Access", value: values.isWritable == true ? "Read & Write" : "Read Only")
          if values.isSymbolicLink == true {
            PreviewFact(label: "Link Target", value: url.resolvingSymlinksInPath().path)
          }
        }.textSelection(.enabled)
      }
      Divider()
      Text("Finder Tags").font(.headline)
      if urls.count > 1 {
        Picker("Action", selection: $mode) {
          ForEach(TagOperation.allCases) { Text($0.rawValue).tag($0) }
        }.pickerStyle(.segmented)
      }
      TextField("Comma-separated tags", text: $tags)
      if let error { Text(error).foregroundStyle(.red).font(.callout).textSelection(.enabled) }
      HStack {
        Spacer()
        Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Save Tags", action: save).keyboardShortcut(.defaultAction)
          .disabled(urls.isEmpty || (mode != .replace && tagNames.isEmpty))
      }
    }
    .padding(16)
    .frame(width: 420)
    .onAppear {
      if urls.count == 1, let url {
        do { tags = try (url.resourceValues(forKeys: [.tagNamesKey]).tagNames ?? []).joined(separator: ", ") }
        catch { self.error = error.localizedDescription }
      }
      if urls.count > 1 { mode = .add }
    }
  }

  private var tagNames: [String] {
    tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
  }

  private func save() {
    var failures: [String] = []
    for url in urls {
      do {
        let values = try url.resourceValues(forKeys: [.tagNamesKey])
        let existing = values.tagNames ?? []
        let updated: [String]
        switch mode {
        case .replace: updated = tagNames
        case .add: updated = existing + tagNames
        case .remove:
          let removed = Set(tagNames.map { $0.lowercased() })
          updated = existing.filter { !removed.contains($0.lowercased()) }
        }
        var seen = Set<String>()
        try (url as NSURL).setResourceValue(
          updated.filter { seen.insert($0.lowercased()).inserted }, forKey: .tagNamesKey)
      } catch {
        failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
      }
    }
    changed()
    if failures.isEmpty { dismiss() }
    else { error = failures.joined(separator: "\n") }
  }
}
