import AppKit
import FolioCore
import FolioUI
import Quartz
import SQLite3
import SwiftUI
import Vision

UserDefaults.standard.removeObject(forKey: "defaultView")
UserDefaults.standard.removeObject(forKey: "showFilePreview")
let originalShowHidden = UserDefaults.standard.object(forKey: "showHidden")
UserDefaults.standard.set(false, forKey: "showHidden")
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
app.activate(ignoringOtherApps: true)
let fixture = FileManager.default.temporaryDirectory.appendingPathComponent(
  UUID().uuidString, isDirectory: true)
try FileManager.default.createDirectory(at: fixture, withIntermediateDirectories: true)
try Data("Folio preview fixture".utf8).write(to: fixture.appendingPathComponent("example.txt"))
let window = NSWindow(
  contentRect: NSRect(x: 0, y: 0, width: 1040, height: 660), styleMask: [.titled, .resizable],
  backing: .buffered, defer: false)
let journalFolder = fixture.deletingLastPathComponent().appending(path: "folio-window-" + UUID().uuidString)
let queue = TransferQueue(folder: journalFolder)
window.contentViewController = NSHostingController(rootView: Browser(initialFolder: fixture, transferQueue: queue))
window.setContentSize(NSSize(width: 1040, height: 660))
window.makeKeyAndOrderFront(nil)
@MainActor func descendants(_ view: NSView) -> [NSView] {
  [view] + view.subviews.flatMap(descendants)
}
@MainActor func waitUntil(_ predicate: () -> Bool) async -> Bool {
  let deadline = ContinuousClock.now + .seconds(4)
  while !predicate() && ContinuousClock.now < deadline {
    try? await Task.sleep(for: .milliseconds(25))
  }
  return predicate()
}
@MainActor func showsText(_ text: String..., in window: NSWindow) -> Bool {
  guard let view = window.contentView,
    let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)
  else { return false }
  view.cacheDisplay(in: view.bounds, to: image)
  guard let cgImage = image.cgImage else { return false }
  let request = VNRecognizeTextRequest()
  request.recognitionLevel = .accurate
  request.usesLanguageCorrection = false
  guard (try? VNImageRequestHandler(cgImage: cgImage).perform([request])) != nil else { return false }
  let lines = request.results?.compactMap { $0.topCandidates(1).first?.string } ?? []
  return text.allSatisfy { expected in lines.contains { $0.contains(expected) } }
}
@MainActor func secondaryClick(in view: NSView, at point: NSPoint) -> NSEvent {
  NSEvent.mouseEvent(
    with: .rightMouseDown, location: view.convert(point, to: nil), modifierFlags: [],
    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: view.window!.windowNumber,
    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
}
Task { @MainActor in
  try await Task.sleep(for: .seconds(1))
  let tables = descendants(window.contentView!).compactMap { $0 as? NSTableView }
  guard let files = tables.first(where: { $0.tableColumns.contains { $0.title == "Modified" } }),
    files.numberOfRows > 0
  else {
    print("Missing file list")
    exit(1)
  }
  guard let outline = files as? NSOutlineView else {
    print("File list is not an NSOutlineView")
    exit(1)
  }
  let code = fixture.appendingPathComponent("compose.yml")
  let codeLines = ["LeadingMarker: 123"] + Array(repeating: String(repeating: "abcdef", count: 30), count: 40)
  try Data(codeLines.joined(separator: "\n").utf8).write(to: code)
  guard await waitUntil({ files.numberOfRows == 2 }) else { exit(28) }
  files.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
  let codeView = { descendants(window.contentView!).compactMap { $0 as? NSTextView }.first {
    $0.string.hasPrefix("LeadingMarker")
  } }
  guard await waitUntil({ codeView() != nil }), let editorView = codeView(),
    let codeScroll = editorView.enclosingScrollView, let previewBody = codeScroll.superview else { exit(28) }
  let firstCharacter = editorView.firstRect(forCharacterRange: NSRange(location: 0, length: 1), actualRange: nil)
  let clip = codeScroll.contentView
  let visibleText = window.convertToScreen(clip.convert(clip.bounds, to: nil))
  let fullPreview = window.convertToScreen(previewBody.convert(previewBody.bounds, to: nil))
  guard visibleText.minX >= fullPreview.minX + 30,
    firstCharacter.minX >= visibleText.minX, firstCharacter.maxX <= visibleText.maxX
  else {
    print("Code preview placed the start of the first line in the line-number gutter")
    exit(28)
  }
  clip.scroll(to: NSPoint(x: 300, y: 60))
  codeScroll.reflectScrolledClipView(clip)
  guard clip.bounds.minX == 300, clip.bounds.minY == 60 else {
    print("Code preview could not scroll to overflow on both axes")
    exit(28)
  }
  clip.scroll(to: .zero)
  codeScroll.reflectScrolledClipView(clip)
  let codeClick = secondaryClick(in: editorView, at: NSPoint(x: 12, y: 12))
  guard let textMenu = editorView.menu(for: codeClick),
    textMenu.items.contains(where: { $0.title == "Copy" }),
    let selectAll = textMenu.items.first(where: { $0.title == "Select All" }),
    let action = selectAll.action, app.sendAction(action, to: selectAll.target, from: selectAll),
    editorView.selectedRange().length == editorView.string.utf16.count
  else {
    print("Code preview did not offer text selection and copy actions")
    exit(28)
  }

  let row = files.rect(ofRow: 1)
  let click = secondaryClick(in: files, at: NSPoint(x: row.minX + 48, y: row.midY))
  guard files.menu(for: click)?.items.contains(where: { $0.title == "Copy" }) == true,
    files.selectedRowIndexes == IndexSet(integer: 1)
  else {
    print("Single-pane file list did not target the right-clicked row with file actions")
    exit(28)
  }
  files.selectRowIndexes(IndexSet(integersIn: 0..<2), byExtendingSelection: false)
  guard let multiMenu = files.menu(for: click),
    multiMenu.items.contains(where: { $0.title == "Move to Trash" }),
    !multiMenu.items.contains(where: { $0.title == "Rename" }), files.selectedRowIndexes.count == 2,
    let folderMenu = files.menu(for: secondaryClick(in: files, at: NSPoint(x: row.minX + 48, y: row.maxY + 25))),
    folderMenu.items.contains(where: { $0.title == "New Folder" }),
    !folderMenu.items.contains(where: { $0.title == "Move to Trash" })
  else {
    print("File list did not distinguish multiple selected rows from empty space")
    exit(28)
  }
  files.deselectAll(nil)
  try FileManager.default.removeItem(at: code)
  guard await waitUntil({ files.numberOfRows == 1 }) else { exit(28) }
  print("Code preview layout, scrolling and right-click actions passed")

  let sub = fixture.appendingPathComponent("subfolder", isDirectory: true)
  try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
  try Data("nested".utf8).write(to: sub.appendingPathComponent("nested.txt"))
  try Data().write(to: sub.appendingPathComponent(".hidden-preview"))
  guard await waitUntil({ outline.numberOfRows == 2 }) else {
    print("Outline did not load subfolder")
    exit(1)
  }
  guard await waitUntil({ showsText("Current Folder", in: window) }) else {
    print("Preview did not show the current folder with no selection")
    exit(21)
  }
  outline.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
  guard await waitUntil({ showsText("nested.txt", "1 item", in: window) }),
    !showsText(".hidden-preview", in: window)
  else {
    print("Preview did not show the selected folder’s visible contents")
    exit(22)
  }
  let added = sub.appendingPathComponent("added-later.txt")
  try Data().write(to: added)
  guard await waitUntil({ showsText("added-later.txt", in: window) }) else {
    print("Selected folder preview did not refresh after adding a file")
    exit(23)
  }
  try FileManager.default.removeItem(at: added)
  UserDefaults.standard.set(true, forKey: "showHidden")
  guard await waitUntil({ showsText(".hidden-preview", in: window) }) else {
    print("Folder preview did not respect Show Hidden Files")
    exit(24)
  }
  UserDefaults.standard.set(false, forKey: "showHidden")
  guard await waitUntil({ !showsText(".hidden-preview", in: window) }) else { exit(24) }
  files.selectRowIndexes(IndexSet(integersIn: 0..<2), byExtendingSelection: false)
  guard await waitUntil({ showsText("2 Items Selected", in: window) }) else {
    print("Preview did not show the multi-selection summary")
    exit(25)
  }
  let folderItem = outline.item(atRow: 0)
  guard let folderItem, outline.isExpandable(folderItem) else {
    print("Subfolder is not expandable in outline")
    exit(1)
  }
  outline.expandItem(folderItem)
  guard await waitUntil({ outline.numberOfRows == 3 && outline.level(forRow: 1) == 1 }) else {
    print("Expanding subfolder did not reveal nested file (rows=\(outline.numberOfRows))")
    exit(1)
  }
  outline.collapseItem(folderItem)
  guard await waitUntil({ outline.numberOfRows == 2 }) else {
    print("Collapsing subfolder did not hide nested file")
    exit(1)
  }
  try FileManager.default.removeItem(at: sub)
  guard await waitUntil({ outline.numberOfRows == 1 }) else {
    print("Outline did not refresh after removing subfolder")
    exit(1)
  }
  print("File tree outline expand/collapse check passed")

  let empty = fixture.appendingPathComponent("zero.pdf")
  try Data().write(to: empty)
  guard await waitUntil({ files.numberOfRows == 2 }) else { exit(26) }
  files.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
  guard await waitUntil({ showsText("Empty File", "Modified", in: window) })
  else {
    print("Preview did not show details for a zero-byte file")
    exit(26)
  }
  try FileManager.default.removeItem(at: empty)
  guard await waitUntil({ files.numberOfRows == 1 }) else { exit(26) }

  let database = fixture.appendingPathComponent("sample.sqlite")
  var db: OpaquePointer?
  guard sqlite3_open(database.path, &db) == SQLITE_OK,
    sqlite3_exec(db, "CREATE TABLE preview_fixture (name TEXT);", nil, nil, nil) == SQLITE_OK
  else { exit(27) }
  sqlite3_close(db)
  guard await waitUntil({ files.numberOfRows == 2 }) else { exit(27) }
  files.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
  guard await waitUntil({ showsText("preview_fixture", in: window) }) else {
    print("Preview did not show the SQLite schema")
    exit(27)
  }
  try FileManager.default.removeItem(at: database)
  guard await waitUntil({ files.numberOfRows == 1 }) else { exit(27) }
  print("Folder contents, refresh, hidden items, multi-selection, empty file and SQLite preview checks passed")

  files.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
  try await Task.sleep(for: .milliseconds(200))
  guard files.selectedRow == 0 else { exit(2) }
  print(
    "Live window displayed \(files.numberOfRows) rows in \(files.tableColumns.count) columns and retained selection"
  )
  @MainActor func key(
    _ character: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = .command,
    target: NSWindow = window
  ) {
    app.activate(ignoringOtherApps: true)
    target.makeKeyAndOrderFront(nil)
    let event = NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: flags,
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber,
      context: nil, characters: character, charactersIgnoringModifiers: character, isARepeat: false,
      keyCode: code)!
    app.postEvent(event, atStart: true)
  }
  @MainActor func fileLists() -> [NSTableView] {
    descendants(window.contentView!).compactMap { $0 as? NSTableView }.filter {
      $0.tableColumns.contains { $0.title == "Modified" }
    }
  }
  window.makeFirstResponder(files)
  key(" ", 49, [])
  guard await waitUntil({ QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared()?.isVisible == true &&
    QLPreviewPanel.shared()?.dataSource?.numberOfPreviewItems(in: QLPreviewPanel.shared()) == 1 })
  else {
    print("Quick Look failed")
    exit(7)
  }
  QLPreviewPanel.shared()?.orderOut(nil)
  window.makeKeyAndOrderFront(nil)
  try await Task.sleep(for: .milliseconds(300))
  key("\\", 42)
  try await Task.sleep(for: .milliseconds(500))
  guard fileLists().count == 2 else {
    print("Split shortcut failed")
    exit(3)
  }
  key("\t", 48, [])
  guard await waitUntil({ (window.firstResponder as? NSView)?.identifier?.rawValue == "folio-pane-1" }) else {
    print("Pane focus failed")
    exit(4)
  }
  key("t", 17)
  try await Task.sleep(for: .milliseconds(150))
  key("w", 13)
  try await Task.sleep(for: .milliseconds(150))
  guard window.isVisible, fileLists().count == 2 else { exit(5) }
  key("k", 40)
  guard await waitUntil({ window.attachedSheet != nil }) else {
    print("Palette shortcut failed")
    exit(6)
  }
  guard let editor = window.attachedSheet?.firstResponder as? NSTextView else {
    print("Missing palette search focus")
    exit(8)
  }
  editor.insertText("Quad Pane", replacementRange: editor.selectedRange())
  try await Task.sleep(for: .milliseconds(150))
  editor.insertNewline(nil)
  try await Task.sleep(for: .milliseconds(450))
  guard fileLists().count == 4 else {
    print("Quad layout failed")
    exit(9)
  }
  for mode in ["Grid", "Columns"] {
    UserDefaults.standard.set(mode, forKey: "defaultView")
    if mode == "Grid" {
      guard await waitUntil({
        let grids = descendants(window.contentView!).compactMap { $0 as? NSCollectionView }
        return grids.count == 4 && grids.allSatisfy { $0.numberOfItems(inSection: 0) == 1 }
      }) else {
        print("Missing grid contents")
        exit(10)
      }
      guard let grid = descendants(window.contentView!).compactMap({ $0 as? NSCollectionView }).first,
        let item = grid.item(at: IndexPath(item: 0, section: 0)), !item.view.frame.isEmpty,
        let menu = grid.menu(for: secondaryClick(
          in: item.view, at: NSPoint(x: item.view.bounds.midX, y: item.view.bounds.midY))),
        menu.items.contains(where: { $0.title == "Copy" }),
        menu.items.contains(where: { $0.title.hasPrefix("Copy to Pane") })
      else {
        print("Grid did not offer item actions and transfers to other panes")
        exit(10)
      }
    } else if await !waitUntil({ fileLists().count == 4 }) {
      print("Missing column file lists")
      exit(11)
    }
  }
  UserDefaults.standard.removeObject(forKey: "defaultView")
  print(
    "Live selection, Quick Look, split, pane focus, tab shortcuts, palette, quad, grid, and column checks passed"
  )
  guard await waitUntil({ fileLists().count == 4 }),
    let current = fileLists().first(where: { $0.identifier?.rawValue == "folio-pane-1" })
  else { exit(12) }
  window.makeFirstResponder(current)
  current.deselectAll(nil)
  current.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
  try await Task.sleep(for: .milliseconds(150))
  key("d", 2)
  guard await waitUntil({ window.attachedSheet != nil }), let preview = window.attachedSheet else {
    print("Duplicate job preview failed")
    exit(13)
  }
  key("\r", 36, [], target: preview)
  guard await waitUntil({ queue.jobs.first?.state == .finished }) else {
    print("Duplicate job did not finish")
    exit(14)
  }
  let copy = fixture.appending(path: "example copy.txt")
  guard try String(contentsOf: copy, encoding: .utf8) == "Folio preview fixture" else { exit(15) }
  key("z", 6)
  guard await waitUntil({ queue.journal.canRedo && !FileManager.default.fileExists(atPath: copy.path) }) else {
    print("Undo shortcut failed for the queued duplicate")
    exit(16)
  }
  for item in queue.journal.trashedItems where item.original == copy {
    try item.verify()
    try FileManager.default.removeItem(at: item.location)
  }
  try FileManager.default.removeItem(at: journalFolder)
  print("Live duplicate preview, queued transfer and grouped undo passed")

  let checkout = fixture.appendingPathComponent("Sample Checkout", isDirectory: true)
  try FileManager.default.createDirectory(at: checkout, withIntermediateDirectories: false)
  let git = Process()
  git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
  git.currentDirectoryURL = checkout
  git.arguments = ["init", "--quiet", "--initial-branch=main"]
  try git.run()
  git.waitUntilExit()
  guard git.terminationStatus == 0 else { exit(17) }
  let document = checkout.appendingPathComponent("Manual.pdf")
  let page = NSHostingView(rootView: Text("Folio document preview fixture").padding())
  page.frame.size = NSSize(width: 300, height: 300)
  try page.dataWithPDF(inside: page.bounds).write(to: document)
  try Data("# Sample Checkout\n\nOpen the manual from the file list.".utf8)
    .write(to: checkout.appendingPathComponent("README.md"))
  let codexHome = fixture.appendingPathComponent("codex-home", isDirectory: true)
  try FileManager.default.createDirectory(at: codexHome, withIntermediateDirectories: true)
  let registration: [String: Any] = ["local-projects": [
    "sample-checkout": ["name": "Sample Checkout", "rootPaths": [checkout.path], "updatedAt": 4_000_000_000_000 as Int64]
  ]]
  try JSONSerialization.data(withJSONObject: registration)
    .write(to: codexHome.appendingPathComponent(".codex-global-state.json"))
  setenv("CODEX_HOME", codexHome.path, 1)
  let savedProjectDirectory = UserDefaults.standard.object(forKey: "projectDirectory")
  UserDefaults.standard.set("", forKey: "projectDirectory")

  key("k", 40)
  guard await waitUntil({ window.attachedSheet?.firstResponder is NSTextView }),
    let search = window.attachedSheet?.firstResponder as? NSTextView else { exit(18) }
  search.insertText("Developer Projects", replacementRange: search.selectedRange())
  try await Task.sleep(for: .milliseconds(150))
  search.insertNewline(nil)
  @MainActor func projectFiles() -> NSTableView? {
    descendants(window.contentView!).compactMap { $0 as? NSTableView }.first {
      $0.numberOfRows == 2 && !$0.tableColumns.contains { $0.title == "Modified" }
    }
  }
  guard await waitUntil({ window.attachedSheet == nil && fileLists().isEmpty && projectFiles() != nil }),
    let projectTable = projectFiles() else {
    print("Developer Projects did not display its checkout files in the main window")
    exit(19)
  }
  window.makeFirstResponder(projectTable)
  projectTable.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
  guard await waitUntil({
    descendants(window.contentView!).compactMap { $0 as? QLPreviewView }.contains {
      $0.previewItem?.previewItemURL?.resolvingSymlinksInPath() == document.resolvingSymlinksInPath()
    }
  }) && window.attachedSheet == nil else {
    print("Selecting a project file did not open an inline preview")
    exit(20)
  }
  UserDefaults.standard.set(savedProjectDirectory, forKey: "projectDirectory")
  UserDefaults.standard.set(originalShowHidden, forKey: "showHidden")
  print("Live Developer Projects automatic discovery and inline PDF preview passed")
  try FileManager.default.removeItem(at: fixture)
  exit(0)
}
app.run()
