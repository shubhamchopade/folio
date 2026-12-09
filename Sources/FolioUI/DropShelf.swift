import FolioCore
import SwiftUI

struct ShelfReference: Codable, Identifiable, Equatable {
  let id: UUID
  let added: Date
  let path: URL
  let bookmark: Data
  let evidence: FileEvidence
  init(_ url: URL) throws {
    id = UUID()
    added = Date()
    path = url
    evidence = try FileEvidence(url)
    bookmark = try url.bookmarkData(
      options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
  }
  func resolve() throws -> URL {
    var stale = false
    let url =
      (try? URL(
        resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting],
        relativeTo: nil, bookmarkDataIsStale: &stale)) ?? path
    let now = try FileEvidence(url)
    guard now.sameObject(as: evidence) else {
      throw CocoaError(
        .fileReadUnknown,
        userInfo: [
          NSLocalizedDescriptionKey: "Review the replacement at " + url.path + " using Locate."
        ])
    }
    return url
  }
}

struct DropShelf: View {
  @Binding var entries: [ShelfReference]
  let perform: ([URL], String) -> Void
  let failure: (String) -> Void
  @Binding var selected: Set<UUID>
  let activate: () -> Void
  let fileCommands: (Set<URL>) -> [PaletteItem]

  private var subset: [ShelfReference] {
    let valid = selected.intersection(entries.map(\.id))
    return valid.isEmpty ? entries : entries.filter { valid.contains($0.id) }
  }
  private func locate(_ entry: ShelfReference) {
    let panel = NSOpenPanel()
    panel.message = "Choose the item to stage in place of " + entry.path.path
    panel.canChooseDirectories = true
    guard panel.runModal() == .OK, let url = panel.url, let i = entries.firstIndex(of: entry) else {
      return
    }
    do { entries[i] = try ShelfReference(url) } catch { failure(error.localizedDescription) }
  }
  var body: some View {
    VStack(alignment: .leading) {
      HStack {
        Text("Drop Stack · \(entries.count)").font(.headline)
        Spacer()
        let available = subset.compactMap { try? $0.resolve() }
        if !available.isEmpty { ShareLink(items: available) }
        ShelfDrag(urls: available).fixedSize()
        ForEach(["Copy Here", "Move Here", "Compress Here"], id: \.self) { title in
          Button(title) {
            do { perform(try subset.map { try $0.resolve() }, title) } catch {
              failure(error.localizedDescription)
            }
          }.disabled(entries.isEmpty)
        }
      }
      List(selection: $selected) {
        ForEach(entries) { entry in
          let resolved = try? entry.resolve()
          HStack {
            Image(systemName: resolved == nil ? "exclamationmark.triangle" : "doc")
            Text((resolved ?? entry.path).path).lineLimit(1).truncationMode(.middle)
            Spacer()
            if let resolved {
              Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([resolved]) }
            } else {
              Button("Locate…") { locate(entry) }
            }
            Menu("Edit") {
              Button("Move Up") {
                if let i = entries.firstIndex(of: entry), i > 0 { entries.swapAt(i, i - 1) }
              }
              Button("Move Down") {
                if let i = entries.firstIndex(of: entry), i + 1 < entries.count {
                  entries.swapAt(i, i + 1)
                }
              }
              Button("Remove") { entries.removeAll { $0.id == entry.id } }
            }.fixedSize()
          }.tag(entry.id)
            .itemProvider { resolved.map { NSItemProvider(object: $0 as NSURL) } }
        }
      }
      .contextMenu(forSelectionType: UUID.self) { ids in
        let urls = Set(entries.filter { ids.contains($0.id) }.compactMap { try? $0.resolve() })
        ForEach(fileCommands(urls)) { Button($0.title, action: $0.action) }
      }
      .onChange(of: selected) { activate() }
      .frame(minHeight: 68, idealHeight: 100, maxHeight: 130)
    }.padding(8)
  }
}
