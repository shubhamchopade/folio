import Foundation

public struct Entry: Identifiable, Sendable, Equatable {
  public var id: URL { url }
  public let url: URL
  public let folder: Bool
  public let size: Int?
  public let modified: Date?
  public let offline: Bool

  public init(url: URL, folder: Bool, size: Int?, modified: Date?, offline: Bool) {
    self.url = url
    self.folder = folder
    self.size = size
    self.modified = modified
    self.offline = offline
  }
}

let metadataKeys: Set<URLResourceKey> = [
  .isDirectoryKey, .isPackageKey, .fileSizeKey, .contentTypeKey,
  .isHiddenKey, .isSymbolicLinkKey, .contentModificationDateKey,
  .ubiquitousItemDownloadingStatusKey,
]

public func isOffline(_ url: URL, values: URLResourceValues? = nil) -> Bool {
  if values?.ubiquitousItemDownloadingStatus == .notDownloaded { return true }
  var info = stat()
  return lstat(url.path, &info) == 0 && info.st_flags & UInt32(SF_DATALESS) != 0
}

public func list(_ folder: URL, hidden: Bool, allowDownload: Bool = false) throws -> [Entry] {
  let parts = folder.standardizedFileURL.pathComponents
  if parts.count > 2, parts[1] == "Volumes" {
    let mount = URL(fileURLWithPath: "/Volumes").appendingPathComponent(parts[2])
    if !FileManager.default.fileExists(atPath: mount.path) || (try? mount.resourceValues(forKeys: [.isVolumeKey]).isVolume) == false {
      throw problem("Volume disconnected: " + mount.lastPathComponent)
    }
  }
  let keys = metadataKeys
  if !allowDownload, isOffline(folder, values: try folder.resourceValues(forKeys: keys)) {
    throw problem("Folder is offline: " + folder.path)
  }
  let urls = try FileManager.default.contentsOfDirectory(
    at: folder,
    includingPropertiesForKeys: Array(keys), options: hidden ? [] : [.skipsHiddenFiles])
  return try urls.map { url in
    try Task.checkCancellation()
    let v = try? url.resourceValues(forKeys: keys)
    return Entry(
      url: url, folder: v?.isDirectory == true && v?.isPackage != true,
      size: v?.fileSize, modified: v?.contentModificationDate,
      offline: isOffline(url, values: v))
  }.sorted { a, b in
    if a.folder != b.folder { return a.folder }
    return a.url.lastPathComponent.localizedStandardCompare(b.url.lastPathComponent)
      == .orderedAscending
  }
}

public final class DirectoryWatch {
  private let source: DispatchSourceFileSystemObject
  public init?(_ url: URL, changed: @escaping @Sendable () -> Void) {
    let fd = open(url.path, O_EVTONLY)
    guard fd >= 0 else { return nil }
    source = DispatchSource.makeFileSystemObjectSource(
      fileDescriptor: fd,
      eventMask: [.write, .rename, .delete, .attrib], queue: .main)
    source.setCancelHandler { close(fd) }
    source.setEventHandler(handler: changed)
    source.resume()
  }
  deinit { source.cancel() }
}

public func parentFolder(of folder: URL) -> URL {
  let standardized = folder.standardizedFileURL
  guard standardized.path != "/" else { return standardized }
  return standardized.deletingLastPathComponent().standardizedFileURL
}

public func ancestorFolders(of folder: URL) -> [URL] {
  var current = folder.standardizedFileURL
  var result = [current]
  while current.path != "/" {
    let parent = parentFolder(of: current)
    if parent.path == current.path { break }
    current = parent
    result.append(current)
  }
  return result.reversed()
}

public func requiresDownload(_ root: URL) throws -> Bool {
  var pending = [root]
  while let url = pending.popLast() {
    try Task.checkCancellation()
    let values = try url.resourceValues(forKeys: metadataKeys)
    if values.isSymbolicLink == true { continue }
    if isOffline(url, values: values) { return true }
    if values.isDirectory == true {
      pending += try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(metadataKeys))
    }
  }
  return false
}
