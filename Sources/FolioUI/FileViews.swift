import FolioCore
import QuickLookThumbnailing
import SwiftUI

func fileRowPrecedes(_ a: Entry, _ b: Entry, order: String) -> Bool {
  if a.folder != b.folder { return a.folder }
  let descending = order.hasPrefix("-")
  let key = descending ? String(order.dropFirst()) : order
  let result: ComparisonResult
  switch key {
  case "Size": result = NSNumber(value: a.size ?? 0).compare(NSNumber(value: b.size ?? 0))
  case "Modified": result = (a.modified ?? .distantPast).compare(b.modified ?? .distantPast)
  case "Kind": result = a.url.pathExtension.localizedStandardCompare(b.url.pathExtension)
  default: result = a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent)
  }
  if result == .orderedSame {
    return a.url.path.localizedStandardCompare(b.url.path) == .orderedAscending
  }
  return descending ? result == .orderedDescending : result == .orderedAscending
}

@MainActor func copyFilePaths(_ urls: Set<URL>) {
  let board = NSPasteboard.general
  board.clearContents()
  board.setString(urls.map(\.path).sorted().joined(separator: "\n"), forType: .string)
}

struct FileLocationActions: View {
  let url: URL
  let open: () -> Void

  var body: some View {
    Button("Open", action: open)
    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    Button("Copy POSIX Path") { copyFilePaths([url]) }
  }
}

struct Thumbnail: View {
  let url: URL
  @State private var image: NSImage?
  var body: some View {
    Image(nsImage: image ?? NSWorkspace.shared.icon(forFile: url.path))
      .resizable().scaledToFit()
      .task(id: url) {
        image = nil
        guard
          let values = try? url.resourceValues(forKeys: [
            .isRegularFileKey, .ubiquitousItemDownloadingStatusKey,
          ]),
          values.isRegularFile == true, !isOffline(url, values: values)
        else { return }
        let request = QLThumbnailGenerator.Request(
          fileAt: url, size: CGSize(width: 80, height: 80),
          scale: 2, representationTypes: .thumbnail)
        let representation = try? await QLThumbnailGenerator.shared.generateBestRepresentation(
          for: request)
        if !Task.isCancelled { image = representation?.nsImage }
      }
  }
}

private struct GridTile: View {
  let entry: Entry
  let git: String?

  var body: some View {
    VStack(spacing: 4) {
      Thumbnail(url: entry.url).frame(height: 64).overlay(alignment: .bottomTrailing) {
        HStack(spacing: 3) {
          if let git { Text(git).font(.caption2.monospaced()).accessibilityLabel("Git " + git) }
          if entry.offline { Image(systemName: "icloud").accessibilityLabel("Cloud placeholder") }
          if (try? entry.url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
            Image(systemName: "link").accessibilityLabel("Symbolic link")
              .help(entry.url.resolvingSymlinksInPath().path)
          }
        }.font(.caption2).padding(3).background(.regularMaterial, in: Capsule())
        .opacity(git != nil || entry.offline || (try? entry.url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true ? 1 : 0)
      }
      Text(entry.url.lastPathComponent)
        .lineLimit(1)
        .truncationMode(.middle)
        .multilineTextAlignment(.center)
        .font(.caption)
    }.padding(3).help(entry.url.lastPathComponent)
  }
}

private final class GridCell: NSCollectionViewItem {
  private var tile: NSHostingView<GridTile>?

  override func loadView() {
    view = NSView()
    view.wantsLayer = true
  }

  func display(_ entry: Entry, git: String?) {
    let root = GridTile(entry: entry, git: git)
    if let tile {
      tile.rootView = root
      return
    }
    let tile = NSHostingView(rootView: root)
    tile.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(tile)
    NSLayoutConstraint.activate([
      tile.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      tile.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      tile.topAnchor.constraint(equalTo: view.topAnchor),
      tile.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])
    self.tile = tile
  }

  override var isSelected: Bool {
    didSet {
      view.layer?.backgroundColor =
        isSelected ? NSColor.selectedContentBackgroundColor.cgColor : nil
    }
  }
}

private final class FileCollection: NSCollectionView, FileSelectionPreviewing {
  var clearDrop: () -> Void = {}
  override func draggingExited(_ sender: (any NSDraggingInfo)?) {
    super.draggingExited(sender)
    clearDrop()
  }
  override func draggingEnded(_ sender: any NSDraggingInfo) {
    super.draggingEnded(sender)
    clearDrop()
  }
  var preview: ([IndexPath]) -> Void = { _ in }
  func previewCurrentSelection() { preview(selectionIndexPaths.sorted()) }

  override func keyDown(with event: NSEvent) {
    if event.keyCode == 49, !event.isARepeat,
      event.modifierFlags.intersection([.command, .option, .shift, .control]).isEmpty {
      previewCurrentSelection()
    } else { super.keyDown(with: event) }
  }

  var contextCommands: (Set<IndexPath>) -> [PaletteItem] = { _ in [] }
  override func menu(for event: NSEvent) -> NSMenu? {
    guard let item = indexPathForItem(at: convert(event.locationInWindow, from: nil)) else {
      return fileContextMenu(contextCommands([]))
    }
    if !selectionIndexPaths.contains(item) {
      selectionIndexPaths = [item]
    }
    return fileContextMenu(contextCommands(selectionIndexPaths))
  }
}

struct FileGrid: NSViewRepresentable {
  let index: Int
  let entries: [Entry]
  let selection: Set<URL>
  let select: (Set<URL>) -> Void
  let open: (Entry) -> Void
  let drop: ([URL], URL?, Bool) -> Void
  let contextCommands: ([Entry]) -> [PaletteItem]
  var folder: URL
  var badges: [String: String] = [:]
  var springOpen: (URL) -> Void = { _ in }
  var dropFeedback: (String?) -> Void = { _ in }
  var preview: ([URL]) -> Void = { _ in }
  var initialScroll: Double?
  var scrollChanged: (Double) -> Void = { _ in }

  func makeCoordinator() -> Coordinator { Coordinator(self) }
  func makeNSView(context: Context) -> NSScrollView {
    let collection = FileCollection(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
    collection.clearDrop = { [weak coordinator = context.coordinator] in coordinator?.clearDrop() }
    collection.identifier = .init("folio-pane-" + String(index))
    collection.registerForDraggedTypes([.fileURL])
    let layout = NSCollectionViewGridLayout()
    layout.minimumItemSize = NSSize(width: 86, height: 106)
    layout.maximumItemSize = NSSize(width: 122, height: 106)
    layout.minimumInteritemSpacing = 4
    layout.minimumLineSpacing = 4
    collection.collectionViewLayout = layout
    collection.isSelectable = true
    collection.allowsMultipleSelection = true
    collection.register(GridCell.self, forItemWithIdentifier: .init("file"))
    collection.dataSource = context.coordinator
    collection.delegate = context.coordinator
    collection.setDraggingSourceOperationMask(.copy, forLocal: false)
    collection.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
    let gesture = NSClickGestureRecognizer(
      target: context.coordinator, action: #selector(Coordinator.doubleClick(_:)))
    gesture.numberOfClicksRequired = 2
    collection.addGestureRecognizer(gesture)
    let scroll = WorkspaceScrollView(frame: collection.frame)
    scroll.hasVerticalScroller = true
    scroll.documentView = collection
    return scroll
  }
  func updateNSView(_ scroll: NSScrollView, context: Context) {
    guard let collection = scroll.documentView as? FileCollection else { return }
    collection.preview = { indices in
      preview(indices.compactMap { entries.indices.contains($0.item) ? entries[$0.item].url : nil })
    }
    collection.contextCommands = { indices in
      let clickedEntries = indices.compactMap { entries.indices.contains($0.item) ? entries[$0.item] : nil }
      if !clickedEntries.isEmpty { select(Set(clickedEntries.map(\.url))) }
      return contextCommands(clickedEntries)
    }
    let changed = context.coordinator.parent.entries != entries || context.coordinator.parent.badges != badges
    context.coordinator.parent = self
    if changed { collection.reloadData() }
    collection.selectionIndexPaths = Set(
      entries.indices.filter { selection.contains(entries[$0].url) }.map {
        IndexPath(item: $0, section: 0)
      })
    (scroll as? WorkspaceScrollView)?.updateWorkspacePosition(folder: folder,
      initial: initialScroll, hasRows: !entries.isEmpty, record: scrollChanged)
  }
  @MainActor final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate
  {
    private let hover = FileDropHover()
    func clearDrop() { hover.clear(parent.dropFeedback) }
    var parent: FileGrid
    init(_ parent: FileGrid) { self.parent = parent }
    @objc func doubleClick(_ gesture: NSClickGestureRecognizer) {
      guard let view = gesture.view as? NSCollectionView,
        let index = view.indexPathForItem(at: gesture.location(in: view))
      else { return }
      parent.open(parent.entries[index.item])
    }
    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int)
      -> Int
    { parent.entries.count }
    func collectionView(
      _ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath
    ) -> NSCollectionViewItem {
      let item = collectionView.makeItem(withIdentifier: .init("file"), for: indexPath) as! GridCell
      let entry = parent.entries[indexPath.item]
      item.display(entry, git: parent.badges[entry.url.standardizedFileURL.path])
      return item
    }
    func collectionView(
      _ collectionView: NSCollectionView, pasteboardWriterForItemAt indexPath: IndexPath
    ) -> NSPasteboardWriting? {
      parent.entries[indexPath.item].url as NSURL
    }
    func collectionView(
      _ collectionView: NSCollectionView, validateDrop info: NSDraggingInfo,
      proposedIndexPath path: AutoreleasingUnsafeMutablePointer<NSIndexPath>,
      dropOperation operation: UnsafeMutablePointer<NSCollectionView.DropOperation>
    ) -> NSDragOperation {
      let position = (path.pointee as IndexPath).item
      if !parent.entries.indices.contains(position) || !parent.entries[position].folder {
        operation.pointee = .before
      }
      let target = operation.pointee == .on && parent.entries.indices.contains(position)
        ? parent.entries[position].url : nil
      hover.update(info, folder: target, target: target ?? parent.folder,
        feedback: parent.dropFeedback, open: parent.springOpen)
      return fileDropMoves(info) ? .move : .copy
    }
    func collectionView(
      _ collectionView: NSCollectionView, acceptDrop info: NSDraggingInfo,
      indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation
    ) -> Bool {
      clearDrop()
      let urls = droppedFiles(info)
      guard !urls.isEmpty else { return false }
      let entry = parent.entries.indices.contains(indexPath.item) ? parent.entries[indexPath.item] : nil
      parent.drop(urls, dropOperation == .on && entry?.folder == true ? entry?.url : nil, fileDropMoves(info))
      return true
    }
    private func update(_ view: NSCollectionView) {
      parent.select(
        Set(
          view.selectionIndexPaths.compactMap {
            parent.entries.indices.contains($0.item) ? parent.entries[$0.item].url : nil
          }))
    }
    func collectionView(
      _ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>
    ) { update(collectionView) }
    func collectionView(
      _ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>
    ) { update(collectionView) }
  }
}

struct FolderColumn: View {
  let folder: URL
  let current: URL
  let hidden: Bool
  let navigate: (URL) -> Void
  var commands: ([Entry]) -> [PaletteItem] = { _ in [] }
  var drop: ([URL], URL) -> Void = { _, _ in }
  @State private var rows: [Entry] = []
  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 1) {
        ForEach(rows) { row in
          ColumnFolderRow(entry: row, current: current == row.url,
            navigate: navigate, commands: commands, drop: drop)
        }
      }
    }.frame(minWidth: 64, idealWidth: 125, maxWidth: 160)
      .task(id: folder.path + String(hidden)) {
        let entries = try? await Task.detached { try list(folder, hidden: hidden) }.value
        if !Task.isCancelled { rows = entries?.filter(\.folder) ?? [] }
      }
  }
}

private struct ColumnFolderRow: View {
  let entry: Entry
  let current: Bool
  let navigate: (URL) -> Void
  let commands: ([Entry]) -> [PaletteItem]
  let drop: ([URL], URL) -> Void
  @State private var hovering = false

  var body: some View {
    Button {
      navigate(entry.url)
    } label: {
      Label(entry.url.lastPathComponent, systemImage: "folder")
        .lineLimit(1)
        .truncationMode(.middle)
        .frame(maxWidth: .infinity, alignment: .leading).padding(4)
        .background(current || hovering ? Color.accentColor.opacity(0.2) : .clear)
        .help(entry.url.lastPathComponent)
    }
    .buttonStyle(.plain)
    .contextMenu {
      ForEach(commands([entry])) { Button($0.title, action: $0.action) }
    }
    .dropDestination(for: URL.self) { urls, _ in
      let files = urls.filter(\.isFileURL)
      guard !files.isEmpty else { return false }
      drop(files, entry.url)
      return true
    } isTargeted: { hovering = $0 }
    .task(id: hovering) {
      guard hovering, !current, (try? await Task.sleep(for: .milliseconds(650))) != nil else { return }
      navigate(entry.url)
    }
  }
}

struct OpenWithPicker: View {
  let file: URL
  let completed: (String?) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var selection: URL?
  @State private var options: [URL]?

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Open With").font(.headline)
        Text(file.lastPathComponent).font(.caption).foregroundStyle(.secondary)
          .lineLimit(1).truncationMode(.middle)
      }.padding(14)
      Divider()
      if let options, !options.isEmpty {
        List(options, id: \.self, selection: $selection) { app in
          Label {
            Text(FileManager.default.displayName(atPath: app.path))
          } icon: {
            Image(nsImage: NSWorkspace.shared.icon(forFile: app.path))
              .resizable().frame(width: 24, height: 24)
          }.tag(app).help(app.path)
        }.listStyle(.plain)
      } else if options == nil {
        ProgressView("Finding apps…").frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        ContentUnavailableView("No Compatible Apps", systemImage: "app.dashed")
      }
      Divider()
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Open") {
          guard let selection else { return }
          Task {
            do {
              _ = try await NSWorkspace.shared.open([file], withApplicationAt: selection, configuration: .init())
              completed(nil)
            } catch { completed(error.localizedDescription) }
          }
          dismiss()
        }.keyboardShortcut(.defaultAction).disabled(selection == nil)
      }.padding(12)
    }.frame(width: 400, height: 340)
      .task {
        let workspace = NSWorkspace.shared
        let defaultApp = workspace.urlForApplication(toOpen: file)
        options = workspace.urlsForApplications(toOpen: file).sorted {
          if $0 == defaultApp || $1 == defaultApp { return $0 == defaultApp && $1 != defaultApp }
          return $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        selection = defaultApp ?? options?.first
      }
  }
}
