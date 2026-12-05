import Testing
@testable import FolioCoreTests

@Test func conflictPreservesHistory() throws { try moveConflictPreservesHistory() }
@Test func enumerationAndCreation() throws { try folderListingAndExclusiveCreation() }
@Test func duplicateNamesAndSearchScope() throws { try namesAndScopedSearch() }
@Test func groupedUndoAndCompression() throws { try groupedOperationsAndArchive() }
@Test func repositoryDiscoveryAndIgnoreRules() throws { try projectShelf() }
@Test func failedPersistenceRestoresFiles() throws { try journalFailureRollsBack() }

@Test func replaceIsUndoableAfterRestart() throws { try undoReplacesOriginalContentsAfterRestart() }
