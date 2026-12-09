import Foundation
import Testing

@testable import FolioCore

@Test func folderComparisonMatchesRelativePathsAndVerifiesBytes() throws {
  let root = FileManager.default.temporaryDirectory.appending(path: "folio-compare-" + UUID().uuidString)
  let left = root.appending(path: "left")
  let right = root.appending(path: "right")
  let fm = FileManager.default
  defer { try? fm.removeItem(at: root) }
  for base in [left, right] {
    try fm.createDirectory(at: base.appending(path: "docs"), withIntermediateDirectories: true)
  }
  let date = Date(timeIntervalSince1970: 1_700_000_000)
  for (base, byte) in [(left, UInt8(1)), (right, UInt8(2))] {
    let file = base.appending(path: "docs/report.txt")
    try Data([byte]).write(to: file)
    try fm.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
    try fm.createSymbolicLink(atPath: base.appending(path: "link").path, withDestinationPath: "missing")
  }
  try Data([3]).write(to: left.appending(path: "left.txt"))
  try Data([4]).write(to: right.appending(path: "right.txt"))
  try Data([5]).write(to: right.appending(path: ".hidden"))

  let metadata = try FolderComparison.compare(left, right, includingHidden: false)
  #expect(metadata.first { $0.path == "docs/report.txt" }?.difference == .same)
  let verified = try FolderComparison.compare(left, right, includingHidden: true, verifyContents: true)
  let expected: [String: FolderComparison.Difference] = [
    "docs": .same, "docs/report.txt": .changed, "left.txt": .leftOnly,
    "right.txt": .rightOnly, ".hidden": .rightOnly, "link": .same,
  ]
  #expect(Dictionary(uniqueKeysWithValues: verified.map { ($0.path, $0.difference) }) == expected)
  #expect(throws: (any Error).self) {
    try FolderComparison.compare(left, root.appending(path: "missing"), includingHidden: false)
  }
}

@Test func folderMetadataSearchWorksWithoutSpotlightAndHonorsScopeAndLimit() throws {
  let root = FileManager.default.temporaryDirectory.appending(path: "folio-search-" + UUID().uuidString)
  let fm = FileManager.default
  defer { try? fm.removeItem(at: root) }
  try fm.createDirectory(at: root.appending(path: "nested"), withIntermediateDirectories: true)
  try Data([1]).write(to: root.appending(path: "small.txt"))
  try Data([1, 2, 3]).write(to: root.appending(path: "large.txt"))
  try Data([1, 2, 3, 4]).write(to: root.appending(path: "nested/large.txt"))
  try Data([1, 2, 3]).write(to: root.appending(path: ".hidden"))
  try fm.createSymbolicLink(atPath: root.appending(path: "nested/cycle").path, withDestinationPath: "..")
  func matches(_ url: URL, _ values: URLResourceValues) -> Bool {
    url.lastPathComponent.contains("large") && values.isRegularFile == true && (values.fileSize ?? 0) > 2
  }
  let direct = try FolderScan.metadata(in: root, recursive: false, hidden: false, limit: 3, matching: matches)
  #expect(direct.urls.map(\.lastPathComponent) == ["large.txt"])
  let all = try FolderScan.metadata(in: root, recursive: true, hidden: false, limit: 3, matching: matches)
  #expect(all.urls.count == 2)
  #expect(!all.capped)
  let limited = try FolderScan.metadata(in: root, recursive: true, hidden: false, limit: 1, matching: matches)
  #expect(limited.urls.count == 1)
  #expect(limited.capped)
}
