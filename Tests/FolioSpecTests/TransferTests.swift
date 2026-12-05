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
