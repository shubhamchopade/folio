import FolioCore
import SwiftUI

@MainActor func fileDropMoves(_ info: NSDraggingInfo) -> Bool {
  info.draggingSourceOperationMask.contains(.move) &&
    (info.draggingSource is NSTableView || info.draggingSource is NSCollectionView) &&
    !NSEvent.modifierFlags.contains(.option)
}

@MainActor func droppedFiles(_ info: NSDraggingInfo) -> [URL] {
  info.draggingPasteboard.readObjects(
    forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
}

@MainActor func fileContextMenu(_ actions: [PaletteItem]) -> NSMenu? {
  guard !actions.isEmpty else { return nil }
  let menu = NSMenu()
  for action in actions { menu.addItem(FileMenuItem(action)) }
  return menu
}

private final class FileMenuItem: NSMenuItem {
  let execute: () -> Void
  init(_ command: PaletteItem) {
    execute = command.action
    super.init(title: command.title, action: #selector(invoke), keyEquivalent: "")
    target = self
  }
  required init(coder: NSCoder) { fatalError("Folio menus are created in code.") }
  @objc private func invoke() { execute() }
}

private final class FileList: NSOutlineView, FileSelectionPreviewing {
  private var marquee: NSRect?
  override func mouseDown(with event: NSEvent) {
    let origin = convert(event.locationInWindow, from: nil)
    guard row(at: origin) < 0, let window else {
      super.mouseDown(with: event)
      return
    }
    window.makeFirstResponder(self)
    let previous = event.modifierFlags.contains(.command) ? selectedRowIndexes : IndexSet()
    selectRowIndexes(previous, byExtendingSelection: false)
    while let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
      if next.type == .leftMouseUp { break }
      autoscroll(with: next)
      let point = convert(next.locationInWindow, from: nil)
      let rect = NSRect(
        x: min(point.x, origin.x), y: min(point.y, origin.y),
        width: max(1, abs(point.x - origin.x)), height: max(1, abs(point.y - origin.y)))
      marquee = rect
      let range = rows(in: rect)
      var indices = previous
      if range.location != NSNotFound, let rows = Range(range) {
        indices.formUnion(IndexSet(integersIn: rows))
      }
      selectRowIndexes(indices, byExtendingSelection: false)
      needsDisplay = true
    }
    marquee = nil
    needsDisplay = true
  }
  override func draw(_ dirtyRect: NSRect) {
    super.draw(dirtyRect)
    if let marquee {
      NSColor.controlAccentColor.withAlphaComponent(0.15).setFill()
      NSBezierPath(rect: marquee).fill()
      NSColor.controlAccentColor.setStroke()
      NSBezierPath(rect: marquee).stroke()
    }
  }
  var contextCommands: ([Entry]) -> [PaletteItem] = { _ in [] }
  override func menu(for event: NSEvent) -> NSMenu? {
    let row = row(at: convert(event.locationInWindow, from: nil))
    guard row >= 0 else { return fileContextMenu(contextCommands([])) }
    if !selectedRowIndexes.contains(row) {
      selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    }
    let entries = selectedRowIndexes.compactMap { (item(atRow: $0) as? FileTreeNode)?.entry }
    return fileContextMenu(contextCommands(entries))
  }
  var clearDrop: () -> Void = {}
  override func draggingExited(_ sender: (any NSDraggingInfo)?) {
    super.draggingExited(sender)
    clearDrop()
  }
  override func draggingEnded(_ sender: any NSDraggingInfo) {
    super.draggingEnded(sender)
    clearDrop()
  }
  var rename: () -> Void = {}
  var preview: ([URL]) -> Void = { _ in }
  var nextPane: () -> Void = {}
  func previewCurrentSelection() {
    let urls = selectedRowIndexes.compactMap { (item(atRow: $0) as? FileTreeNode)?.entry.url }
    preview(urls)
  }

  override func keyDown(with event: NSEvent) {
    switch event.keyCode {
    case 36: rename()
    case 49 where !event.isARepeat && event.modifierFlags.intersection([.command, .option, .shift, .control]).isEmpty:
      previewCurrentSelection()
    case 48: nextPane()
    default: super.keyDown(with: event)
    }
  }
}

@MainActor
private final class FileTreeNode {
  var entry: Entry
  var children: [FileTreeNode]?
  var loading = false
  init(entry: Entry) { self.entry = entry }
}

struct FileTable: NSViewRepresentable {
  let index: Int
  let folder: URL
  let hidden: Bool
  let sortOrder: String
  let changeSort: (String) -> Void
  let entries: [Entry]
  let selected: Set<URL>
  let cut: Set<URL>
  let editing: URL?
  let select: (Set<URL>) -> Void
  let open: (Entry) -> Void
  let beginRename: () -> Void
  let rename: (URL, String?) -> Void
  let preview: ([URL]) -> Void
  let nextPane: (NSWindow?) -> Void
  let drop: ([URL], URL?, Bool) -> Void
  let contextCommands: ([Entry]) -> [PaletteItem]
  var badges: [String: String] = [:]
  var springOpen: (URL) -> Void = { _ in }
  var dropFeedback: (String?) -> Void = { _ in }

  var initialScroll: Double?
  var scrollChanged: (Double) -> Void = { _ in }

  func makeCoordinator() -> Coordinator { Coordinator(self) }
  func makeNSView(context: Context) -> NSScrollView {
    let outline = FileList()
    outline.identifier = .init("folio-pane-" + String(index))
    let controller = context.coordinator
    outline.clearDrop = { [weak controller] in controller?.clearDrop() }
    var nameColumn: NSTableColumn?
    for (name, width, minWidth) in [
      ("Name", 280, 140), ("Size", 85, 64), ("Modified", 185, 110), ("Kind", 95, 60),
    ] {
      let column = NSTableColumn(identifier: .init(name))
      column.title = name
      column.width = CGFloat(width)
      column.minWidth = CGFloat(minWidth)
      column.sortDescriptorPrototype = NSSortDescriptor(key: name, ascending: true)
      outline.addTableColumn(column)
      if name == "Name" { nameColumn = column }
    }
    outline.outlineTableColumn = nameColumn
    outline.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
    outline.indentationPerLevel = 16
    outline.allowsMultipleSelection = true
    outline.usesAlternatingRowBackgroundColors = false
    outline.allowsTypeSelect = true
    outline.rowHeight = 25
    outline.autosaveName = "Folio file list v2"
    outline.autosaveTableColumns = true
    outline.dataSource = controller
    outline.delegate = controller
    outline.target = controller
    outline.doubleAction = #selector(Coordinator.activate(_:))
    outline.registerForDraggedTypes([.fileURL])
    outline.setDraggingSourceOperationMask([.copy, .move], forLocal: true)
    outline.setDraggingSourceOperationMask(.copy, forLocal: false)
    let scroll = WorkspaceScrollView()
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = true
    scroll.documentView = outline
    return scroll
  }
  func updateNSView(_ scroll: NSScrollView, context: Context) {
    guard let outline = scroll.documentView as? FileList else { return }
    let c = context.coordinator
    let folderChanged = c.folder != folder
    let hiddenChanged = c.hidden != hidden
    let sortChanged = c.parent.sortOrder != sortOrder || outline.sortDescriptors.isEmpty
    let reload = folderChanged || hiddenChanged || sortChanged || c.source != entries || c.parent.cut != cut || c.parent.badges != badges
    c.parent = self
    c.folder = folder
    c.hidden = hidden
    outline.rename = beginRename
    outline.preview = preview
    outline.nextPane = { [weak outline] in nextPane(outline?.window) }
    outline.contextCommands = contextCommands
    c.updating = true
    defer { c.updating = false }
    if sortChanged {
      let descending = sortOrder.hasPrefix("-")
      let key = descending ? String(sortOrder.dropFirst()) : sortOrder
      outline.sortDescriptors = [NSSortDescriptor(key: key, ascending: !descending)]
    }
    if folderChanged {
      c.resetTree()
    }
    if reload {
      c.source = entries
      c.syncRootNodes(entries, in: outline)
      if hiddenChanged && !folderChanged {
        c.reloadExpandedFolders(in: outline)
      }
    }
    (scroll as? WorkspaceScrollView)?.updateWorkspacePosition(folder: folder,
      initial: initialScroll, hasRows: !entries.isEmpty, record: scrollChanged)
    c.applySelection(selected, in: outline)
    if let editing, c.editing != editing, let row = c.row(for: editing, in: outline) {
      c.editing = editing
      outline.scrollRowToVisible(row)
      let column = outline.column(withIdentifier: .init("Name"))
      if let field =
        (outline.view(atColumn: column, row: row, makeIfNecessary: true) as? NSTableCellView)?
        .textField
      {
        field.stringValue = editing.lastPathComponent
        field.cell?.isScrollable = true
        field.isEditable = true
        outline.window?.makeFirstResponder(field)
        field.selectText(nil)
      }
    }
  }
  @MainActor
  final class Coordinator: NSObject, NSOutlineViewDelegate, NSOutlineViewDataSource, NSTextFieldDelegate
  {
    private let hover = FileDropHover()
    func clearDrop() { hover.clear(parent.dropFeedback) }
    var parent: FileTable
    var folder: URL
    var hidden: Bool
    var source: [Entry]?
    private var rootNodes: [FileTreeNode] = []
    private var nodesByURL: [URL: FileTreeNode] = [:]
    private var watches: [URL: DirectoryWatch] = [:]
    private var loadGeneration = 0
    var editing: URL?
    var updating = false
    init(_ parent: FileTable) {
      self.parent = parent
      self.folder = parent.folder
      self.hidden = parent.hidden
    }
    func resetTree() {
      loadGeneration += 1
      watches.removeAll()
      nodesByURL.removeAll()
      rootNodes.removeAll()
    }
    private func node(for entry: Entry) -> FileTreeNode {
      let key = entry.url.standardizedFileURL
      if let existing = nodesByURL[key] {
        existing.entry = entry
        return existing
      }
      let created = FileTreeNode(entry: entry)
      nodesByURL[key] = created
      return created
    }
    private func sortNodes(_ nodes: inout [FileTreeNode], using sort: NSSortDescriptor?) {
      let order = (sort?.ascending == false ? "-" : "") + (sort?.key ?? "Name")
      nodes.sort { fileRowPrecedes($0.entry, $1.entry, order: order) }
      for node in nodes where node.children != nil {
        sortNodes(&node.children!, using: sort)
      }
    }
    func syncRootNodes(_ entries: [Entry], in outline: NSOutlineView) {
      rootNodes = entries.map { node(for: $0) }
      sortNodes(&rootNodes, using: outline.sortDescriptors.first)
      outline.reloadData()
    }
    func reloadExpandedFolders(in outline: NSOutlineView) {
      for url in Array(watches.keys) {
        if let node = nodesByURL[url], outline.isItemExpanded(node) {
          loadChildren(for: node, in: outline)
        } else {
          watches.removeValue(forKey: url)
        }
      }
    }
    func applySelection(_ selected: Set<URL>, in outline: NSOutlineView) {
      var indices = IndexSet()
      for row in 0..<outline.numberOfRows {
        if let node = outline.item(atRow: row) as? FileTreeNode, selected.contains(node.entry.url) {
          indices.insert(row)
        }
      }
      if outline.selectedRowIndexes != indices {
        outline.selectRowIndexes(indices, byExtendingSelection: false)
      }
    }
    func row(for url: URL, in outline: NSOutlineView) -> Int? {
      for row in 0..<outline.numberOfRows {
        if let node = outline.item(atRow: row) as? FileTreeNode, node.entry.url == url {
          return row
        }
      }
      return nil
    }
    private func loadChildren(for node: FileTreeNode, in outline: NSOutlineView) {
      let url = node.entry.url
      let key = url.standardizedFileURL
      let includeHidden = hidden
      let generation = loadGeneration
      node.loading = true
      watches[key] = DirectoryWatch(url) { [weak self, weak outline, weak node] in
        Task { @MainActor in
          guard let self, let outline, let node, self.loadGeneration == generation,
            outline.isItemExpanded(node) else { return }
          self.loadChildren(for: node, in: outline)
        }
      }
      Task { @MainActor [weak self, weak outline, weak node] in
        let entries = (try? await Task.detached { try list(url, hidden: includeHidden) }.value) ?? []
        guard let self, let outline, let node, self.loadGeneration == generation else { return }
        node.loading = false
        guard outline.isItemExpanded(node) else { return }
        var children = entries.map { self.node(for: $0) }
        self.sortNodes(&children, using: outline.sortDescriptors.first)
        node.children = children
        self.updating = true
        outline.reloadItem(node, reloadChildren: true)
        self.applySelection(self.parent.selected, in: outline)
        self.updating = false
      }
    }
    private func removeDescendantWatches(under node: FileTreeNode) {
      watches.removeValue(forKey: node.entry.url.standardizedFileURL)
      if let children = node.children {
        for child in children { removeDescendantWatches(under: child) }
      }
    }
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
      if let node = item as? FileTreeNode { return node.children?.count ?? 0 }
      return rootNodes.count
    }
    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
      if let node = item as? FileTreeNode { return node.children![index] }
      return rootNodes[index]
    }
    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
      guard let node = item as? FileTreeNode else { return false }
      return node.entry.folder && !node.entry.offline
    }
    func outlineViewItemWillExpand(_ notification: Notification) {
      guard let outline = notification.object as? NSOutlineView,
        let node = notification.userInfo?["NSObject"] as? FileTreeNode else { return }
      if node.children == nil && !node.loading {
        loadChildren(for: node, in: outline)
      }
    }
    func outlineViewItemDidCollapse(_ notification: Notification) {
      guard let node = notification.userInfo?["NSObject"] as? FileTreeNode else { return }
      removeDescendantWatches(under: node)
      node.children = nil
    }
    func outlineView(
      _ outlineView: NSOutlineView, sortDescriptorsDidChange oldDescriptors: [NSSortDescriptor]
    ) {
      guard !updating, let descriptor = outlineView.sortDescriptors.first, let key = descriptor.key
      else { return }
      parent.changeSort((descriptor.ascending ? "" : "-") + key)
      Task { @MainActor in
        updating = true
        sortNodes(&rootNodes, using: outlineView.sortDescriptors.first)
        outlineView.reloadData()
        applySelection(parent.selected, in: outlineView)
        updating = false
      }
    }
    @objc func activate(_ sender: NSOutlineView) {
      let row = sender.clickedRow
      if row >= 0, let node = sender.item(atRow: row) as? FileTreeNode {
        parent.open(node.entry)
      }
    }
    func outlineViewSelectionDidChange(_ notification: Notification) {
      guard !updating, let outline = notification.object as? NSOutlineView else { return }
      parent.select(
        Set(outline.selectedRowIndexes.compactMap {
          (outline.item(atRow: $0) as? FileTreeNode)?.entry.url
        }))
    }
    func outlineView(
      _ outlineView: NSOutlineView, typeSelectStringFor tableColumn: NSTableColumn?, item: Any
    ) -> String? { (item as? FileTreeNode)?.entry.url.lastPathComponent }
    func outlineView(_ outlineView: NSOutlineView, viewFor column: NSTableColumn?, item: Any) -> NSView? {
      guard let id = column?.identifier, let node = item as? FileTreeNode else { return nil }
      let cell =
        outlineView.makeView(withIdentifier: id, owner: self) as? NSTableCellView ?? NSTableCellView()
      let isName = id.rawValue == "Name"
      if cell.textField == nil {
        cell.identifier = id
        cell.clipsToBounds = true
        let field = NSTextField(labelWithString: "")
        field.lineBreakMode = isName ? .byTruncatingMiddle : .byTruncatingTail
        field.usesSingleLineMode = true
        field.maximumNumberOfLines = 1
        field.cell?.isScrollable = false
        field.cell?.truncatesLastVisibleLine = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.translatesAutoresizingMaskIntoConstraints = false
        cell.addSubview(field)
        cell.textField = field
        var leading = cell.leadingAnchor
        if isName {
          let icon = NSImageView()
          icon.translatesAutoresizingMaskIntoConstraints = false
          cell.addSubview(icon)
          cell.imageView = icon
          NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: leading),
            icon.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 18),
            icon.heightAnchor.constraint(equalToConstant: 18),
          ])
          leading = icon.trailingAnchor
        }
        NSLayoutConstraint.activate([
          field.leadingAnchor.constraint(equalTo: leading, constant: 4),
          field.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -4),
          field.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
        ])
      }
      let entry = node.entry
      let label: String
      var accessibilityLabel: String?
      switch id.rawValue {
      case "Name":
        label = entry.url.lastPathComponent
        cell.imageView?.image = NSWorkspace.shared.icon(forFile: entry.url.path)
        let link = (try? entry.url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true
        let git = parent.badges[entry.url.standardizedFileURL.path]
        let decorations = [
          git,
          entry.offline ? "icloud" : nil,
          link ? "link" : nil,
        ].compactMap { $0 }
        if let field = cell.textField, !field.isEditable {
          let paragraph = NSMutableParagraphStyle()
          paragraph.lineBreakMode = .byTruncatingMiddle
          let baseAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
            .paragraphStyle: paragraph,
          ]
          let decorated = NSMutableAttributedString(string: label, attributes: baseAttributes)
          for badge in decorations {
            decorated.append(NSAttributedString(string: "  ", attributes: baseAttributes))
            if let icon = ["icloud", "link"].contains(badge)
              ? NSImage(systemSymbolName: badge, accessibilityDescription: badge == "link" ? "Symbolic link" : "Cloud placeholder") : nil {
              let attachment = NSTextAttachment()
              attachment.image = icon
              attachment.bounds = NSRect(x: 0, y: -1, width: 13, height: 13)
              decorated.append(NSAttributedString(attachment: attachment))
            } else {
              decorated.append(NSAttributedString(string: badge, attributes: [
                .foregroundColor: NSColor.secondaryLabelColor,
                .font: NSFont.monospacedSystemFont(ofSize: 10, weight: .semibold),
                .paragraphStyle: paragraph,
              ]))
            }
          }
          field.attributedStringValue = decorated
        }
        let hints = [git.map { "Git " + $0 }, entry.offline ? "Cloud placeholder" : nil,
          link ? "Links to " + entry.url.resolvingSymlinksInPath().path : nil].compactMap { $0 }
        cell.toolTip = ([label] + hints).joined(separator: " · ")
        accessibilityLabel = ([label] + hints).joined(separator: ", ")
      case "Modified":
        label = entry.modified?.formatted(date: .abbreviated, time: .shortened) ?? "—"
      case "Kind": label = entry.folder ? "Folder" : entry.url.pathExtension.uppercased()
      default:
        label =
          entry.folder
          ? "—"
          : ByteCountFormatter.string(fromByteCount: Int64(entry.size ?? 0), countStyle: .file)
      }
      if !isName {
        cell.textField?.stringValue = label
        cell.textField?.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        cell.toolTip = label == "—" || label.isEmpty ? nil : label
      }
      cell.textField?.setAccessibilityLabel(accessibilityLabel ?? label)
      cell.textField?.cell?.isScrollable = false
      cell.textField?.isEditable = false
      cell.textField?.delegate = self
      cell.alphaValue = parent.cut.contains(entry.url) ? 0.5 : 1
      return cell
    }
    func controlTextDidEndEditing(_ obj: Notification) {
      guard let url = editing, let field = obj.object as? NSTextField else { return }
      editing = nil
      field.isEditable = false
      field.cell?.isScrollable = false
      let cancelled = obj.userInfo?["NSTextMovement"] as? Int == NSTextMovement.cancel.rawValue
      let proposed = field.stringValue
      field.stringValue = url.lastPathComponent
      parent.rename(url, cancelled ? nil : proposed)
    }
    func outlineView(_ outlineView: NSOutlineView, pasteboardWriterForItem item: Any)
      -> NSPasteboardWriting?
    { (item as? FileTreeNode)?.entry.url as NSURL? }
    func outlineView(
      _ outlineView: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?,
      proposedChildIndex index: Int
    ) -> NSDragOperation {
      let target = (item as? FileTreeNode).flatMap { $0.entry.folder ? $0.entry.url : nil }
      hover.update(info, folder: target, target: target ?? parent.folder,
        feedback: parent.dropFeedback, open: parent.springOpen)
      if let node = item as? FileTreeNode, node.entry.folder {
        if index != NSOutlineViewDropOnItemIndex {
          outlineView.setDropItem(node, dropChildIndex: NSOutlineViewDropOnItemIndex)
        }
      } else {
        outlineView.setDropItem(nil, dropChildIndex: NSOutlineViewDropOnItemIndex)
      }
      return fileDropMoves(info) ? .move : .copy
    }
    func outlineView(
      _ outlineView: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?,
      childIndex index: Int
    ) -> Bool {
      clearDrop()
      let urls = droppedFiles(info)
      guard !urls.isEmpty else { return false }
      let destination = (item as? FileTreeNode).flatMap { $0.entry.folder ? $0.entry.url : nil }
      parent.drop(urls, destination, fileDropMoves(info))
      return true
    }
  }
}
