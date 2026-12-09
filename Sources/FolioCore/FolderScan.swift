import Foundation

public enum FolderScan {
  public struct SizeReport: Sendable {
    public var bytes: Int64 = 0
    public var skippedItems = 0
  }

  public struct SearchReport: Sendable {
    public var entries: [Entry] = []
    public var skippedItems = 0
  }
  private static func walk(
    _ root: URL, hidden: Bool, descendPackages: Bool = false,
    visit: (URL, URLResourceValues) -> Void
  ) throws -> Int {
    let keys = metadataKeys
    if isOffline(root, values: try root.resourceValues(forKeys: keys)) { throw problem("Folder is offline: " + root.path) }
    var skipped = 0
    var pending = [root]
    while let folder = pending.popLast() {
      try Task.checkCancellation()
      let children: [URL]
      do {
        children = try FileManager.default.contentsOfDirectory(
          at: folder, includingPropertiesForKeys: Array(keys), options: hidden ? [] : [.skipsHiddenFiles])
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
        visit(url, values)
        if isOffline(url, values: values) { skipped += 1 }
        if values.isDirectory == true, values.isSymbolicLink != true,
          descendPackages || values.isPackage != true,
          !isOffline(url, values: values)
        {
          pending.append(url)
        }
      }
    }
    return skipped
  }

  public struct MetadataReport: Sendable {
    public let urls: [URL]
    public let skipped: Int
    public let capped: Bool
  }

  public static func metadata(in root: URL, recursive: Bool, hidden: Bool, limit: Int,
    matching: (URL, URLResourceValues) -> Bool
  ) throws -> MetadataReport {
    let keys = metadataKeys.union([.tagNamesKey, .isRegularFileKey])
    var pending = [root]
    var matches: [URL] = []
    var skipped = 0
    guard !isOffline(root, values: try root.resourceValues(forKeys: keys)) else {
      throw problem("Folder is offline: " + root.path)
    }
    while let folder = pending.popLast() {
      try Task.checkCancellation()
      let urls: [URL]
      do {
        urls = try FileManager.default.contentsOfDirectory(at: folder,
          includingPropertiesForKeys: Array(keys), options: hidden ? [] : [.skipsHiddenFiles])
      } catch {
        if folder == root { throw error }
        skipped += 1
        continue
      }
      for url in urls {
        try Task.checkCancellation()
        guard let values = try? url.resourceValues(forKeys: keys) else { skipped += 1; continue }
        if matching(url, values) {
          if matches.count == limit { return MetadataReport(urls: matches, skipped: skipped, capped: true) }
          matches.append(url)
        }
        if recursive, values.isDirectory == true, values.isPackage != true, values.isSymbolicLink != true {
          if isOffline(url, values: values) { skipped += 1 }
          else { pending.append(url) }
        }
      }
    }
    return MetadataReport(urls: matches, skipped: skipped, capped: false)
  }

  public static func bytes(in root: URL) throws -> Int64 {
    try size(in: root).bytes
  }

  public static func size(in root: URL) throws -> SizeReport {
    var bytes: Int64 = 0
    let skipped = try walk(root, hidden: true, descendPackages: true) { url, values in
      if values.isDirectory != true, values.isSymbolicLink != true,
        !isOffline(url, values: values)
      {
        bytes += Int64(values.fileSize ?? 0)
      }
    }
    return SizeReport(bytes: bytes, skippedItems: skipped)
  }

  public static func search(_ query: String, in root: URL, hidden: Bool) throws -> [Entry] {
    try searchReport(query, in: root, hidden: hidden).entries
  }

  public static func searchReport(_ query: String, in root: URL, hidden: Bool) throws -> SearchReport {
    var matches: [Entry] = []
    let skipped = try walk(root, hidden: hidden) { url, values in
      guard url.lastPathComponent.localizedCaseInsensitiveContains(query) else { return }
      matches.append(
        Entry(
          url: url, folder: values.isDirectory == true && values.isPackage != true,
          size: values.fileSize, modified: values.contentModificationDate,
          offline: isOffline(url, values: values)))
    }
    let sorted = matches.sorted { $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending }
    return SearchReport(entries: sorted, skippedItems: skipped)
  }
}
