import CryptoKit
import Foundation

public struct FileEvidence: Codable, Equatable, Sendable {
  public let device: UInt64
  public let inode: UInt64
  public let volume: String?
  public let kind: UInt32
  public let birthSeconds: Int?
  public let birthNanos: Int?
  public let size: Int64
  public let seconds: Int
  public let nanos: Int
  public var directory: Bool { kind == S_IFDIR }
  public var modified: Date { Date(timeIntervalSince1970: Double(seconds) + Double(nanos) / 1e9) }

  public init(_ url: URL, stableVolume: Bool = true) throws {
    var info = stat()
    guard lstat(url.path, &info) == 0 else {
      throw NSError(
        domain: NSPOSIXErrorDomain, code: Int(errno),
        userInfo: [NSFilePathErrorKey: url.path])
    }
    device = UInt64(UInt32(bitPattern: info.st_dev))
    volume =
      stableVolume ? try? url.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString : nil
    inode = info.st_ino
    birthSeconds = info.st_birthtimespec.tv_sec
    birthNanos = info.st_birthtimespec.tv_nsec
    kind = UInt32(info.st_mode & S_IFMT)
    size = info.st_size
    seconds = info.st_mtimespec.tv_sec
    nanos = info.st_mtimespec.tv_nsec
  }
  public func sameObject(as other: Self) -> Bool {
    let sameVolume =
      volume != nil && other.volume != nil ? volume == other.volume : device == other.device
    return sameVolume && inode == other.inode && kind == other.kind
      && birthSeconds == other.birthSeconds && birthNanos == other.birthNanos
  }

  func matches(_ other: Self?) -> Bool {
    guard let other else { return false }
    return sameObject(as: other) && size == other.size && seconds == other.seconds
      && nanos == other.nanos
  }

  static func existing(_ url: URL) throws -> Self? {
    do { return try Self(url) } catch let error as NSError
      where error.domain == NSPOSIXErrorDomain && error.code == ENOENT
    {
      return nil
    }
  }
}

// Include descendants so edits inside an otherwise unchanged directory are visible to undo.
func fingerprint(_ root: URL) throws -> String {
  var digest = SHA256()
  func visit(_ url: URL, relative: String) throws {
    let info = try FileEvidence(url, stableVolume: false)
    digest.update(data: Data(relative.utf8))
    digest.update(data: Data([0]))
    digest.update(
      data: Data(
        "\(info.inode):\(info.kind):\(info.birthSeconds ?? 0):\(info.birthNanos ?? 0)".utf8))
    if !info.directory {
      digest.update(data: Data(":\(info.size):\(info.seconds):\(info.nanos)".utf8))
    }
    digest.update(data: Data([0]))
    if info.directory && !isOffline(url) {
      for name in try FileManager.default.contentsOfDirectory(atPath: url.path).sorted() {
        try visit(url.appendingPathComponent(name), relative: relative + "/" + name)
      }
    }
  }
  try visit(root, relative: "")
  return Data(digest.finalize()).base64EncodedString()
}

func problem(_ message: String) -> NSError {
  NSError(domain: "Folio", code: 3, userInfo: [NSLocalizedDescriptionKey: message])
}

func isInside(_ url: URL, directory: FileEvidence) -> Bool {
  var folder = url.resolvingSymlinksInPath().standardizedFileURL
  for _ in folder.pathComponents {
    if (try? FileEvidence(folder))?.sameObject(as: directory) == true { return true }
    folder.deleteLastPathComponent()
  }
  return false
}
