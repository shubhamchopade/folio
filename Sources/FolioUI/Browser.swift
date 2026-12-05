import FolioCore
import QuickLook
import SwiftUI

@MainActor @Observable
private final class Pane: Identifiable {
  let id = UUID()
  var folder = FileManager.default.homeDirectoryForCurrentUser
  var back: [URL] = []
  var forward: [URL] = []
  var rows: [Entry] = []
  var selection: Set<URL> = []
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

  func load(_ url: URL, hidden: Bool) async {
    revision += 1
    loading = true
    let token = revision
    if folder != url {
      selection = []
      rows = []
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
      selection = selection.filter { FileManager.default.fileExists(atPath: $0.path) }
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
  @State private var count = 1
  @State private var shelfVisible = false
  @AppStorage("defaultSort") private var defaultSort = "Name"
  @State private var pinnedSort =
    UserDefaults.standard.dictionary(forKey: "folderSort") as? [String: String] ?? [:]
  @AppStorage("defaultView") private var defaultView = "List"
  @State private var pinned =
    UserDefaults.standard.dictionary(forKey: "folderViews") as? [String: String] ?? [:]
  private enum Location { case files, projects }
  @State private var location: Location? = .files
  @AppStorage("showFilePreview") private var showFilePreview = true
  @State private var recentsVisible = false
  @State private var batch = false
  @State private var palette = false
  @State private var namingWorkspace = false
  @State private var workspaceName = ""
  @AppStorage("workspaces") private var workspaceData = Data()
  @State private var recent = UserDefaults.standard.stringArray(forKey: "recentFolders") ?? []
  @State private var bookmarks = UserDefaults.standard.stringArray(forKey: "bookmarks") ?? []
  @State private var sizeResult: String?
  @State private var templates: [URL] = []
  private var templatesFolder: URL {
    URL.applicationSupportDirectory.appending(path: "Folio/Templates")
  }
  @State private var history = false
  @AppStorage("dropShelfV1") private var shelfData = Data()
  @State private var stack: [ShelfReference] = []
  @State private var queue: TransferQueue
  @State private var confirmation: TransferPreview?
  @State private var afterPalette: TransferPreview?
  @State private var assistant = false
  @State private var openAssistantAfterPalette = false
  private struct TransferPreview: Identifiable {
    let id = UUID()
    let title: String
    let items: [TransferItem]
  }
  @State private var cutItems: Set<URL> = []
  @AppStorage("quickActions") private var quickActionData = Data()
  @State private var namingAction = false
  @State private var actionName = ""
  private var quickActions: [QuickAction] {
    (try? JSONDecoder().decode([QuickAction].self, from: quickActionData)) ?? []
  }
  @State private var cutChange: Int?
  @State private var failure: String?
  @State private var preview: URL?
  @State private var previewDownload: URL?
  @State private var showTrash = false
  @AppStorage("showHidden") private var hidden = false
  @State private var horizontal = false
  @State private var jump = false
  @State private var path = ""
  @AppStorage("showPath") private var showPath = true
  private var active: Pane { tabs[slot][selected[slot]] }
  private var projectsVisible: Bool { location == .projects }
  public init(initialFolder: URL? = nil, transferQueue: TransferQueue = .shared) {
    _queue = State(initialValue: transferQueue)
    if let initialFolder {
      _tabs = State(
        initialValue: (0..<4).map { _ in
          let pane = Pane()
          pane.folder = initialFolder
          return [pane]
        })
    }
  }

  private func go(_ url: URL, in pane: Pane, record: Bool = true) {
    if record && url != pane.folder {
      pane.back.append(pane.folder)
      pane.forward = []
      recent = Array(([url.path] + recent.filter { $0 != url.path }).prefix(30))
    }
    Task { await pane.load(url, hidden: hidden) }
  }
  private func browse(_ url: URL) {
    location = .files
    go(url, in: active)
  }
  private func quickLook(_ url: URL?) {
    guard let url else { return }
    Task {
      do {
        if try await Task.detached(operation: { try requiresDownload(url) }).value {
          previewDownload = url
        } else { preview = url }
      } catch { failure = error.localizedDescription }
    }
  }
  private func clipboard(cut: Bool, selection: Set<URL>? = nil) {
    let urls = selection ?? active.selection
    let board = NSPasteboard.general
    board.clearContents()
    board.writeObjects(urls.map { $0 as NSURL })
    cutItems = cut ? urls : []
    cutChange = cut ? board.changeCount : nil
  }
  private func paste(into folder: URL) {
    let board = NSPasteboard.general
    let urls = board.readObjects(
      forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    let cut = cutChange == board.changeCount
    transfer(cut ? urls.filter { cutItems.contains($0) } : urls, move: cut, to: folder)
  }
  private func submit(_ title: String, _ items: [TransferItem], review: Bool = true) {
    guard !items.isEmpty else { return }
    if review {
      let plan = TransferPreview(title: title, items: items)
      if palette { afterPalette = plan }
      else { confirmation = plan }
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
      var commands = [PaletteItem(title: "New Folder") { create(true, in: folder) }]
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
          if entry.folder { go(entry.url, in: pane) } else { NSWorkspace.shared.open(entry.url) }
        },
        PaletteItem(title: "Quick Look") { quickLook(entry.url) },
        PaletteItem(title: "Rename") { beginRename(urls, pane: pane) },
      ]
    }
    commands += [
      PaletteItem(title: "Copy") { clipboard(cut: false, selection: urls) },
      PaletteItem(title: "Cut") { clipboard(cut: true, selection: urls) },
      PaletteItem(title: "Duplicate") { duplicate(urls) },
      PaletteItem(title: "Copy POSIX Path") { copyFilePaths(urls) },
      PaletteItem(title: "Reveal in Finder") {
        NSWorkspace.shared.activateFileViewerSelecting(Array(urls))
      },
    ]
    commands += paneCommands(pane, index: index, selection: urls)
    commands.append(PaletteItem(title: "Move to Trash") { trash(urls) })
    return commands
  }
  private func paneView(_ pane: Pane, index: Int) -> some View {
    VStack(alignment: .leading, spacing: 0) {
      tabStrip(index: index)
      HStack {
        Button {
          go(pane.folder.deletingLastPathComponent(), in: pane)
        } label: {
          Image(systemName: "arrow.up")
        }.help("Parent folder")
        if showPath {
          ScrollView(.horizontal) {
            HStack(spacing: 3) {
              ForEach(ancestors(pane.folder), id: \.self) { url in
                Button(url.lastPathComponent.isEmpty ? "/" : url.lastPathComponent) {
                  go(url, in: pane)
                }
                .buttonStyle(.link)
                if url != pane.folder { Image(systemName: "chevron.right").font(.caption2) }
              }
            }
          }
        }
        Spacer()
        if count > 1 {
          Text(slot == index ? "Pane \(index + 1) · Active" : "Pane \(index + 1)").font(.caption)
        }
      }.padding(10)
      Divider()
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
      let mode = pinned[pane.folder.path] ?? defaultView
      if mode == "Columns" {
        HSplitView {
          let chain = ancestors(pane.folder)
          ForEach(Array(chain.dropLast().suffix(2)), id: \.self) { ancestor in
            FolderColumn(
              folder: ancestor, current: chain[chain.firstIndex(of: ancestor)! + 1], hidden: hidden
            ) { go($0, in: pane) }
          }
          fileTable(pane, index: index).overlay { paneEmptyState(pane) }
        }
      } else {
        Group {
          if mode == "Grid" && pane.editing == nil {
            FileGrid(
              index: index, entries: pane.visibleRows, selection: pane.selection,
              select: {
                pane.selection = $0
                slot = index
              },
              open: { if $0.folder { go($0.url, in: pane) } else { NSWorkspace.shared.open($0.url) } },
              drop: { urls, folder, move in transfer(urls, move: move, to: folder ?? pane.folder) },
              contextCommands: { fileContextCommands($0, in: pane, index: index) })
          } else {
            fileTable(pane, index: index)
          }
        }.overlay { paneEmptyState(pane) }
      }
      Divider()
      HStack {
        Text(pane.loading ? "Loading…" : "\(pane.visibleRows.count) items")
        if !pane.selection.isEmpty { Text("· \(pane.selection.count) selected") }
        if pane.skippedSearchItems > 0 { Text("· \(pane.skippedSearchItems) unavailable") }
      }.font(.caption).foregroundStyle(.secondary).padding(8)
    }
    .overlay { if let problem = pane.problem { Text(problem).padding().background(.regularMaterial) } }
    .dropDestination(for: URL.self) { urls, _ in
      let files = urls.filter(\.isFileURL)
      guard !files.isEmpty else { return false }
      slot = index
      transfer(files, move: false, to: pane.folder)
      return true
    }
    .simultaneousGesture(TapGesture().onEnded { slot = index })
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
      cut: cutChange == NSPasteboard.general.changeCount ? cutItems : [], editing: pane.editing,
      select: {
        guard pane.selection != $0 else { return }
        pane.selection = $0
        slot = index
      },
      open: { if $0.folder { go($0.url, in: pane) } else { NSWorkspace.shared.open($0.url) } },
      beginRename: { beginRename(pane.selection, pane: pane) },
      rename: { url, name in
        pane.editing = nil
        if let name, name != url.lastPathComponent {
          do {
            let destination = try renamedURL(for: url, name: name)
            submit("Rename", [TransferItem(.move, url, to: destination, exact: true)], review: false)
          } catch { failure = error.localizedDescription }
        }
      }, preview: { quickLook(pane.selection.first) },
      nextPane: { switchPane() },
      drop: { urls, folder, move in transfer(urls, move: move, to: folder ?? pane.folder) },
      contextCommands: { fileContextCommands($0, in: pane, index: index) }
    )
  }
  private func newTab() {
    let pane = Pane()
    pane.folder = active.folder
    tabs[slot].append(pane)
    selected[slot] = tabs[slot].count - 1
  }
  private func closeTab() {
    guard tabs[slot].count > 1 else { return }
    let index = selected[slot]
    selected[slot] = max(0, index - 1)
    tabs[slot].remove(at: index)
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
  private func ancestors(_ folder: URL) -> [URL] {
    var result = [folder]
    var url = folder
    while url.pathComponents.count > 1 {
      url.deleteLastPathComponent()
      result.append(url)
    }
    return result.reversed()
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
    paneView(tabs[index][selected[index]], index: index)
  }
  @ViewBuilder private var layout: some View {
    if count == 4 {
      VSplitView {
        HSplitView {
          panel(0)
          panel(1)
        }
        HSplitView {
          panel(2)
          panel(3)
        }
      }
    } else if count == 2 && horizontal {
      VSplitView {
        panel(0)
        panel(1)
      }
    } else {
      HSplitView {
        panel(0)
        if count == 2 { panel(1) }
      }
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
    var saved = workspaces
    saved[workspaceName] = Workspace(
      tabs: tabs.map { $0.map(\.folder) }, selected: selected,
      count: count, horizontal: horizontal, active: slot)
    do { workspaceData = try JSONEncoder().encode(saved) } catch {
      failure = error.localizedDescription
    }
  }
  private func restore(_ workspace: Workspace) {
    guard workspace.tabs.count == 4, workspace.selected.count == 4,
      [1, 2, 4].contains(workspace.count), (0..<workspace.count).contains(workspace.active),
      (0..<4).allSatisfy({ workspace.tabs[$0].indices.contains(workspace.selected[$0]) })
    else { return }
    selected = [0, 0, 0, 0]
    tabs = workspace.tabs.map {
      $0.map { url in
        let pane = Pane()
        pane.folder = url
        return pane
      }
    }
    selected = workspace.selected
    setLayout(workspace.count, horizontal: workspace.horizontal)
    slot = workspace.active
  }
  private var commands: [PaletteItem] {
    let destinations = [
      PaletteItem(title: "Files") { location = .files },
      PaletteItem(title: "Developer Projects") { location = .projects },
      PaletteItem(title: showFilePreview ? "Hide Preview" : "Show Preview") { showFilePreview.toggle() },
      PaletteItem(title: "Show Operation History") { history.toggle() },
      PaletteItem(title: "Ask Apple Intelligence…") {
        if palette { openAssistantAfterPalette = true }
        else { assistant = true }
      },
    ]
    guard !projectsVisible else { return destinations }
    var items = destinations + [
      PaletteItem(title: "Single Pane") { setLayout(1) },
      PaletteItem(title: "Dual Pane · Vertical") { setLayout(2) },
      PaletteItem(title: "Dual Pane · Horizontal") { setLayout(2, horizontal: true) },
      PaletteItem(title: "Quad Pane") { setLayout(4) },
      PaletteItem(title: "New Tab") { newTab() },
      PaletteItem(title: "Filter Folder") { active.filtering.toggle() },
      PaletteItem(title: "Show Drop Stack") { shelfVisible.toggle() },
      PaletteItem(title: "Bookmark Current Folder") {
        if !bookmarks.contains(active.folder.path) { bookmarks.append(active.folder.path) }
      },
      PaletteItem(title: "Save Workspace…") { namingWorkspace = true },
    ]
    for path in bookmarks {
      items.append(
        PaletteItem(title: "Bookmark · " + path) { go(URL(fileURLWithPath: path), in: active) })
    }
    for path in recent {
      items.append(
        PaletteItem(title: "Recent · " + path) { go(URL(fileURLWithPath: path), in: active) })
    }
    for (name, workspace) in workspaces.sorted(by: { $0.key < $1.key }) {
      items.append(PaletteItem(title: "Workspace · " + name) { restore(workspace) })
    }
    if !active.selection.isEmpty { items += paneCommands(active, index: slot) }
    return items
  }
  private func compressStack(_ sources: [URL]) {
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
      if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
      {
        NSWorkspace.shared.open(
          [active.folder], withApplicationAt: app, configuration: .init(),
          completionHandler: { _, _ in })
      }
    }
    Button("Move Clipboard Items Here") {
      let urls =
        NSPasteboard.general.readObjects(
          forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
      transfer(urls, move: true)
    }.keyboardShortcut("v", modifiers: [.option, .command])
    Button("New File") {
      create(false)
    }.keyboardShortcut("n")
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
    if projectsVisible {
      switch (flags, key) {
      case (.command, "k"): palette = true
      case ([.command, .shift], "h"): history.toggle()
      case ([.command, .shift], "."), ([.command, .shift], ">"): hidden.toggle()
      default: return false
      }
      return true
    }
    switch (flags, key) {
    case (.command, "k"): palette = true
    case ([], " "): quickLook(active.selection.first)
    case (.command, "f"): active.filtering.toggle()
    case (.command, "t"): newTab()
    case (.command, "w") where tabs[slot].count > 1: closeTab()
    case (.command, "c") where !active.selection.isEmpty: clipboard(cut: false)
    case (.command, "x") where !active.selection.isEmpty: clipboard(cut: true)
    case (.command, "v"), ([.command, .option], "v"):
      let board = NSPasteboard.general
      let urls =
        board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        as? [URL] ?? []
      let cut = cutChange == board.changeCount
      transfer(
        cut ? urls.filter { cutItems.contains($0) } : urls, move: cut || flags.contains(.option))
    case (.command, "z"): queue.reverse(redo: false)
    case ([.command, .shift], "z"): queue.reverse(redo: true)
    case ([.command, .shift], "h"): history.toggle()
    case ([.command, .shift], "b"): shelfVisible.toggle()
    case ([.command, .shift], "s"): stage(active.selection)
    case ([.command, .shift], "."), ([.command, .shift], ">"): hidden.toggle()
    case ([.command, .shift], "g"):
      path = active.folder.path
      jump = true
    case ([.command, .option], "p"): showPath.toggle()
    case ([.command, .option], "c"):
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(
        active.selection.map(\.path).sorted().joined(separator: "\n"), forType: .string)
    case (.command, "["): travel(back: true)
    case (.command, "]"): travel(back: false)
    case ([.command, .shift], "n"):
      create(true)
    case (.command, _) where event.keyCode == 51:
      trash()
    case (.command, "n"):
      create(false)
    case (.command, "d") where !active.selection.isEmpty: duplicate(active.selection)
    case (.command, "\\"): setLayout(count == 2 && !horizontal ? 1 : 2)
    case ([.command, .shift], "|"), ([.command, .shift], "\\"):
      setLayout(count == 2 && horizontal ? 1 : 2, horizontal: true)
    case ([], "\t") where count > 1: switchPane()
    default: return false
    }
    return true
  }
  private func switchPane() {
    slot = (slot + 1) % count
    let target = NSUserInterfaceItemIdentifier("folio-pane-" + String(slot))
    func locate(_ view: NSView) -> NSView? {
      if view.identifier == target { return view }
      for child in view.subviews { if let result = locate(child) { return result } }
      return nil
    }
    if let window = NSApp.keyWindow, let root = window.contentView, let view = locate(root) {
      window.makeFirstResponder(view)
    }
  }
  private var actionsMenu: some View {
    Menu {
      Button("Command Palette…") { palette = true }.keyboardShortcut("k")
      Button("Batch Rename…") { batch = true }.disabled(active.selection.isEmpty)
      Menu("View") {
        ForEach(["List", "Grid", "Columns"], id: \.self) { mode in
          Button(mode) {
            if pinned[active.folder.path] != nil {
              pinned[active.folder.path] = mode
            } else {
              defaultView = mode
            }
          }
        }
        Toggle(
          "Pin View to Folder",
          isOn: Binding(
            get: { pinned[active.folder.path] != nil },
            set: {
              pinned[active.folder.path] = $0 ? defaultView : nil
              pinnedSort[active.folder.path] = $0 ? defaultSort : nil
            }))
      }
      if count > 1 { Menu("Transfer to Pane") { paneActions(active, index: slot) } }
      toolsMenu
      navigationActions
      Button("New Tab") { newTab() }.keyboardShortcut("t")
      Button("Close Tab") { closeTab() }.keyboardShortcut("w")
        .disabled(tabs[slot].count < 2)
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
      Button("Quick Look") { quickLook(active.selection.first) }.keyboardShortcut(
        .space, modifiers: [])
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
      Label("File Actions", systemImage: "ellipsis.circle")
    }
  }
  private var sidebar: some View {
    List(selection: $location) {
      Label("Files", systemImage: "folder").tag(Location.files)
      Label("Developer Projects", systemImage: "chevron.left.forwardslash.chevron.right")
        .tag(Location.projects)
      Section("Favorites") {
        Button {
          location = .files
          recentsVisible = true
        } label: {
          Label("Recents", systemImage: "clock")
        }.buttonStyle(.plain)
        ForEach(["Home", "Desktop", "Documents", "Downloads"], id: \.self) { name in
          Button {
            let home = FileManager.default.homeDirectoryForCurrentUser
            browse(name == "Home" ? home : home.appendingPathComponent(name))
          } label: {
            Label(
              name,
              systemImage: [
                "Desktop": "desktopcomputer", "Documents": "doc",
                "Downloads": "arrow.down.circle",
              ][name] ?? "house")
          }.buttonStyle(.plain)
        }
      }
      let cloud = FileManager.default.homeDirectoryForCurrentUser.appending(
        path: "Library/Mobile Documents/com~apple~CloudDocs")
      if FileManager.default.fileExists(atPath: cloud.path) {
        Button {
          browse(cloud)
        } label: {
          Label("iCloud Drive", systemImage: "icloud")
        }.buttonStyle(.plain)
      }
      DisclosureGroup("Recent Folders") {
        ForEach(recent, id: \.self) { path in
          Button(URL(fileURLWithPath: path).lastPathComponent) {
            browse(URL(fileURLWithPath: path))
          }.help(path)
        }
      }
      Section("Volumes") {
        ForEach(
          FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: nil, options: .skipHiddenVolumes) ?? [], id: \.self
        ) { volume in
          Button {
            browse(volume)
          } label: {
            Label(
              FileManager.default.displayName(atPath: volume.path), systemImage: "externaldrive")
          }.buttonStyle(.plain)
        }
      }
    }.navigationSplitViewColumnWidth(196)
  }
  private var fileInspector: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(active.selection.isEmpty ? "Current Folder" : "Preview").font(.headline)
        .padding(.horizontal, 12).frame(height: 38)
        .frame(maxWidth: .infinity, alignment: .leading)
      Divider()
      Group {
        if active.selection.count == 1, let url = active.selection.first {
          let pane = active
          let modified = pane.visibleRows.first(where: { $0.url == url })?.modified
          FilePreview(url: url, hidden: hidden, modified: modified) { folder in
            go(folder, in: pane)
          }.id(url)
        } else if active.selection.isEmpty {
          currentFolderPreview
        } else {
          selectionPreview
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color(nsColor: .controlBackgroundColor))
  }

  private var currentFolderPreview: some View {
    let pane = active
    return ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 8) {
          Image(nsImage: NSWorkspace.shared.icon(forFile: pane.folder.path))
            .resizable().aspectRatio(contentMode: .fit).frame(width: 28, height: 28)
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 3) {
            Text(pane.folder.path == "/" ? "/" : pane.folder.lastPathComponent)
              .font(.headline).lineLimit(1).truncationMode(.middle)
            if pane.loading {
              Text("Loading…").font(.caption).foregroundStyle(.secondary)
            } else if pane.problem == nil {
              Text(previewItemCount(pane.rows.count)).font(.caption).foregroundStyle(.secondary)
            }
          }
        }
        PreviewFact(label: "Path", value: previewPath(pane.folder))
        if let problem = pane.problem {
          Text(problem).font(.callout).foregroundStyle(.secondary)
        } else if !pane.visibleRows.isEmpty {
          Text("Select an item to preview it.").font(.callout).foregroundStyle(.secondary)
        }
      }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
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
      if projectsVisible {
        ProjectWorkspace(showPreview: $showFilePreview, showHidden: hidden, browse: browse)
      } else {
        HSplitView {
          layout.frame(minWidth: showFilePreview ? 284 : nil, idealWidth: 544, maxWidth: .infinity)
          if showFilePreview {
            fileInspector.frame(minWidth: 260, idealWidth: 326, maxWidth: .infinity)
              .layoutPriority(-1)
          }
        }
      }
      if shelfVisible && !projectsVisible {
        Divider()
        DropShelf(entries: $stack) { urls, action in
          switch action {
          case "Compress Here": compressStack(urls)
          default: transfer(urls, move: action == "Move Here")
          }
        } failure: { failure = $0 }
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
  private var window: some View {
    NavigationSplitView {
      sidebar
    } detail: {
      detail
    }
    .toolbar {
      if !projectsVisible {
        Button {
          setLayout(count == 2 && !horizontal ? 1 : 2)
        } label: {
          Label("Split Pane", systemImage: "rectangle.split.2x1")
        }.keyboardShortcut("\\")
      }
      Button {
        showFilePreview.toggle()
      } label: {
        Label(showFilePreview ? "Hide Preview" : "Show Preview", systemImage: "sidebar.right")
      }
      .keyboardShortcut("p", modifiers: [.command, .shift])
      Button {
        assistant = true
      } label: {
        Label("Assistant", systemImage: "sparkles")
      }
      .keyboardShortcut("i", modifiers: .command)
      Button {
        history.toggle()
      } label: {
        Label("History", systemImage: "clock.arrow.circlepath")
      }
      .keyboardShortcut("h", modifiers: [.shift, .command])
      if !projectsVisible { actionsMenu }
    }
    .onChange(of: pinnedSort) { _, value in UserDefaults.standard.set(value, forKey: "folderSort") }
    .onChange(of: pinned) { _, value in UserDefaults.standard.set(value, forKey: "folderViews") }
    .onChange(of: recent) { _, paths in UserDefaults.standard.set(paths, forKey: "recentFolders") }
    .onChange(of: bookmarks) { _, paths in UserDefaults.standard.set(paths, forKey: "bookmarks") }
  }
  private var sheets: some View {
    window.sheet(isPresented: $batch) {
      BatchRename(sources: active.selection.sorted { $0.path < $1.path }) { actions in
        submit("Batch Rename", actions.compactMap {
          guard case .move(let source, let destination) = $0 else { return nil }
          return TransferItem(.move, source, to: destination, exact: true)
        }, review: false)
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
      if let plan = afterPalette {
        confirmation = plan
        afterPalette = nil
      }
      if openAssistantAfterPalette {
        openAssistantAfterPalette = false
        assistant = true
      }
    }) { Palette(items: commands) }
    .sheet(isPresented: $assistant) {
      let otherFolder: URL? = (0..<count)
        .first(where: { $0 != slot })
        .map { tabs[$0][selected[$0]].folder }
      AssistantSheet(
        context: AgentContext(
          folder: active.folder,
          selection: active.selection.sorted { $0.path < $1.path },
          targetFolder: otherFolder,
          showHidden: hidden
        ),
        onApply: { actions in
          let items = actions.map { $0.toTransferItem() }
          submit("Apple Intelligence", items, review: false)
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
    .alert("Save Workspace", isPresented: $namingWorkspace) {
      TextField("Workspace name", text: $workspaceName)
      Button("Save") { saveWorkspace() }.disabled(workspaceName.isEmpty)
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
      history = queue.jobs.contains { ![.finished, .cancelled].contains($0.state) }
      if !shelfData.isEmpty {
        do {
          stack = try JSONDecoder().decode([ShelfReference].self, from: shelfData)
          removeMovedShelfItems()
        } catch { failure = "The saved Drop Stack could not be read. " + error.localizedDescription }
      }
    }
    .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in refreshPanes() }
    .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in refreshPanes() }
    .onChange(of: stack) { _, value in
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
      cutItems.subtract(moved)
      removeMovedShelfItems()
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
      ), presenting: previewDownload) { url in
        Button("Download and Preview") { preview = url; previewDownload = nil }
        Button("Cancel", role: .cancel) { previewDownload = nil }
      } message: { url in
        Text(url.path)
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
      VStack(alignment: .leading) {
        Text(plan.title + " · \(plan.items.count) items").font(.headline)
        List(plan.items) { item in
          ForEach(item.sources, id: \.self) { url in Text(url.path) }
          if let destination = item.destination { Text("To " + destination.path) }
        }.frame(height: 150)
        HStack {
          Spacer()
          Button("Cancel") { confirmation = nil }.keyboardShortcut(.cancelAction)
          Button("Start") {
            confirmation = nil
            submit(plan.title, plan.items, review: false)
          }.keyboardShortcut(.defaultAction)
        }
      }.padding().frame(width: 580)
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
    .background { QuickLookPanel(url: $preview).frame(width: 0, height: 0) }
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
