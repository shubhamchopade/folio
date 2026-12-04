import Foundation
import FolioCore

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
    var journal = Journal()
    try journal.perform(.move(a, b))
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
print("All filesystem checks passed.")
