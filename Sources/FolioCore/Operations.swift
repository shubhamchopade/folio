import Foundation

public enum Action: Sendable, Codable {
  case move(URL, URL)
  case copy(URL, URL)
  case publishCopy(URL, URL)
  case folder(URL)
  case file(URL)
  case trash(URL)
}

public struct UndoReview: Error, Identifiable, Sendable {
  public var id: URL { url }
  public let url: URL
  fileprivate let evidence: String
}

public struct TrashedItem: Identifiable, Sendable {
  public var id: URL { location }
  public let location: URL
  public let original: URL
  fileprivate let inode: UInt64
  fileprivate let device: UInt64
  fileprivate let resultIdentity: FileEvidence?
  fileprivate let originalParent: FileEvidence?
  public func verify() throws {
    let info = try FileEvidence(location)
    guard resultIdentity.map(info.sameObject(as:)) ?? (info.inode == inode && info.device == device) else {
      throw problem("The Trash item at " + location.path + " has been replaced.")
    }
  }
  func verifyOriginalFolder() throws {
    if let originalParent {
      let folder = original.deletingLastPathComponent().resolvingSymlinksInPath()
      guard try FileEvidence(folder).sameObject(as: originalParent) else {
        throw problem("Reconnect the original folder at " + folder.path)
      }
    }
  }

}

public struct Journal: Codable, Sendable {
  private var storage: URL?
  private enum CodingKeys: CodingKey { case past, future, history, version }
  private struct Step: Codable, Sendable {
    let inverse: Action
    let inode: UInt64
    var children: [Step]? = nil
    var evidence: String? = nil
    var job: UUID? = nil
    var receipts: [UUID]? = nil
    var trashed: Bool? = nil
    var resultIdentity: FileEvidence? = nil
    var inverseParent: FileEvidence? = nil
    let device: UInt64
  }
  private var version: Int? = 1
  private var past: [Step] = []
  private var future: [Step] = []
  public private(set) var history: [String] = []
  public var canUndo: Bool { !past.isEmpty }
  public var canRedo: Bool { !future.isEmpty }
  public init() {}
  public init(restoring url: URL) throws {
    if FileManager.default.fileExists(atPath: url.path) {
      self = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
      guard version == nil || version == 1 else { throw problem("Unsupported journal version.") }
      version = 1
    } else {
      self.init()
    }
    storage = url
  }
  private mutating func record(_ description: String) throws {
    history.append(Date().formatted() + "  " + description)
    if let storage {
      try FileManager.default.createDirectory(
        at: storage.deletingLastPathComponent(), withIntermediateDirectories: true)
      try JSONEncoder().encode(self).write(to: storage, options: .atomic)
    }
  }

  private enum Change { case perform, undo, redo }

  private mutating func commit(_ step: Step, change: Change, description: String) throws {
    let before = self
    switch change {
    case .perform:
      past.append(step)
      future.removeAll()
    case .undo:
      future.append(step)
      past.removeLast()
    case .redo:
      past.append(step)
      future.removeLast()
    }
    do {
      try record(description)
    } catch {
      self = before
      let restored = try reverse(step)
      // A move between volumes can allocate a fresh inode during rollback.
      if change == .undo { past[past.count - 1] = restored }
      if change == .redo { future[future.count - 1] = restored }
      throw error
    }
  }
  public mutating func perform(_ action: Action) throws {
    let step = try execute(action)
    try commit(
      step, change: .perform,
      description: String(describing: action) + " → " + String(describing: step.inverse))
  }
  public mutating func perform(_ actions: [Action]) throws {
    guard !actions.isEmpty else { return }
    let step = try group(actions) { try execute($0) }
    try commit(
      step, change: .perform,
      description: actions.map { String(describing: $0) }.joined(separator: "\n"))
  }
  public func recorded(_ item: UUID) -> Bool {
    past.contains { $0.receipts?.contains(item) == true }
  }

  mutating func perform(_ action: Action, job: UUID, item: UUID, title: String) throws {
    guard !recorded(item) else { return }
    let addition = try execute(action)
    do { try recordJob(addition, job: job, item: item, title: title) }
    catch {
      do {
        if case .publishCopy(let staging, let destination) = action {
          try exclusiveRename(destination, staging)
        } else { _ = try reverse(addition) }
      } catch {
        throw problem("Could not roll back " + String(describing: addition.inverse) + ". " + error.localizedDescription)
      }
      throw error
    }
  }

  mutating func adopt(_ inverse: Action, result: URL, originalParent: FileEvidence?, trashed: Bool = false,
                      job: UUID, item: UUID, title: String) throws {
    var step = try makeStep(inverse, result: result)
    step.inverseParent = originalParent
    step.trashed = trashed
    try recordJob(step, job: job, item: item, title: title)
  }

  private mutating func recordJob(_ addition: Step, job: UUID, item: UUID, title: String) throws {
    let before = self
    var entry = addition
    if let previous = past.last, previous.job == job {
      past.removeLast()
      entry.children = (addition.children ?? [addition]) + (previous.children ?? [previous])
      entry.receipts = previous.receipts
      history.removeLast()
    }
    entry.job = job
    entry.receipts = (entry.receipts ?? []) + [item]
    past.append(entry)
    future.removeAll()
    do { try record(title) }
    catch { self = before; throw error }
  }
  private func group<T>(_ inputs: [T], executeOne: (T) throws -> Step) throws -> Step {
    var completed: [Step] = []
    do {
      for input in inputs { completed.append(try executeOne(input)) }
    } catch {
      for step in completed.reversed() {
        do { _ = try reverse(step) }
        catch { throw problem("Rollback could not restore " + String(describing: step.inverse) + ". " + error.localizedDescription) }
      }
      throw error
    }
    var group = completed[0]
    group.children = Array(completed.reversed())
    return group
  }
  public var trashedItems: [TrashedItem] {
    func collect(_ step: Step) -> [TrashedItem] {
      if let children = step.children { return children.flatMap(collect) }
      guard case .move(let location, let original) = step.inverse,
            step.trashed == true ||
            (step.trashed == nil && location.pathComponents.contains(where: { $0 == ".Trash" || $0 == ".Trashes" }))
      else { return [] }
      return [.init(location: location, original: original, inode: step.inode, device: step.device, resultIdentity: step.resultIdentity, originalParent: step.inverseParent)]
    }
    var seen = Set<URL>()
    return (past.reversed().flatMap(collect) + future.reversed().flatMap(collect))
      .filter { seen.insert($0.location).inserted && (try? $0.verify()) != nil }
  }

  public mutating func undo(allowing reviews: [UndoReview] = []) throws {
    guard let step = past.last else { return }
    try commit(
      reverse(step, allowing: reviews), change: .undo, description: "Undo " + String(describing: step.inverse))
  }
  public mutating func redo(allowing reviews: [UndoReview] = []) throws {
    guard let step = future.last else { return }
    try commit(
      reverse(step, allowing: reviews), change: .redo, description: "Redo " + String(describing: step.inverse))
  }
  private func identity(_ url: URL) throws -> (UInt64, UInt64) {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    guard let inode = attributes[.systemFileNumber] as? NSNumber,
      let device = attributes[.systemNumber] as? NSNumber
    else { throw CocoaError(.fileReadUnknown) }
    return (inode.uint64Value, device.uint64Value)
  }
  private func reverse(_ step: Step, allowing reviews: [UndoReview] = []) throws -> Step {
    if let children = step.children {
      var result = try group(children) { try reverse($0, allowing: reviews) }
      result.job = step.job
      result.receipts = step.receipts
      return result
    }
    let source: URL
    switch step.inverse {
    case .move(let url, _), .trash(let url): source = url
    default: throw CocoaError(.fileWriteUnknown)
    }
    let same: Bool
    if let expected = step.resultIdentity { same = try FileEvidence(source).sameObject(as: expected) }
    else { same = try identity(source) == (step.inode, step.device) }
    guard same else {
      throw NSError(
        domain: "Folio", code: 1,
        userInfo: [
          NSLocalizedDescriptionKey:
            "The item at this path has been replaced."
        ])
    }
    if case .move(_, let destination) = step.inverse, let expected = step.inverseParent {
      let folder = destination.deletingLastPathComponent().resolvingSymlinksInPath()
      guard try FileEvidence(folder).sameObject(as: expected) else {
        throw problem("Reconnect the original folder at " + folder.path)
      }
    }
    if let expected = step.evidence {
      let actual = try fingerprint(source)
      if actual != expected, !reviews.contains(where: { $0.url == source && $0.evidence == actual }) {
        throw UndoReview(url: source, evidence: actual)
      }
    }
    return try execute(step.inverse)
  }
  private func execute(_ action: Action) throws -> Step {
    let fm = FileManager.default
    let inverse: Action
    let result: URL
    var originalParent: FileEvidence?
    switch action {
    case .move(let source, _), .trash(let source):
      originalParent = try FileEvidence(source.deletingLastPathComponent().resolvingSymlinksInPath())
    default: break
    }
    switch action {
    case .move(let source, let target), .copy(let source, let target), .publishCopy(let source, let target):
      let info = try FileEvidence(source)
      if info.directory, isInside(target.deletingLastPathComponent(), directory: info) {
        throw problem("Choose a destination outside the source folder.")
      }
    default: break
    }
    switch action {
    case .move(let src, let dst):
      if try FileEvidence(src).device == FileEvidence(dst.deletingLastPathComponent()).device {
        try exclusiveRename(src, dst)
      } else {
        try fm.moveItem(at: src, to: dst)
      }
      result = dst
      inverse = .move(dst, src)
    case .publishCopy(let src, let dst):
      try exclusiveRename(src, dst)
      result = dst
      inverse = .trash(dst)
    case .copy(let src, let dst):
      try fm.copyItem(at: src, to: dst)
      result = dst
      inverse = .trash(dst)
    case .folder(let dst):
      try fm.createDirectory(at: dst, withIntermediateDirectories: false)
      result = dst
      inverse = .trash(dst)
    case .file(let dst):
      try Data().write(to: dst, options: .withoutOverwriting)
      result = dst
      inverse = .trash(dst)
    case .trash(let src):
      var location: NSURL?
      try fm.trashItem(at: src, resultingItemURL: &location)
      guard let location else { throw CocoaError(.fileWriteUnknown) }
      result = location as URL
      inverse = .move(result, src)
    }
    var step = try makeStep(inverse, result: result)
    step.inverseParent = originalParent
    if case .trash = action { step.trashed = true }
    return step
  }

  private func makeStep(_ inverse: Action, result: URL) throws -> Step {
    let (inode, device) = try identity(result)
    return Step(inverse: inverse, inode: inode, evidence: try fingerprint(result),
                resultIdentity: try FileEvidence(result), device: device)
  }
}
