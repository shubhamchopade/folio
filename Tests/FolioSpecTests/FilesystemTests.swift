import Foundation
import FolioCore
import Testing
@testable import FolioCoreTests

@Test func conflictPreservesHistory() throws { try moveConflictPreservesHistory() }
@Test func enumerationAndCreation() throws { try folderListingAndExclusiveCreation() }
@Test func duplicateNamesAndSearchScope() throws { try namesAndScopedSearch() }
@Test func groupedUndoAndCompression() throws { try groupedOperationsAndArchive() }
@Test func repositoryDiscoveryAndIgnoreRules() throws { try projectShelf() }
@Test func failedPersistenceRestoresFiles() throws { try journalFailureRollsBack() }

@Test func replaceIsUndoableAfterRestart() throws { try undoReplacesOriginalContentsAfterRestart() }

@Test func parentAndAncestorsStopAtRootForBridgedURLs() {
  let root = URL(fileURLWithPath: "/")
  #expect(parentFolder(of: root).path == "/")
  #expect(ancestorFolders(of: root).map(\.path) == ["/"])

  let bridgedRoot = (FileManager.default.mountedVolumeURLs(
    includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? [])
    .first { $0.path == "/" } ?? (NSURL(fileURLWithPath: "/") as URL)
  #expect(parentFolder(of: bridgedRoot).path == "/")
  #expect(ancestorFolders(of: bridgedRoot).map(\.path) == ["/"])

  // Bridged NSURL turns file:/// into file:///../ on deletingLastPathComponent().
  let aboveRoot = bridgedRoot.deletingLastPathComponent()
  #expect(parentFolder(of: aboveRoot).path == "/")
  #expect(ancestorFolders(of: aboveRoot).map(\.path) == ["/"])

  let nested = URL(fileURLWithPath: "/Users/example/Documents")
  #expect(parentFolder(of: nested).path == "/Users/example")
  #expect(ancestorFolders(of: nested).map(\.path) == ["/", "/Users", "/Users/example", "/Users/example/Documents"])
}
