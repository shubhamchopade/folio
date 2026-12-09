import Foundation
import Testing

@testable import FolioCore

private struct TransferFixture {
  let root: URL
  var storage: URL { root.appending(path: "state") }
  var source: URL { root.appending(path: "source") }
  var destination: URL
  init() throws {
    root = FileManager.default.temporaryDirectory.appending(path: "folio-test-" + UUID().uuidString)
    destination = root.appending(path: "destination")
    for folder in [source, destination] {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
  }

  func cleanup(_ queue: TransferQueue) async {
    for item in await queue.journal.trashedItems
    where item.original.pathComponents.starts(with: root.pathComponents) {
      try? FileManager.default.removeItem(at: item.location)
    }
    try? FileManager.default.removeItem(at: root)
  }
}

@MainActor private func waitFor(at location: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async throws {
  let deadline = ContinuousClock.now + .seconds(5)
  while !condition() && ContinuousClock.now < deadline {
    try await Task.sleep(for: .milliseconds(10))
  }
  try #require(condition(), sourceLocation: location)
}

@MainActor @Test func aGestureSurvivesRelaunchAndUndoReviewsAnEditedCopy() async throws {
  let fixture = try TransferFixture()
  let queue = TransferQueue(folder: fixture.storage)
  var targets: [URL] = []
  var items: [TransferItem] = []
  for index in 1...20 {
    let source = fixture.source.appending(path: "\(index).txt")
    let target = fixture.destination.appending(path: "\(index).txt")
    try Data([UInt8(index)]).write(to: source)
    targets.append(target)
    items.append(TransferItem(.copy, source, to: target))
  }
  queue.submit("Copy", items)
  try await waitFor { !queue.busy }
  #expect(queue.jobs.first?.completed == 20)
  #expect(queue.journal.history.count == 1)
  let reopened = TransferQueue(folder: fixture.storage)
  let edited = targets[0]
  let handle = try FileHandle(forWritingTo: edited)
  try handle.seekToEnd()
  try handle.write(contentsOf: Data([99]))
  try handle.close()
  reopened.reverse(redo: false)
  try await waitFor { !reopened.busy }
  #expect(reopened.undoReview?.url.path == edited.path)
  #expect(try Data(contentsOf: edited) == Data([1, 99]))
  #expect(targets.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
  reopened.confirmUndoReview(true)
  try await waitFor { !reopened.busy }
  #expect(targets.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
  await fixture.cleanup(reopened)
}

@MainActor @Test func mergeAndKeepBothFromTwoSources() async throws {
  let fixture = try TransferFixture()
  let queue = TransferQueue(folder: fixture.storage)
  let incoming = fixture.source.appending(path: "nested")
  let destination = fixture.destination.appending(path: "nested")
  for folder in [incoming, destination] {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
  }
  let source = incoming.appending(path: "notes.txt")
  let existing = destination.appending(path: "notes.txt")
  try Data([1]).write(to: source)
  try Data([2]).write(to: existing)
  let extra = destination.appending(path: "untouched.txt")
  try Data([3]).write(to: extra)
  queue.submit("Move", [TransferItem(.move, incoming, to: destination)])
  try await waitFor { queue.conflict != nil }
  queue.decide(.merge, remaining: false)
  try await waitFor { queue.conflict?.destination.path == existing.path }
  queue.decide(.keepBoth, remaining: false)
  try await waitFor { !queue.busy }
  #expect(queue.jobs.first?.state == .finished)
  #expect(try Data(contentsOf: destination.appending(path: "notes copy.txt")) == Data([1]))
  #expect(try Data(contentsOf: existing) == Data([2]))
  #expect(try Data(contentsOf: extra) == Data([3]))
  queue.reverse(redo: false)
  try await waitFor { !queue.busy }
  #expect(try Data(contentsOf: source) == Data([1]))
  queue.reverse(redo: true)
  try await waitFor { !queue.busy }
  #expect(queue.error == nil)
  #expect(queue.undoReview == nil)
  #expect(!FileManager.default.fileExists(atPath: incoming.path))
  await fixture.cleanup(queue)
}

@MainActor @Test func aChangedCollisionReturnsToReview() async throws {
  let fixture = try TransferFixture()
  let queue = TransferQueue(folder: fixture.storage)
  let source = fixture.source.appending(path: "file")
  let target = fixture.destination.appending(path: "file")
  try Data([1]).write(to: source)
  try Data([2]).write(to: target)
  queue.submit("Copy", [TransferItem(.copy, source, to: target)])
  try await waitFor { queue.conflict != nil }
  let old = try #require(queue.conflict).existing
  try Data([3, 4]).write(to: target)
  queue.decide(.replace, remaining: true)
  try await waitFor { queue.conflict?.existing != old && queue.conflict != nil }
  #expect(try Data(contentsOf: target) == Data([3, 4]))
  queue.decide(.replace, remaining: false)
  try await waitFor { !queue.busy }
  #expect(try Data(contentsOf: target) == Data([1]))
  queue.reverse(redo: false)
  try await waitFor { !queue.busy }
  #expect(try Data(contentsOf: target) == Data([3, 4]))
  await fixture.cleanup(queue)
}

@MainActor @Test func resumesAnAlreadyPublishedCopyBeforeRemovingSource() async throws {
  let fixture = try TransferFixture()
  try FileManager.default.createDirectory(at: fixture.storage, withIntermediateDirectories: false)
  let original = fixture.source.appending(path: "report")
  let destination = fixture.destination.appending(path: "report")
  try Data([7, 8, 9]).write(to: original)
  let job = UUID()
  var item = TransferItem(.move, original, to: destination)
  var staging = try CopyStaging(in: destination, for: item.id)
  try FileManager.default.copyItem(at: original, to: staging.payload)
  staging.copied = try FileEvidence(staging.payload)
  staging.beforeCopy = try fingerprint(original)
  item.staging = staging
  item.state = .writing
  item.writes = try [
    TransferWrite(.publishCopy(staging.payload, destination), source: staging.payload),
    TransferWrite(.trash(original), source: original, evidence: fingerprint(original)),
  ]
  struct FixtureStore: Encodable {
    let version = 1
    let jobs: [TransferJob]
  }
  let saved = TransferJob(
    id: job, title: "Move", created: .now, items: [item], state: .running, started: true)
  try JSONEncoder().encode(FixtureStore(jobs: [saved])).write(
    to: fixture.storage.appending(path: "jobs.json"))
  try exclusiveRename(staging.payload, destination)
  let queue = TransferQueue(folder: fixture.storage)
  #expect(queue.jobs.first?.state == .paused)
  queue.resume(job)
  try await waitFor { !queue.busy }
  #expect(queue.jobs.first?.state == .finished)
  #expect(!FileManager.default.fileExists(atPath: original.path))
  #expect(
    try FileManager.default.contentsOfDirectory(atPath: fixture.destination.path) == ["report"])
  #expect(queue.journal.history.count == 1)
  queue.reverse(redo: false)
  try await waitFor { !queue.busy }
  #expect(try Data(contentsOf: original) == Data([7, 8, 9]))
  #expect(!FileManager.default.fileExists(atPath: destination.path))
  await fixture.cleanup(queue)
}

@MainActor @Test func corruptJournalBlocksChangesAndRetainsBytes() async throws {
  let fixture = try TransferFixture()
  try FileManager.default.createDirectory(at: fixture.storage, withIntermediateDirectories: false)
  let file = fixture.storage.appending(path: "history.json")
  let original = Data("invalid journal".utf8)
  try original.write(to: file)
  let queue = TransferQueue(folder: fixture.storage)
  let target = fixture.destination.appending(path: "file")
  queue.submit("New file", [TransferItem(.file, target)])
  #expect(queue.blocked != nil)
  #expect(!FileManager.default.fileExists(atPath: target.path))
  #expect(try Data(contentsOf: file) == original)
  await fixture.cleanup(queue)
}

@MainActor @Test func crossVolumeMovePreservesLinksAndMetadata() async throws {
  guard let mount = ProcessInfo.processInfo.environment["FOLIO_TEST_VOLUME"] else { return }
  let fixture = try TransferFixture()
  let external = URL(fileURLWithPath: mount, isDirectory: true).appending(
    path: "folio-" + UUID().uuidString)
  let fm = FileManager.default
  try fm.createDirectory(at: external, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: external) }
  let queue = TransferQueue(folder: fixture.storage)
  let data = fixture.source.appending(path: "data")
  let link = fixture.source.appending(path: "hardlink")
  let alias = fixture.source.appending(path: "dangling")
  try Data([1, 2, 3]).write(to: data)
  try fm.linkItem(at: data, to: link)
  try fm.createSymbolicLink(atPath: alias.path, withDestinationPath: "missing")
  let xattr = [UInt8](arrayLiteral: 8, 9)
  try #require(
    xattr.withUnsafeBytes {
      setxattr(data.path, "com.folio.test", $0.baseAddress, $0.count, 0, 0) == 0
    })
  let destination = external.appending(path: "destination")
  let sourceDevice = try FileEvidence(fixture.source).device
  let targetDevice = try FileEvidence(external).device
  try #require(sourceDevice != targetDevice)
  queue.submit("Cross-volume move", [TransferItem(.move, fixture.source, to: destination)])
  try await waitFor { !queue.busy }
  #expect(queue.jobs.first?.state == .finished, "\(queue.jobs.first?.items.first?.note ?? "")")
  let copiedData = destination.appending(path: "data")
  let copiedLink = destination.appending(path: "hardlink")
  let dataInode = try FileEvidence(copiedData).inode
  let linkInode = try FileEvidence(copiedLink).inode
  #expect(dataInode == linkInode)
  #expect(
    try fm.destinationOfSymbolicLink(atPath: destination.appending(path: "dangling").path)
      == "missing")
  var copiedXattr = [UInt8](repeating: 0, count: 2)
  #expect(
    copiedXattr.withUnsafeMutableBytes {
      getxattr(copiedData.path, "com.folio.test", $0.baseAddress, $0.count, 0, 0)
    } == 2)
  #expect(copiedXattr == xattr)
  queue.reverse(redo: false)
  try await waitFor { !queue.busy }
  #expect(try Data(contentsOf: data) == Data([1, 2, 3]))
  #expect(!fm.fileExists(atPath: destination.path))
  for item in queue.journal.trashedItems
  where item.original.pathComponents.starts(with: external.pathComponents) {
    try? fm.removeItem(at: item.location)
  }
  await fixture.cleanup(queue)
}

@MainActor @Test func insufficientSpaceLeavesTheSourceAndRecordsTheFailure() async throws {
  guard let mount = ProcessInfo.processInfo.environment["FOLIO_TEST_VOLUME"] else { return }
  let fixture = try TransferFixture()
  let external = URL(fileURLWithPath: mount, isDirectory: true).appending(
    path: "folio-" + UUID().uuidString)
  let fm = FileManager.default
  try fm.createDirectory(at: external, withIntermediateDirectories: false)
  defer { try? fm.removeItem(at: external) }
  let queue = TransferQueue(folder: fixture.storage)
  let original = fixture.source.appending(path: "sparse")
  try Data().write(to: original)
  let handle = try FileHandle(forWritingTo: original)
  try handle.truncate(atOffset: 1_024 * 1_024 * 1_024)
  try handle.close()
  let target = external.appending(path: "file")
  queue.submit("Move", [TransferItem(.move, original, to: target)])
  try await waitFor { !queue.busy }
  #expect(queue.jobs.first?.state == .review)
  #expect(queue.jobs.first?.items.first?.note?.isEmpty == false)
  #expect(try fm.contentsOfDirectory(atPath: external.path).isEmpty)
  #expect(fm.fileExists(atPath: original.path))
  await fixture.cleanup(queue)
}

@MainActor @Test func cancellationWhileReviewingKeepsCompletedItemsUndoable() async throws {
  let fixture = try TransferFixture()
  let queue = TransferQueue(folder: fixture.storage)
  let original = fixture.source.appending(path: "first")
  let target = fixture.destination.appending(path: "first")
  let other = fixture.source.appending(path: "second")
  let collision = fixture.destination.appending(path: "second")
  try Data([1]).write(to: original)
  try Data([2]).write(to: other)
  try Data([3]).write(to: collision)
  queue.submit(
    "Move", [TransferItem(.move, original, to: target), TransferItem(.move, other, to: collision)])
  try await waitFor { queue.conflict != nil && !queue.busy }
  let job = try #require(queue.jobs.first)
  queue.cancel(job.id)
  #expect(queue.jobs.first?.state == .cancelled)
  #expect(queue.jobs.first?.completed == 1)
  queue.reverse(redo: false)
  try await waitFor { !queue.busy }
  #expect(try Data(contentsOf: original) == Data([1]))
  #expect(try Data(contentsOf: other) == Data([2]))
  #expect(try Data(contentsOf: collision) == Data([3]))
  await fixture.cleanup(queue)
}

@MainActor @Test func dryRunRejectsChangedSourcesAndDoesNotWriteFiles() async throws {
  let fixture = try TransferFixture()
  let queue = TransferQueue(folder: fixture.storage)
  let source = fixture.source.appending(path: "original.txt")
  let destination = fixture.destination.appending(path: "final.txt")
  try Data([1]).write(to: source)
  let review = try TransferReviewLine.prepare([TransferItem(.move, source, to: destination)])
  #expect(review.count == 1)
  #expect(review.first?.blocksStart == false)
  #expect(!FileManager.default.fileExists(atPath: destination.path))
  try Data([2, 3]).write(to: source)
  queue.submit("Reviewed Move", review.map(\.item))
  try await waitFor { !queue.busy }
  #expect(queue.jobs.first?.state == .review)
  #expect(try Data(contentsOf: source) == Data([2, 3]))
  #expect(!FileManager.default.fileExists(atPath: destination.path))
  await fixture.cleanup(queue)
}

@MainActor @Test func archiveExtractionUsesJournalAndCanUndoAfterRelaunch() async throws {
  let fixture = try TransferFixture()
  let queue = TransferQueue(folder: fixture.storage)
  let file = fixture.source.appending(path: "notes[1].txt")
  try Data("member payload".utf8).write(to: file)
  let archive = try Archive.prepare([fixture.source])
  defer { try? FileManager.default.removeItem(at: archive.deletingLastPathComponent()) }
  let members = try Archive.contents(of: archive)
  let member = try #require(members.first { $0.name == file.lastPathComponent })
  #expect(member.path == ["source", file.lastPathComponent])
  let review = try TransferReviewLine.prepare([TransferItem(extracting: member, from: archive, to: fixture.destination)])
  #expect(review.first?.blocksStart == false)
  queue.submit("Extract from Archive", review.map(\.item))
  try await waitFor { !queue.busy }
  let output = fixture.destination.appending(path: member.name)
  #expect(try Data(contentsOf: output) == Data("member payload".utf8))
  let reopened = TransferQueue(folder: fixture.storage)
  reopened.reverse(redo: false)
  try await waitFor { !reopened.busy }
  #expect(!FileManager.default.fileExists(atPath: output.path))
  await fixture.cleanup(reopened)
}

@MainActor @Test func organizationCreatesFoldersAndReversesAsOneJob() async throws {
  let fixture = try TransferFixture()
  let file = fixture.source.appending(path: "notes.txt")
  try Data([7]).write(to: file)
  let result = try LocalOrganizer.organize.plan(in: AgentContext(folder: fixture.source))
  let review = try TransferReviewLine.prepare(result.plannedActions.map { $0.toTransferItem() })
  #expect(review.count == 2)
  #expect(review.filter(\.blocksStart).isEmpty)
  let queue = TransferQueue(folder: fixture.storage)
  queue.submit("Organize", review.map(\.item))
  try await waitFor { !queue.busy }
  #expect(queue.jobs.first?.completed == 2)
  let folder = try #require(result.plannedActions.first?.source)
  #expect(try Data(contentsOf: folder.appending(path: file.lastPathComponent)) == Data([7]))
  let reopened = TransferQueue(folder: fixture.storage)
  reopened.reverse(redo: false)
  try await waitFor { !reopened.busy }
  #expect(try Data(contentsOf: file) == Data([7]))
  #expect(!FileManager.default.fileExists(atPath: folder.path))
  await fixture.cleanup(reopened)
}

@Test func compressedTarListsSubfoldersAndSkipsLinkExtraction() throws {
  let fixture = try TransferFixture()
  defer { try? FileManager.default.removeItem(at: fixture.root) }
  let child = fixture.source.appending(path: "docs", directoryHint: .isDirectory)
  try FileManager.default.createDirectory(at: child, withIntermediateDirectories: false)
  let document = child.appending(path: "notes.txt")
  try Data("tar member".utf8).write(to: document)
  try FileManager.default.createSymbolicLink(at: child.appending(path: "link"), withDestinationURL: document)
  let archive = fixture.root.appending(path: "docs.tar.gz")
  let tar = Process()
  tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
  tar.arguments = ["-czf", archive.path, "-C", fixture.source.path, "docs"]
  try tar.run()
  tar.waitUntilExit()
  try #require(tar.terminationStatus == 0)
  let members = try Archive.contents(of: archive)
  #expect(members.first { $0.name == "docs" }?.folder == true)
  #expect(members.first { $0.name == "link" }?.extractable == false)
  let member = try #require(members.first { $0.name == "notes.txt" })
  let output = fixture.destination.appending(path: member.name)
  try Archive.extract(member, from: archive, to: output, control: TransferControl())
  #expect(try Data(contentsOf: output) == Data("tar member".utf8))
}

@MainActor @Test func extractsMultipleArchiveMembersAsOneUndoableFolder() async throws {
  let fixture = try TransferFixture()
  let fm = FileManager.default
  let docs = fixture.source.appending(path: "docs")
  try fm.createDirectory(at: docs.appending(path: "empty"), withIntermediateDirectories: true)
  let notes = docs.appending(path: "notes.txt")
  try Data("first".utf8).write(to: notes)
  let archive = fixture.root.appending(path: "Delivery.tar")
  func tar(_ args: [String]) throws {
    let command = Process()
    command.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
    command.arguments = args
    try command.run()
    command.waitUntilExit()
    try #require(command.terminationStatus == 0)
  }
  try tar(["-cf", archive.path, "-C", fixture.source.path, "docs"])
  try Data("second".utf8).write(to: notes)
  try tar(["-rf", archive.path, "-C", fixture.source.path, "docs/notes.txt"])

  let members = try Archive.contents(of: archive)
  let listed = try FileEvidence(archive)
  let first = try #require(members.first { $0.extractable })
  let preview = fixture.root.appending(path: "preview")
  try await Archive.preview(first, from: archive, at: preview, evidence: listed)
  #expect(try String(contentsOf: preview, encoding: .utf8) == "first")
  let lines = try TransferReviewLine.prepare([
    TransferItem(extracting: members, from: archive, to: fixture.destination, evidence: listed)
  ])
  #expect(lines.first?.blocksStart == false)
  let queue = TransferQueue(folder: fixture.storage)
  queue.submit("Extract archive", lines.map(\.item))
  try await waitFor { !queue.busy }
  let output = fixture.destination.appending(path: "Delivery/docs")
  #expect(try String(contentsOf: output.appending(path: "notes.txt"), encoding: .utf8) == "first")
  #expect(try String(contentsOf: output.appending(path: "notes 2.txt"), encoding: .utf8) == "second")
  #expect(try fm.contentsOfDirectory(atPath: output.appending(path: "empty").path).isEmpty)
  #expect(queue.journal.history.count == 1)
  queue.reverse(redo: false)
  try await waitFor { !queue.busy }
  #expect(try fm.contentsOfDirectory(atPath: fixture.destination.path).isEmpty)

  try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: archive.path)
  let stale = try TransferReviewLine.prepare([
    TransferItem(extracting: members, from: archive, to: fixture.destination, evidence: listed)
  ])
  #expect(stale.first?.blocksStart == true)
  await fixture.cleanup(queue)
}

@MainActor @Test func reviewingABatchAllowsTwoSourcesWithTheSameName() async throws {
  let fixture = try TransferFixture()
  let fm = FileManager.default
  let secondFolder = fixture.root.appending(path: "second")
  try fm.createDirectory(at: secondFolder, withIntermediateDirectories: false)
  let first = fixture.source.appending(path: "notes.txt")
  let second = secondFolder.appending(path: "notes.txt")
  let target = fixture.destination.appending(path: "notes.txt")
  try Data([1]).write(to: first)
  try Data([2]).write(to: second)

  let lines = try TransferReviewLine.prepare([
    TransferItem(.move, first, to: target), TransferItem(.move, second, to: target),
  ])
  #expect(lines.filter(\.blocksStart).isEmpty)
  #expect(lines.last?.detail?.contains("earlier item") == true)
  let queue = TransferQueue(folder: fixture.storage)
  queue.submit("Move notes", lines.map(\.item))
  try await waitFor { queue.conflict != nil }
  queue.decide(.keepBoth, remaining: false)
  try await waitFor { !queue.busy }
  #expect(queue.jobs.first?.completed == 2)
  #expect(try fm.contentsOfDirectory(atPath: fixture.destination.path).count == 2)
  queue.reverse(redo: false)
  try await waitFor { !queue.busy }
  #expect(try Data(contentsOf: first) == Data([1]))
  #expect(try Data(contentsOf: second) == Data([2]))
  await fixture.cleanup(queue)
}
