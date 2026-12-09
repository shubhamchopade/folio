import AppKit
import FolioCore
import FolioUI
import Quartz
import SQLite3
import SwiftUI
import Vision
import WebKit

UserDefaults.standard.removeObject(forKey: "defaultView")
UserDefaults.standard.removeObject(forKey: "defaultSort")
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
@MainActor func waitUntil(_ predicate: () -> Bool, timeout: Duration = .seconds(10)) async -> Bool {
  let deadline = ContinuousClock.now + timeout
  repeat {
    try? await Task.sleep(for: .milliseconds(40))
    if predicate() { return true }
  } while ContinuousClock.now < deadline
  return false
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
@MainActor func capture(_ name: String, from window: NSWindow) throws {
  guard let path = ProcessInfo.processInfo.environment["FOLIO_TEST_CAPTURES"],
    let content = window.contentView,
    let image = content.bitmapImageRepForCachingDisplay(in: content.bounds) else { return }
  content.cacheDisplay(in: content.bounds, to: image)
  let folder = URL(fileURLWithPath: path, isDirectory: true)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  try image.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(name + ".png"))
}
@MainActor func secondaryClick(in view: NSView, at point: NSPoint) -> NSEvent {
  NSEvent.mouseEvent(
    with: .rightMouseDown, location: view.convert(point, to: nil), modifierFlags: [],
    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: view.window!.windowNumber,
    context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
}
@MainActor func checkDeliveryPreviews() async throws {
  let fm = FileManager.default
  let files = fixture.appending(path: "Preview Fixtures")
  try fm.createDirectory(at: files, withIntermediateDirectories: false)
  let dataFile = files.appendingPathComponent("sample.csv")
  try Data("Item,Status\nBudget,Reviewed\n".utf8).write(to: dataFile)
  let receipt = fixture.appendingPathComponent("receipt.txt")
  try Data("Archive member".utf8).write(to: receipt)
  let builtArchive = try Archive.prepare([receipt])
  defer { try? fm.removeItem(at: builtArchive.deletingLastPathComponent()) }
  try fm.moveItem(at: builtArchive, to: files.appendingPathComponent("delivery.zip"))

  let previewWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 660),
    styleMask: [.titled, .resizable], backing: .buffered, defer: false)
  previewWindow.isReleasedWhenClosed = false
  previewWindow.contentViewController = NSHostingController(rootView: Browser(initialFolder: files, transferQueue: queue))
  previewWindow.setContentSize(NSSize(width: 1040, height: 660))
  previewWindow.makeKeyAndOrderFront(nil)
  defer {
    previewWindow.close()
    try? fm.removeItem(at: files)
    try? fm.removeItem(at: receipt)
    window.makeKeyAndOrderFront(nil)
  }
  @MainActor func selectFile(_ name: String) -> Bool {
    guard let content = previewWindow.contentView,
      let list = descendants(content).compactMap({ $0 as? NSTableView }).first(where: {
        $0.identifier?.rawValue == "folio-pane-0"
      }) else { return false }
    let column = list.column(withIdentifier: .init("Name"))
    guard column >= 0, let row = (0..<list.numberOfRows).first(where: {
      (list.view(atColumn: column, row: $0, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue == name
    }) else { return false }
    if !list.selectedRowIndexes.contains(row) {
      list.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
    }
    return true
  }
  guard await waitUntil({ selectFile("sample.csv") }) else { exit(30) }
  try await Task.sleep(for: .milliseconds(350))
  guard await waitUntil({ showsText("Budget", "Reviewed", in: previewWindow) }, timeout: .seconds(12)) else {
    try capture("table-failure", from: previewWindow)
    print("Selecting CSV did not open the tabular preview")
    exit(30)
  }
  try capture("table-preview", from: previewWindow)
  guard await waitUntil({ selectFile("delivery.zip") }) else { exit(30) }
  try await Task.sleep(for: .milliseconds(350))
  guard await waitUntil({ showsText("Archive Contents", "receipt.txt", in: previewWindow) }, timeout: .seconds(12)) else {
    try capture("archive-failure", from: previewWindow)
    print("Selecting ZIP did not open the archive browser")
    exit(30)
  }
  try capture("archive-preview", from: previewWindow)
}
@MainActor func key(
  _ character: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = .command,
  target: NSWindow = window, directTo responder: NSResponder? = nil
) {
  app.activate(ignoringOtherApps: true)
  target.makeKeyAndOrderFront(nil)
  let event = NSEvent.keyEvent(
    with: .keyDown, location: .zero, modifierFlags: flags,
    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: target.windowNumber,
    context: nil, characters: character, charactersIgnoringModifiers: character, isARepeat: false,
    keyCode: code)!
  if let responder { responder.keyDown(with: event) }
  else { app.postEvent(event, atStart: true) }
}
@MainActor func fileLists() -> [NSTableView] {
  descendants(window.contentView!).compactMap { $0 as? NSTableView }.filter {
    $0.tableColumns.contains { $0.title == "Modified" }
  }
}

@MainActor func chooseCommand(_ title: String) async -> Bool {
  key("k", 40)
  guard await waitUntil({ window.attachedSheet?.firstResponder is NSTextView }),
    let editor = window.attachedSheet?.firstResponder as? NSTextView else { return false }
  editor.insertText(title, replacementRange: editor.selectedRange())
  try? await Task.sleep(for: .milliseconds(150))
  editor.insertNewline(nil)
  return await waitUntil({ window.attachedSheet == nil })
}

@MainActor func checkWorkspaceAndComparison() async throws {
  struct WorkspaceFixture: Encodable {
    let tabs: [[URL]]
    let selected = [0, 0, 0, 0]
    let count = 2
    let horizontal = false
    let active = 0
    let selections: [[[URL]]]
    let offsets = [[150.0], [0.0], [0.0], [0.0]]
    let splits = ["dual-columns": 0.42]
  }
  let left = fixture.appending(path: "Left Reference")
  let right = fixture.appending(path: "Right Reference")
  for folder in [left, right] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false) }
  for row in 1...32 {
    let text = String(format: "record-%02d.txt", row)
    try Data([UInt8(row)]).write(to: left.appending(path: text))
  }
  try Data("Right folder".utf8).write(to: right.appending(path: "a-right-only.txt"))
  let selected = left.appending(path: "record-24.txt")
  let previousWorkspaces = UserDefaults.standard.data(forKey: "workspaces")
  let saved = WorkspaceFixture(tabs: [[left], [right], [fixture], [fixture]],
    selections: [[[selected]], [[]], [[]], [[]]])
  UserDefaults.standard.set(try JSONEncoder().encode(["Release Fixture": saved]), forKey: "workspaces")
  guard await chooseCommand("Release Fixture"), await waitUntil({
    let primary = fileLists().first { $0.identifier?.rawValue == "folio-pane-0" }
    let secondary = fileLists().first { $0.identifier?.rawValue == "folio-pane-1" }
    let leftWidth = primary?.enclosingScrollView?.bounds.width ?? 0
    let rightWidth = secondary?.enclosingScrollView?.bounds.width ?? 0
    let proportion = leftWidth / max(1, leftWidth + rightWidth)
    return primary?.numberOfRows == 32 && primary?.selectedRow == 23 && secondary?.numberOfRows == 1
      && (primary?.enclosingScrollView?.contentView.bounds.minY ?? 0) > 100
      && abs(proportion - 0.42) < 0.07
  }) else {
    try capture("workspace-failure", from: window)
    print("Opening a saved workspace did not restore its pane sizes, selection, and scroll offset")
    for pane in fileLists() {
      print(pane.identifier?.rawValue ?? "", "rows", pane.numberOfRows, "selection", pane.selectedRow,
        "offset", pane.enclosingScrollView?.contentView.bounds.minY ?? 0,
        "width", pane.enclosingScrollView?.bounds.width ?? 0)
    }
    exit(30)
  }
  try capture("workspace-restored", from: window)
  UserDefaults.standard.set(previousWorkspaces, forKey: "workspaces")
  guard await chooseCommand("Compare Folders"),
    await waitUntil({ showsText("Relative Path", "a-right-only.txt", in: window) }) else {
    try capture("compare-failure", from: window)
    print("Folder comparison did not use the restored pane folders")
    exit(30)
  }
  try capture("compare-results", from: window)
  print("Live workspace restoration and folder comparison passed")
}

@MainActor func checkLongNames() async throws {
  // Long names in a narrow Name column must stay on one line with middle
  // truncation (Finder-style), including rows carrying badge attachments
  // (symlink here; iCloud-offline rows use the same code path).
  let longNames = [
    "ShubhamChopade 2023 W-2 unlocked.pdf",
    "ShubhamChopade_GFPwhh31h4294 320255858010104202.pdf",
    "Multiple Documents - 2026-05-04T144321.011.pdf",
    "Screenshot 2026-08-30 at 4.52.15 PM.png",
    "latest-affidavit-for-cignature_updated (1).pdf",
    "latest-affidavit-for-cignature_updated.pdf",
    "New Jersey Department of Health.pdf",
  ]
  let linkNames = [
    "LinkedLongName 2023 W-2 unlocked copy.pdf",
    "Another Linked Screenshot 2026-08-30 at 4.52 PM.png",
    "Linked affidavit-for-cignature_updated_copy.pdf",
  ]
  for name in longNames {
    try Data("x".utf8).write(to: fixture.appendingPathComponent(name))
  }
  for (index, name) in linkNames.enumerated() {
    let target = fixture.appendingPathComponent("link-target-\(index).txt")
    try Data("x".utf8).write(to: target)
    try FileManager.default.createSymbolicLink(
      at: fixture.appendingPathComponent(name), withDestinationURL: target)
  }
  defer {
    for name in longNames + linkNames {
      try? FileManager.default.removeItem(at: fixture.appendingPathComponent(name))
    }
    for index in linkNames.indices {
      try? FileManager.default.removeItem(
        at: fixture.appendingPathComponent("link-target-\(index).txt"))
    }
  }
  let tables = descendants(window.contentView!).compactMap { $0 as? NSTableView }
  guard let list = tables.first(where: { $0.tableColumns.contains { $0.title == "Modified" } }),
    let nameColumn = list.tableColumn(withIdentifier: .init("Name"))
  else { exit(31) }
  guard await waitUntil({
    list.numberOfRows == longNames.count + 2 * linkNames.count + 1
  }) else {
    print("Long-name fixture did not load (rows=\(list.numberOfRows))")
    exit(31)
  }
  let originalWidth = nameColumn.width
  nameColumn.width = 210
  defer { nameColumn.width = originalWidth }
  try await Task.sleep(for: .milliseconds(600))
  let nameIndex = list.column(withIdentifier: .init("Name"))
  for row in 0..<list.numberOfRows {
    guard
      let cell = list.view(atColumn: nameIndex, row: row, makeIfNecessary: true) as? NSTableCellView,
      let field = cell.textField
    else { exit(31) }
    guard field.lineBreakMode == .byTruncatingMiddle, field.maximumNumberOfLines == 1,
      field.frame.height <= list.rowHeight, field.intrinsicContentSize.height <= list.rowHeight
    else {
      print(
        "Long name wrapped or tail-truncated in row \(row): \(field.stringValue) "
          + "frame=\(field.frame) intrinsic=\(field.intrinsicContentSize) rowHeight=\(list.rowHeight) "
          + "lineBreak=\(field.lineBreakMode.rawValue) maxLines=\(field.maximumNumberOfLines)")
      try? capture("long-names-failure", from: window)
      exit(31)
    }
  }
  try? capture("long-names", from: window)
  print("Long filenames stay single-line with middle truncation")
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
  if ProcessInfo.processInfo.environment["FOLIO_TEST_PREVIEWS_ONLY"] == "1" {
    try await checkDeliveryPreviews()
    try FileManager.default.removeItem(at: fixture)
    try? FileManager.default.removeItem(at: journalFolder)
    print("Live CSV and archive previews passed")
    exit(0)
  }
  if ProcessInfo.processInfo.environment["FOLIO_TEST_WORKSPACE_ONLY"] == "1" {
    try await checkWorkspaceAndComparison()
    try FileManager.default.removeItem(at: fixture)
    try? FileManager.default.removeItem(at: journalFolder)
    exit(0)
  }
  guard let outline = files as? NSOutlineView else {
    print("File list is not an NSOutlineView")
    exit(1)
  }
  let previewPane = { () -> NSView? in
    var parent = files.superview
    while let view = parent {
      if let split = view as? NSSplitView, split.isVertical, split.arrangedSubviews.count == 2 {
        return split.arrangedSubviews.last
      }
      parent = view.superview
    }
    return nil
  }
  guard let widthBeforePreview = previewPane()?.frame.width else { exit(29) }
  try await checkLongNames()
  guard await waitUntil({ files.numberOfRows == 1 }) else { exit(31) }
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
  guard await waitUntil({ (previewPane()?.frame.width ?? 0) > widthBeforePreview + 25 }),
    let initialPreviewWidth = previewPane()?.frame.width
  else {
    print("Preview pane did not widen for the first file's long lines")
    exit(29)
  }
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

  let markdown = fixture.appendingPathComponent("example.Markdown")
  let markdownSource = """
    # Rendered heading

    **Bold** and `inline code`.

    | Column |
    | --- |
    | Cell |

    ```swift
    let answer = 42
    ```

    ![Local image](.preview.svg)

    <script>document.body.textContent = 'Replaced content'</script>
    """
  let markdownImage = fixture.appendingPathComponent(".preview.svg")
  try Data("""
    <svg xmlns="http://www.w3.org/2000/svg" width="12" height="12">
      <rect width="12" height="12" fill="blue"/>
    </svg>
    """.utf8).write(to: markdownImage)
  try Data(markdownSource.utf8).write(to: markdown)
  guard await waitUntil({ files.numberOfRows == 2 }) else { exit(29) }
  files.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
  let markdownWebView = { descendants(window.contentView!).compactMap { $0 as? WKWebView }.first }
  let markdownPicker = {
    descendants(window.contentView!).compactMap { $0 as? NSSegmentedControl }
      .first { $0.label(forSegment: 0) == "Markdown Preview" && $0.label(forSegment: 1) == "Source" }
  }
  guard await waitUntil({
    markdownWebView()?.url != nil && markdownWebView()?.isLoading == false && markdownPicker() != nil
  }), let webView = markdownWebView(), let picker = markdownPicker() else {
    print("Markdown file did not show the rendered preview and source options")
    exit(29)
  }
  let renderedMarkdown = try? await webView.evaluateJavaScript("""
    Boolean(document.querySelector('h1')?.textContent === 'Rendered heading' &&
    document.querySelector('strong')?.textContent === 'Bold' &&
    document.querySelector('td')?.textContent === 'Cell' &&
    document.querySelector('pre code')?.textContent.includes('let answer = 42') &&
    document.querySelector('img')?.naturalWidth === 12 &&
    document.querySelector('script') === null)
    """, in: nil, contentWorld: .defaultClient) as? Bool
  guard renderedMarkdown == true else {
    print("Markdown preview did not render the expected document structure and local image")
    exit(29)
  }
  guard let markdownWidth = previewPane()?.frame.width,
    abs(markdownWidth - initialPreviewWidth) < 2 else {
    print("Switching from code to Markdown changed the preview pane width")
    exit(29)
  }
  picker.selectedSegment = 1
  if let action = picker.action { app.sendAction(action, to: picker.target, from: picker) }
  guard await waitUntil({
    descendants(window.contentView!).compactMap { $0 as? NSTextView }
      .contains { $0.string == markdownSource }
  }) else {
    print("Markdown Source option did not return to the original text")
    exit(29)
  }
  files.deselectAll(nil)
  try FileManager.default.removeItem(at: markdown)
  try FileManager.default.removeItem(at: markdownImage)
  guard await waitUntil({ files.numberOfRows == 1 }) else { exit(29) }
  print("Markdown preview rendering and source switching passed")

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
  window.makeFirstResponder(files)
  // Exercise the AppKit file-list responder directly. The test runner is
  // an accessory app and macOS may delay its activation under load.
  key(" ", 49, [], directTo: files)
  guard await waitUntil({ QLPreviewPanel.sharedPreviewPanelExists() && QLPreviewPanel.shared()?.isVisible == true &&
    QLPreviewPanel.shared()?.dataSource?.numberOfPreviewItems(in: QLPreviewPanel.shared()) == 1 })
  else {
    let panel = QLPreviewPanel.sharedPreviewPanelExists() ? QLPreviewPanel.shared() : nil
    print("Quick Look failed. Main window key \(window.isKeyWindow), preview visible \(panel?.isVisible ?? false), preview items \(panel?.dataSource?.numberOfPreviewItems(in: panel) ?? 0)")
    exit(7)
  }
  QLPreviewPanel.shared()?.orderOut(nil)
  guard await waitUntil({ QLPreviewPanel.shared()?.isVisible == false }) else { exit(7) }
  let extra = fixture.appending(path: "zulu.txt")
  try Data("Second preview".utf8).write(to: extra)
  guard await waitUntil({ files.numberOfRows == 2 }) else { exit(7) }
  files.selectRowIndexes(IndexSet(integersIn: 0..<2), byExtendingSelection: false)
  window.makeFirstResponder(files)
  guard await waitUntil({ files.selectedRowIndexes.count == 2 }) else { exit(7) }
  key(" ", 49, [], directTo: files)
  guard await waitUntil({
    guard let panel = QLPreviewPanel.shared(), panel.isVisible, let source = panel.dataSource,
      source.numberOfPreviewItems(in: panel) == 2 else { return false }
    return source.previewPanel(panel, previewItemAt: 0)?.previewItemURL?.lastPathComponent == "example.txt"
      && source.previewPanel(panel, previewItemAt: 1)?.previewItemURL?.lastPathComponent == "zulu.txt"
  }) else {
    let panel = QLPreviewPanel.shared()
    print("Quick Look did not retain the selected files in visible sort order. Visible \(panel?.isVisible ?? false), selection \(files.selectedRowIndexes), preview count \(panel?.dataSource?.numberOfPreviewItems(in: panel) ?? 0)")
    if let panel, let source = panel.dataSource {
      print((0..<source.numberOfPreviewItems(in: panel)).compactMap {
        source.previewPanel(panel, previewItemAt: $0)?.previewItemURL?.lastPathComponent
      })
    }
    exit(7)
  }
  QLPreviewPanel.shared()?.orderOut(nil)
  try FileManager.default.removeItem(at: extra)
  guard await waitUntil({ files.numberOfRows == 1 }) else { exit(7) }
  print("Quick Look opened both selected files in visible sort order")
  window.makeKeyAndOrderFront(nil)
  try await Task.sleep(for: .milliseconds(300))
  key("\\", 42)
  try await Task.sleep(for: .milliseconds(500))
  guard fileLists().count == 2 else {
    print("Split shortcut failed")
    exit(3)
  }
  guard let firstPane = fileLists().first(where: { $0.identifier?.rawValue == "folio-pane-0" }) else { exit(4) }
  window.makeFirstResponder(firstPane)
  key("\t", 48, [], directTo: firstPane)
  guard await waitUntil({ (window.firstResponder as? NSView)?.identifier?.rawValue == "folio-pane-1" }) else {
    print("Pane focus failed with responder \(String(describing: window.firstResponder))")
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
  guard await waitUntil({ showsText("example copy.txt", in: preview) }) else {
    print("Duplicate plan never resolved its destination")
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
  key("i", 34)
  guard await waitUntil({ window.attachedSheet != nil }), let info = window.attachedSheet,
    await waitUntil({ showsText("Finder Tags", in: info) })
  else {
    print("Get Info shortcut did not show Finder tags for a project file")
    exit(21)
  }
  key("\u{1b}", 53, [], target: info)
  guard await waitUntil({ window.attachedSheet == nil }) else { exit(21) }
  key("k", 40)
  guard await waitUntil({ window.attachedSheet?.firstResponder is NSTextView }),
    let searchEditor = window.attachedSheet?.firstResponder as? NSTextView else { exit(22) }
  searchEditor.insertText("New Saved Search", replacementRange: searchEditor.selectedRange())
  try await Task.sleep(for: .milliseconds(150))
  searchEditor.insertNewline(nil)
  guard await waitUntil({
    if let sheet = window.attachedSheet { return showsText("Finder tag", "Modified", in: sheet) }
    return false
  }) else {
    print("Command palette did not open Saved Search filters")
    exit(22)
  }
  print("Project file Get Info and Saved Search editor passed")
  if let sheet = window.attachedSheet {
    try capture("saved-search", from: sheet)
    key("\u{1b}", 53, [], target: sheet)
  }
  guard await waitUntil({ window.attachedSheet == nil }) else { exit(30) }

  guard await chooseCommand("Files"), await waitUntil({ fileLists().count == 4 }),
    await chooseCommand("Single Pane"), await waitUntil({ fileLists().count == 1 }) else {
    print("Couldn’t return to the one-pane file browser")
    exit(30)
  }
  try await checkDeliveryPreviews()
  guard await chooseCommand("Compare Folders"),
    await waitUntil({ showsText("Choose a Second Folder", in: window) }) else {
    print("Compare Folders did not open from the command palette")
    exit(30)
  }
  try capture("compare-empty", from: window)
  guard await chooseCommand("Files"), await waitUntil({ fileLists().count == 1 }) else { exit(30) }

  try await checkWorkspaceAndComparison()
  try FileManager.default.removeItem(at: fixture)
  exit(0)
}
app.run()
