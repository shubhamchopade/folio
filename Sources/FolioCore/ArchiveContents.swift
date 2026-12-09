import CFolioArchive
import Foundation

extension Archive {
  public struct Member: Codable, Identifiable, Sendable {
    public let id: Int
    public let path: [String]
    public let size: Int64
    public let folder: Bool
    public let extractable: Bool
    public var name: String { path.last ?? "" }
  }

  public static func supportsBrowsing(_ url: URL) -> Bool {
    let name = url.lastPathComponent.lowercased()
    return [".zip", ".tar", ".tar.gz", ".tgz"].contains(where: { name.hasSuffix($0) })
  }

  public static func contents(of url: URL) throws -> [Member] {
    try read(url) { reader in
      var members: [Member] = []
      var index = 0
      while let entry = try next(reader) {
        try Task.checkCancellation()
        guard index < 100_000 else { throw problem("This archive has more than 100,000 entries.") }
        if let member = member(entry, index: index) { members.append(member) }
        index += 1
      }
      return members
    }
  }

  public static func preview(_ member: Member, from url: URL, at destination: URL, evidence: FileEvidence? = nil) async throws {
    guard member.size <= 32 * 1024 * 1024 else { throw problem("Preview is limited to 32 MB. Extract this file to open it.") }
    let control = TransferControl()
    let work = Task.detached {
      guard try !requiresDownload(url) else { throw problem("Download the archive before previewing a member.") }
      if let evidence, try !evidence.matches(FileEvidence(url)) {
        throw problem("The archive changed. Open it again.")
      }
      try extract(member, from: url, to: destination, control: control)
      if let evidence, try !evidence.matches(FileEvidence(url)) {
        throw problem("The archive changed while preparing the preview.")
      }
    }
    try await withTaskCancellationHandler { try await work.value } onCancel: {
      control.cancel()
      work.cancel()
    }
  }

  static func extract(_ member: Member, from url: URL, to destination: URL, control: TransferControl) throws {
    guard member.extractable else { throw CocoaError(.fileReadUnsupportedScheme) }
    try extractEntries([member.id: (member, destination)], from: url, control: control)
  }

  static func extract(_ members: [Member], from url: URL, to destination: URL, control: TransferControl) throws {
    let fm = FileManager.default
    try fm.createDirectory(at: destination, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    func target(_ path: [String]) -> URL {
      path.reduce(destination) { $0.appendingPathComponent($1) }
    }
    func key(_ path: [String]) -> String {
      path.joined(separator: "/").precomposedStringWithCanonicalMapping
        .folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
    }
    var directories: Set<[String]> = []
    var names = Set<String>()
    var entries: [Int: (Member, URL)] = [:]
    for member in members {
      guard validPath(member.path), member.folder || member.extractable else {
        throw problem("The archive selection contains an unsupported entry.")
      }
      let count = member.folder ? member.path.count : member.path.count - 1
      for i in 0..<count { directories.insert(Array(member.path.prefix(i + 1))) }
      names.insert(key(member.path))
    }
    var claimed = Set<String>()
    // Reject case-equivalent directory paths. A mounted filesystem may treat
    // these as the same location and otherwise merge unrelated trees silently.
    for path in directories {
      guard claimed.insert(key(path)).inserted else {
        throw problem("Archive contains folders that differ only in letter case or Unicode spelling.")
      }
    }
    for path in directories.sorted(by: { $0.count < $1.count }) {
      if control.isCancelled { throw CancellationError() }
      try fm.createDirectory(at: target(path), withIntermediateDirectories: false)
    }
    for member in members where !member.folder {
      if control.isCancelled { throw CancellationError() }
      var path = member.path
      if claimed.contains(key(path)) {
        let base = (member.name as NSString).deletingPathExtension
        let ext = (member.name as NSString).pathExtension
        var index = 2
        repeat {
          path[path.count - 1] = base + " " + String(index) + (ext.isEmpty ? "" : "." + ext)
          index += 1
        } while claimed.contains(key(path)) || names.contains(key(path))
      }
      claimed.insert(key(path))
      guard entries.updateValue((member, target(path)), forKey: member.id) == nil else {
        throw problem("The archive selection contains a duplicate entry reference.")
      }
    }
    try extractEntries(entries, from: url, control: control)
  }

  private static func extractEntries(_ entries: [Int: (Member, URL)], from url: URL, control: TransferControl) throws {
    try read(url) { reader in
      var pending = entries
      var index = 0
      while !pending.isEmpty, let entry = try next(reader) {
        if control.isCancelled { throw CancellationError() }
        if let (member, destination) = pending.removeValue(forKey: index) {
          guard let actual = Self.member(entry, index: index), actual.extractable,
            actual.path == member.path, actual.size == member.size else {
            throw problem("The archive entry changed. Open the archive again.")
          }
          try write(member, reader: reader, to: destination, control: control)
        }
        index += 1
      }
      guard pending.isEmpty else { throw problem("A selected archive entry is unavailable.") }
    }
  }

  private static func write(_ member: Member, reader: OpaquePointer, to destination: URL, control: TransferControl) throws {
    let descriptor = open(destination.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    defer { try? file.close() }
    var buffer = Data(count: 128 * 1024)
    var total: Int64 = 0
    while !control.isCancelled {
      let count = buffer.withUnsafeMutableBytes { archive_read_data(reader, $0.baseAddress, $0.count) }
      guard count >= 0 else { throw archiveError(reader) }
      if count == 0 {
        guard total == member.size else { throw problem("The archive entry ended early.") }
        try file.synchronize()
        return
      }
      total += Int64(count)
      guard total <= member.size else { throw problem("The archive entry exceeds its declared size.") }
      try file.write(contentsOf: buffer.prefix(count))
      control.add(Int64(count))
    }
    throw CancellationError()
  }

  private static func validPath(_ parts: [String]) -> Bool {
    !parts.isEmpty && parts.first != "__MACOSX"
      && parts.allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." && !$0.contains("/") && !$0.contains("\0") }
  }

  private static func read<T>(_ url: URL, _ body: (OpaquePointer) throws -> T) throws -> T {
    guard let reader = archive_read_new() else { throw CocoaError(.fileReadUnknown) }
    defer { archive_read_free(reader) }
    archive_read_support_filter_gzip(reader)
    archive_read_support_format_tar(reader)
    archive_read_support_format_zip(reader)
    guard archive_read_open_filename(reader, url.path, 128 * 1024) == 0 else {
      throw archiveError(reader)
    }
    return try body(reader)
  }

  private static func next(_ reader: OpaquePointer) throws -> OpaquePointer? {
    var entry: OpaquePointer?
    let status = archive_read_next_header(reader, &entry)
    if status == 1 { return nil }
    guard status == 0, let entry else { throw archiveError(reader) }
    return entry
  }

  private static func member(_ entry: OpaquePointer, index: Int) -> Member? {
    guard let raw = archive_entry_pathname(entry), let path = String(validatingCString: raw),
      !path.hasPrefix("/") else { return nil }
    let parts = path.split(separator: "/").map(String.init).filter { $0 != "." }
    guard validPath(parts) else { return nil }
    let kind = archive_entry_filetype(entry)
    let size = archive_entry_size(entry)
    return Member(id: index, path: parts, size: size, folder: kind == S_IFDIR,
      extractable: kind == S_IFREG && size >= 0 && archive_entry_hardlink(entry) == nil
        && archive_entry_symlink(entry) == nil)
  }

  private static func archiveError(_ reader: OpaquePointer) -> NSError {
    problem(archive_error_string(reader).flatMap { String(validatingCString: $0) } ?? "Couldn’t read the archive.")
  }
}
