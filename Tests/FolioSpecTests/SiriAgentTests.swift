import FolioCore
import Foundation
import Testing

@Test func siriAgentResolvesRelativeAndAbsolutePaths() {
  let base = URL(fileURLWithPath: "/tmp/folio-test", isDirectory: true)
  #expect(SiriAgent.resolvePath(".", relativeTo: base) == base.standardizedFileURL)
  #expect(SiriAgent.resolvePath("", relativeTo: base) == base.standardizedFileURL)
  #expect(
    SiriAgent.resolvePath("notes.txt", relativeTo: base)
      == URL(fileURLWithPath: "/tmp/folio-test/notes.txt").standardizedFileURL
  )
  #expect(
    SiriAgent.resolvePath("/var/tmp/other.txt", relativeTo: base)
      == URL(fileURLWithPath: "/var/tmp/other.txt").standardizedFileURL
  )
}

@Test func plannedActionMapsToTransferItem() {
  let src = URL(fileURLWithPath: "/tmp/a.txt")
  let dst = URL(fileURLWithPath: "/tmp/b.txt")

  let rename = AgentPlannedAction(kind: .move, source: src, destination: dst, reason: "Clean name")
  let renameItem = rename.toTransferItem()
  #expect(renameItem.operation == .move)
  #expect(renameItem.source == src)
  #expect(renameItem.destination == dst)
  #expect(rename.summary == "Rename a.txt → b.txt")

  let copy = AgentPlannedAction(kind: .copy, source: src, destination: dst)
  #expect(copy.toTransferItem().operation == .copy)

  let folder = AgentPlannedAction(kind: .createFolder, source: URL(fileURLWithPath: "/tmp/Archive"))
  #expect(folder.toTransferItem().operation == .folder)

  let trash = AgentPlannedAction(kind: .trash, source: src)
  #expect(trash.toTransferItem().operation == .trash)
}

@Test func agentPlanStoreAccumulatesActionsHighlightsAndLogs() async {
  let store = AgentPlanStore()
  let fileA = URL(fileURLWithPath: "/tmp/a.txt")
  let fileB = URL(fileURLWithPath: "/tmp/b.txt")

  await store.addAction(AgentPlannedAction(kind: .trash, source: fileA))
  await store.highlight([fileA, fileB, fileA])
  await store.record("Listed folder")

  let snapshot = await store.snapshot()
  #expect(snapshot.actions.count == 1)
  #expect(snapshot.highlighted == [fileA, fileB])
  #expect(snapshot.log == ["Listed folder"])
}

@Test func siriAgentAvailabilityReportsNonEmptyLabel() {
  let status = SiriAgent.availability()
  #expect(!status.label.isEmpty)
}
