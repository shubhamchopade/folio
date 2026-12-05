import FolioCore
import QuickLookThumbnailing
import SwiftUI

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

  var body: some View {
    VStack {
      Thumbnail(url: entry.url).frame(height: 64)
      Text(entry.url.lastPathComponent).lineLimit(2).font(.caption)
      if entry.offline { Image(systemName: "icloud") }
    }.padding(3)
  }
}

private final class GridCell: NSCollectionViewItem {
  private var tile: NSHostingView<GridTile>?

  override func loadView() {
    view = NSView()
    view.wantsLayer = true
  }

  func display(_ entry: Entry) {
    let root = GridTile(entry: entry)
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

private final class FileCollection: NSCollectionView {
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
  func makeCoordinator() -> Coordinator { Coordinator(self) }
  func makeNSView(context: Context) -> NSScrollView {
    let collection = FileCollection(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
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
    let scroll = NSScrollView(frame: collection.frame)
    scroll.hasVerticalScroller = true
    scroll.documentView = collection
    return scroll
  }
  func updateNSView(_ scroll: NSScrollView, context: Context) {
    guard let collection = scroll.documentView as? FileCollection else { return }
    collection.contextCommands = { indices in
      let clickedEntries = indices.compactMap { entries.indices.contains($0.item) ? entries[$0.item] : nil }
      if !clickedEntries.isEmpty { select(Set(clickedEntries.map(\.url))) }
      return contextCommands(clickedEntries)
    }
    let changed = context.coordinator.parent.entries != entries
    context.coordinator.parent = self
    if changed { collection.reloadData() }
    collection.selectionIndexPaths = Set(
      entries.indices.filter { selection.contains(entries[$0].url) }.map {
        IndexPath(item: $0, section: 0)
      })
  }
  @MainActor final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate
  {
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
      item.display(parent.entries[indexPath.item])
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
      return fileDropMoves(info) ? .move : .copy
    }
    func collectionView(
      _ collectionView: NSCollectionView, acceptDrop info: NSDraggingInfo,
      indexPath: IndexPath, dropOperation: NSCollectionView.DropOperation
    ) -> Bool {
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
  @State private var rows: [Entry] = []
  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 1) {
        ForEach(rows) { row in
          Button {
            navigate(row.url)
          } label: {
            Label(row.url.lastPathComponent, systemImage: "folder").lineLimit(1)
              .frame(maxWidth: .infinity, alignment: .leading).padding(4)
              .background(row.url == current ? Color.accentColor.opacity(0.2) : .clear)
          }.buttonStyle(.plain)
            .contextMenu { FileLocationActions(url: row.url) { navigate(row.url) } }
        }
      }
    }.frame(minWidth: 64, idealWidth: 125, maxWidth: 160)
      .task(id: folder.path + String(hidden)) {
        let entries = try? await Task.detached { try list(folder, hidden: hidden) }.value
        if !Task.isCancelled { rows = entries?.filter(\.folder) ?? [] }
      }
  }
}
