import FolioCore
import Foundation

private enum CheckFailure: Error { case expectedFailure, mismatch }
private func expectFailure(_ body: () throws -> Void) throws {
  do { try body() } catch { return }
  throw CheckFailure.expectedFailure
}
private func check(_ condition: Bool) throws {
  guard condition else { throw CheckFailure.mismatch }
}

func moveConflictPreservesHistory() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let fm = FileManager.default
  try fm.createDirectory(at: root, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: root) }
  let a = root.appendingPathComponent("before")
  let b = root.appendingPathComponent("after")
  try Data("original".utf8).write(to: a)
  let storage = root.appendingPathComponent("history.json")
  var journal = try Journal(restoring: storage)
  try journal.perform(.move(a, b))
  journal = try Journal(restoring: storage)
  try Data("occupied".utf8).write(to: a)
  try expectFailure { try journal.undo() }
  try check(try Data(contentsOf: a) == Data("occupied".utf8))
  try fm.removeItem(at: a)
  try journal.undo()
  try journal.redo()
  try check(try Data(contentsOf: b) == Data("original".utf8))
}

func folderListingAndExclusiveCreation() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  var journal = Journal()
  try journal.perform(.folder(root))
  defer { try? FileManager.default.removeItem(at: root) }
  let visible = root.appendingPathComponent("visible")
  try journal.perform(.file(visible))
  try journal.perform(.file(root.appendingPathComponent(".hidden")))
  try expectFailure { try journal.perform(.file(visible)) }
  try check(try list(root, hidden: false).count == 1)
  try check(try list(root, hidden: true).count == 2)
}

try moveConflictPreservesHistory()
try folderListingAndExclusiveCreation()

func namesAndScopedSearch() throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let nested = root.appendingPathComponent("nested")
  try fm.createDirectory(at: nested, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }
  let source = nested.appendingPathComponent("draft.txt")
  try Data().write(to: source)
  try Data().write(to: try duplicateURL(for: source))
  try check(try duplicateURL(for: source).lastPathComponent == "draft copy 2.txt")
  try expectFailure { _ = try renamedURL(for: source, name: "../outside") }
  try fm.createSymbolicLink(at: nested.appendingPathComponent("cycle"), withDestinationURL: root)
  try check(try FolderScan.search("draft", in: root, hidden: false).count == 2)
}
try namesAndScopedSearch()

func groupedOperationsAndArchive() throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try fm.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }
  let a = root.appendingPathComponent("a")
  let b = root.appendingPathComponent("b")
  let c = root.appendingPathComponent("c")
  let d = root.appendingPathComponent("d")
  try Data([1]).write(to: a)
  try Data([2]).write(to: b)
  var journal = Journal()
  try expectFailure { try journal.perform([.move(a, c), .move(b, c)]) }
  try check(try Data(contentsOf: a) == Data([1]))
  try journal.perform([.move(a, c), .move(b, d)])
  try journal.undo()
  try check(try Data(contentsOf: b) == Data([2]))
  try journal.redo()
  try check(try FolderScan.bytes(in: root) == 2)
  let archive = try Archive.prepare([c, d])
  defer { try? fm.removeItem(at: archive.deletingLastPathComponent()) }
  let extractor = Process()
  extractor.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
  let expanded = root.appendingPathComponent("expanded")
  extractor.arguments = ["-x", "-k", archive.path, expanded.path]
  try extractor.run()
  extractor.waitUntilExit()
  try check(extractor.terminationStatus == 0)
  try check(try Data(contentsOf: expanded.appendingPathComponent("c")) == Data([1]))
  try check(try Data(contentsOf: expanded.appendingPathComponent("d")) == Data([2]))
}
try groupedOperationsAndArchive()

func projectShelf() throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
  try fm.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }
  let git = Process()
  git.executableURL = URL(fileURLWithPath: "/usr/bin/git")
  git.currentDirectoryURL = root
  git.arguments = ["init", "-q"]
  try git.run()
  git.waitUntilExit()
  try check(git.terminationStatus == 0)
  try Data("ignored.txt\n".utf8).write(to: root.appendingPathComponent(".gitignore"))
  try Data("fixture needle".utf8).write(to: root.appendingPathComponent("README.md"))
  try Data("fixture needle".utf8).write(to: root.appendingPathComponent("ignored.txt"))
  let found = try Projects.discover(root)
  try check(found.count == 1)
  try check(try Projects.overview(found[0]).contains("fixture needle"))
  try check(
    try Projects.search("needle", projects: found, contents: true, ignored: false).count == 1)
  try check(
    try Projects.search("needle", projects: found, contents: true, ignored: true).count == 2)
  try check(
    try Projects.search("ignored.txt", projects: found, contents: false, ignored: false).isEmpty)
}
try projectShelf()

func journalFailureRollsBack() throws {
  let fm = FileManager.default
  let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try fm.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? fm.removeItem(at: root) }
  let before = root.appendingPathComponent("before")
  let after = root.appendingPathComponent("after")
  try Data([7]).write(to: before)
  var journal = try Journal(restoring: root.appendingPathComponent("blocked/history.json"))
  try Data().write(to: root.appendingPathComponent("blocked"))
  try expectFailure { try journal.perform(.move(before, after)) }
  try check(try Data(contentsOf: before) == Data([7]))
  try check(!journal.canUndo && !fm.fileExists(atPath: after.path))
}
try journalFailureRollsBack()
func undoReplacesOriginalContentsAfterRestart() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: root) }
    let incoming = root.appendingPathComponent("incoming")
    let existing = root.appendingPathComponent("existing")
    let history = root.appendingPathComponent("history.json")
    try Data([1]).write(to: incoming)
    try Data([2]).write(to: existing)
    var journal = try Journal(restoring: history)
    try journal.perform([.trash(existing), .move(incoming, existing)])
    try check(try Data(contentsOf: existing) == Data([1]))
    journal = try Journal(restoring: history)
    try journal.undo()
    try check(try Data(contentsOf: existing) == Data([2]))
    try check(try Data(contentsOf: incoming) == Data([1]))
    try journal.redo()
    try check(!fm.fileExists(atPath: incoming.path))
    try journal.undo()
}

try undoReplacesOriginalContentsAfterRestart()
print("All filesystem checks passed.")
