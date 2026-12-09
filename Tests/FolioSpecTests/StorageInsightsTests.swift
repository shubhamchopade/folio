import CoreGraphics
import Foundation
import Testing

@testable import FolioCore

@Test func squarifiedTreemapProducesNonOverlappingProportionalTiles() {
  let bounds = CGRect(x: 0, y: 0, width: 800, height: 500)

  // Empty input
  #expect(SquarifiedTreemap.layout(nodes: [], in: bounds).isEmpty)

  // Single item
  let single = DiskUsageNode(
    id: "only", url: nil, name: "Only", bytes: 1000, fileCount: 1,
    isDirectory: false, category: .documents, modified: nil
  )
  let singleTiles = SquarifiedTreemap.layout(nodes: [single], in: bounds, padding: 0)
  #expect(singleTiles.count == 1)
  #expect(abs(singleTiles[0].rect.width - bounds.width) < 0.01)
  #expect(abs(singleTiles[0].rect.height - bounds.height) < 0.01)

  // 12 skewed items
  let sizes: [Int64] = [5000, 2500, 1200, 600, 350, 200, 150, 90, 60, 40, 25, 15]
  let nodes = sizes.enumerated().map { idx, bytes in
    DiskUsageNode(
      id: "node-\(idx)",
      url: nil,
      name: "Item \(idx)",
      bytes: bytes,
      fileCount: 1,
      isDirectory: idx < 3,
      category: idx < 3 ? .folders : .other,
      modified: nil
    )
  }

  let tiles = SquarifiedTreemap.layout(nodes: nodes, in: bounds, padding: 0)
  #expect(tiles.count == nodes.count)

  let totalArea = Double(bounds.width * bounds.height)
  var sumArea = 0.0
  for i in tiles.indices {
    let rect = tiles[i].rect
    #expect(rect.width > 0)
    #expect(rect.height > 0)
    #expect(rect.minX >= bounds.minX - 0.01)
    #expect(rect.minY >= bounds.minY - 0.01)
    #expect(rect.maxX <= bounds.maxX + 0.01)
    #expect(rect.maxY <= bounds.maxY + 0.01)

    let actualFraction = Double(rect.width * rect.height) / totalArea
    #expect(abs(actualFraction - tiles[i].fraction) < 0.002)
    sumArea += Double(rect.width * rect.height)

    for j in (i + 1)..<tiles.count {
      let overlap = rect.intersection(tiles[j].rect)
      #expect(overlap.isNull || overlap.width < 0.01 || overlap.height < 0.01)
    }
  }
  #expect(abs(sumArea - totalArea) < 1.0)
}

@Test func squarifiedTreemapGroupsTinyTailItems() {
  var nodes: [DiskUsageNode] = [
    DiskUsageNode(id: "big-1", url: nil, name: "Big 1", bytes: 100_000, fileCount: 1, isDirectory: true, category: .folders, modified: nil),
    DiskUsageNode(id: "big-2", url: nil, name: "Big 2", bytes: 50_000, fileCount: 1, isDirectory: true, category: .folders, modified: nil),
  ]
  for i in 0..<25 {
    nodes.append(
      DiskUsageNode(id: "tiny-\(i)", url: nil, name: "Tiny \(i)", bytes: 100, fileCount: 1, isDirectory: false, category: .other, modified: nil)
    )
  }
  let prepared = SquarifiedTreemap.prepareNodes(nodes)
  #expect(prepared.count == 3)
  #expect(prepared.last?.groupedItems == 25)
  #expect(prepared.reduce(Int64(0)) { $0 + $1.bytes } == nodes.reduce(Int64(0)) { $0 + $1.bytes })
}

@Test func diskUsageMeasuresNestedFoldersHiddenToggleSymlinkLoopsAndCategories() throws {
  let root = FileManager.default.temporaryDirectory.appending(path: "folio-du-" + UUID().uuidString)
  let fm = FileManager.default
  defer { try? fm.removeItem(at: root) }

  let sub = root.appending(path: "Projects")
  try fm.createDirectory(at: sub.appending(path: "Nested"), withIntermediateDirectories: true)
  try Data(repeating: 1, count: 400).write(to: sub.appending(path: "Nested/code.swift"))
  try Data(repeating: 2, count: 300).write(to: root.appending(path: "clip.mp4"))
  try Data(repeating: 3, count: 150).write(to: root.appending(path: "notes.pdf"))
  try Data(repeating: 4, count: 250).write(to: root.appending(path: ".secret.txt"))
  try fm.createSymbolicLink(atPath: sub.appending(path: "loop").path, withDestinationPath: "..")

  let visible = try StorageInsights.diskUsage(in: root, hidden: false)
  #expect(visible.totalBytes == 850)
  #expect(visible.totalFiles == 3)
  #expect(visible.nodes.map(\.name) == ["Projects", "clip.mp4", "notes.pdf"])
  #expect(visible.categoryBreakdown.reduce(Int64(0)) { $0 + $1.bytes } == visible.totalBytes)

  let withHidden = try StorageInsights.diskUsage(in: root, hidden: true)
  #expect(withHidden.totalBytes == 1100)
  #expect(withHidden.totalFiles == 4)
  #expect(withHidden.categoryBreakdown.reduce(Int64(0)) { $0 + $1.bytes } == withHidden.totalBytes)
}

@Test func largeFilesFiltersSortsAndLimitsResults() throws {
  let root = FileManager.default.temporaryDirectory.appending(path: "folio-large-" + UUID().uuidString)
  let fm = FileManager.default
  defer { try? fm.removeItem(at: root) }

  try fm.createDirectory(at: root.appending(path: "sub"), withIntermediateDirectories: true)
  try Data(repeating: 1, count: 100).write(to: root.appending(path: "small.bin"))
  try Data(repeating: 2, count: 500).write(to: root.appending(path: "medium.bin"))
  try Data(repeating: 3, count: 1200).write(to: root.appending(path: "sub/huge.mp4"))
  try Data(repeating: 4, count: 900).write(to: root.appending(path: "sub/large.zip"))

  let report = try StorageInsights.largeFiles(in: root, minBytes: 400, limit: 2, hidden: false)
  #expect(report.items.count == 2)
  #expect(report.items.map { $0.url.lastPathComponent } == ["huge.mp4", "large.zip"])
  #expect(report.items.map(\.bytes) == [1200, 900])
  #expect(report.items[0].category == .video)
  #expect(report.items[1].category == .archives)
}

@Test func duplicatesFindsTrueDuplicatesAndRejectsSameSizePartialCollisions() throws {
  let root = FileManager.default.temporaryDirectory.appending(path: "folio-dups-" + UUID().uuidString)
  let fm = FileManager.default
  defer { try? fm.removeItem(at: root) }

  try fm.createDirectory(at: root.appending(path: "a"), withIntermediateDirectories: true)
  try fm.createDirectory(at: root.appending(path: "b"), withIntermediateDirectories: true)

  // > 128 KB payload so partial hash (first 64 KB + last 64 KB) differs from middle bytes
  let size = 160 * 1024
  var base = Data(repeating: 0xAA, count: size)
  try base.write(to: root.appending(path: "a/original.bin"))
  try base.write(to: root.appending(path: "b/copy1.bin"))
  try base.write(to: root.appending(path: "b/copy2.bin"))

  // Same size, identical first 64 KB and last 64 KB, different middle byte
  base[80 * 1024] = 0x55
  try base.write(to: root.appending(path: "a/same-edges-different-middle.bin"))

  // Different size unique file
  try Data(repeating: 0xBB, count: size + 12).write(to: root.appending(path: "a/unique.bin"))

  let report = try StorageInsights.duplicates(in: root, minBytes: 1024, hidden: false)
  #expect(report.groups.count == 1)
  let group = try #require(report.groups.first)
  #expect(group.files.count == 3)
  #expect(group.bytes == Int64(size))
  #expect(group.reclaimableBytes == Int64(size * 2))
  #expect(report.totalReclaimableBytes == Int64(size * 2))
}
