import CoreGraphics
import CryptoKit
import Foundation
import UniformTypeIdentifiers

public enum StorageCategory: String, CaseIterable, Identifiable, Sendable, Hashable {
  case folders
  case video
  case images
  case audio
  case archives
  case documents
  case code
  case other

  public var id: String { rawValue }

  public var displayName: String {
    switch self {
    case .folders: "Folders"
    case .video: "Video"
    case .images: "Images"
    case .audio: "Audio"
    case .archives: "Archives"
    case .documents: "Documents"
    case .code: "Code"
    case .other: "Other"
    }
  }

  public var symbolName: String {
    switch self {
    case .folders: "folder.fill"
    case .video: "film"
    case .images: "photo"
    case .audio: "music.note"
    case .archives: "doc.zipper"
    case .documents: "doc.text"
    case .code: "chevron.left.forwardslash.chevron.right"
    case .other: "doc"
    }
  }

  private static let archiveExtensions: Set<String> = [
    "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar", "dmg", "pkg", "iso", "zst", "lz4",
  ]
  private static let codeExtensions: Set<String> = [
    "swift", "ts", "tsx", "js", "jsx", "mjs", "cjs", "py", "rs", "go", "c", "h", "cpp", "cc",
    "hpp", "m", "mm", "java", "kt", "kts", "rb", "php", "sh", "zsh", "bash", "fish", "css",
    "scss", "less", "html", "htm", "sql", "toml", "yml", "yaml", "json", "jsonc", "xml",
    "plist", "gradle", "cmake", "dockerfile", "makefile", "lua", "r", "dart", "zig", "ex", "exs",
  ]
  private static let documentExtensions: Set<String> = [
    "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "pages", "numbers", "key",
    "md", "markdown", "txt", "rtf", "rtfd", "csv", "tsv", "epub", "odt", "ods", "odp",
  ]

  public static func classify(url: URL, isDirectory: Bool, contentType: UTType? = nil) -> StorageCategory {
    if isDirectory { return .folders }
    let ext = url.pathExtension.lowercased()
    let type = contentType ?? UTType(filenameExtension: ext)

    if let type {
      if type.conforms(to: .movie) || type.conforms(to: .video) || type.conforms(to: .audiovisualContent) {
        return .video
      }
      if type.conforms(to: .image) { return .images }
      if type.conforms(to: .audio) { return .audio }
      if type.conforms(to: .archive) || type.conforms(to: .gzip) || type.conforms(to: .zip) || type.conforms(to: .bz2) {
        return .archives
      }
    }
    if archiveExtensions.contains(ext) { return .archives }
    if codeExtensions.contains(ext) { return .code }
    if let type, type.conforms(to: .sourceCode) || type.conforms(to: .script) || type.conforms(to: .json) || type.conforms(to: .yaml) || type.conforms(to: .propertyList) {
      return .code
    }
    if documentExtensions.contains(ext) { return .documents }
    if let type, type.conforms(to: .pdf) || type.conforms(to: .presentation) || type.conforms(to: .spreadsheet) || type.conforms(to: .text) || type.conforms(to: .rtf) {
      return .documents
    }
    return .other
  }
}

public struct DiskUsageNode: Identifiable, Sendable, Equatable, Hashable {
  public let id: String
  public let url: URL?
  public let name: String
  public let bytes: Int64
  public let fileCount: Int
  public let isDirectory: Bool
  public let category: StorageCategory
  public let modified: Date?
  public let groupedItems: Int

  public init(
    id: String,
    url: URL?,
    name: String,
    bytes: Int64,
    fileCount: Int,
    isDirectory: Bool,
    category: StorageCategory,
    modified: Date?,
    groupedItems: Int = 0
  ) {
    self.id = id
    self.url = url
    self.name = name
    self.bytes = bytes
    self.fileCount = fileCount
    self.isDirectory = isDirectory
    self.category = category
    self.modified = modified
    self.groupedItems = groupedItems
  }
}

public struct CategoryTotal: Identifiable, Sendable, Equatable {
  public var id: StorageCategory { category }
  public let category: StorageCategory
  public let bytes: Int64
  public let itemCount: Int

  public init(category: StorageCategory, bytes: Int64, itemCount: Int) {
    self.category = category
    self.bytes = bytes
    self.itemCount = itemCount
  }
}

public struct DiskUsageReport: Sendable, Equatable {
  public let root: URL
  public let totalBytes: Int64
  public let totalFiles: Int
  public let nodes: [DiskUsageNode]
  public let categoryBreakdown: [CategoryTotal]
  public let skippedItems: Int
  public let generatedAt: Date

  public init(
    root: URL,
    totalBytes: Int64,
    totalFiles: Int,
    nodes: [DiskUsageNode],
    categoryBreakdown: [CategoryTotal],
    skippedItems: Int,
    generatedAt: Date = Date()
  ) {
    self.root = root
    self.totalBytes = totalBytes
    self.totalFiles = totalFiles
    self.nodes = nodes
    self.categoryBreakdown = categoryBreakdown
    self.skippedItems = skippedItems
    self.generatedAt = generatedAt
  }
}

public struct TreemapTile: Identifiable, Sendable, Equatable {
  public var id: String { node.id }
  public let node: DiskUsageNode
  public let rect: CGRect
  public let fraction: Double

  public init(node: DiskUsageNode, rect: CGRect, fraction: Double) {
    self.node = node
    self.rect = rect
    self.fraction = fraction
  }
}

public enum SquarifiedTreemap {
  public static func prepareNodes(
    _ nodes: [DiskUsageNode],
    maxIndividual: Int = 24,
    minFraction: Double = 0.008
  ) -> [DiskUsageNode] {
    let positive = nodes.filter { $0.bytes > 0 }.sorted { a, b in
      if a.bytes != b.bytes { return a.bytes > b.bytes }
      return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }
    guard positive.count > 18 else { return positive }
    let total = Double(positive.reduce(Int64(0)) { $0 + $1.bytes })
    guard total > 0 else { return [] }

    var kept: [DiskUsageNode] = []
    var tail: [DiskUsageNode] = []
    for node in positive {
      let fraction = Double(node.bytes) / total
      if kept.count < maxIndividual && fraction >= minFraction {
        kept.append(node)
      } else {
        tail.append(node)
      }
    }
    if tail.count >= 2 {
      let tailBytes = tail.reduce(Int64(0)) { $0 + $1.bytes }
      let tailFiles = tail.reduce(0) { $0 + $1.fileCount }
      kept.append(
        DiskUsageNode(
          id: "folio-treemap-other-\(tail.count)",
          url: nil,
          name: "Other (\(tail.count) items)",
          bytes: tailBytes,
          fileCount: tailFiles,
          isDirectory: false,
          category: .other,
          modified: nil,
          groupedItems: tail.count
        )
      )
    } else {
      kept.append(contentsOf: tail)
    }
    return kept
  }

  public static func layout(
    nodes: [DiskUsageNode],
    in bounds: CGRect,
    padding: CGFloat = 0
  ) -> [TreemapTile] {
    guard bounds.width > 0, bounds.height > 0 else { return [] }
    let sorted = nodes.filter { $0.bytes > 0 }.sorted { a, b in
      if a.bytes != b.bytes { return a.bytes > b.bytes }
      return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }
    guard !sorted.isEmpty else { return [] }

    let totalBytes = Double(sorted.reduce(Int64(0)) { $0 + $1.bytes })
    guard totalBytes > 0 else { return [] }

    let totalArea = Double(bounds.width * bounds.height)
    let weighted: [(node: DiskUsageNode, area: Double, fraction: Double)] = sorted.map { node in
      let fraction = Double(node.bytes) / totalBytes
      return (node, fraction * totalArea, fraction)
    }

    var tiles: [TreemapTile] = []
    tiles.reserveCapacity(weighted.count)

    var remaining = bounds
    var index = 0

    while index < weighted.count {
      let shortSide = Double(min(remaining.width, remaining.height))
      guard shortSide > 0 else { break }

      var row: [(node: DiskUsageNode, area: Double, fraction: Double)] = [weighted[index]]
      index += 1

      while index < weighted.count {
        let candidate = row + [weighted[index]]
        if worstAspectRatio(candidate, side: shortSide) <= worstAspectRatio(row, side: shortSide) {
          row = candidate
          index += 1
        } else {
          break
        }
      }

      let rowArea = row.reduce(0.0) { $0 + $1.area }
      let horizontalStrip = remaining.width >= remaining.height

      if horizontalStrip {
        // Place a vertical column on the left of `remaining`
        let stripWidth = min(Double(remaining.width), rowArea / Double(remaining.height))
        var cursorY = Double(remaining.minY)
        for (i, item) in row.enumerated() {
          let isLast = i == row.count - 1
          let itemHeight = isLast
            ? max(0, Double(remaining.maxY) - cursorY)
            : (stripWidth > 0 ? item.area / stripWidth : 0)
          let raw = CGRect(x: Double(remaining.minX), y: cursorY, width: stripWidth, height: itemHeight)
          tiles.append(TreemapTile(node: item.node, rect: inset(raw, padding: padding, within: bounds), fraction: item.fraction))
          cursorY += itemHeight
        }
        let nextX = min(Double(remaining.maxX), Double(remaining.minX) + stripWidth)
        remaining = CGRect(
          x: nextX,
          y: Double(remaining.minY),
          width: max(0, Double(remaining.maxX) - nextX),
          height: Double(remaining.height)
        )
      } else {
        // Place a horizontal row on the top of `remaining`
        let stripHeight = min(Double(remaining.height), rowArea / Double(remaining.width))
        var cursorX = Double(remaining.minX)
        for (i, item) in row.enumerated() {
          let isLast = i == row.count - 1
          let itemWidth = isLast
            ? max(0, Double(remaining.maxX) - cursorX)
            : (stripHeight > 0 ? item.area / stripHeight : 0)
          let raw = CGRect(x: cursorX, y: Double(remaining.minY), width: itemWidth, height: stripHeight)
          tiles.append(TreemapTile(node: item.node, rect: inset(raw, padding: padding, within: bounds), fraction: item.fraction))
          cursorX += itemWidth
        }
        let nextY = min(Double(remaining.maxY), Double(remaining.minY) + stripHeight)
        remaining = CGRect(
          x: Double(remaining.minX),
          y: nextY,
          width: Double(remaining.width),
          height: max(0, Double(remaining.maxY) - nextY)
        )
      }
    }

    return tiles
  }

  private static func worstAspectRatio(
    _ row: [(node: DiskUsageNode, area: Double, fraction: Double)],
    side: Double
  ) -> Double {
    guard !row.isEmpty, side > 0 else { return .infinity }
    var sum = 0.0
    var minArea = Double.infinity
    var maxArea = 0.0
    for item in row {
      sum += item.area
      if item.area < minArea { minArea = item.area }
      if item.area > maxArea { maxArea = item.area }
    }
    guard minArea > 0, sum > 0 else { return .infinity }
    let s2 = side * side
    let sum2 = sum * sum
    return max((s2 * maxArea) / sum2, sum2 / (s2 * minArea))
  }

  private static func inset(_ rect: CGRect, padding: CGFloat, within bounds: CGRect) -> CGRect {
    let clamped = rect.intersection(bounds)
    guard padding > 0, !clamped.isNull else { return clamped.isNull ? .zero : clamped }
    let dx = min(padding / 2, max(0, (clamped.width - 1) / 2))
    let dy = min(padding / 2, max(0, (clamped.height - 1) / 2))
    return clamped.insetBy(dx: dx, dy: dy)
  }
}

public struct LargeFileItem: Identifiable, Sendable, Equatable {
  public var id: URL { url }
  public let url: URL
  public let bytes: Int64
  public let modified: Date?
  public let category: StorageCategory

  public init(url: URL, bytes: Int64, modified: Date?, category: StorageCategory) {
    self.url = url
    self.bytes = bytes
    self.modified = modified
    self.category = category
  }
}

public struct LargeFilesReport: Sendable, Equatable {
  public let root: URL
  public let minBytes: Int64
  public let items: [LargeFileItem]
  public let scannedFiles: Int
  public let skippedItems: Int

  public init(root: URL, minBytes: Int64, items: [LargeFileItem], scannedFiles: Int, skippedItems: Int) {
    self.root = root
    self.minBytes = minBytes
    self.items = items
    self.scannedFiles = scannedFiles
    self.skippedItems = skippedItems
  }
}

public struct DuplicateFile: Identifiable, Sendable, Equatable {
  public var id: URL { url }
  public let url: URL
  public let modified: Date?

  public init(url: URL, modified: Date?) {
    self.url = url
    self.modified = modified
  }
}

public struct DuplicateGroup: Identifiable, Sendable, Equatable {
  public let id: String
  public let bytes: Int64
  public let files: [DuplicateFile]
  public let category: StorageCategory

  public var reclaimableBytes: Int64 {
    bytes * Int64(max(0, files.count - 1))
  }

  public init(id: String, bytes: Int64, files: [DuplicateFile], category: StorageCategory) {
    self.id = id
    self.bytes = bytes
    self.files = files
    self.category = category
  }
}

public struct DuplicatesReport: Sendable, Equatable {
  public let root: URL
  public let minBytes: Int64
  public let groups: [DuplicateGroup]
  public let totalReclaimableBytes: Int64
  public let scannedFiles: Int
  public let skippedItems: Int

  public init(
    root: URL,
    minBytes: Int64,
    groups: [DuplicateGroup],
    totalReclaimableBytes: Int64,
    scannedFiles: Int,
    skippedItems: Int
  ) {
    self.root = root
    self.minBytes = minBytes
    self.groups = groups
    self.totalReclaimableBytes = totalReclaimableBytes
    self.scannedFiles = scannedFiles
    self.skippedItems = skippedItems
  }
}

public struct FolderSizeSummary: Sendable, Equatable {
  public let bytes: Int64
  public let fileCount: Int
  public let skippedItems: Int

  public init(bytes: Int64, fileCount: Int, skippedItems: Int) {
    self.bytes = bytes
    self.fileCount = fileCount
    self.skippedItems = skippedItems
  }
}

public enum StorageInsights {
  private static let scanKeys: Set<URLResourceKey> = metadataKeys.union([
    .isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey,
  ])

  public static func diskUsage(in root: URL, hidden: Bool = false) throws -> DiskUsageReport {
    let root = root.standardizedFileURL
    let keys = scanKeys
    let rootValues = try root.resourceValues(forKeys: keys)
    if isOffline(root, values: rootValues) {
      throw problem("Folder is offline: " + root.path)
    }

    let children = try FileManager.default.contentsOfDirectory(
      at: root,
      includingPropertiesForKeys: Array(keys),
      options: hidden ? [] : [.skipsHiddenFiles]
    )

    var nodes: [DiskUsageNode] = []
    var totalBytes: Int64 = 0
    var totalFiles = 0
    var skipped = 0
    var categoryTotals: [StorageCategory: (bytes: Int64, count: Int)] = [:]

    for child in children {
      try Task.checkCancellation()
      guard let values = try? child.resourceValues(forKeys: keys) else {
        skipped += 1
        continue
      }
      if values.isSymbolicLink == true { continue }
      if isOffline(child, values: values) {
        skipped += 1
        continue
      }

      let isDir = values.isDirectory == true
      let isPackage = values.isPackage == true

      if isDir {
        let sub = try measureDirectory(child, hidden: true)
        skipped += sub.skippedItems
        let category: StorageCategory = isPackage
          ? StorageCategory.classify(url: child, isDirectory: false, contentType: values.contentType)
          : .folders
        let node = DiskUsageNode(
          id: child.path,
          url: child,
          name: child.lastPathComponent,
          bytes: sub.bytes,
          fileCount: sub.fileCount,
          isDirectory: !isPackage,
          category: category,
          modified: values.contentModificationDate
        )
        nodes.append(node)
        totalBytes += sub.bytes
        totalFiles += sub.fileCount
        var bucket = categoryTotals[category] ?? (0, 0)
        bucket.bytes += sub.bytes
        bucket.count += 1
        categoryTotals[category] = bucket
      } else {
        let size = Int64(values.fileSize ?? 0)
        let category = StorageCategory.classify(url: child, isDirectory: false, contentType: values.contentType)
        let node = DiskUsageNode(
          id: child.path,
          url: child,
          name: child.lastPathComponent,
          bytes: size,
          fileCount: 1,
          isDirectory: false,
          category: category,
          modified: values.contentModificationDate
        )
        nodes.append(node)
        totalBytes += size
        totalFiles += 1
        var bucket = categoryTotals[category] ?? (0, 0)
        bucket.bytes += size
        bucket.count += 1
        categoryTotals[category] = bucket
      }
    }

    nodes.sort { a, b in
      if a.bytes != b.bytes { return a.bytes > b.bytes }
      return a.name.localizedStandardCompare(b.name) == .orderedAscending
    }

    let breakdown = StorageCategory.allCases.compactMap { category -> CategoryTotal? in
      guard let entry = categoryTotals[category], entry.bytes > 0 else { return nil }
      return CategoryTotal(category: category, bytes: entry.bytes, itemCount: entry.count)
    }.sorted { a, b in
      if a.bytes != b.bytes { return a.bytes > b.bytes }
      return a.category.displayName < b.category.displayName
    }

    return DiskUsageReport(
      root: root,
      totalBytes: totalBytes,
      totalFiles: totalFiles,
      nodes: nodes,
      categoryBreakdown: breakdown,
      skippedItems: skipped
    )
  }

  public static func folderSummary(in root: URL, hidden: Bool = true) throws -> FolderSizeSummary {
    let root = root.standardizedFileURL
    let values = try root.resourceValues(forKeys: scanKeys)
    if isOffline(root, values: values) {
      throw problem("Folder is offline: " + root.path)
    }
    return try measureDirectory(root, hidden: hidden)
  }

  private static func measureDirectory(_ root: URL, hidden: Bool) throws -> FolderSizeSummary {
    let keys = scanKeys
    var bytes: Int64 = 0
    var fileCount = 0
    var skipped = 0
    var pending = [root]

    while let folder = pending.popLast() {
      try Task.checkCancellation()
      let children: [URL]
      do {
        children = try FileManager.default.contentsOfDirectory(
          at: folder,
          includingPropertiesForKeys: Array(keys),
          options: hidden ? [] : [.skipsHiddenFiles]
        )
      } catch {
        skipped += 1
        continue
      }
      for url in children {
        try Task.checkCancellation()
        guard let values = try? url.resourceValues(forKeys: keys) else {
          skipped += 1
          continue
        }
        if values.isSymbolicLink == true { continue }
        if isOffline(url, values: values) {
          skipped += 1
          continue
        }
        if values.isDirectory == true {
          pending.append(url)
        } else {
          bytes += Int64(values.fileSize ?? 0)
          fileCount += 1
        }
      }
    }

    return FolderSizeSummary(bytes: bytes, fileCount: fileCount, skippedItems: skipped)
  }

  public static func largeFiles(
    in root: URL,
    minBytes: Int64 = 50 * 1024 * 1024,
    limit: Int = 200,
    hidden: Bool = false
  ) throws -> LargeFilesReport {
    let root = root.standardizedFileURL
    let keys = scanKeys
    if isOffline(root, values: try root.resourceValues(forKeys: keys)) {
      throw problem("Folder is offline: " + root.path)
    }

    var matches: [LargeFileItem] = []
    var scannedFiles = 0
    var skipped = 0
    var pending = [root]

    while let folder = pending.popLast() {
      try Task.checkCancellation()
      let children: [URL]
      do {
        children = try FileManager.default.contentsOfDirectory(
          at: folder,
          includingPropertiesForKeys: Array(keys),
          options: hidden ? [] : [.skipsHiddenFiles]
        )
      } catch {
        if folder == root { throw error }
        skipped += 1
        continue
      }

      for url in children {
        try Task.checkCancellation()
        guard let values = try? url.resourceValues(forKeys: keys) else {
          skipped += 1
          continue
        }
        if values.isSymbolicLink == true { continue }
        if isOffline(url, values: values) {
          skipped += 1
          continue
        }
        if values.isDirectory == true {
          if values.isPackage != true {
            pending.append(url)
          }
          continue
        }
        guard values.isRegularFile == true else { continue }
        scannedFiles += 1
        let size = Int64(values.fileSize ?? 0)
        if size >= minBytes {
          let category = StorageCategory.classify(url: url, isDirectory: false, contentType: values.contentType)
          matches.append(LargeFileItem(url: url, bytes: size, modified: values.contentModificationDate, category: category))
        }
      }
    }

    matches.sort { a, b in
      if a.bytes != b.bytes { return a.bytes > b.bytes }
      return a.url.path.localizedStandardCompare(b.url.path) == .orderedAscending
    }
    if limit > 0 && matches.count > limit {
      matches = Array(matches.prefix(limit))
    }

    return LargeFilesReport(
      root: root,
      minBytes: minBytes,
      items: matches,
      scannedFiles: scannedFiles,
      skippedItems: skipped
    )
  }

  public static func duplicates(
    in root: URL,
    minBytes: Int64 = 1 * 1024 * 1024,
    hidden: Bool = false
  ) throws -> DuplicatesReport {
    let root = root.standardizedFileURL
    let keys = scanKeys
    if isOffline(root, values: try root.resourceValues(forKeys: keys)) {
      throw problem("Folder is offline: " + root.path)
    }

    struct Candidate {
      let url: URL
      let bytes: Int64
      let modified: Date?
      let category: StorageCategory
    }

    var bySize: [Int64: [Candidate]] = [:]
    var scannedFiles = 0
    var skipped = 0
    var pending = [root]

    // Stage 1: Group regular, non-offline files by exact byte size
    while let folder = pending.popLast() {
      try Task.checkCancellation()
      let children: [URL]
      do {
        children = try FileManager.default.contentsOfDirectory(
          at: folder,
          includingPropertiesForKeys: Array(keys),
          options: hidden ? [] : [.skipsHiddenFiles]
        )
      } catch {
        if folder == root { throw error }
        skipped += 1
        continue
      }

      for url in children {
        try Task.checkCancellation()
        guard let values = try? url.resourceValues(forKeys: keys) else {
          skipped += 1
          continue
        }
        if values.isSymbolicLink == true { continue }
        if isOffline(url, values: values) {
          skipped += 1
          continue
        }
        if values.isDirectory == true {
          if values.isPackage != true {
            pending.append(url)
          }
          continue
        }
        guard values.isRegularFile == true else { continue }
        scannedFiles += 1
        let size = Int64(values.fileSize ?? 0)
        guard size >= max(1, minBytes) else { continue }
        let category = StorageCategory.classify(url: url, isDirectory: false, contentType: values.contentType)
        bySize[size, default: []].append(
          Candidate(url: url, bytes: size, modified: values.contentModificationDate, category: category)
        )
      }
    }

    var groups: [DuplicateGroup] = []

    // Stage 2: Partial hash (first 64 KB + last 64 KB) for size collisions
    for (size, candidates) in bySize where candidates.count >= 2 {
      try Task.checkCancellation()
      var byPartial: [String: [Candidate]] = [:]
      for candidate in candidates {
        try Task.checkCancellation()
        do {
          let partial = try partialHash(of: candidate.url, fileSize: size)
          byPartial[partial, default: []].append(candidate)
        } catch {
          skipped += 1
        }
      }

      // Stage 3: Full streaming SHA-256 for partial-hash matches
      for (_, partialGroup) in byPartial where partialGroup.count >= 2 {
        try Task.checkCancellation()
        var byFull: [String: [Candidate]] = [:]
        for candidate in partialGroup {
          try Task.checkCancellation()
          do {
            let digest = try fullHash(of: candidate.url)
            byFull[digest, default: []].append(candidate)
          } catch {
            skipped += 1
          }
        }

        for (digest, matches) in byFull where matches.count >= 2 {
          let sortedFiles = matches.sorted { a, b in
            let dateA = a.modified ?? .distantPast
            let dateB = b.modified ?? .distantPast
            if dateA != dateB { return dateA > dateB }
            return a.url.path.localizedStandardCompare(b.url.path) == .orderedAscending
          }.map { DuplicateFile(url: $0.url, modified: $0.modified) }

          groups.append(
            DuplicateGroup(
              id: digest,
              bytes: size,
              files: sortedFiles,
              category: matches[0].category
            )
          )
        }
      }
    }

    groups.sort { a, b in
      if a.reclaimableBytes != b.reclaimableBytes { return a.reclaimableBytes > b.reclaimableBytes }
      if a.bytes != b.bytes { return a.bytes > b.bytes }
      return a.id < b.id
    }

    let totalReclaimable = groups.reduce(Int64(0)) { $0 + $1.reclaimableBytes }

    return DuplicatesReport(
      root: root,
      minBytes: minBytes,
      groups: groups,
      totalReclaimableBytes: totalReclaimable,
      scannedFiles: scannedFiles,
      skippedItems: skipped
    )
  }

  private static let sampleChunkSize = 64 * 1024
  private static let streamChunkSize = 256 * 1024

  private static func partialHash(of url: URL, fileSize: Int64) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    if fileSize <= Int64(sampleChunkSize * 2) {
      if let data = try handle.readToEnd() {
        hasher.update(data: data)
      }
    } else {
      if let head = try handle.read(upToCount: sampleChunkSize) {
        hasher.update(data: head)
      }
      try handle.seek(toOffset: UInt64(fileSize - Int64(sampleChunkSize)))
      if let tail = try handle.read(upToCount: sampleChunkSize) {
        hasher.update(data: tail)
      }
    }
    return hexDigest(hasher.finalize())
  }

  private static func fullHash(of url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    while true {
      try Task.checkCancellation()
      guard let chunk = try handle.read(upToCount: streamChunkSize), !chunk.isEmpty else {
        break
      }
      hasher.update(data: chunk)
    }
    return hexDigest(hasher.finalize())
  }

  private static func hexDigest(_ digest: SHA256.Digest) -> String {
    digest.map { String(format: "%02x", $0) }.joined()
  }
}

public actor DiskUsageCache {
  public static let shared = DiskUsageCache()

  private struct Key: Hashable {
    let path: String
    let hidden: Bool
  }

  private var reports: [Key: DiskUsageReport] = [:]
  private var summaries: [String: FolderSizeSummary] = [:]

  public func cached(for root: URL, hidden: Bool) -> DiskUsageReport? {
    reports[Key(path: root.standardizedFileURL.path, hidden: hidden)]
  }

  public func report(for root: URL, hidden: Bool, forceRefresh: Bool = false) async throws -> DiskUsageReport {
    let standardized = root.standardizedFileURL
    let key = Key(path: standardized.path, hidden: hidden)
    if !forceRefresh, let existing = reports[key] {
      return existing
    }
    let worker = Task.detached(priority: .utility) {
      try StorageInsights.diskUsage(in: standardized, hidden: hidden)
    }
    let computed = try await withTaskCancellationHandler {
      try await worker.value
    } onCancel: {
      worker.cancel()
    }
    reports[key] = computed
    summaries[standardized.path] = FolderSizeSummary(
      bytes: computed.totalBytes,
      fileCount: computed.totalFiles,
      skippedItems: computed.skippedItems
    )
    for node in computed.nodes where node.isDirectory {
      if let nodeURL = node.url {
        summaries[nodeURL.standardizedFileURL.path] = FolderSizeSummary(
          bytes: node.bytes,
          fileCount: node.fileCount,
          skippedItems: 0
        )
      }
    }
    return computed
  }

  public func summary(for folder: URL, forceRefresh: Bool = false) async throws -> FolderSizeSummary {
    let standardized = folder.standardizedFileURL
    if !forceRefresh, let cached = summaries[standardized.path] {
      return cached
    }
    let worker = Task.detached(priority: .utility) {
      try StorageInsights.folderSummary(in: standardized, hidden: true)
    }
    let computed = try await withTaskCancellationHandler {
      try await worker.value
    } onCancel: {
      worker.cancel()
    }
    summaries[standardized.path] = computed
    return computed
  }

  public func invalidate(pathPrefix: String? = nil) {
    guard let prefix = pathPrefix else {
      reports.removeAll()
      summaries.removeAll()
      return
    }
    reports = reports.filter { !$0.key.path.hasPrefix(prefix) && !prefix.hasPrefix($0.key.path) }
    summaries = summaries.filter { !$0.key.hasPrefix(prefix) && !prefix.hasPrefix($0.key) }
  }
}
