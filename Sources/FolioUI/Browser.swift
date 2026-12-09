import FolioCore
import QuickLook
import SwiftUI

@MainActor @Observable
private final class FileClipboard {
  static let shared = FileClipboard()
  var cutItems: Set<URL> = []
  var changeCount: Int?
}

@MainActor @Observable
private final class Pane: Identifiable {
  let id = UUID()
  var folder = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
  var back: [URL] = []
  var forward: [URL] = []
  var rows: [Entry] = []
  var gitBadges: [String: String] = [:]
  var dropMessage: String?
  var selection: Set<URL> = []
  @ObservationIgnored var scrollOffset: Double = 0
  var editing: URL?
  var filtering = false
  var query = ""
  var recursive = false
  var matches: [Entry] = []
  var searching = false
  var skippedSearchItems = 0
  var visibleRows: [Entry] {
    guard filtering && !query.isEmpty else { return rows }
    if recursive { return matches }
    return rows.filter { $0.url.lastPathComponent.localizedCaseInsensitiveContains(query) }
  }
  var problem: String?
  var loading = false
  private var watch: DirectoryWatch?
  private var revision = 0

  static func selectionLocation(_ url: URL) -> URL {
    url.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
      .appendingPathComponent(url.lastPathComponent)
  }

  func load(_ url: URL, hidden: Bool) async {
    let url = url.standardizedFileURL
    revision += 1
    loading = true
    let token = revision
    if folder != url {
      selection = []
      scrollOffset = 0
      rows = []
      gitBadges = [:]
      editing = nil
      folder = url
    }
    watch = DirectoryWatch(url) { [weak self] in
      Task { @MainActor in
        guard let self, self.revision == token else { return }
        await self.load(url, hidden: hidden)
      }
    }
    do {
      let result = try await Task.detached { try list(url, hidden: hidden) }.value
      guard revision == token else { return }
      loading = false
      rows = result
      if !selection.isEmpty {
        let parent = url.resolvingSymlinksInPath().standardizedFileURL
        var remaining = Dictionary(selection.map { (Self.selectionLocation($0).path, $0) },
          uniquingKeysWith: { first, _ in first })
        let visible = result.compactMap { entry -> URL? in
          let key = parent.appendingPathComponent(entry.url.lastPathComponent).path
          return remaining.removeValue(forKey: key) == nil ? nil : entry.url
        }
        selection = Set(visible).union(remaining.values.filter { FileManager.default.fileExists(atPath: $0.path) })
      }
      problem = nil
    } catch {
      guard revision == token else { return }
      loading = false
      problem = error.localizedDescription
      rows = []
      selection = []
    }
  }
}

public struct Browser: View {
  @State private var tabs = [[Pane()], [Pane()], [Pane()], [Pane()]]
  @State private var selected = [0, 0, 0, 0]
  @State private var slot = 0
  @State private var closedTabs: [Pane] = []
  @State private var count = 1
  @State private var shelfVisible = false
  @AppStorage("defaultSort") private var defaultSort = "Name"
  @State private var pinnedSort =
    UserDefaults.standard.dictionary(forKey: "folderSort") as? [String: String] ?? [:]
  @AppStorage("defaultView") private var defaultView = "List"
  @State private var pinned =
    UserDefaults.standard.dictionary(forKey: "folderViews") as? [String: String] ?? [:]
  private enum Location: Hashable { case files, projects, comparison, largeFiles, duplicates, search(UUID) }
  @AppStorage("savedSearchesV1") private var savedSearchData = Data()
  @State private var searchEditor: SavedSearch?
  @State private var searchSelection: Set<URL> = []
  @State private var insightsSelection: Set<URL> = []
  @State private var projectSelection: Set<URL> = []
  @State private var projectFolder: URL?
  @State private var info: InfoRequest?
  @State private var openWith: InfoRequest?
  private struct InfoRequest: Identifiable {
    let id = UUID()
    let urls: [URL]
  }
  @State private var location: Location? = .files
  @AppStorage("showFilePreview") private var showFilePreview = true
  @State private var recentsVisible = false
  @State private var batch = false
  @State private var afterBatch: TransferPreview?
  @State private var palette = false
  @State private var namingWorkspace = false
  @State private var workspaceName = ""
  @AppStorage("workspaces") private var workspaceData = Data()
  @State private var recent = UserDefaults.standard.stringArray(forKey: "recentFolders") ?? []
  @State private var frequentCounts =
    UserDefaults.standard.dictionary(forKey: "frequentFoldersV1") as? [String: Int] ?? [:]
  @AppStorage("favorites.v1") private var favoriteData = Data()
  @State private var favoriteEditor: FolderFavorite?
  @State private var favoriteName = ""
  @State private var renameWorkspaceFrom: String?
  @SceneStorage("folio.window.workspace.v2") private var sessionData: Data?
  @State private var sessionLoaded = false
  @State private var sessionTask: Task<Void, Never>?
  @State private var layoutIdentity = UUID()
  @State private var restoreSplits: [String: Double] = [:]
  @State private var geometry = WorkspaceGeometry()
  private let restoreLastSession: Bool
  @State private var sizeResult: String?
  @State private var templates: [URL] = []
  private var templatesFolder: URL {
    URL.applicationSupportDirectory.appending(path: "Folio/Templates")
  }
  @State private var history = false
  @AppStorage("dropShelfV1") private var shelfData = Data()
  @State private var stack: [ShelfReference] = []
  @State private var shelfSelection: Set<UUID> = []
  @State private var shelfActive = false
  @State private var queue: TransferQueue
  @State private var confirmation: TransferPreview?
  @State private var afterPalette: (() -> Void)?
  @State private var assistant = false
  @State private var afterAssistant: TransferPreview?
  private struct TransferPreview: Identifiable {
    let id = UUID()
    let title: String
    let items: [TransferItem]
  }
  @State private var fileClipboard = FileClipboard.shared
  @AppStorage("quickActions") private var quickActionData = Data()
  @State private var namingAction = false
  @State private var actionName = ""
  private var quickActions: [QuickAction] {
    (try? JSONDecoder().decode([QuickAction].self, from: quickActionData)) ?? []
  }
  @State private var failure: String?
  @State private var preview: [URL]?
  @State private var previewDownload: PreviewDownload?
  @State private var previewTask: Task<Void, Never>?
  private struct PreviewDownload {
    let urls: [URL]
    let offline: URL
  }
  @State private var showTrash = false
  @AppStorage("showHidden") private var hidden = false
  @State private var horizontal = false
  @State private var jump = false
  @State private var path = ""
  @AppStorage("showPath") private var showPath = true
  private var active: Pane { tabs[slot][selected[slot]] }
  private var comparisonVisible: Bool { location == .comparison }
  private var projectsVisible: Bool { location == .projects }
  private var insightsVisible: Bool { location == .largeFiles || location == .duplicates }
  private var savedSearches: [SavedSearch] {
    (try? JSONDecoder().decode([SavedSearch].self, from: savedSearchData)) ?? []
  }
  private var currentSearch: SavedSearch? {
    guard case .search(let id) = location else { return nil }
    return savedSearches.first { $0.id == id }
  }
  private var selectedURLs: Set<URL> {
    if shelfVisible && shelfActive {
      return Set(stack.filter { shelfSelection.contains($0.id) }.compactMap { try? $0.resolve() })
    }
    if comparisonVisible { return [] }
    if insightsVisible { return insightsSelection }
    if projectsVisible { return projectSelection }
    if currentSearch != nil { return searchSelection }
    return active.selection
  }

  private var actionFolder: URL {
    currentSearch?.folder ?? (projectsVisible ? projectFolder : nil) ?? active.folder
  }

  private var alternateSelection: Bool {
    comparisonVisible || insightsVisible || projectsVisible || currentSearch != nil || (shelfVisible && shelfActive)
  }

  private static let supportedViewModes = ["Grid", "List", "Columns", "Disk Usage"]

  private func currentViewMode(for pane: Pane) -> String {
    let raw = pinned[pane.folder.path] ?? defaultView
    return Self.supportedViewModes.contains(raw) ? raw : "List"
  }

  private func setViewMode(_ mode: String) {
    guard Self.supportedViewModes.contains(mode) else { return }
    if location != .files { location = .files }
    if pinned[active.folder.path] != nil {
      pinned[active.folder.path] = mode
    } else {
      defaultView = mode
    }
  }

  private func openInTerminal(_ folder: URL) {
    if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
      NSWorkspace.shared.open(
        [folder], withApplicationAt: app, configuration: .init(),
        completionHandler: { _, _ in })
    }
  }

  private var topFrequentFolders: [URL] {
    let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
    let excluded: Set<String> = [
      home.path,
      home.appendingPathComponent("Desktop").path,
      home.appendingPathComponent("Documents").path,
      home.appendingPathComponent("Downloads").path,
      "/Applications",
      "/",
    ]
    return frequentCounts
      .filter { $0.value > 0 && !excluded.contains($0.key) && FileManager.default.fileExists(atPath: $0.key) }
      .sorted { lhs, rhs in
        if lhs.value != rhs.value { return lhs.value > rhs.value }
        return lhs.key.localizedStandardCompare(rhs.key) == .orderedAscending
      }
      .prefix(5)
      .map { URL(fileURLWithPath: $0.key, isDirectory: true) }
  }

  private func saveSearch(_ search: SavedSearch) {
    do {
      var searches = savedSearches
      if let index = searches.firstIndex(where: { $0.id == search.id }) { searches[index] = search }
      else { searches.append(search) }
      savedSearchData = try JSONEncoder().encode(searches)
      location = .search(search.id)
    } catch { failure = error.localizedDescription }
  }

  private func removeSearch(_ search: SavedSearch) {
    do {
      savedSearchData = try JSONEncoder().encode(savedSearches.filter { $0.id != search.id })
      if location == .search(search.id) { location = .files }
    } catch { failure = error.localizedDescription }
  }

  private func showInfo(_ urls: Set<URL>) {
    guard !urls.isEmpty else { return }
    info = InfoRequest(urls: urls.sorted { $0.path < $1.path })
  }

  private func openFile(_ url: URL, in pane: Pane) {
    if Archive.supportsBrowsing(url) {
      pane.selection = [url]
      showFilePreview = true
    } else { NSWorkspace.shared.open(url) }
  }

  private func openResult(_ url: URL) {
    if (try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])).map({
      $0.isDirectory == true && $0.isPackage != true
    }) == true { browse(url) }
    else if Archive.supportsBrowsing(url) { showFilePreview = true }
    else { NSWorkspace.shared.open(url) }
  }

  private func resultCommands(_ urls: Set<URL>) -> [PaletteItem] {
    guard !urls.isEmpty else { return [] }
    var items = selectionCommands(urls)
    if let url = urls.count == 1 ? urls.first : nil {
      items.insert(PaletteItem(title: "Open") { openResult(url) }, at: 0)
    }
    items += paneCommands(active, index: slot, selection: urls)
    return items
  }

  private func selectionCommands(_ urls: Set<URL>) -> [PaletteItem] {
    var commands = [
      PaletteItem(title: "Get Info & Finder Tags…") { showInfo(urls) },
      PaletteItem(title: "Quick Look") { quickLook(urls) },
      PaletteItem(title: "Copy") { clipboard(cut: false, selection: urls) },
      PaletteItem(title: "Cut") { clipboard(cut: true, selection: urls) },
      PaletteItem(title: "Duplicate") { duplicate(urls) },
      PaletteItem(title: "Batch Rename…") { batch = true },
      PaletteItem(title: "Copy POSIX Path") { copyFilePaths(urls) },
      PaletteItem(title: "Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting(Array(urls)) },
      PaletteItem(title: "Add to Drop Stack") { stage(urls) },
      PaletteItem(title: "Move to Trash") { trash(urls) },
    ]
    if let url = urls.count == 1 ? urls.first : nil,
      let values = try? url.resourceValues(forKeys: [.isPackageKey, .isDirectoryKey, .isAliasFileKey, .isSymbolicLinkKey]) {
      if values.isDirectory != true || values.isPackage == true {
        commands.insert(PaletteItem(title: "Open With…") { openWith = InfoRequest(urls: [url]) }, at: 0)
      }
      if values.isPackage == true {
        commands.insert(PaletteItem(title: "Show Package Contents") { browse(url) }, at: 0)
      }
      if values.isAliasFile == true || values.isSymbolicLink == true {
        commands.append(PaletteItem(title: "Reveal Original") {
          do {
            let target = values.isAliasFile == true
              ? try URL(resolvingAliasFileAt: url, options: [.withoutUI, .withoutMounting])
              : url.resolvingSymlinksInPath()
            NSWorkspace.shared.activateFileViewerSelecting([target])
          } catch { failure = error.localizedDescription }
        })
      }
    }
    return commands
  }

  public init(initialFolder: URL? = nil, transferQueue: TransferQueue = .shared) {
    restoreLastSession = initialFolder == nil
    _queue = State(initialValue: transferQueue)
    if let initialFolder {
      _tabs = State(
        initialValue: (0..<4).map { _ in
          let pane = Pane()
          pane.folder = initialFolder.standardizedFileURL
          return [pane]
        })
    }
  }

  private func go(_ url: URL, in pane: Pane, record: Bool = true) {
    let url = url.standardizedFileURL
    if record && url != pane.folder {
      pane.back.append(pane.folder)
      pane.forward = []
      let shared = UserDefaults.standard.stringArray(forKey: "recentFolders") ?? recent
      recent = Array(([url.path] + shared.filter { $0 != url.path }).prefix(30))
      frequentCounts[url.path, default: 0] += 1
    }
    Task { await pane.load(url, hidden: hidden) }
  }
  private func browse(_ url: URL) {
    location = .files
    go(url, in: active)
  }
  private func quickLook(_ urls: Set<URL>) {
    guard !urls.isEmpty else { return }
    let visible = alternateSelection ? [] : sortedRows(active).map(\.url).filter(urls.contains)
    let remainder = urls.subtracting(visible).sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    quickLook(visible + remainder)
  }

  private func quickLook(_ items: [URL]) {
    guard !items.isEmpty else { return }
    previewTask?.cancel()
    previewDownload = nil
    previewTask = Task {
      let check = Task.detached {
        try items.first { url in
          try Task.checkCancellation()
          return try requiresDownload(url)
        }
      }
      do {
        let offline = try await withTaskCancellationHandler { try await check.value } onCancel: { check.cancel() }
        try Task.checkCancellation()
        if let offline { previewDownload = PreviewDownload(urls: items, offline: offline) }
        else { preview = items }
      } catch {
        if !Task.isCancelled { failure = error.localizedDescription }
      }
    }
  }
  private func clipboard(cut: Bool, selection: Set<URL>? = nil) {
    let urls = selection ?? active.selection
    let board = NSPasteboard.general
    board.clearContents()
    board.writeObjects(urls.map { $0 as NSURL })
    fileClipboard.cutItems = cut ? urls : []
    fileClipboard.changeCount = cut ? board.changeCount : nil
  }
  private func paste(into folder: URL, forceMove: Bool = false) {
    let board = NSPasteboard.general
    let urls = board.readObjects(
      forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    let cut = fileClipboard.changeCount == board.changeCount
    transfer(cut ? urls.filter { fileClipboard.cutItems.contains($0) } : urls, move: cut || forceMove, to: folder)
  }
  private func submit(_ title: String, _ items: [TransferItem], review: Bool = true) {
    guard !items.isEmpty else { return }
    if review {
      let plan = TransferPreview(title: title, items: items)
      confirmation = plan
    } else {
      history = true
      queue.submit(title, items)
    }
  }
  private func transfer(_ urls: [URL], move: Bool, to folder: URL? = nil) {
    let destination = folder ?? active.folder
    var seen = Set<URL>()
    let items = urls.filter { seen.insert($0).inserted }.map { url in
      TransferItem(move ? .move : .copy, url, to: destination.appendingPathComponent(url.lastPathComponent))
    }
    submit(move ? "Move" : "Copy", items)
  }
  private func create(_ folder: Bool, in directory: URL? = nil) {
    let url = (directory ?? active.folder).appendingPathComponent(folder ? "Untitled Folder" : "Untitled")
    submit(folder ? "New Folder" : "New File", [TransferItem(folder ? .folder : .file, url)], review: false)
  }
  private func trash(_ urls: Set<URL>? = nil) {
    let items = (urls ?? active.selection).sorted { $0.path < $1.path }.map { TransferItem(.trash, $0) }
    submit("Move to Trash", items)
  }
  private func paneCommands(_ pane: Pane, index: Int, selection: Set<URL>? = nil) -> [PaletteItem] {
    (0..<count).filter { $0 != index }.flatMap { target -> [PaletteItem] in
      let folder = tabs[target][selected[target]].folder
      return [false, true].map { move in
        PaletteItem(title: (move ? "Move to Pane " : "Copy to Pane ") + "\(target + 1) · " + folder.path) {
          transfer((selection ?? pane.selection).sorted { $0.path < $1.path }, move: move, to: folder)
        }
      }
    }
  }
  @ViewBuilder private func paneActions(_ pane: Pane, index: Int) -> some View {
    ForEach(paneCommands(pane, index: index)) { command in
      Button(command.title, action: command.action).disabled(pane.selection.isEmpty)
    }
  }
  private func fileContextCommands(_ entries: [Entry], in pane: Pane, index: Int) -> [PaletteItem] {
    let urls = Set(entries.map(\.url))
    if urls.isEmpty {
      let folder = pane.folder
      var commands = [PaletteItem(title: "Get Folder Info…") { showInfo([folder]) }, PaletteItem(title: "New Folder") { create(true, in: folder) }]
      if NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) {
        commands.append(PaletteItem(title: "Paste Here") { paste(into: folder) })
      }
      commands.append(PaletteItem(title: "Reveal in Finder") {
        NSWorkspace.shared.activateFileViewerSelecting([folder])
      })
      return commands
    }

    var commands: [PaletteItem] = []
    if entries.count == 1, let entry = entries.first {
      commands = [
        PaletteItem(title: "Open") {
          if entry.folder { go(entry.url, in: pane) } else { openFile(entry.url, in: pane) }
        },
        PaletteItem(title: "Rename") { beginRename(urls, pane: pane) },
      ]
    }
    commands += selectionCommands(urls)
    commands += paneCommands(pane, index: index, selection: urls)
    return commands
  }
  private func paneView(_ pane: Pane, index: Int) -> some View {
    let mode = currentViewMode(for: pane)
    return VStack(alignment: .leading, spacing: 0) {
      tabStrip(index: index)
      if count > 1 {
        HStack {
          Button {
            go(parentFolder(of: pane.folder), in: pane)
          } label: {
            Image(systemName: "arrow.up")
          }.help("Parent folder").disabled(pane.folder.standardizedFileURL.path == "/")
          if showPath {
            ScrollView(.horizontal, showsIndicators: false) {
              HStack(spacing: 3) {
                let chain = ancestorFolders(of: pane.folder)
                ForEach(chain, id: \.self) { url in
                  Button(url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent) {
                    go(url, in: pane)
                  }
                  .buttonStyle(.link)
                  if url != chain.last { Image(systemName: "chevron.right").font(.caption2) }
                }
              }
            }
          }
          Spacer()
          Text(slot == index ? "Pane \(index + 1) · Active" : "Pane \(index + 1)").font(.caption)
        }.padding(.horizontal, 10).padding(.vertical, 7)
        Divider()
      }
      if pane.filtering {
        HStack {
          TextField(
            pane.recursive
              ? "Search filenames in this folder and subfolders" : "Filter this folder",
            text: Binding(
              get: { pane.query },
              set: {
                pane.query = $0
                pane.selection.formIntersection(pane.visibleRows.map(\.url))
              })
          ).textFieldStyle(.roundedBorder)
          Toggle("Subfolders", isOn: Binding(get: { pane.recursive }, set: { pane.recursive = $0 }))
          if pane.searching { ProgressView().controlSize(.small) }
        }.padding(6)
      }
      if mode == "Disk Usage" {
        DiskUsageView(
          folder: pane.folder,
          hidden: hidden,
          selection: pane.selection,
          select: {
            pane.selection = $0
            slot = index
            shelfActive = false
          },
          open: { node in
            if let url = node.url {
              if node.isDirectory { go(url, in: pane) }
              else { openFile(url, in: pane) }
            }
          },
          contextCommands: { fileContextCommands($0, in: pane, index: index) }
        )
      } else if mode == "Columns" {
        HSplitView {
          let chain = ancestorFolders(of: pane.folder)
          ForEach(Array(chain.dropLast().suffix(2)), id: \.self) { ancestor in
            FolderColumn(
              folder: ancestor, current: chain[chain.firstIndex(of: ancestor)! + 1], hidden: hidden,
              navigate: { go($0, in: pane) },
              commands: { fileContextCommands($0, in: pane, index: index) },
              drop: { transfer($0, move: false, to: $1) }
            )
          }
          fileTable(pane, index: index).overlay { paneEmptyState(pane) }
        }
      } else {
        Group {
          if mode == "Grid" && pane.editing == nil {
            FileGrid(
              index: index, entries: sortedRows(pane), selection: pane.selection,
              select: {
                pane.selection = $0
                slot = index
                shelfActive = false
              },
              open: { if $0.folder { go($0.url, in: pane) } else { openFile($0.url, in: pane) } },
              drop: { urls, folder, move in transfer(urls, move: move, to: folder ?? pane.folder) },
              contextCommands: { fileContextCommands($0, in: pane, index: index) },
              folder: pane.folder, badges: pane.gitBadges,
              springOpen: { slot = index; go($0, in: pane) },
              dropFeedback: { pane.dropMessage = $0 }, preview: quickLook, initialScroll: pane.scrollOffset,
              scrollChanged: { recordScroll($0, pane: pane) })
          } else {
            fileTable(pane, index: index)
          }
        }.overlay { paneEmptyState(pane) }
      }
      if mode != "Disk Usage" {
        Divider()
        HStack {
          Text(pane.loading ? "Loading…" : "\(pane.visibleRows.count) items")
          if !pane.selection.isEmpty { Text("· \(pane.selection.count) selected") }
          if pane.skippedSearchItems > 0 { Text("· \(pane.skippedSearchItems) unavailable") }
        }.font(.caption).foregroundStyle(.secondary).padding(8)
      }
    }
    .overlay {
      if count > 1 && slot == index {
        RoundedRectangle(cornerRadius: 4).strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 1)
          .allowsHitTesting(false).accessibilityHidden(true)
      }
    }
    .overlay(alignment: .bottomTrailing) {
      if let message = pane.dropMessage {
        Text(message).font(.callout.weight(.medium))
          .padding(.horizontal, 12).padding(.vertical, 7)
          .background(.regularMaterial, in: Capsule())
          .padding(12).allowsHitTesting(false)
      }
    }
    .overlay { if let problem = pane.problem { Text(problem).padding().background(.regularMaterial) } }
    .dropDestination(for: URL.self) { urls, _ in
      let files = urls.filter(\.isFileURL)
      guard !files.isEmpty else { return false }
      slot = index
      transfer(files, move: false, to: pane.folder)
      return true
    }
    .simultaneousGesture(TapGesture().onEnded { slot = index; shelfActive = false })
    .task(id: [
      pane.id.uuidString, pane.folder.path, pane.query, String(hidden),
      String(pane.filtering && pane.recursive),
    ]) {
      pane.searching = false
      pane.matches = []
      pane.skippedSearchItems = 0
      guard pane.filtering, pane.recursive, !pane.query.isEmpty else { return }
      pane.searching = true
      let root = pane.folder
      let query = pane.query
      let includeHidden = hidden
      do {
        try await Task.sleep(for: .milliseconds(180))
        let worker = Task.detached { try FolderScan.searchReport(query, in: root, hidden: includeHidden) }
        let rows = try await withTaskCancellationHandler {
          try await worker.value
        } onCancel: {
          worker.cancel()
        }
        try Task.checkCancellation()
        pane.matches = rows.entries
        pane.skippedSearchItems = rows.skippedItems
        pane.selection.formIntersection(rows.entries.map(\.url))
        pane.searching = false
      } catch {
        guard !Task.isCancelled else { return }
        pane.searching = false
        failure = error.localizedDescription
      }
    }
    .task(id: pane.id.uuidString + String(hidden)) { await pane.load(pane.folder, hidden: hidden) }
    .task(id: pane.folder) {
      let folder = pane.folder
      while !Task.isCancelled {
        let worker = Task.detached { try Projects.badges(in: folder) }
        let badges = await withTaskCancellationHandler { try? await worker.value } onCancel: { worker.cancel() }
        guard !Task.isCancelled, pane.folder == folder else { return }
        pane.gitBadges = badges ?? [:]
        guard Projects.repository(containing: folder) != nil,
          (try? await Task.sleep(for: .seconds(3))) != nil else { return }
      }
    }
  }
  @ViewBuilder private func paneEmptyState(_ pane: Pane) -> some View {
    if pane.visibleRows.isEmpty, pane.problem == nil, !pane.loading, !pane.searching {
      Group {
        if pane.filtering && !pane.query.isEmpty {
          ContentUnavailableView.search(text: pane.query)
        } else {
          ContentUnavailableView(
            hidden ? "Empty Folder" : "No Visible Items", systemImage: "folder")
        }
      }.allowsHitTesting(false)
    }
  }

  private func sortedRows(_ pane: Pane) -> [Entry] {
    let order = pinnedSort[pane.folder.path] ?? defaultSort
    return pane.visibleRows.sorted { fileRowPrecedes($0, $1, order: order) }
  }

  private func fileTable(_ pane: Pane, index: Int) -> some View {
    FileTable(
      index: index, folder: pane.folder, hidden: hidden,
      sortOrder: pinnedSort[pane.folder.path] ?? defaultSort,
      changeSort: { order in
        if pinned[pane.folder.path] != nil {
          pinnedSort[pane.folder.path] = order
        } else {
          defaultSort = order
        }
      }, entries: pane.visibleRows, selected: pane.selection,
      cut: fileClipboard.changeCount == NSPasteboard.general.changeCount ? fileClipboard.cutItems : [], editing: pane.editing,
      select: {
        guard pane.selection != $0 else { return }
        pane.selection = $0
        slot = index
        shelfActive = false
      },
      open: { if $0.folder { go($0.url, in: pane) } else { openFile($0.url, in: pane) } },
      beginRename: { beginRename(pane.selection, pane: pane) },
      rename: { url, name in
        pane.editing = nil
        if let name, name != url.lastPathComponent {
          do {
            let destination = try renamedURL(for: url, name: name)
            submit("Rename", [TransferItem(.move, url, to: destination, exact: true)], review: false)
          } catch { failure = error.localizedDescription }
        }
      }, preview: quickLook,
      nextPane: { switchPane(in: $0) },
      drop: { urls, folder, move in transfer(urls, move: move, to: folder ?? pane.folder) },
      contextCommands: { fileContextCommands($0, in: pane, index: index) },
      badges: pane.gitBadges,
      springOpen: { slot = index; go($0, in: pane) },
      dropFeedback: { pane.dropMessage = $0 }, initialScroll: pane.scrollOffset,
      scrollChanged: { recordScroll($0, pane: pane) }
    )
  }
  private func newTab() {
    let pane = Pane()
    pane.folder = active.folder
    tabs[slot].append(pane)
    selected[slot] = tabs[slot].count - 1
  }
  private func closeTab(in index: Int? = nil, at tab: Int? = nil) {
    let index = index ?? slot
    let tab = tab ?? selected[index]
    guard tabs[index].count > 1, tabs[index].indices.contains(tab) else { return }
    closedTabs.append(tabs[index].remove(at: tab))
    if closedTabs.count > 12 { closedTabs.removeFirst() }
    if tab <= selected[index] { selected[index] = max(0, selected[index] - 1) }
  }

  private func reopenTab() {
    guard let pane = closedTabs.popLast() else { return }
    tabs[slot].append(pane)
    selected[slot] = tabs[slot].count - 1
  }

  private func reorderTab(in index: Int, tab: Int, by direction: Int) {
    let target = tab + direction
    guard tabs[index].indices.contains(tab), tabs[index].indices.contains(target) else { return }
    let current = tabs[index][selected[index]]
    tabs[index].swapAt(tab, target)
    selected[index] = tabs[index].firstIndex { $0 === current } ?? 0
  }

  private func moveTab(from index: Int, tab: Int, to target: Int) {
    guard tabs[index].indices.contains(tab), target != index else { return }
    let moved = tabs[index].remove(at: tab)
    if tabs[index].isEmpty { tabs[index] = [Pane()] }
    if tab <= selected[index] { selected[index] = max(0, selected[index] - 1) }
    tabs[target].append(moved)
    selected[target] = tabs[target].count - 1
    slot = target
  }
  @ViewBuilder private func tabStrip(index: Int) -> some View {
    let tabs = tabs[index]
    if tabs.count > 1 {
      ScrollView(.horizontal) {
        HStack {
          ForEach(tabs) { tab in
            SpringTab(name: tab.folder.lastPathComponent, current: tab === tabs[selected[index]]) {
              slot = index
              selected[index] = tabs.firstIndex { $0 === tab } ?? 0
            } drop: { urls in
              transfer(urls, move: false, to: tab.folder)
            }
            .help(tab.folder.path)
            .contextMenu {
              if let position = tabs.firstIndex(where: { $0 === tab }) {
                Button("Move Tab Left") { reorderTab(in: index, tab: position, by: -1) }.disabled(position == 0)
                Button("Move Tab Right") { reorderTab(in: index, tab: position, by: 1) }.disabled(position == tabs.count - 1)
                if count > 1 {
                  Menu("Move Tab to Pane") {
                    ForEach((0..<count).filter { $0 != index }, id: \.self) { target in
                      Button("Pane \(target + 1)") { moveTab(from: index, tab: position, to: target) }
                    }
                  }
                }
                Button("Close Tab") { closeTab(in: index, at: position) }
              }
            }
          }
        }.padding(6)
      }
    }
  }
  private func beginRename(_ ids: Set<URL>, pane: Pane) {
    guard ids.count == 1, let url = ids.first else { return }
    pane.editing = url
  }
  private func duplicate(_ urls: Set<URL>) {
    submit("Duplicate", urls.sorted { $0.path < $1.path }.map { TransferItem(.duplicate, $0) })
  }
  private func travel(back: Bool) {
    let pane = active
    let next = back ? pane.back.popLast() : pane.forward.popLast()
    guard let next else { return }
    if back { pane.forward.append(pane.folder) } else { pane.back.append(pane.folder) }
    go(next, in: pane, record: false)
  }
  private func setLayout(_ n: Int, horizontal: Bool = false) {
    slot = min(slot, n - 1)
    count = n
    self.horizontal = horizontal
  }
  private func panel(_ index: Int) -> some View {
    let pane = tabs[index][selected[index]]
    return paneView(pane, index: index).id(pane.id)
  }
  private func recordSplit(_ fraction: Double, named name: String) {
    guard abs((geometry.fractions[name] ?? 0) - fraction) > 0.001 else { return }
    geometry.fractions[name] = fraction
    scheduleSessionSave()
  }

  private func paneSplit<First: View, Second: View>(_ axis: Axis, named name: String,
    @ViewBuilder first: @escaping () -> First, @ViewBuilder second: @escaping () -> Second
  ) -> some View {
    WorkspacePaneSplit(axis, fraction: geometry.fractions[name],
      resized: { recordSplit($0, named: name) }, first: first, second: second)
  }

  @ViewBuilder private var layout: some View {
    if count == 4 {
      paneSplit(.vertical, named: "quad-rows") {
        paneSplit(.horizontal, named: "quad-top") { panel(0) } second: { panel(1) }
      } second: {
        paneSplit(.horizontal, named: "quad-bottom") { panel(2) } second: { panel(3) }
      }
    } else if count == 2 && horizontal {
      paneSplit(.vertical, named: "dual-rows") { panel(0) } second: { panel(1) }
    } else if count == 2 {
      paneSplit(.horizontal, named: "dual-columns") { panel(0) } second: { panel(1) }
    } else {
      panel(0)
    }
  }

  private var snapshot: Workspace {
    Workspace(tabs: tabs.map { $0.map(\.folder) }, selected: selected,
      count: count, horizontal: horizontal, active: slot,
      selections: tabs.map { $0.map { $0.selection.sorted { $0.path < $1.path } } },
      offsets: tabs.map { $0.map(\.scrollOffset) }, splits: geometry.fractions)
  }

  private func recordScroll(_ offset: Double, pane: Pane) {
    guard offset.isFinite, abs(pane.scrollOffset - offset) >= 0.5 else { return }
    pane.scrollOffset = offset
    DispatchQueue.main.async { scheduleSessionSave() }
  }

  private func scheduleSessionSave() {
    guard restoreLastSession, sessionLoaded else { return }
    sessionTask?.cancel()
    sessionTask = Task { @MainActor in
      do {
        try await Task.sleep(for: .milliseconds(250))
        sessionData = try JSONEncoder().encode(snapshot)
      } catch is CancellationError {} catch { failure = error.localizedDescription }
    }
  }

  private var workspaces: [String: Workspace] {
    (try? JSONDecoder().decode([String: Workspace].self, from: workspaceData)) ?? [:]
  }
  private func saveQuickAction(move: Bool) {
    let action = QuickAction(name: actionName, destination: active.folder, move: move)
    do { quickActionData = try JSONEncoder().encode(quickActions + [action]) } catch {
      failure = error.localizedDescription
    }
  }
  private func saveWorkspace() {
    let name = workspaceName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else { return }
    var saved = workspaces
    if let original = renameWorkspaceFrom {
      if name != original, saved[name] != nil {
        failure = "A workspace named " + name + " already exists."
      } else {
        saved[name] = saved.removeValue(forKey: original)
        storeWorkspaces(saved)
      }
    } else {
      saved[name] = snapshot
      storeWorkspaces(saved)
    }
    renameWorkspaceFrom = nil
  }

  private func storeWorkspaces(_ saved: [String: Workspace]) {
    do { workspaceData = try JSONEncoder().encode(saved) }
    catch { failure = error.localizedDescription }
  }

  private func restore(_ workspace: Workspace) {
    guard workspace.tabs.count == 4, workspace.selected.count == 4,
      [1, 2, 4].contains(workspace.count), (0..<workspace.count).contains(workspace.active),
      (0..<4).allSatisfy({ workspace.tabs[$0].indices.contains(workspace.selected[$0]) })
    else { return }
    selected = [0, 0, 0, 0]
    tabs = workspace.tabs.enumerated().map { index, urls in
      urls.enumerated().map { tab, url in
        let pane = Pane()
        pane.folder = url.standardizedFileURL
        if let selections = workspace.selections, selections.indices.contains(index),
          selections[index].indices.contains(tab) {
          let parent = url.resolvingSymlinksInPath().standardizedFileURL.pathComponents
          pane.selection = Set(selections[index][tab].filter {
            $0.isFileURL && Pane.selectionLocation($0).pathComponents.starts(with: parent)
          })
        }
        if let offsets = workspace.offsets, offsets.indices.contains(index), offsets[index].indices.contains(tab) {
          pane.scrollOffset = offsets[index][tab]
        }
        return pane
      }
    }
    selected = workspace.selected
    setLayout(workspace.count, horizontal: workspace.horizontal)
    slot = workspace.active
    restoreSplits = workspace.splits ?? [:]
    geometry.fractions = restoreSplits
    layoutIdentity = UUID()
    location = .files
  }

  private var favorites: [FolderFavorite] {
    (try? JSONDecoder().decode([FolderFavorite].self, from: favoriteData)) ?? []
  }

  private func configureFavorites() {
    guard favoriteData.isEmpty else { return }
    let paths = UserDefaults.standard.stringArray(forKey: "bookmarks") ?? []
    storeFavorites(paths.map {
      let url = URL(fileURLWithPath: $0, isDirectory: true)
      return FolderFavorite(name: url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent, folder: url)
    })
  }

  private func storeFavorites(_ favorites: [FolderFavorite]) {
    do { favoriteData = try JSONEncoder().encode(favorites) }
    catch { failure = error.localizedDescription }
  }

  private func addFavorite(_ folder: URL) {
    guard !favorites.contains(where: { $0.folder.standardizedFileURL == folder.standardizedFileURL }) else { return }
    let name = folder.lastPathComponent.isEmpty ? "/" : folder.lastPathComponent
    storeFavorites(favorites + [FolderFavorite(name: name, folder: folder)])
  }

  private func shiftFavorite(_ id: UUID, by offset: Int) {
    var updated = favorites
    guard let index = updated.firstIndex(where: { $0.id == id }),
      updated.indices.contains(index + offset) else { return }
    updated.swapAt(index, index + offset)
    storeFavorites(updated)
  }

  private var commands: [PaletteItem] {
    var destinations = [
      PaletteItem(title: "New Saved Search…") { searchEditor = SavedSearch(folder: actionFolder) },
      PaletteItem(title: "Files") { location = .files },
      PaletteItem(title: "Large Files") { location = .largeFiles },
      PaletteItem(title: "Duplicates") { location = .duplicates },
      PaletteItem(title: "Developer Projects") { location = .projects },
      PaletteItem(title: "Compare Folders") { location = .comparison },
      PaletteItem(title: "View · Grid") { setViewMode("Grid") },
      PaletteItem(title: "View · List") { setViewMode("List") },
      PaletteItem(title: "View · Columns") { setViewMode("Columns") },
      PaletteItem(title: "View · Disk Usage") { setViewMode("Disk Usage") },
      PaletteItem(title: showFilePreview ? "Hide Inspector" : "Show Inspector") { showFilePreview.toggle() },
      PaletteItem(title: history ? "Hide Operation History" : "Show Operation History") { history.toggle() },
      PaletteItem(title: shelfVisible ? "Hide Drop Stack" : "Show Drop Stack") { shelfVisible.toggle() },
      PaletteItem(title: "Paste Here · " + actionFolder.lastPathComponent) { paste(into: actionFolder) },
      PaletteItem(title: "File Organizer…") { assistant = true },
    ]
    if queue.canReverse && queue.journal.canUndo {
      destinations.append(PaletteItem(title: "Undo File Operation") { queue.reverse(redo: false) })
    }
    if queue.canReverse && queue.journal.canRedo {
      destinations.append(PaletteItem(title: "Redo File Operation") { queue.reverse(redo: true) })
    }
    destinations += savedSearches.map { search in
      PaletteItem(title: "Saved Search · " + search.title) { location = .search(search.id) }
    }
    if let currentSearch { destinations.append(PaletteItem(title: "Edit Saved Search…") { searchEditor = currentSearch }) }
    if shelfVisible && shelfActive {
      let urls = selectedURLs
      return destinations + resultCommands(urls) + [
        PaletteItem(title: "Copy from Drop Stack Here") { transfer(Array(urls), move: false) },
        PaletteItem(title: "Move from Drop Stack Here") { transfer(Array(urls), move: true) },
        PaletteItem(title: "Compress Drop Stack Selection") { compressStack(Array(urls)) },
      ]
    }
    if comparisonVisible || insightsVisible || projectsVisible || currentSearch != nil { return destinations + resultCommands(selectedURLs) }

    var items = destinations + [
      PaletteItem(title: "Single Pane") { setLayout(1) },
      PaletteItem(title: "Dual Pane · Vertical") { setLayout(2) },
      PaletteItem(title: "Dual Pane · Horizontal") { setLayout(2, horizontal: true) },
      PaletteItem(title: "Quad Pane") { setLayout(4) },
      PaletteItem(title: "New Tab") { newTab() },
      PaletteItem(title: "Filter Folder") { active.filtering.toggle() },
      PaletteItem(title: "Add Current Folder to Favorites") { addFavorite(active.folder) },
      PaletteItem(title: "Save Workspace…") { workspaceName = ""; namingWorkspace = true },
    ]
    for favorite in favorites {
      items.append(PaletteItem(title: "Favorite · " + favorite.name + " · " + favorite.folder.path) { browse(favorite.folder) })
    }
    for path in recent {
      items.append(
        PaletteItem(title: "Recent · " + path) { go(URL(fileURLWithPath: path), in: active) })
    }
    for (name, workspace) in workspaces.sorted(by: { $0.key < $1.key }) {
      items.append(PaletteItem(title: "Workspace · " + name) { restore(workspace) })
    }
    if !selectedURLs.isEmpty {
      let entries = active.visibleRows.filter { selectedURLs.contains($0.url) }
      items += entries.count == selectedURLs.count
        ? fileContextCommands(entries, in: active, index: slot) : resultCommands(selectedURLs)
    }
    return items
  }
  private func compressStack(_ sources: [URL]) {
    guard !sources.isEmpty else { return }
    submit("Compress", [TransferItem(archiving: sources, to: active.folder)])
  }
  private func stage(_ urls: Set<URL>) {
    shelfVisible = true
    for url in urls.sorted(by: { $0.path < $1.path }) where !stack.contains(where: { (try? $0.resolve()) == url }) {
      do { stack.append(try ShelfReference(url)) }
      catch { failure = error.localizedDescription }
    }
  }
  @ViewBuilder private var navigationActions: some View {
    Button("Horizontal Split") { setLayout(count == 2 && horizontal ? 1 : 2, horizontal: true) }
      .keyboardShortcut("\\", modifiers: [.command, .shift])
    Button("Back") { travel(back: true) }.keyboardShortcut("[").disabled(active.back.isEmpty)
    Button("Forward") { travel(back: false) }.keyboardShortcut("]").disabled(active.forward.isEmpty)
    Button("Go to Folder…") {
      path = active.folder.path
      jump = true
    }.keyboardShortcut("g", modifiers: [.shift, .command])
    Toggle("Show Path Bar", isOn: $showPath).keyboardShortcut("p", modifiers: [.option, .command])
    Button("Copy POSIX Path") {
      copyFilePaths(active.selection)
    }.keyboardShortcut("c", modifiers: [.command, .option]).disabled(active.selection.isEmpty)
    Button("Reveal in Finder") {
      NSWorkspace.shared.activateFileViewerSelecting(Array(active.selection))
    }.disabled(active.selection.isEmpty)
    Button("Open in Terminal") {
      openInTerminal(active.folder)
    }
    Button("Move Clipboard Items Here") {
      let urls =
        NSPasteboard.general.readObjects(
          forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
      transfer(urls, move: true)
    }.keyboardShortcut("v", modifiers: [.option, .command])
    Button("New File") {
      create(false)
    }.keyboardShortcut("n", modifiers: [.command, .option])
  }
  private var toolsMenu: some View {
    Menu("Folder Tools") {
      Button("Calculate Folder Size") {
        let folder = active.folder
        Task {
          do {
            let report = try await Task.detached { try FolderScan.size(in: folder) }.value
            let size = ByteCountFormatter.string(fromByteCount: report.bytes, countStyle: .file)
            sizeResult = folder.path + "\n" + size
            if report.skippedItems > 0 { sizeResult? += "\n\(report.skippedItems) unavailable items or folders were skipped." }
          } catch { failure = error.localizedDescription }
        }
      }
      Menu("Quick Actions") {
        ForEach(quickActions) { action in
          Button(action.name) {
            transfer(Array(active.selection), move: action.move, to: action.destination)
          }
          .disabled(active.selection.isEmpty)
        }
        Divider()
        Button("Create Action for This Destination…") {
          actionName = ""
          namingAction = true
        }
      }
      Menu("New from Template") {
        ForEach(templates, id: \.self) { template in
          Button(template.lastPathComponent) { transfer([template], move: false) }
        }
        Divider()
        Button("Manage Templates…") {
          do {
            try FileManager.default.createDirectory(
              at: templatesFolder, withIntermediateDirectories: true)
            NSWorkspace.shared.open(templatesFolder)
          } catch { failure = error.localizedDescription }
        }
      }.onAppear {
        templates = (try? list(templatesFolder, hidden: false).map(\.url)) ?? []
      }
    }
  }
  private func handleKey(_ event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
    let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
    if !projectsVisible && currentSearch == nil {
      var responder = (event.window ?? NSApp.keyWindow)?.firstResponder as? NSView
      while let view = responder {
        if let name = view.identifier?.rawValue, name.hasPrefix("folio-pane-"),
          let index = Int(name.dropFirst("folio-pane-".count)), (0..<count).contains(index) {
          slot = index
          shelfActive = false
          if key == " ", flags.isEmpty, let fileList = view as? any FileSelectionPreviewing {
            if !event.isARepeat { fileList.previewCurrentSelection() }
            return true
          }
          break
        }
        responder = view.superview
      }
    }
    let urls = selectedURLs
    switch (flags, key) {
    case (.command, "k"): palette = true
    case (.command, "1"): setViewMode("Grid")
    case (.command, "2"): setViewMode("List")
    case (.command, "3"): setViewMode("Columns")
    case (.command, "4"): setViewMode("Disk Usage")
    case ([.command, .shift], "i"): assistant = true
    case (.command, "i"):
      showInfo(!urls.isEmpty ? urls : alternateSelection ? [] : [actionFolder])
    case ([], " ") where !urls.isEmpty: quickLook(urls)
    case (.command, "c") where !urls.isEmpty: clipboard(cut: false, selection: urls)
    case (.command, "x") where !urls.isEmpty: clipboard(cut: true, selection: urls)
    case (.command, "v"), ([.command, .option], "v"):
      guard NSPasteboard.general.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) else { return false }
      paste(into: actionFolder, forceMove: flags.contains(.option))
    case ([.command, .option], "c") where !urls.isEmpty: copyFilePaths(urls)
    case (.command, "d") where !urls.isEmpty: duplicate(urls)
    case (.command, _) where event.keyCode == 51 && !urls.isEmpty: trash(urls)
    case (.command, "z"): queue.reverse(redo: false)
    case ([.command, .shift], "z"): queue.reverse(redo: true)
    case ([.command, .shift], "s") where !urls.isEmpty: stage(urls)
    case ([.command, .shift], "b"): shelfVisible.toggle()
    case ([.command, .shift], "h"): history.toggle()
    case ([.command, .shift], "."), ([.command, .shift], ">"): hidden.toggle()
    case ([], "\r") where alternateSelection && !urls.isEmpty: batch = true
    default: return alternateSelection ? false : handlePaneKey(flags: flags, key: key, window: event.window)
    }
    return true
  }

  private func handlePaneKey(flags: NSEvent.ModifierFlags, key: String, window: NSWindow?) -> Bool {
    switch (flags, key) {
    case ([], "\r") where active.selection.count == 1: beginRename(active.selection, pane: active)
    case (.command, "f"): active.filtering.toggle()
    case (.command, "t"): newTab()
    case ([.command, .shift], "t") where !closedTabs.isEmpty: reopenTab()
    case (.command, "w") where tabs[slot].count > 1: closeTab()
    case ([.command, .shift], "g"):
      path = active.folder.path
      jump = true
    case ([.command, .option], "p"): showPath.toggle()
    case (.command, "["): travel(back: true)
    case (.command, "]"): travel(back: false)
    case ([.command, .shift], "n"):
      create(true)
    case ([.command, .option], "n"):
      create(false)
    case (.command, "\\"): setLayout(count == 2 && !horizontal ? 1 : 2)
    case ([.command, .shift], "|"), ([.command, .shift], "\\"):
      setLayout(count == 2 && horizontal ? 1 : 2, horizontal: true)
    case ([], "\t") where count > 1: switchPane(in: window)
    default: return false
    }
    return true
  }
  private func switchPane(in targetWindow: NSWindow? = nil) {
    shelfActive = false
    slot = (slot + 1) % count
    let target = NSUserInterfaceItemIdentifier("folio-pane-" + String(slot))
    func locate(_ view: NSView) -> NSView? {
      if view.identifier == target { return view }
      for child in view.subviews { if let result = locate(child) { return result } }
      return nil
    }
    if let window = targetWindow ?? NSApp.keyWindow, let root = window.contentView, let view = locate(root) {
      window.makeFirstResponder(view)
    }
  }
  private var actionsMenu: some View {
    Menu {
      Button("Command Palette…") { palette = true }.keyboardShortcut("k")
      Button("File Organizer…") { assistant = true }.keyboardShortcut("i", modifiers: [.command, .shift])
      Toggle("Operation History", isOn: $history).keyboardShortcut("h", modifiers: [.shift, .command])
      Divider()
      Button("Get Info & Finder Tags…") { showInfo(active.selection.isEmpty ? [active.folder] : active.selection) }.keyboardShortcut("i")
      Button("New Saved Search…") { searchEditor = SavedSearch(folder: active.folder) }
      Button("Batch Rename…") { batch = true }.disabled(selectedURLs.isEmpty)
      Menu("View") {
        Button("Grid") { setViewMode("Grid") }.keyboardShortcut("1")
        Button("List") { setViewMode("List") }.keyboardShortcut("2")
        Button("Columns") { setViewMode("Columns") }.keyboardShortcut("3")
        Button("Disk Usage") { setViewMode("Disk Usage") }.keyboardShortcut("4")
        Divider()
        Toggle(
          "Pin View to Folder",
          isOn: Binding(
            get: { pinned[active.folder.path] != nil },
            set: {
              pinned[active.folder.path] = $0 ? defaultView : nil
              pinnedSort[active.folder.path] = $0 ? defaultSort : nil
            }))
      }
      Button("Add Current Folder to Favorites") { addFavorite(active.folder) }
      Button("Save Workspace…") { workspaceName = ""; namingWorkspace = true }
      if count > 1 { Menu("Transfer to Pane") { paneActions(active, index: slot) } }
      toolsMenu
      navigationActions
      Button("New Tab") { newTab() }.keyboardShortcut("t")
      Button("Close Tab") { closeTab() }.keyboardShortcut("w")
        .disabled(tabs[slot].count < 2)
      Button("Reopen Closed Tab") { reopenTab() }.keyboardShortcut("t", modifiers: [.command, .shift])
        .disabled(closedTabs.isEmpty)
      if !selectedURLs.isEmpty { ShareLink(items: Array(selectedURLs)) }
      Button("Switch Pane") { switchPane() }.keyboardShortcut(.tab, modifiers: []).disabled(
        count == 1)
      Toggle("Show Drop Stack", isOn: $shelfVisible).keyboardShortcut(
        "b", modifiers: [.command, .shift])
      Button("Filter Folder") { active.filtering.toggle() }.keyboardShortcut("f")
      Button("Rename") { beginRename(active.selection, pane: active) }
        .keyboardShortcut(.return, modifiers: []).disabled(
          active.selection.count != 1 || active.editing != nil)
      Button("Duplicate") { duplicate(active.selection) }.keyboardShortcut("d").disabled(
        active.selection.isEmpty)
      Button("Copy") { clipboard(cut: false) }.keyboardShortcut("c").disabled(
        active.selection.isEmpty)
      Button("Cut") { clipboard(cut: true) }.keyboardShortcut("x").disabled(
        active.selection.isEmpty)
      Button("Paste Here") {
        paste(into: active.folder)
      }.keyboardShortcut("v")
      Button("New Folder") {
        create(true)
      }
      .keyboardShortcut("n", modifiers: [.command, .shift])
      Button("Move to Trash") {
        trash()
      }
      .keyboardShortcut(.delete, modifiers: .command).disabled(active.selection.isEmpty)
      Button("Quick Look") { quickLook(selectedURLs) }.disabled(selectedURLs.isEmpty)
      Button("Add to Drop Stack") { stage(active.selection) }.keyboardShortcut(
        "s", modifiers: [.command, .shift])
      Divider()
      Button("Undo") { queue.reverse(redo: false) }.keyboardShortcut("z").disabled(
        !queue.canReverse || !queue.journal.canUndo)
      Button("Redo") { queue.reverse(redo: true) }.keyboardShortcut(
        "z", modifiers: [.command, .shift]
      ).disabled(!queue.canReverse || !queue.journal.canRedo)
      Toggle("Show Hidden Files", isOn: $hidden).keyboardShortcut(
        ".", modifiers: [.command, .shift])
    } label: {
      Label("File Actions", systemImage: "ellipsis")
    }
    .menuIndicator(.hidden)
  }
  private var sidebar: some View {
    let home = FileManager.default.homeDirectoryForCurrentUser
    let standardFavorites: [(name: String, url: URL, icon: String)] = [
      ("Home", home, "house"),
      ("Desktop", home.appendingPathComponent("Desktop"), "desktopcomputer"),
      ("Documents", home.appendingPathComponent("Documents"), "doc"),
      ("Downloads", home.appendingPathComponent("Downloads"), "arrow.down.circle"),
      ("Applications", URL(fileURLWithPath: "/Applications", isDirectory: true), "app.badge"),
    ]
    let cloud = home.appending(path: "Library/Mobile Documents/com~apple~CloudDocs")
    let mountedVolumes = FileManager.default.mountedVolumeURLs(
      includingResourceValuesForKeys: [.volumeIsEjectableKey, .volumeIsRemovableKey],
      options: .skipHiddenVolumes
    ) ?? []

    return List(selection: $location) {
      Section("Favorites") {
        Button {
          location = .files
          recentsVisible = true
        } label: {
          Label("Recents", systemImage: "clock")
        }.buttonStyle(.plain)
        ForEach(standardFavorites, id: \.name) { item in
          Button {
            browse(item.url)
          } label: {
            Label(item.name, systemImage: item.icon)
          }.buttonStyle(.plain)
        }
        ForEach(favorites) { favorite in
          Button { browse(favorite.folder) } label: {
            Label(favorite.name, systemImage: "folder").lineLimit(1)
          }.buttonStyle(.plain).help(favorite.folder.path)
            .contextMenu {
              Button("Rename…") { favoriteName = favorite.name; favoriteEditor = favorite }
              Button("Move Up") { shiftFavorite(favorite.id, by: -1) }.disabled(favorites.first?.id == favorite.id)
              Button("Move Down") { shiftFavorite(favorite.id, by: 1) }.disabled(favorites.last?.id == favorite.id)
              Button("Remove Favorite", role: .destructive) {
                storeFavorites(favorites.filter { $0.id != favorite.id })
              }
            }
        }
        Button { addFavorite(active.folder) } label: {
          Label("Add Current Folder", systemImage: "plus")
            .foregroundStyle(.secondary)
        }.buttonStyle(.plain)
          .disabled(favorites.contains { $0.folder.standardizedFileURL == active.folder.standardizedFileURL })
      }

      if !topFrequentFolders.isEmpty {
        Section("Frequent") {
          ForEach(topFrequentFolders, id: \.self) { url in
            Button {
              browse(url)
            } label: {
              Label(url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent, systemImage: "folder")
                .lineLimit(1)
            }.buttonStyle(.plain).help(url.path)
          }
        }
      }

      Section("Insights") {
        Label("Large Files", systemImage: "gauge.with.dots.needle.67percent")
          .tag(Location.largeFiles)
        Label("Duplicates", systemImage: "doc.on.doc")
          .tag(Location.duplicates)
      }

      Section("Locations") {
        ForEach(mountedVolumes, id: \.self) { volume in
          let values = try? volume.resourceValues(forKeys: [.volumeIsEjectableKey, .volumeIsRemovableKey])
          let ejectable = values?.volumeIsEjectable == true || values?.volumeIsRemovable == true
          HStack(spacing: 6) {
            Button {
              browse(volume)
            } label: {
              Label(
                FileManager.default.displayName(atPath: volume.path),
                systemImage: ejectable ? "externaldrive.fill" : "internaldrive"
              ).lineLimit(1)
            }.buttonStyle(.plain)
            Spacer(minLength: 4)
            if ejectable {
              Button {
                do {
                  try NSWorkspace.shared.unmountAndEjectDevice(at: volume)
                } catch {
                  failure = error.localizedDescription
                }
              } label: {
                Image(systemName: "eject.fill")
                  .font(.caption2)
                  .foregroundStyle(.secondary)
              }
              .buttonStyle(.plain)
              .help("Eject \(FileManager.default.displayName(atPath: volume.path))")
            }
          }
        }
        if FileManager.default.fileExists(atPath: cloud.path) {
          Button {
            browse(cloud)
          } label: {
            Label("iCloud Drive", systemImage: "icloud")
          }.buttonStyle(.plain)
        }
      }

      Section("Workspace & Tools") {
        Label("Files", systemImage: "folder").tag(Location.files)
        Label("Developer Projects", systemImage: "chevron.left.forwardslash.chevron.right")
          .tag(Location.projects)
        Label("Compare Folders", systemImage: "rectangle.split.2x1").tag(Location.comparison)
        ForEach(savedSearches) { search in
          Label(search.title, systemImage: "magnifyingglass").tag(Location.search(search.id))
            .contextMenu {
              Button("Edit Search…") { searchEditor = search }
              Button("Remove Search", role: .destructive) { removeSearch(search) }
            }
        }
        Button { searchEditor = SavedSearch(folder: active.folder) } label: {
          Label("New Saved Search", systemImage: "plus")
            .foregroundStyle(.secondary)
        }.buttonStyle(.plain)
        if !workspaces.isEmpty {
          ForEach(workspaces.keys.sorted(), id: \.self) { name in
            Button {
              if let workspace = workspaces[name] { restore(workspace) }
            } label: { Label(name, systemImage: "squares.leading.rectangle") }.buttonStyle(.plain)
              .contextMenu {
                Button("Rename…") {
                  renameWorkspaceFrom = name
                  workspaceName = name
                  namingWorkspace = true
                }
                Button("Remove Workspace", role: .destructive) {
                  storeWorkspaces(workspaces.filter { $0.key != name })
                }
              }
          }
        }
      }
    }.navigationSplitViewColumnWidth(min: 184, ideal: 204, max: 260).scrollContentBackground(.hidden).background(.ultraThinMaterial)
  }
  private func isRegularDirectory(_ url: URL) -> Bool {
    (try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])).map {
      $0.isDirectory == true && $0.isPackage != true
    } ?? false
  }

  private var fileInspector: some View {
    VStack(alignment: .leading, spacing: 0) {
      Group {
        if active.selection.count == 1, let url = active.selection.first {
          let pane = active
          if isRegularDirectory(url) {
            FolderInspectorCard(
              folder: url,
              hidden: hidden,
              showContents: true,
              onGetInfo: { showInfo([url]) },
              onOpenInTerminal: { openInTerminal(url) },
              onOpenFolder: { go($0, in: pane) }
            ).id(url)
          } else {
            let modified = pane.visibleRows.first(where: { $0.url == url })?.modified
            FilePreview(url: url, hidden: hidden, modified: modified,
              openFolder: { go($0, in: pane) },
              extract: { submit("Extract from Archive", [$0]) }, showGitDiff: true).id(url)
          }
        } else if active.selection.isEmpty {
          let pane = active
          FolderInspectorCard(
            folder: pane.folder,
            hidden: hidden,
            isCurrentFolder: true,
            itemCountHint: pane.problem == nil ? pane.rows.count : nil,
            onGetInfo: { showInfo([pane.folder]) },
            onOpenInTerminal: { openInTerminal(pane.folder) }
          ).id(pane.folder)
        } else {
          selectionPreview
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color(nsColor: .controlBackgroundColor))
  }

  private var insightsInspector: some View {
    VStack(alignment: .leading, spacing: 0) {
      Group {
        if insightsSelection.count == 1, let url = insightsSelection.first {
          if isRegularDirectory(url) {
            FolderInspectorCard(
              folder: url,
              hidden: hidden,
              onGetInfo: { showInfo([url]) },
              onOpenInTerminal: { openInTerminal(url) },
              onOpenFolder: browse
            ).id(url)
          } else {
            FilePreview(
              url: url, hidden: hidden, openFolder: browse,
              extract: { submit("Extract from Archive", [$0]) }, showGitDiff: true
            ).id(url)
          }
        } else if insightsSelection.isEmpty {
          ContentUnavailableView(
            "Select a File",
            systemImage: "doc.text.magnifyingglass",
            description: Text("Select an item to preview and inspect its details.")
          )
        } else {
          let items = insightsSelection.sorted {
            $0.path.localizedStandardCompare($1.path) == .orderedAscending
          }
          ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
              Text("\(items.count) Items Selected")
                .font(.headline).accessibilityAddTraits(.isHeader).padding(.bottom, 8)
              ForEach(items, id: \.self) { url in
                PreviewItemRow(url: url, entry: nil, openFolder: browse)
              }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
          }
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color(nsColor: .controlBackgroundColor))
  }

  private func revealInActivePane(_ url: URL) {
    let pane = active
    let parent = url.deletingLastPathComponent()
    location = .files
    Task {
      await pane.load(parent, hidden: hidden)
      pane.selection = [url]
    }
  }

  private var selectionPreview: some View {
    let pane = active
    let items = pane.selection.sorted { lhs, rhs in
      lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
    }
    let entries = Dictionary(
      pane.visibleRows.map { ($0.url, $0) }, uniquingKeysWith: { first, _ in first })
    return ScrollView {
      LazyVStack(alignment: .leading, spacing: 0) {
        Text("\(items.count) Items Selected")
          .font(.headline).accessibilityAddTraits(.isHeader).padding(.bottom, 8)
        ForEach(items, id: \.self) { url in
          PreviewItemRow(url: url, entry: entries[url]) { folder in go(folder, in: pane) }
        }
      }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
    }
  }

  private var detail: some View {
    VStack(spacing: 0) {
      if comparisonVisible {
        let other = (0..<count).first { $0 != slot }.map { tabs[$0][selected[$0]].folder }
        FolderComparisonView(left: active.folder, right: other, showHidden: hidden) { url in
          revealInActivePane(url)
        }
      } else if location == .largeFiles {
        PreviewSplit(showPreview: showFilePreview, minimumListWidth: 320, idealListWidth: 560,
          savedWidth: restoreSplits["preview-width"].map { CGFloat($0) },
          resized: { recordSplit($0, named: "preview-width") }) {
          LargeFilesView(
            activeFolder: active.folder,
            hidden: hidden,
            selection: $insightsSelection,
            reveal: revealInActivePane,
            quickLook: quickLook,
            trash: { trash($0) },
            commands: resultCommands
          )
        } preview: {
          insightsInspector
        }
        .onChange(of: insightsSelection) { shelfActive = false }
      } else if location == .duplicates {
        PreviewSplit(showPreview: showFilePreview, minimumListWidth: 320, idealListWidth: 560,
          savedWidth: restoreSplits["preview-width"].map { CGFloat($0) },
          resized: { recordSplit($0, named: "preview-width") }) {
          DuplicatesView(
            activeFolder: active.folder,
            hidden: hidden,
            selection: $insightsSelection,
            reveal: revealInActivePane,
            quickLook: quickLook,
            trash: { trash($0) },
            commands: resultCommands
          )
        } preview: {
          insightsInspector
        }
        .onChange(of: insightsSelection) { shelfActive = false }
      } else if projectsVisible {
        ProjectWorkspace(showPreview: $showFilePreview, showHidden: hidden, browse: browse,
          selectionChanged: { projectSelection = $0; shelfActive = false },
          folderChanged: { projectFolder = $0 }, fileCommands: selectionCommands,
          extract: { submit("Extract from Archive", [$0]) })
      } else if let search = currentSearch {
        HSplitView {
          SavedSearchResults(search: search, showHidden: hidden, selection: $searchSelection,
            edit: { searchEditor = search }, open: openResult, commands: resultCommands)
            .frame(minWidth: 280, maxWidth: .infinity, maxHeight: .infinity)
          if showFilePreview {
            Group {
              if let url = searchSelection.count == 1 ? searchSelection.first : nil {
                FilePreview(url: url, hidden: hidden, openFolder: browse,
                  extract: { submit("Extract from Archive", [$0]) }, showGitDiff: true).id(url)
              } else {
                ContentUnavailableView("Select a Search Result", systemImage: "doc.text.magnifyingglass")
              }
            }.frame(minWidth: 260, idealWidth: 326, maxWidth: .infinity)
          }
        }.id(search.id).onChange(of: searchSelection) { shelfActive = false }
      } else {
        PreviewSplit(showPreview: showFilePreview, minimumListWidth: 284, idealListWidth: 544,
          savedWidth: restoreSplits["preview-width"].map { CGFloat($0) },
          resized: { recordSplit($0, named: "preview-width") }) {
          layout
        } preview: {
          fileInspector
        }.id(layoutIdentity)
      }
      if shelfVisible {
        Divider()
        DropShelf(entries: $stack, perform: { urls, action in
          switch action {
          case "Compress Here": compressStack(urls)
          default: transfer(urls, move: action == "Move Here")
          }
        }, failure: { failure = $0 }, selected: $shelfSelection, activate: { shelfActive = true },
          fileCommands: resultCommands)
        .dropDestination(for: URL.self) { urls, _ in
          stage(Set(urls.filter(\.isFileURL)))
          return true
        }
      }
      if history || queue.blocked != nil || queue.conflict != nil || queue.download != nil {
        Divider()
        HStack {
          Text("Operation History").font(.headline)
          Spacer()
          Button("Trash") { showTrash = true }
          Button("Undo") { queue.reverse(redo: false) }.disabled(!queue.canReverse || !queue.journal.canUndo)
          Button("Redo") { queue.reverse(redo: true) }.disabled(!queue.canReverse || !queue.journal.canRedo)
        }.padding(.horizontal)
        TransferPanel(queue: queue)
        if !queue.journal.history.isEmpty {
          Menu("Journal Entries") {
            ForEach(queue.journal.history.indices.reversed(), id: \.self) {
              Text(queue.journal.history[$0])
            }
          }.padding(.horizontal)
        }
      }
    }.frame(minHeight: 360)
  }
  private var toolbarBreadcrumbBar: some View {
    let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
    let folder = active.folder.standardizedFileURL
    let chain = ancestorFolders(of: folder)
    let insideHome = folder.path == home.path || folder.path.hasPrefix(home.path + "/")
    let displayChain: [(url: URL, label: String, icon: String?)] = {
      if insideHome {
        let homeIndex = chain.firstIndex(of: home) ?? 0
        return chain[homeIndex...].enumerated().map { idx, url in
          if idx == 0 {
            return (url, url.lastPathComponent, "house")
          }
          return (url, url.lastPathComponent, nil)
        }
      }
      return chain.enumerated().map { idx, url in
        if idx == 0 {
          return (url, FileManager.default.displayName(atPath: "/"), "internaldrive")
        }
        return (url, url.lastPathComponent, nil)
      }
    }()

    return HStack(spacing: 4) {
      if location == .files {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 2) {
            ForEach(Array(displayChain.enumerated()), id: \.element.url) { idx, segment in
              let isCurrent = idx == displayChain.count - 1
              ToolbarBreadcrumbSegment(
                label: segment.label,
                icon: segment.icon,
                isCurrent: isCurrent
              ) {
                go(segment.url, in: active)
              }
              if !isCurrent {
                Image(systemName: "chevron.right")
                  .font(.system(size: 9, weight: .semibold))
                  .foregroundStyle(.quaternary)
                  .padding(.horizontal, 1)
              }
            }
          }
          .padding(.vertical, 2)
        }
        .fixedSize(horizontal: true, vertical: false)
        .frame(maxWidth: 380, alignment: .leading)
      } else {
        HStack(spacing: 6) {
          Image(systemName: toolbarLocationIcon)
            .font(.subheadline)
            .foregroundStyle(.secondary)
          Text(toolbarLocationTitle)
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1)
        }
        .padding(.horizontal, 4)
      }
      Button {
        path = active.folder.path
        jump = true
      } label: {
        Image(systemName: "arrow.turn.down.right")
          .font(.system(size: 10, weight: .medium))
          .foregroundStyle(.tertiary)
          .padding(4)
          .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .help("Go to Folder… (⇧⌘G)")
    }
    .padding(.leading, 4)
  }

  private var toolbarLocationTitle: String {
    switch location {
    case .largeFiles: "Large Files"
    case .duplicates: "Duplicates"
    case .projects: "Developer Projects"
    case .comparison: "Compare Folders"
    case .search: currentSearch?.title ?? "Saved Search"
    case .files, nil: active.folder.lastPathComponent
    }
  }

  private var toolbarLocationIcon: String {
    switch location {
    case .largeFiles: "gauge.with.dots.needle.67percent"
    case .duplicates: "doc.on.doc"
    case .projects: "chevron.left.forwardslash.chevron.right"
    case .comparison: "rectangle.split.2x1"
    case .search: "magnifyingglass"
    case .files, nil: "folder"
    }
  }

  private var toolbarViewSwitcher: some View {
    let activeMode = currentViewMode(for: active)
    let modes: [(id: String, icon: String, tip: String)] = [
      ("Grid", "square.grid.2x2", "Grid View (⌘1)"),
      ("List", "list.bullet", "List View (⌘2)"),
      ("Columns", "rectangle.split.3x1", "Columns View (⌘3)"),
      ("Disk Usage", "chart.pie", "Disk Usage Treemap (⌘4)"),
    ]
    return Picker("View", selection: Binding(
      get: { location == .files ? activeMode : "" },
      set: { if !$0.isEmpty { setViewMode($0) } }
    )) {
      ForEach(modes, id: \.id) { mode in
        Image(systemName: mode.icon)
          .help(mode.tip)
          .tag(mode.id)
      }
    }
    .pickerStyle(.segmented)
    .labelsHidden()
  }

  @ToolbarContentBuilder
  private var mainToolbar: some ToolbarContent {
    ToolbarItemGroup(placement: .navigation) {
      Button {
        if location != .files { location = .files }
        else { travel(back: true) }
      } label: {
        Label("Back", systemImage: "chevron.left")
      }
      .disabled(location == .files && active.back.isEmpty)
      .help("Back (⌘[)")

      Button {
        travel(back: false)
      } label: {
        Label("Forward", systemImage: "chevron.right")
      }
      .disabled(location != .files || active.forward.isEmpty)
      .help("Forward (⌘])")
    }

    if #available(macOS 26.0, *) {
      ToolbarItem(placement: .navigation) {
        toolbarBreadcrumbBar
      }
      .sharedBackgroundVisibility(.hidden)
    } else {
      ToolbarItem(placement: .navigation) {
        toolbarBreadcrumbBar
      }
    }

    ToolbarItemGroup(placement: .primaryAction) {
      if !projectsVisible && !comparisonVisible && currentSearch == nil {
        toolbarViewSwitcher
      }

      if !projectsVisible && currentSearch == nil && !insightsVisible {
        Button {
          if location != .files { location = .files }
          setLayout(count == 2 && !horizontal ? 1 : 2)
        } label: {
          Label("Dual Pane", systemImage: "rectangle.split.2x1")
        }
        .keyboardShortcut("\\")
        .help("Toggle Dual Pane (⌘\\)")
      }

      if location == .files {
        Button {
          active.filtering.toggle()
        } label: {
          Label("Filter", systemImage: "magnifyingglass")
        }
        .help("Filter Folder (⌘F)")
      }

      if !projectsVisible && !comparisonVisible && currentSearch == nil && !insightsVisible {
        actionsMenu
      } else {
        Button { palette = true } label: { Label("Command Palette", systemImage: "command") }
          .keyboardShortcut("k")
      }
    }

    if #available(macOS 26.0, *) {
      ToolbarSpacer(.fixed, placement: .primaryAction)
    }

    ToolbarItem(placement: .primaryAction) {
      Button {
        showFilePreview.toggle()
      } label: {
        Label(showFilePreview ? "Hide Inspector" : "Show Inspector", systemImage: "sidebar.right")
      }
      .keyboardShortcut("p", modifiers: [.command, .shift])
      .help("Toggle Inspector (⇧⌘P)")
    }
  }

  private var splitView: some View {
    NavigationSplitView {
      sidebar
    } detail: {
      detail
    }
    .navigationTitle(toolbarLocationTitle)
    .toolbar { mainToolbar }
  }

  private var window: some View {
    splitView
      .onChange(of: pinnedSort) { _, value in UserDefaults.standard.set(value, forKey: "folderSort") }
      .onChange(of: pinned) { _, value in UserDefaults.standard.set(value, forKey: "folderViews") }
      .onChange(of: recent) { _, paths in UserDefaults.standard.set(paths, forKey: "recentFolders") }
      .onChange(of: frequentCounts) { _, counts in UserDefaults.standard.set(counts, forKey: "frequentFoldersV1") }
      .onChange(of: snapshot) { scheduleSessionSave() }
  }
  private var sheets: some View {
    window
    .sheet(item: $info) { request in FileInformation(urls: request.urls, changed: refreshPanes) }
    .sheet(item: $openWith) { request in
      if let file = request.urls.first { OpenWithPicker(file: file) { failure = $0 } }
    }
    .sheet(item: $searchEditor) { search in SavedSearchEditor(search: search, save: saveSearch) }
    .onChange(of: location) { searchSelection = []; insightsSelection = []; projectSelection = []; shelfActive = false }
    .sheet(isPresented: $batch, onDismiss: {
      if let plan = afterBatch { confirmation = plan; afterBatch = nil }
    }) {
      BatchRename(sources: selectedURLs.sorted { $0.path < $1.path }) { actions in
        let items = actions.compactMap { action -> TransferItem? in
          guard case .move(let source, let destination) = action else { return nil }
          return TransferItem(.move, source, to: destination, exact: true)
        }
        if !items.isEmpty { afterBatch = TransferPreview(title: "Batch Rename", items: items) }
      }
    }
    .sheet(isPresented: $recentsVisible) {
      RecentFiles { url in
        let pane = active
        let parent = url.deletingLastPathComponent()
        if parent != pane.folder {
          pane.back.append(pane.folder)
          pane.forward = []
        }
        Task {
          await pane.load(parent, hidden: hidden)
          pane.selection = [url]
        }
      }
    }
    .sheet(isPresented: $palette, onDismiss: {
      let action = afterPalette
      afterPalette = nil
      action?()
    }) {
      Palette(items: commands) { action in afterPalette = action }
    }
    .sheet(isPresented: $assistant, onDismiss: {
      if let plan = afterAssistant { confirmation = plan; afterAssistant = nil }
    }) {
      let otherFolder: URL? = (0..<count)
        .first(where: { $0 != slot })
        .map { tabs[$0][selected[$0]].folder }
      AssistantSheet(
        context: AgentContext(
          folder: currentSearch?.folder ?? (projectsVisible ? projectSelection.first?.deletingLastPathComponent() ?? projectFolder : nil) ?? active.folder,
          selection: selectedURLs.sorted { $0.path < $1.path },
          targetFolder: otherFolder,
          showHidden: hidden
        ),
        onApply: { actions in
          let folders = actions.filter { $0.kind == .createFolder }.sorted {
            $0.source.pathComponents.count < $1.source.pathComponents.count
          }
          let items = (folders + actions.filter { $0.kind != .createFolder }).map { $0.toTransferItem() }
          afterAssistant = TransferPreview(title: "Organize Files", items: items)
        },
        onSelect: { urls in
          guard let first = urls.first else { return }
          location = .files
          let pane = active
          let parent = first.deletingLastPathComponent()
          if parent != pane.folder {
            pane.back.append(pane.folder)
            pane.forward = []
          }
          Task {
            await pane.load(parent, hidden: hidden)
            pane.selection = Set(urls.filter { $0.deletingLastPathComponent() == parent })
          }
        }
      )
    }
    .alert("Create Quick Action", isPresented: $namingAction) {
      TextField("Action name", text: $actionName)
      Button("Copy Here") { saveQuickAction(move: false) }.disabled(actionName.isEmpty)
      Button("Move Here") { saveQuickAction(move: true) }.disabled(actionName.isEmpty)
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(active.folder.path)
    }
    .alert(renameWorkspaceFrom == nil ? "Save Workspace" : "Rename Workspace", isPresented: $namingWorkspace) {
      TextField("Workspace name", text: $workspaceName)
      Button("Save") { saveWorkspace() }.disabled(workspaceName.isEmpty)
      Button("Cancel", role: .cancel) { renameWorkspaceFrom = nil }
    }
    .alert("Rename Favorite", isPresented: Binding(get: { favoriteEditor != nil },
      set: { if !$0 { favoriteEditor = nil } }), presenting: favoriteEditor) { favorite in
      TextField("Favorite name", text: $favoriteName)
      Button("Save") {
        let name = favoriteName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        storeFavorites(favorites.map { item in
          item.id == favorite.id ? FolderFavorite(id: item.id, name: name, folder: item.folder) : item
        })
      }.disabled(favoriteName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      Button("Cancel", role: .cancel) {}
    }
    .sheet(isPresented: $jump) {
      VStack(alignment: .leading) {
        Text("Go to Folder").font(.headline)
        TextField("Folder path", text: $path)
        HStack {
          Spacer()
          Button("Cancel") { jump = false }.keyboardShortcut(.cancelAction)
          Button("Go") {
            let url = URL(
              fileURLWithPath: (path as NSString).expandingTildeInPath, relativeTo: active.folder
            ).standardizedFileURL
            jump = false
            go(url, in: active)
          }.keyboardShortcut(.defaultAction)
        }
      }.padding().frame(width: 420)
    }
  }
  private var persistentWindow: some View {
    sheets.task {
      if !sessionLoaded {
        configureFavorites()
        if restoreLastSession, let sessionData {
          do { restore(try JSONDecoder().decode(Workspace.self, from: sessionData)) }
          catch { failure = "The last workspace could not be restored. " + error.localizedDescription }
        }
        sessionLoaded = true
      }
      history = queue.jobs.contains { ![.finished, .cancelled].contains($0.state) }
      if !shelfData.isEmpty {
        do {
          stack = try JSONDecoder().decode([ShelfReference].self, from: shelfData)
          removeMovedShelfItems()
        } catch { failure = "The saved Drop Stack could not be read. " + error.localizedDescription }
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
      if restoreLastSession, sessionLoaded { sessionData = try? JSONEncoder().encode(snapshot) }
    }
    .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in refreshPanes() }
    .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in refreshPanes() }
    .onChange(of: shelfData) { _, data in
      guard let entries = try? JSONDecoder().decode([ShelfReference].self, from: data), entries != stack else { return }
      stack = entries
    }
    .onChange(of: stack) { _, value in
      guard (try? JSONDecoder().decode([ShelfReference].self, from: shelfData)) != value else { return }
      do { shelfData = try JSONEncoder().encode(value) }
      catch { failure = error.localizedDescription }
    }
    .onChange(of: queue.error) { _, error in
      if let error { failure = error; queue.error = nil }
    }
    .onChange(of: queue.jobs.flatMap(\.items).filter { $0.state == .completed }.map(\.id)) { old, new in
      let additions = Set(new).subtracting(old)
      let moved = queue.jobs.flatMap(\.items).filter {
        additions.contains($0.id) && ($0.operation == .move || $0.operation == .emptyFolder)
      }.map(\.source)
      fileClipboard.cutItems.subtract(moved)
      removeMovedShelfItems()
      if !additions.isEmpty {
        Task { await DiskUsageCache.shared.invalidate() }
      }
    }
  }
  private func removeMovedShelfItems() {
    stack.removeAll { entry in
      queue.jobs.contains { job in
        entry.added <= job.created && job.items.contains { item in
          item.state == .completed && (item.operation == .move || item.operation == .emptyFolder) &&
            item.sourceIdentity?.sameObject(as: entry.evidence) == true
        }
      }
    }
  }
  private func refreshPanes() {
    for i in 0..<count {
      let pane = tabs[i][selected[i]]
      go(pane.folder, in: pane, record: false)
    }
  }
  private var trashView: some View {
    VStack(alignment: .leading) {
      Text("Folio Trash").font(.headline)
      List(queue.journal.trashedItems) { item in
        HStack {
          Text(item.original.path).textSelection(.enabled)
          Spacer()
          Button("Locate") { NSWorkspace.shared.activateFileViewerSelecting([item.location]) }
          Button("Put Back") { queue.putBack(item); showTrash = false }
        }.buttonStyle(.borderless)
      }.overlay {
        if queue.journal.trashedItems.isEmpty { Text("No available items").foregroundStyle(.secondary) }
      }
      Button("Close") { showTrash = false }.keyboardShortcut(.cancelAction)
    }.padding().frame(width: 550, height: 300)
  }
  private var recoveryPrompts: some View {
    persistentWindow
      .sheet(isPresented: $showTrash) { trashView }
      .alert("Download to Preview", isPresented: Binding(
        get: { previewDownload != nil },
        set: { if !$0 { previewDownload = nil } }
      ), presenting: previewDownload) { request in
        Button("Download and Preview") { preview = request.urls; previewDownload = nil }
        Button("Cancel", role: .cancel) { previewDownload = nil }
      } message: { request in
        Text(request.offline.path)
      }
      .alert("File Changed Since the Operation", isPresented: Binding(
        get: { queue.undoReview != nil },
        set: { if !$0 { queue.confirmUndoReview(false) } }
      ), presenting: queue.undoReview) { _ in
        Button("Reverse Anyway") { queue.confirmUndoReview(true) }
        Button("Keep the File", role: .cancel) { queue.confirmUndoReview(false) }
      } message: { review in
        Text(review.url.path)
      }
  }
  public var body: some View {
    recoveryPrompts.sheet(item: $confirmation) { plan in
      TransferReview(title: plan.title, items: plan.items) { items in
        confirmation = nil
        submit(plan.title, items, review: false)
      }
    }
    .alert(
      "Folder Size",
      isPresented: Binding(get: { sizeResult != nil }, set: { if !$0 { sizeResult = nil } })
    ) {
      Button("OK") { sizeResult = nil }
    } message: {
      Text(sizeResult ?? "")
    }
    .background { WindowKeys(handle: handleKey).frame(width: 0, height: 0) }
    .background { QuickLookPanel(request: $preview).frame(width: 0, height: 0) }
    .alert(
      "File operation failed",
      isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
    ) {
      Button("OK") { failure = nil }
    } message: {
      Text(failure ?? "")
    }
  }
}

private struct ToolbarBreadcrumbSegment: View {
  let label: String
  let icon: String?
  let isCurrent: Bool
  let action: () -> Void
  @State private var hovering = false

  var body: some View {
    Button(action: action) {
      HStack(spacing: 4) {
        if let icon {
          Image(systemName: icon)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(isCurrent ? .primary : .secondary)
        }
        Text(label)
          .font(.system(size: 13, weight: isCurrent ? .semibold : .regular))
          .foregroundStyle(isCurrent ? .primary : (hovering ? .primary : .secondary))
          .lineLimit(1)
      }
      .padding(.horizontal, 6)
      .padding(.vertical, 3)
      .background(
        RoundedRectangle(cornerRadius: 6, style: .continuous)
          .fill(Color.primary.opacity(hovering ? 0.08 : 0))
      )
      .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
    .buttonStyle(.plain)
    .onHover { hovering = $0 }
  }
}
