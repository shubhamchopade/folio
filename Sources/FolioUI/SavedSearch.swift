import FolioCore
import SwiftUI
import UniformTypeIdentifiers

struct SavedSearch: Codable, Identifiable, Equatable {
  enum Scope: String, CaseIterable, Codable, Identifiable {
    case folder = "This Folder", subfolders = "Folder and Subfolders", mac = "Indexed Mac"
    var id: Self { self }
  }

  enum Kind: String, CaseIterable, Codable, Identifiable {
    case any = "Any Kind", folder = "Folder", document = "Document", image = "Image", media = "Audio or Video"
    var id: Self { self }

    var types: [UTType] {
      switch self {
      case .any: []
      case .folder: [.folder]
      case .document: [.content]
      case .image: [.image]
      case .media: [.audio, .movie]
      }
    }
  }

  enum DateRange: String, CaseIterable, Codable, Identifiable {
    case any = "Any Date", day = "Past Day", week = "Past Week", month = "Past Month"
    var id: Self { self }

    var days: Int? {
      switch self {
      case .any: nil
      case .day: 1
      case .week: 7
      case .month: 30
      }
    }
  }

  var id = UUID()
  var folder: URL
  var title = ""
  var filename = ""
  var contents = ""
  var tag = ""
  var kind = Kind.any
  var modified = DateRange.any
  var scope: Scope?
  var minimumMB: Double?
  var maximumMB: Double?

  var effectiveScope: Scope { scope ?? .subfolders }
  var traversable: Bool { effectiveScope != .mac && contents.isEmpty }

  private var sizeLimits: (minimum: Double?, maximum: Double?) {
    (minimumMB.map { $0 * 1_000_000 }, maximumMB.map { $0 * 1_000_000 })
  }

  private var cutoff: Date? {
    modified.days.map { Calendar.current.date(byAdding: .day, value: -$0, to: .now) ?? .now }
  }

  func matches(_ url: URL, _ values: URLResourceValues) -> Bool {
    if !filename.isEmpty && !url.lastPathComponent.localizedStandardContains(filename) { return false }
    if !tag.isEmpty && values.tagNames?.contains(where: { $0.localizedCaseInsensitiveCompare(tag) == .orderedSame }) != true {
      return false
    }
    if !kind.types.isEmpty {
      guard let type = values.contentType, kind.types.contains(where: { type.conforms(to: $0) }) else { return false }
      if kind == .document && [UTType.image, .audio, .movie].contains(where: { type.conforms(to: $0) }) {
        return false
      }
    }
    if let cutoff, (values.contentModificationDate ?? .distantPast) < cutoff { return false }
    let limits = sizeLimits
    if limits.minimum != nil || limits.maximum != nil {
      guard values.isRegularFile == true, let size = values.fileSize else { return false }
      if let minimum = limits.minimum, Double(size) < minimum { return false }
      if let maximum = limits.maximum, Double(size) > maximum { return false }
    }
    return true
  }

  var predicate: NSPredicate {
    var filters = [NSPredicate(format: "%K LIKE %@", NSMetadataItemFSNameKey, "*")]
    if !filename.isEmpty {
      filters.append(NSPredicate(format: "%K CONTAINS[cd] %@", NSMetadataItemFSNameKey, filename))
    }
    if !contents.isEmpty {
      filters.append(NSPredicate(format: "%K CONTAINS[cd] %@", NSMetadataItemTextContentKey, contents))
    }
    if !tag.isEmpty {
      filters.append(NSPredicate(format: "ANY %K ==[cd] %@", "kMDItemUserTags", tag))
    }
    if !kind.types.isEmpty {
      filters.append(NSCompoundPredicate(orPredicateWithSubpredicates: kind.types.map { type in
        NSPredicate(format: "ANY %K == %@", NSMetadataItemContentTypeTreeKey, type.identifier)
      }))
      if kind == .document {
        for type in [UTType.image, .audio, .movie] {
          filters.append(NSCompoundPredicate(notPredicateWithSubpredicate:
            NSPredicate(format: "ANY %K == %@", NSMetadataItemContentTypeTreeKey, type.identifier)))
        }
      }
    }
    if let cutoff {
      filters.append(NSPredicate(format: "%K >= %@", NSMetadataItemFSContentChangeDateKey, cutoff as NSDate))
    }
    let limits = sizeLimits
    if let minimum = limits.minimum {
      filters.append(NSPredicate(format: "%K >= %@", NSMetadataItemFSSizeKey, NSNumber(value: minimum)))
    }
    if let maximum = limits.maximum {
      filters.append(NSPredicate(format: "%K <= %@", NSMetadataItemFSSizeKey, NSNumber(value: maximum)))
    }
    return NSCompoundPredicate(andPredicateWithSubpredicates: filters)
  }
}

struct SavedSearchEditor: View {
  @Environment(\.dismiss) private var dismiss
  @State var search: SavedSearch
  let save: (SavedSearch) -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Saved Search").font(.headline)
      Form {
        TextField("Name", text: $search.title)
        Picker("Scope", selection: Binding(get: { search.effectiveScope }, set: { search.scope = $0 })) {
          ForEach(SavedSearch.Scope.allCases) { Text($0.rawValue).tag($0) }
        }
        if search.effectiveScope != .mac {
          LabeledContent("Look in") {
            Button(search.folder.lastPathComponent.isEmpty ? "/" : search.folder.lastPathComponent) {
              let panel = NSOpenPanel()
              panel.canChooseDirectories = true
              panel.canChooseFiles = false
              panel.directoryURL = search.folder
              if panel.runModal() == .OK, let url = panel.url { search.folder = url }
            }.help(search.folder.path)
          }
        }
        TextField("Filename contains", text: $search.filename)
        TextField("Spotlight content contains", text: $search.contents)
        TextField("Finder tag", text: $search.tag)
        Picker("Kind", selection: $search.kind) {
          ForEach(SavedSearch.Kind.allCases) { Text($0.rawValue).tag($0) }
        }
        LabeledContent("File size (MB)") {
          HStack {
            TextField("Min", value: $search.minimumMB, format: .number).accessibilityLabel("Minimum size in MB")
            Text("to").foregroundStyle(.secondary)
            TextField("Max", value: $search.maximumMB, format: .number).accessibilityLabel("Maximum size in MB")
          }
        }
        Picker("Modified", selection: $search.modified) {
          ForEach(SavedSearch.DateRange.allCases) { Text($0.rawValue).tag($0) }
        }
      }
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Save") {
          search.title = search.title.trimmingCharacters(in: .whitespacesAndNewlines)
          save(search)
          dismiss()
        }.keyboardShortcut(.defaultAction)
          .disabled(search.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || (search.minimumMB ?? 0) < 0 || (search.maximumMB ?? 0) < 0
            || (search.minimumMB ?? 0) > (search.maximumMB ?? .greatestFiniteMagnitude))
      }
    }.padding(16).frame(width: 440)
  }
}

@MainActor @Observable
final class LiveSavedSearch {
  private var query: NSMetadataQuery?
  var urls: [URL] = []
  var loading = false
  var error: String?
  var capped = false

  func start(_ search: SavedSearch, hidden: Bool) async {
    stop()
    urls = []
    error = nil
    capped = false
    loading = true
    guard search.effectiveScope == .mac || (try? search.folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
      error = "The search folder is unavailable."
      loading = false
      return
    }
    let query = NSMetadataQuery()
    query.searchScopes = search.effectiveScope == .mac ? [NSMetadataQueryLocalComputerScope] : [search.folder]
    query.predicate = search.predicate
    query.sortDescriptors = [NSSortDescriptor(key: NSMetadataItemFSNameKey, ascending: true)]
    self.query = query
    let center = NotificationCenter.default
    let (changes, events) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let observations = [Notification.Name.NSMetadataQueryDidFinishGathering, .NSMetadataQueryDidUpdate, .NSMetadataQueryGatheringProgress].map {
      center.addObserver(forName: $0, object: query, queue: nil) { _ in events.yield() }
    }
    defer {
      observations.forEach(center.removeObserver)
      events.finish()
      if self.query === query { stop() }
    }
    guard query.start() else {
      error = "Spotlight couldn’t start this search."
      loading = false
      return
    }
    for await _ in changes {
      guard !Task.isCancelled, self.query === query else { break }
      query.disableUpdates()
      let limit = 2000
      capped = false
      let root = search.folder.resolvingSymlinksInPath().standardizedFileURL.path
      var matches: [URL] = []
      for index in 0..<query.resultCount {
        guard let path = (query.result(at: index) as? NSMetadataItem)?.value(forAttribute: NSMetadataItemPathKey) as? String,
          path != root || search.effectiveScope == .mac else { continue }
        let url = URL(fileURLWithPath: path)
        if search.effectiveScope != .mac {
          guard path.hasPrefix(root == "/" ? "/" : root + "/") else { continue }
          if search.effectiveScope == .folder, url.deletingLastPathComponent().path != root { continue }
        }
        if !hidden {
          let scopedPath = search.effectiveScope == .mac ? path[...] : path.dropFirst(root.count)
          if scopedPath.split(separator: "/").contains(where: { $0.hasPrefix(".") }) { continue }
          if (try? url.resourceValues(forKeys: [.isHiddenKey]).isHidden) == true { continue }
        }
        if matches.count == limit { capped = true; break }
        matches.append(url)
      }
      urls = matches
      query.enableUpdates()
      loading = query.isGathering
    }
  }

  private func stop() {
    query?.stop()
    query = nil
  }
}

struct SavedSearchResults: View {
  let search: SavedSearch
  let showHidden: Bool
  @Binding var selection: Set<URL>
  let edit: () -> Void
  let open: (URL) -> Void
  let commands: (Set<URL>) -> [PaletteItem]
  @State private var model = LiveSavedSearch()
  @State private var dateWindow = 0
  @State private var scan: FolderScan.MetadataReport?
  @State private var scanError: String?
  @State private var scanning = false
  @State private var refresh = 0

  private var resultURLs: [URL] {
    let urls = scan?.urls ?? model.urls
    return urls.sorted {
      let nameOrder = $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent)
      return nameOrder == .orderedSame ? $0.path < $1.path : nameOrder == .orderedAscending
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        VStack(alignment: .leading, spacing: 3) {
          Text(search.title).font(.headline)
          Text(search.effectiveScope == .mac ? "Indexed Mac" : previewPath(search.folder)).font(.caption).foregroundStyle(.secondary)
            .lineLimit(1).truncationMode(.middle)
        }
        Spacer()
        if scanning || model.loading {
          ProgressView().controlSize(.small).accessibilityLabel("Searching")
        } else {
          Text((scan?.capped ?? model.capped) ? "First \(resultURLs.count) matches" : previewItemCount(resultURLs.count))
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        Button {
          refresh += 1
        } label: { Label("Refresh", systemImage: "arrow.clockwise").labelStyle(.iconOnly) }
        Button("Edit Search", action: edit)
      }.padding(10)
      Divider()
      if let error = scanError ?? (search.traversable ? nil : model.error), resultURLs.isEmpty {
        ContentUnavailableView("Search Unavailable", systemImage: "magnifyingglass", description: Text(error))
      } else if resultURLs.isEmpty && (scanning || model.loading) {
        ProgressView("Searching…").controlSize(.small).frame(maxHeight: .infinity)
      } else if resultURLs.isEmpty {
        ContentUnavailableView(search.traversable ? "No Matches" : "No Indexed Matches", systemImage: "magnifyingglass",
          description: Text(search.traversable ? "Try broadening the search criteria." : "This search uses the Spotlight index."))
      } else {
        List(resultURLs, id: \.self, selection: $selection) { url in
          HStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
              .resizable().frame(width: 18, height: 18).accessibilityHidden(true)
            VStack(alignment: .leading) {
              Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle).help(url.path)
              Text(previewPath(url.deletingLastPathComponent())).font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
            }
          }.tag(url)
        }.listStyle(.plain)
          .contextMenu(forSelectionType: URL.self) { urls in
            ForEach(commands(urls)) { Button($0.title, action: $0.action) }
          } primaryAction: { urls in
            if let url = urls.first { open(url) }
          }
      }
      if let skipped = scan?.skipped, skipped > 0 {
        Divider()
        Text("\(skipped.formatted()) locations could not be searched").font(.caption)
          .foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(8)
      }
    }
    .task(id: [search.id.uuidString, String(describing: search), String(showHidden), String(dateWindow), String(refresh)]) {
      await model.start(search, hidden: showHidden)
    }
    .task(id: search.modified) {
      guard search.modified != .any else { return }
      while !Task.isCancelled {
        guard (try? await Task.sleep(for: .seconds(300))) != nil else { return }
        dateWindow += 1
      }
    }
    .onChange(of: resultURLs) { _, urls in selection.formIntersection(urls) }
    .task(id: [refresh, dateWindow]) {
      scan = nil
      scanError = nil
      scanning = false
      guard search.traversable else { return }
      while !Task.isCancelled {
        scanning = scan == nil
        let query = search
        let includeHidden = showHidden
        let worker = Task.detached {
          try FolderScan.metadata(in: query.folder, recursive: query.effectiveScope == .subfolders,
            hidden: includeHidden, limit: 2000, matching: query.matches)
        }
        do {
          let report = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
          try Task.checkCancellation()
          scan = report
          scanError = nil
        } catch {
          guard !Task.isCancelled else { return }
          scanError = error.localizedDescription
        }
        scanning = false
        guard (try? await Task.sleep(for: .seconds(15))) != nil else { return }
      }
    }
    .onChange(of: search) { refresh += 1 }
    .onChange(of: showHidden) { refresh += 1 }

  }
}
