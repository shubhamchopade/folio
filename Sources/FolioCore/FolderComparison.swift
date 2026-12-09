import Foundation

public enum FolderComparison {
  public enum Difference: String, CaseIterable, Sendable {
    case leftOnly = "Left Only"
    case rightOnly = "Right Only"
    case changed = "Changed"
    case same = "Same"
    case unavailable = "Unavailable"
  }

  public struct Side: Sendable {
    public let url: URL
    public let size: Int64?
    public let modified: Date?
    fileprivate let kind: Kind
    fileprivate let offline: Bool
  }

  public struct Row: Identifiable, Sendable {
    public var id: String { path }
    public let path: String
    public let left: Side?
    public let right: Side?
    public let difference: Difference
  }

  fileprivate enum Kind: Equatable, Sendable { case folder, file, link, other }

  public static func compare(_ left: URL, _ right: URL, includingHidden: Bool,
    verifyContents: Bool = false
  ) throws -> [Row] {
    let first = try inventory(left, includingHidden: includingHidden)
    let second = try inventory(right, includingHidden: includingHidden)
    let paths = Set(first.keys).union(second.keys).sorted {
      let order = $0.localizedStandardCompare($1)
      return order == .orderedSame ? $0 < $1 : order == .orderedAscending
    }
    return try paths.map { path in
      try Task.checkCancellation()
      let a = first[path]
      let b = second[path]
      let difference: Difference
      switch (a, b) {
      case (let a?, _) where a.offline: difference = .unavailable
      case (_, let b?) where b.offline: difference = .unavailable
      case (nil, _): difference = .rightOnly
      case (_, nil): difference = .leftOnly
      case (let a?, let b?):
        do {
          difference = try equal(a, b, verifyContents: verifyContents) ? .same : .changed
        } catch is CancellationError {
          throw CancellationError()
        } catch {
          difference = .unavailable
        }
      }
      return Row(path: path, left: a, right: b, difference: difference)
    }
  }

  private static func inventory(_ root: URL, includingHidden: Bool) throws -> [String: Side] {
    let keys = metadataKeys.union([.isRegularFileKey])
    let root = root.resolvingSymlinksInPath()
    let rootValues = try root.resourceValues(forKeys: keys)
    guard rootValues.isDirectory == true, !isOffline(root, values: rootValues) else {
      throw problem("Folder is unavailable: " + root.path)
    }
    let manager = FileManager.default
    var pending = [(root, "")]
    var items: [String: Side] = [:]
    while let (folder, prefix) = pending.popLast() {
      try Task.checkCancellation()
      // Fail the comparison if a directory cannot be read. Treating its children
      // as missing would make the differences misleading.
      let entries = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
        options: includingHidden ? [] : [.skipsHiddenFiles])
      for url in entries {
        try Task.checkCancellation()
        let values = try url.resourceValues(forKeys: keys)
        let kind: Kind
        if values.isSymbolicLink == true { kind = .link }
        else if values.isDirectory == true { kind = .folder }
        else if values.isRegularFile == true { kind = .file }
        else { kind = .other }
        let path = prefix + url.lastPathComponent
        let offline = isOffline(url, values: values)
        if kind == .folder {
          // An offline tree cannot be distinguished reliably from an empty tree.
          guard !offline else { throw problem("Download the folder before comparing: " + url.path) }
          pending.append((url, path + "/"))
        }
        items[path] = Side(url: url, size: kind == .file ? values.fileSize.map(Int64.init) : nil,
          modified: values.contentModificationDate, kind: kind, offline: offline)
      }
    }
    return items
  }

  private static func equal(_ first: Side, _ second: Side, verifyContents: Bool) throws -> Bool {
    guard first.kind == second.kind else { return false }
    switch first.kind {
    case .folder: return true
    case .link:
      return try FileManager.default.destinationOfSymbolicLink(atPath: first.url.path)
        == FileManager.default.destinationOfSymbolicLink(atPath: second.url.path)
    case .other: return false
    case .file:
      guard first.size == second.size else { return false }
      guard verifyContents else { return first.modified == second.modified }
      guard !isOffline(first.url), !isOffline(second.url) else {
        throw problem("A file became unavailable during the comparison.")
      }
      let beforeFirst = try FileEvidence(first.url)
      let beforeSecond = try FileEvidence(second.url)
      let a = try FileHandle(forReadingFrom: first.url)
      defer { try? a.close() }
      let b = try FileHandle(forReadingFrom: second.url)
      defer { try? b.close() }
      while true {
        try Task.checkCancellation()
        let left = try a.read(upToCount: 256 * 1024) ?? Data()
        let right = try b.read(upToCount: 256 * 1024) ?? Data()
        if left != right { return false }
        if left.isEmpty {
          guard try beforeFirst.matches(FileEvidence(first.url)),
            try beforeSecond.matches(FileEvidence(second.url)) else {
            throw problem("A file changed during the comparison.")
          }
          return true
        }
      }
    }
  }
}
