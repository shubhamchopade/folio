import Darwin
import Foundation

final class TransferControl: @unchecked Sendable {
  private let lock = NSLock()
  private var cancelled = false
  private var bytes: Int64 = 0
  func cancel() { lock.withLock { cancelled = true } }
  var isCancelled: Bool { lock.withLock { cancelled } }
  var total: Int64 { lock.withLock { bytes } }
  func add(_ delta: Int64) { lock.withLock { bytes += delta } }
}

private final class CopyContext {
  let control: TransferControl
  var last: Int64 = 0
  var failure: Int32?
  init(_ control: TransferControl) { self.control = control }
}

private let copyStatus: copyfile_callback_t = { what, stage, state, _, _, context in
  guard let context else { return COPYFILE_QUIT }
  let info = Unmanaged<CopyContext>.fromOpaque(context).takeUnretainedValue()
  if stage == COPYFILE_ERR {
    info.failure = errno
    return COPYFILE_QUIT
  }
  if info.control.isCancelled { return COPYFILE_QUIT }
  if what == COPYFILE_COPY_DATA {
    if stage == COPYFILE_START { info.last = 0 }
    if stage == COPYFILE_PROGRESS {
      var value: Int64 = 0
      if copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &value) == 0 {
        info.control.add(max(0, value - info.last))
        info.last = value
      }
    }
  }
  return COPYFILE_CONTINUE
}

func transferCopy(_ source: URL, _ destination: URL, control: TransferControl) throws {
  guard let state = copyfile_state_alloc() else { throw CocoaError(.fileWriteUnknown) }
  defer { copyfile_state_free(state) }
  let context = CopyContext(control)
  let pointer = Unmanaged.passUnretained(context).toOpaque()
  let callback = unsafeBitCast(copyStatus, to: UnsafeRawPointer.self)
  guard copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), callback) == 0,
    copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), pointer) == 0
  else {
    throw CocoaError(.fileWriteUnknown)
  }
  let flags = copyfile_flags_t(
    COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_EXCL | COPYFILE_NOFOLLOW)
  let result = withExtendedLifetime(context) {
    copyfile(source.path, destination.path, state, flags)
  }
  if control.isCancelled { throw CancellationError() }
  if let failure = context.failure {
    throw NSError(domain: NSPOSIXErrorDomain, code: Int(failure))
  }
  guard result == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
}

func exclusiveRename(_ source: URL, _ destination: URL) throws {
  guard renamex_np(source.path, destination.path, UInt32(RENAME_EXCL)) == 0 else {
    throw NSError(
      domain: NSPOSIXErrorDomain, code: Int(errno),
      userInfo: [
        NSFilePathErrorKey: source.path,
        "NSDestinationFilePath": destination.path,
      ])
  }
}

struct CopyStaging: Codable, Sendable {
  let folder: URL
  let owner: FileEvidence
  var payload: URL { folder.appendingPathComponent("payload") }
  var copied: FileEvidence?
  var beforeCopy: String?

  init(in destination: URL, for item: UUID) throws {
    folder = destination.deletingLastPathComponent().appendingPathComponent(
      ".folio-transfer-" + item.uuidString)
    try FileManager.default.createDirectory(
      at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    owner = try FileEvidence(folder)
  }

  func verifyOwner() throws {
    guard try FileEvidence.existing(folder)?.sameObject(as: owner) == true else {
      throw problem("Check the staging folder at " + folder.path)
    }
  }

  func cleanup() throws {
    if try FileEvidence.existing(folder) == nil { return }
    try verifyOwner()
    let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
    guard names.allSatisfy({ $0 == "payload" }) else {
      throw problem("The staging folder contains other files. Review " + folder.path)
    }
    try FileManager.default.removeItem(at: folder)
  }
}

struct TransferWrite: Codable, Sendable {
  let id: UUID
  let action: Action
  let before: FileEvidence?
  let sourceParent: FileEvidence?
  let evidence: String?

  init(_ action: Action, source: URL, evidence: String? = nil) throws {
    id = UUID()
    self.action = action
    before = try FileEvidence.existing(source)
    sourceParent = try FileEvidence.existing(
      source.deletingLastPathComponent().resolvingSymlinksInPath())
    self.evidence = evidence
  }

  func apply(to journal: inout Journal, job: UUID, title: String) throws {
    if journal.recorded(id) { return }
    switch action {
    case .move(let source, let destination), .publishCopy(let source, let destination):
      let current = try FileEvidence.existing(source)
      if current == nil, let before,
        try before.matches(FileEvidence.existing(destination))
      {
        let inverse: Action
        if case .publishCopy = action {
          inverse = .trash(destination)
        } else {
          inverse = .move(destination, source)
        }
        if let evidence, try fingerprint(destination) != evidence {
          throw problem("Review changes to the recovered item at " + destination.path)
        }
        try journal.adopt(
          inverse, result: destination, originalParent: sourceParent, job: job, item: id,
          title: title)
        return
      }
      guard let before, before.matches(current) else {
        throw problem("Review the item at " + source.path + " and destination " + destination.path)
      }
      if let evidence, try fingerprint(source) != evidence {
        throw problem("Review changes at " + source.path)
      }
    case .trash(let source):
      let current = try FileEvidence.existing(source)
      if current == nil, let before,
        let trash = try? FileManager.default.url(
          for: .trashDirectory, in: .userDomainMask,
          appropriateFor: source, create: false),
        let result = try FileManager.default.contentsOfDirectory(
          at: trash, includingPropertiesForKeys: nil
        )
        .first(where: { before.matches(try? FileEvidence($0)) })
      {
        try journal.adopt(
          .move(result, source), result: result, originalParent: sourceParent,
          trashed: true, job: job, item: id, title: title)
        return
      }
      guard let before, before.matches(current) else {
        throw problem("Review the item originally at " + source.path + " and check the Trash.")
      }
      if let evidence, try fingerprint(source) != evidence {
        throw problem("Review changes to " + source.path + ". The source was retained.")
      }
    case .folder, .file: break
    case .copy: throw problem("Unsupported write in transfer queue.")
    }
    try journal.perform(action, job: job, item: id, title: title)
  }
}

func preserveHardLinks(from source: URL, in copy: URL, control: TransferControl) throws {
  struct Key: Hashable {
    let device: dev_t
    let inode: ino_t
  }
  var paths: [Key: URL] = [:]
  let fm = FileManager.default
  func visit(_ url: URL, _ target: URL) throws {
    if control.isCancelled { throw CancellationError() }
    var metadata = stat()
    guard lstat(url.path, &metadata) == 0 else {
      throw NSError(
        domain: NSPOSIXErrorDomain, code: Int(errno), userInfo: [NSFilePathErrorKey: url.path])
    }
    switch metadata.st_mode & S_IFMT {
    case S_IFDIR:
      for name in try fm.contentsOfDirectory(atPath: url.path) {
        try visit(url.appendingPathComponent(name), target.appendingPathComponent(name))
      }
    case S_IFREG where metadata.st_nlink > 1:
      let key = Key(device: metadata.st_dev, inode: metadata.st_ino)
      if let first = paths[key] {
        let firstInfo = try FileEvidence(first, stableVolume: false)
        let current = try FileEvidence(target, stableVolume: false)
        if firstInfo.inode != current.inode {
          try fm.removeItem(at: target)
          do {
            try fm.linkItem(at: first, to: target)
          } catch {
            throw problem(
              "The destination could not preserve hard links for " + url.path + ". "
                + error.localizedDescription)
          }
        }
      } else {
        paths[key] = target
      }
    default: break
    }
  }
  try visit(source, copy)
}

func verifyCopiedContents(_ source: URL, _ destination: URL, control: TransferControl) throws {
  if control.isCancelled { throw CancellationError() }
  let original = try FileEvidence(source, stableVolume: false)
  let copy = try FileEvidence(destination, stableVolume: false)
  guard original.kind == copy.kind else { throw problem("The copy differs from " + source.path) }
  switch original.kind {
  case UInt32(S_IFDIR):
    let fm = FileManager.default
    let names = try fm.contentsOfDirectory(atPath: source.path).sorted()
    guard try names == fm.contentsOfDirectory(atPath: destination.path).sorted() else {
      throw problem("The copy differs from " + source.path)
    }
    for name in names {
      try verifyCopiedContents(
        source.appendingPathComponent(name), destination.appendingPathComponent(name),
        control: control)
    }
  case UInt32(S_IFLNK):
    let fm = FileManager.default
    guard
      try fm.destinationOfSymbolicLink(atPath: source.path)
        == fm.destinationOfSymbolicLink(atPath: destination.path)
    else {
      throw problem("The symlink differs from " + source.path)
    }
  case UInt32(S_IFREG):
    let left = try FileHandle(forReadingFrom: source)
    defer { try? left.close() }
    let right = try FileHandle(forReadingFrom: destination)
    defer { try? right.close() }
    while true {
      if control.isCancelled { throw CancellationError() }
      let bytes = try left.read(upToCount: 1_048_576)
      guard try bytes == right.read(upToCount: 1_048_576) else {
        throw problem("The copy differs from " + source.path)
      }
      if bytes == nil || bytes?.isEmpty == true { break }
    }
  default:
    throw problem("Cannot verify this file type at " + source.path)
  }
}
