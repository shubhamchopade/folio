import Foundation
import Observation

public enum CollisionRule: String, CaseIterable, Codable, Sendable {
  case keepBoth = "Keep Both"
  case replace = "Replace"
  case skip = "Skip"
  case stop = "Stop"
  case merge = "Merge"
  case older = "Replace Older"
}

public struct TransferItem: Codable, Sendable, Identifiable {
  public enum Operation: String, Codable, Sendable {
    case copy, move, duplicate, archive, extract, trash, emptyFolder, file, folder
  }
  public enum State: String, Codable, Sendable { case pending, writing, completed, skipped, review }
  public var id = UUID()
  public let operation: Operation
  public let source: URL
  public var destination: URL?
  public var state = State.pending
  public var note: String?
  public var bytes: Int64?
  var approved: FileEvidence?
  var approvedTree: String?
  var rule: CollisionRule?
  var download = false
  var exact = false
  var origin: FileEvidence?
  var reviewedSource: FileEvidence?
  var reviewedTree: String?
  var targetFolder: FileEvidence?
  var staging: CopyStaging?
  var writes: [TransferWrite]?
  struct ArchiveInput: Codable, Sendable {
    var url: URL
    var identity: FileEvidence?
  }
  public private(set) var archiveMember: Archive.Member?
  public private(set) var archiveMembers: [Archive.Member]?
  var archiveInputs: [ArchiveInput]?
  public var sources: [URL] { archiveInputs?.map(\.url) ?? [source] }
  public var stagingPath: URL? { staging?.folder }
  public var sourceIdentity: FileEvidence? { origin }
  public init(
    _ operation: Operation, _ source: URL, to destination: URL? = nil, exact: Bool = false
  ) {
    self.operation = operation
    self.source = source
    self.destination = destination
    self.exact = exact
    origin = try? FileEvidence(source)
    if let destination {
      targetFolder = try? FileEvidence(
        destination.deletingLastPathComponent().resolvingSymlinksInPath())
    }
  }
  public init(extracting member: Archive.Member, from archive: URL, to folder: URL, evidence: FileEvidence? = nil) {
    self.init(.extract, archive, to: folder.appendingPathComponent(member.name))
    archiveMember = member
    if let evidence { origin = evidence }
  }

  public init(extracting members: [Archive.Member], from archive: URL, to folder: URL, evidence: FileEvidence? = nil) {
    let name = archive.lastPathComponent
    let stem = name.lowercased().hasSuffix(".tar.gz") ? String(name.dropLast(7))
      : archive.deletingPathExtension().lastPathComponent
    self.init(.extract, archive, to: folder.appendingPathComponent(stem.isEmpty || stem == name ? "Archive Contents" : stem))
    archiveMembers = members
    if let evidence { origin = evidence }
  }

  public init(archiving sources: [URL], to folder: URL) {
    let target = folder.appendingPathComponent("Archive.zip")
    self.init(.archive, target, to: target)
    archiveInputs = sources.map { ArchiveInput(url: $0, identity: try? FileEvidence($0)) }
  }

}

public struct TransferReviewLine: Identifiable, Sendable {
  public var id: UUID { item.id }
  public let item: TransferItem
  public let proposedDestination: URL?
  public let detail: String?
  public let blocksStart: Bool

  public static func prepare(_ items: [TransferItem]) throws -> [Self] {
    var plannedFolders = Set<String>()
    var destinations: [String: TransferItem] = [:]
    var destructiveSources = Set<String>()
    return try items.map { original in
      try Task.checkCancellation()
      var item = original
      let target = item.destination ?? ([.file, .folder].contains(item.operation) ? item.source : nil)
      let parent = target?.deletingLastPathComponent()
      do {
        var sharedDestination = false
        if let target {
          let path = target.standardizedFileURL.path
          if let earlier = destinations[path] {
            guard !item.exact, !earlier.exact,
              [.move, .copy, .extract, .archive].contains(item.operation),
              [.move, .copy, .extract, .archive].contains(earlier.operation) else {
              throw problem("More than one action uses this destination.")
            }
            sharedDestination = true
          }
          destinations[path] = item
        }
        if [.move, .trash].contains(item.operation),
          !destructiveSources.insert(item.source.standardizedFileURL.path).inserted {
          throw problem("More than one action changes this source.")
        }
        if let parent, !plannedFolders.contains(parent.standardizedFileURL.path) {
          let values = try parent.resourceValues(forKeys: [.isDirectoryKey, .isWritableKey])
          guard values.isDirectory == true, values.isWritable == true else {
            throw problem("The destination folder is unavailable or read-only.")
          }
        }
        if [.file, .folder].contains(item.operation) {
          guard try FileEvidence.existing(item.source) == nil else { throw CocoaError(.fileWriteFileExists) }
          if item.operation == .folder { plannedFolders.insert(item.source.standardizedFileURL.path) }
          return Self(item: item, proposedDestination: target, detail: nil, blocksStart: false)
        }
        if item.archiveInputs == nil {
          let evidence = try FileEvidence(item.source)
          guard item.origin?.sameObject(as: evidence) == true else {
            throw problem("The source changed. Stage the intended item again.")
          }
          item.reviewedSource = evidence
          if evidence.directory, !isOffline(item.source) { item.reviewedTree = try fingerprint(item.source) }
        }
        if let parent, plannedFolders.contains(parent.standardizedFileURL.path),
          try FileEvidence.existing(parent) == nil {
          let offline = try firstOffline([item.source]) != nil
          return Self(item: item, proposedDestination: target,
            detail: offline ? "Download requires confirmation." : "Uses a folder created by this plan.", blocksStart: false)
        }
        let inspection = try inspect(item)
        let detail: String?
        if let conflict = inspection.conflict {
          detail = conflict.rules.contains(.merge)
            ? "Folder already exists. Choose Merge, Replace, Keep Both or Skip during the transfer."
            : "Destination exists. Folio will ask how to proceed."
        } else if inspection.offline != nil {
          detail = "Download requires confirmation."
        } else if sharedDestination {
          detail = "An earlier item uses this name. Folio will ask how to keep or replace it."
        } else if let bytes = inspection.bytes, item.destination != nil {
          detail = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        } else { detail = nil }
        return Self(item: item, proposedDestination: inspection.destination ?? target, detail: detail, blocksStart: false)
      } catch {
        return Self(item: item, proposedDestination: target, detail: error.localizedDescription, blocksStart: true)
      }
    }
  }
}

public struct TransferJob: Codable, Sendable, Identifiable {
  public enum State: String, Codable, Sendable {
    case waiting, preparing, running, paused, review, cancelled, finished
  }
  public let id: UUID
  public let title: String
  public let created: Date
  public var items: [TransferItem]
  public var state: State
  var rules: [String: CollisionRule] = [:]
  var started: Bool?
  public var completed: Int { items.filter { $0.state == .completed }.count }
}

public struct TransferConflict: Identifiable, Sendable {
  public let id: UUID
  public let source: URL
  public let destination: URL
  public let incoming: FileEvidence
  public let existing: FileEvidence
  public let rules: [CollisionRule]
  let tree: String?
  var type: String { "\(incoming.kind)/\(existing.kind)" }
}

@MainActor @Observable public final class TransferQueue {
  public static let shared = TransferQueue(
    folder: URL.applicationSupportDirectory.appending(path: "Folio"))
  public private(set) var jobs: [TransferJob] = []
  public private(set) var journal = Journal()
  public private(set) var conflict: TransferConflict?
  public private(set) var download: URL?
  public private(set) var busy = false
  public private(set) var blocked: String?
  public var error: String?
  public private(set) var undoReview: UndoReview?
  private var reviewRedo = false
  private var acceptedReviews: [UndoReview] = []
  public var canReverse: Bool {
    !busy && blocked == nil
      && !jobs.contains { $0.started == true && ![.finished, .cancelled].contains($0.state) }
  }
  private let file: URL
  private let historyFile: URL
  private var current: UUID?
  private var control: TransferControl?
  public private(set) var copiedBytes: Int64 = 0
  public private(set) var copyingJob: UUID?
  private struct Store: Codable {
    var version = 1
    var jobs: [TransferJob]
  }
  public init(folder: URL) {
    file = folder.appending(path: "jobs.json")
    historyFile = folder.appending(path: "history.json")
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      journal = try Journal(restoring: historyFile)
      if FileManager.default.fileExists(atPath: file.path) {
        let saved = try JSONDecoder().decode(Store.self, from: Data(contentsOf: file))
        guard saved.version == 1 else { throw problem("Unsupported transfer queue version.") }
        jobs = saved.jobs
        for j in jobs.indices where ![.finished, .cancelled].contains(jobs[j].state) {
          for i in jobs[j].items.indices where jobs[j].items[i].state == .writing {
            if let writes = jobs[j].items[i].writes, writes.allSatisfy({ journal.recorded($0.id) })
            {
              jobs[j].items[i].state = .completed
            } else {
              jobs[j].items[i].state = .pending
              jobs[j].items[i].note =
                "Interrupted. Resume checks the recorded source and destination before writing."
            }
          }
          jobs[j].state = jobs[j].items.contains { $0.state == .review } ? .review : .paused
        }
      }
    } catch {
      blocked =
        "Operation history or transfer queue could not be opened. Recover the files in "
        + folder.path + ". " + error.localizedDescription
    }
  }
  @discardableResult private func save() -> Bool {
    do {
      try JSONEncoder().encode(Store(jobs: jobs)).write(to: file, options: .atomic)
      return true
    } catch {
      blocked = "Queue changes could not be saved. " + error.localizedDescription
      return false
    }
  }
  public func submit(_ title: String, _ items: [TransferItem]) {
    guard !items.isEmpty, blocked == nil else { return }
    jobs.append(.init(id: UUID(), title: title, created: Date(), items: items, state: .waiting))
    if save() { schedule() }
  }
  public func completedWrites(for item: TransferItem) -> Int {
    item.writes?.filter { journal.recorded($0.id) }.count ?? 0
  }
  public func pause(_ id: UUID) { change(id, .paused) }
  public func cancel(_ id: UUID) {
    change(id, .cancelled)
    if current != id {
      Task { await cleanCancelled(id) }
    }
  }

  private func cleanCancelled(_ id: UUID) async {
    guard let job = jobs.first(where: { $0.id == id && $0.state == .cancelled }) else { return }
    for item in job.items where item.state != .completed {
      var note: String?
      do { try await Task.detached { try item.staging?.cleanup() }.value } catch {
        note = error.localizedDescription
      }
      guard let j = jobs.firstIndex(where: { $0.id == id }),
        let i = jobs[j].items.firstIndex(where: { $0.id == item.id })
      else { continue }
      if let note {
        jobs[j].items[i].note = note
      } else {
        jobs[j].items[i].staging = nil
        jobs[j].items[i].state = .skipped
        jobs[j].items[i].note = "Cancelled."
      }
    }
    _ = save()
  }
  public func resume(_ id: UUID) {
    guard let j = jobs.firstIndex(where: { $0.id == id }),
      !jobs[j].items.contains(where: { $0.state == .review })
    else { return }
    change(id, .waiting)
  }
  public func reviewed(job id: UUID, item: UUID, retry: Bool) {
    guard let j = jobs.firstIndex(where: { $0.id == id }),
      let i = jobs[j].items.firstIndex(where: { $0.id == item && $0.state == .review })
    else { return }
    jobs[j].items[i].state = retry ? .pending : .skipped
    jobs[j].items[i].approved = nil
    jobs[j].items[i].rule = nil
    if retry {
      resume(id)
    } else {
      let staging = jobs[j].items[i].staging
      Task {
        do { try await Task.detached { try staging?.cleanup() }.value } catch {
          self.error = error.localizedDescription
        }
        resume(id)
      }
      _ = save()
    }
  }
  private func change(_ id: UUID, _ state: TransferJob.State) {
    guard let j = jobs.firstIndex(where: { $0.id == id }) else { return }
    jobs[j].state = state
    if current == id || jobs[j].started == true {
      conflict = nil
      download = nil
      if state == .cancelled { control?.cancel() }
    }
    if save() { schedule() }
  }
  public func prioritize(_ id: UUID) {
    guard let from = jobs.firstIndex(where: { $0.id == id && $0.state == .waiting }),
      let to = jobs.firstIndex(where: { $0.state == .waiting }), from > to
    else { return }
    jobs.insert(jobs.remove(at: from), at: to)
    _ = save()
  }
  private func schedule() {
    guard !busy, blocked == nil, undoReview == nil else { return }
    let started = jobs.first { $0.started == true && ![.finished, .cancelled].contains($0.state) }
    guard let job = started ?? jobs.first(where: { $0.state == .waiting }), job.state == .waiting
    else { return }
    busy = true
    current = job.id
    Task {
      await run(job.id)
      await cleanCancelled(job.id)
      busy = false
      current = nil
      schedule()
    }
  }
  public func mergePlan(for conflict: TransferConflict) async throws -> [TransferItem] {
    guard self.conflict?.id == conflict.id, conflict.rules.contains(.merge),
      let item = jobs.first(where: { $0.started == true && $0.state == .paused })?
        .items.first(where: { $0.id == conflict.id })
    else { throw problem("The folder collision changed. Review the current collision.") }
    let worker = Task.detached { try mergeChildren(item, conflict: conflict) }
    return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
  }

  public func decide(_ rule: CollisionRule, remaining: Bool) {
    guard let c = conflict, c.rules.contains(rule),
      let j = jobs.firstIndex(where: { $0.started == true && $0.state == .paused }),
      let i = jobs[j].items.firstIndex(where: { $0.id == c.id })
    else { return }
    conflict = nil
    if rule == .stop {
      cancel(jobs[j].id)
      return
    }
    jobs[j].items[i].approved = c.existing
    jobs[j].items[i].approvedTree = c.tree
    jobs[j].items[i].rule = rule
    if remaining { jobs[j].rules[c.type] = rule }
    change(jobs[j].id, .waiting)
  }
  public func allowDownload(_ allow: Bool) {
    guard let j = jobs.firstIndex(where: { $0.started == true && $0.state == .paused }),
      let i = jobs[j].items.firstIndex(where: { $0.state == .pending })
    else { return }
    if allow { jobs[j].items[i].download = true } else { jobs[j].items[i].state = .skipped }
    change(jobs[j].id, .waiting)
  }
  public func reverse(redo: Bool) {
    guard canReverse, undoReview == nil else { return }
    acceptedReviews = []
    runReverse(redo: redo)
  }

  public func confirmUndoReview(_ confirmed: Bool) {
    guard let undoReview else { return }
    self.undoReview = nil
    if confirmed, canReverse {
      acceptedReviews.append(undoReview)
      runReverse(redo: reviewRedo)
    } else {
      schedule()
    }
  }

  private func runReverse(redo: Bool) {
    busy = true
    let snapshot = journal
    let approvals = acceptedReviews
    Task {
      do {
        journal = try await Task.detached {
          var next = snapshot
          if redo { try next.redo(allowing: approvals) } else { try next.undo(allowing: approvals) }
          return next
        }.value
      } catch let review as UndoReview {
        reviewRedo = redo
        undoReview = review
      } catch { self.error = error.localizedDescription }
      busy = false
      schedule()
    }
  }

  public func putBack(_ item: TrashedItem) {
    do {
      try item.verify()
      try item.verifyOriginalFolder()
      submit("Put Back", [TransferItem(.move, item.location, to: item.original, exact: true)])
    } catch { self.error = error.localizedDescription }
  }

  private func run(_ id: UUID) async {
    // Jobs are never removed. Reordering touches waiting rows only. Look up the index after awaits.
    func index() -> Int { jobs.firstIndex { $0.id == id }! }
    jobs[index()].started = true
    if jobs[index()].state == .waiting { jobs[index()].state = .preparing }
    guard save() else { return }
    while [.preparing, .running].contains(jobs[index()].state), blocked == nil {
      guard let i = jobs[index()].items.firstIndex(where: { $0.state == .pending }) else {
        let remaining = jobs[index()].items.filter { $0.state == .completed && $0.staging != nil }
        for item in remaining {
          if let i = jobs[index()].items.firstIndex(where: { $0.id == item.id }) {
            do {
              try await Task.detached { try item.staging?.cleanup() }.value
              jobs[index()].items[i].staging = nil
            } catch { jobs[index()].items[i].note = error.localizedDescription }
          }
        }
        change(id, .finished)
        return
      }
      var item = jobs[index()].items[i]
      do {
        if let writes = item.writes {
          try await apply(writes, item: item, job: id, title: jobs[index()].title)
        } else {
          let inspection = try await Task.detached { [item] in try inspect(item) }.value
          guard [.preparing, .running].contains(jobs[index()].state) else { return }
          jobs[index()].state = .running
          item.destination = inspection.destination
          item.bytes = inspection.bytes
          if let destination = item.destination,
            item.targetFolder == nil
          {
            item.targetFolder = try FileEvidence(
              destination.deletingLastPathComponent().resolvingSymlinksInPath())
          }
          jobs[index()].items[i] = item
          if let offline = inspection.offline, !item.download {
            download = offline
            jobs[index()].state = .paused
            _ = save()
            return
          }
          var replacement: TransferConflict?
          if let c = inspection.conflict {
            var rule =
              item.approved?.matches(c.existing) == true && item.approvedTree == c.tree
              ? item.rule : nil
            if item.approved == nil, let preset = jobs[index()].rules[c.type],
              c.rules.contains(preset)
            {
              rule = preset
            }
            if rule == .older {
              rule =
                c.incoming.modified == c.existing.modified
                ? nil : (c.incoming.modified > c.existing.modified ? .replace : .skip)
            }
            guard let rule, c.rules.contains(rule) else {
              conflict = c
              jobs[index()].state = .paused
              _ = save()
              return
            }
            switch rule {
            case .skip:
              jobs[index()].items[i].state = .skipped
              if !save() { return }
              continue
            case .keepBoth:
              let namingSource = [.archive, .extract].contains(item.operation) ? c.destination : item.source
              item.destination = try duplicateURL(for: namingSource, beside: c.destination)
              item.approved = nil
            case .merge:
              let expanded = try await Task.detached { [item] in
                try mergeChildren(item, conflict: c)
              }.value
              guard jobs[index()].state == .running else { return }
              jobs[index()].items.replaceSubrange(i...i, with: expanded)
              if !save() { return }
              continue
            case .replace: replacement = c
            default: throw problem("Unsupported collision decision.")
            }
          }

          if try needsCopy(item) {
            if item.staging == nil {
              item.staging = try CopyStaging(in: item.destination!, for: item.id)
            }
            item.state = .writing
            jobs[index()].items[i] = item
            guard save() else { return }
            item.staging = try await stage(item, job: id)
          }
          let expectedTarget = replacement
          let writes = try await Task.detached { [item] in
            try planWrites(item, replacement: expectedTarget)
          }.value
          if jobs[index()].state == .cancelled {
            try item.staging?.cleanup()
            jobs[index()].items[i].state = .skipped
            _ = save()
            return
          }
          item.writes = writes
          item.state = .writing
          jobs[index()].items[i] = item
          guard save() else { return }
          try await apply(writes, item: item, job: id, title: jobs[index()].title)
        }
        jobs[index()].items[i].state = .completed
        jobs[index()].items[i].note = nil
        jobs[index()].items[i].staging = nil
        if !save() { return }
      } catch is CancellationError {
        do {
          try jobs[index()].items[i].staging?.cleanup()
          jobs[index()].items[i].staging = nil
          jobs[index()].items[i].state = .skipped
          _ = save()
        } catch {
          jobs[index()].items[i].state = .review
          jobs[index()].items[i].note = error.localizedDescription
          change(id, .review)
        }
        return
      } catch is NonemptyMergeSource {
        jobs[index()].items[i].state = .skipped
        jobs[index()].items[i].note = "Source folder retained because some files remain."
        if !save() { return }
      } catch is DestinationChanged {
        // The destination was changed externally while the payload was staged.
        jobs[index()].items[i].state = .pending
        jobs[index()].items[i].approved = item.approved ?? item.origin
        jobs[index()].items[i].rule = nil
        if !save() { return }
      } catch {
        jobs[index()].items[i].state = .review
        jobs[index()].items[i].note = error.localizedDescription
        change(id, .review)
        return
      }
    }
  }
  private func stage(_ item: TransferItem, job: UUID) async throws -> CopyStaging {
    let control = TransferControl()
    self.control = control
    copyingJob = job
    copiedBytes = 0
    let timer = Task {
      while !Task.isCancelled {
        copiedBytes = control.total
        try await Task.sleep(for: .milliseconds(100))
      }
    }
    defer {
      timer.cancel()
      self.control = nil
      copyingJob = nil
    }
    return try await Task.detached {
      guard var staging = item.staging else { throw CocoaError(.fileWriteUnknown) }
      try verifyDestinationFolder(item)
      try staging.verifyOwner()
      if let partial = try FileEvidence.existing(staging.payload) {
        guard staging.copied?.matches(partial) == true || staging.copied == nil else {
          throw problem("Review the partial output at " + staging.payload.path)
        }
        try FileManager.default.removeItem(at: staging.payload)
      }
      if let member = item.archiveMember {
        let before = try FileEvidence(item.source)
        guard item.origin?.matches(before) == true else { throw problem("The archive changed. Open it again.") }
        try Archive.extract(member, from: item.source, to: staging.payload, control: control)
        guard try before.matches(FileEvidence(item.source)) else { throw problem("The archive changed during extraction.") }
      } else if let members = item.archiveMembers {
        let before = try FileEvidence(item.source)
        guard item.origin?.matches(before) == true else { throw problem("The archive changed. Open it again.") }
        try Archive.extract(members, from: item.source, to: staging.payload, control: control)
        guard try before.matches(FileEvidence(item.source)) else { throw problem("The archive changed during extraction.") }
      } else if let inputs = item.archiveInputs {
        try validateArchiveInputs(inputs)
        try Archive.build(inputs.map(\.url), at: staging.payload, control: control)
      } else {
        try verifyReviewedSource(item)
        let before = try fingerprint(item.source)
        try transferCopy(item.source, staging.payload, control: control)
        try preserveHardLinks(from: item.source, in: staging.payload, control: control)
        try verifyCopiedContents(item.source, staging.payload, control: control)
        guard try fingerprint(item.source) == before else {
          throw problem("The source changed while copying " + item.source.path)
        }
        staging.beforeCopy = before
      }
      staging.copied = try FileEvidence(staging.payload)
      return staging
    }.value
  }

  private func apply(_ writes: [TransferWrite], item: TransferItem, job: UUID, title: String)
    async throws
  {
    let published = writes.first {
      if case .publishCopy = $0.action { return true }
      return false
    }
    for write in writes {
      let snapshot = journal
      journal = try await Task.detached {
        try verifyDestinationFolder(item)
        if !snapshot.recorded(write.id), case .trash(let source) = write.action,
          source == item.source, let published, let destination = item.destination
        {
          guard let expected = published.before,
            try expected.matches(FileEvidence.existing(destination)),
            try published.evidence == nil || fingerprint(destination) == published.evidence
          else {
            throw problem(
              "The destination changed after verification. The source was retained at "
                + source.path)
          }
        }
        var next = snapshot
        try write.apply(to: &next, job: job, title: title)
        return next
      }.value
    }
    try await Task.detached { try item.staging?.cleanup() }.value
  }

}

private struct Inspection: Sendable {
  var destination: URL?
  var bytes: Int64?
  var offline: URL?
  var conflict: TransferConflict?
}

private func inspect(_ item: TransferItem) throws -> Inspection {
  if [.file, .folder].contains(item.operation) { return Inspection() }
  var result = Inspection(destination: item.destination)
  if let inputs = item.archiveInputs {
    try validateArchiveInputs(inputs)
    try verifyDestinationFolder(item)
    result.offline = try firstOffline(inputs.map(\.url))
    if let dst = result.destination, let existing = try FileEvidence.existing(dst) {
      result.conflict = TransferConflict(
        id: item.id, source: item.source, destination: dst,
        incoming: existing, existing: existing, rules: [.keepBoth, .replace, .skip, .stop],
        tree: existing.directory ? try? fingerprint(dst) : nil)
    }
    return result
  }
  try verifyReviewedSource(item)
  let incoming = try FileEvidence(item.source)
  guard let origin = item.origin,
    (item.operation == .extract ? origin.matches(incoming) : incoming.sameObject(as: origin))
  else {
    throw problem("The source at " + item.source.path + " changed. Stage the intended item again.")
  }
  result.bytes = item.archiveMember?.size ?? (incoming.directory ? nil : incoming.size)
  if let members = item.archiveMembers {
    guard !members.isEmpty else { throw problem("Select at least one archive entry.") }
    result.bytes = try members.filter(\.extractable).reduce(0) { total, entry in
      let (sum, overflow) = total.addingReportingOverflow(entry.size)
      guard !overflow else { throw problem("The archive is too large to extract.") }
      return sum
    }
  }
  if try needsCopy(item) { result.offline = try firstOffline([item.source]) }
  if item.operation == .duplicate { result.destination = try duplicateURL(for: item.source) }
  if let dst = result.destination {
    try verifyDestinationFolder(item)
    let parent = dst.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
    if incoming.directory && isInside(parent, directory: incoming) {
      throw problem("Choose a destination outside the source folder.")
    }
    let volume = try FileEvidence(parent)
    if item.operation != .move || volume.device != incoming.device {
      if incoming.directory && result.offline == nil {
        result.bytes = try FolderScan.bytes(in: item.source)
      }
      if let required = result.bytes,
        let available = try parent.resourceValues(forKeys: [.volumeAvailableCapacityKey])
          .volumeAvailableCapacity,
        required > available
      {
        throw CocoaError(.fileWriteOutOfSpace)
      }
    }
    if let existing = try FileEvidence.existing(dst) {
      guard !item.exact else { throw CocoaError(.fileWriteFileExists) }
      var rules: [CollisionRule] = [.keepBoth, .skip, .stop]
      if incoming.device != existing.device || incoming.inode != existing.inode {
        guard
          !existing.directory
            || !isInside(item.source.deletingLastPathComponent(), directory: existing)
        else {
          throw problem("The destination contains the source.")
        }
        rules += item.operation == .extract ? [.replace] : [.replace, .older]
        if incoming.directory, existing.directory,
          (try? item.source.resourceValues(forKeys: [.isPackageKey]).isPackage) != true,
          (try? dst.resourceValues(forKeys: [.isPackageKey]).isPackage) != true
        {
          rules.append(.merge)
        }
      }
      result.conflict = TransferConflict(
        id: item.id, source: item.source, destination: dst, incoming: incoming, existing: existing,
        rules: rules, tree: existing.directory ? try? fingerprint(dst) : nil)
    }
  }
  return result
}

private struct DestinationChanged: Error {}
private struct NonemptyMergeSource: Error {}

private func verifyReviewedSource(_ item: TransferItem) throws {
  guard let expected = item.reviewedSource else { return }
  guard try expected.matches(FileEvidence(item.source)),
    try item.reviewedTree == nil || item.reviewedTree == fingerprint(item.source) else {
    throw problem("This source changed after review. Stage it again: " + item.source.path)
  }
}

private func verifyDestinationFolder(_ item: TransferItem) throws {
  guard let destination = item.destination, let expected = item.targetFolder else { return }
  let folder = destination.deletingLastPathComponent().resolvingSymlinksInPath()
  let values = try folder.resourceValues(forKeys: [.volumeIsReadOnlyKey, .isWritableKey])
  if values.volumeIsReadOnly == true || values.isWritable == false {
    throw problem("The destination folder is read-only: " + folder.path)
  }
  guard try FileEvidence(folder).sameObject(as: expected) else {
    throw problem("Reconnect the original destination folder at " + folder.path)
  }
}

private func needsCopy(_ item: TransferItem) throws -> Bool {
  if [.copy, .duplicate, .archive, .extract].contains(item.operation) { return true }
  guard item.operation == .move, let destination = item.destination else { return false }
  return try FileEvidence(item.source).device
    != FileEvidence(destination.deletingLastPathComponent()).device
}

private func mergeChildren(_ item: TransferItem, conflict: TransferConflict) throws
  -> [TransferItem]
{
  guard try conflict.existing.matches(FileEvidence(conflict.destination)),
    try conflict.tree == nil || fingerprint(conflict.destination) == conflict.tree
  else { throw DestinationChanged() }
  let children = try FileManager.default.contentsOfDirectory(atPath: item.source.path).sorted()
  try verifyReviewedSource(item)
  var result = try children.map { name in
    try Task.checkCancellation()
    var child = TransferItem(
      item.operation, item.source.appendingPathComponent(name),
      to: conflict.destination.appendingPathComponent(name))
    if item.reviewedSource != nil {
      child.reviewedSource = try FileEvidence(child.source)
      if child.reviewedSource?.directory == true, !isOffline(child.source) {
        child.reviewedTree = try fingerprint(child.source)
      }
    }
    return child
  }
  if item.operation == .move { result.append(TransferItem(.emptyFolder, item.source)) }
  return result
}

private func planWrites(_ item: TransferItem, replacement: TransferConflict?) throws
  -> [TransferWrite]
{
  try verifyReviewedSource(item)
  switch item.operation {
  case .file: return [try TransferWrite(.file(item.source), source: item.source)]
  case .folder: return [try TransferWrite(.folder(item.source), source: item.source)]
  case .emptyFolder:
    guard try FileManager.default.contentsOfDirectory(atPath: item.source.path).isEmpty else {
      throw NonemptyMergeSource()
    }
    fallthrough
  case .trash:
    return [
      try TransferWrite(
        .trash(item.source), source: item.source, evidence: fingerprint(item.source))
    ]
  case .move, .copy, .duplicate, .archive, .extract:
    guard let destination = item.destination else { throw CocoaError(.fileWriteInvalidFileName) }
    try verifyDestinationFolder(item)
    guard try targetMatches(destination, expected: replacement?.existing) else {
      throw DestinationChanged()
    }
    if item.operation != .archive {
      guard let origin = item.origin, try FileEvidence(item.source).sameObject(as: origin) else {
        throw problem("The source changed at " + item.source.path)
      }
    }
    var writes: [TransferWrite] = []
    if let replacement {
      let backup = try TransferWrite(
        .trash(destination), source: destination, evidence: fingerprint(destination))
      guard replacement.existing.matches(backup.before),
        replacement.tree == nil || backup.evidence == replacement.tree
      else { throw DestinationChanged() }
      writes.append(backup)
    }
    if let staging = item.staging {
      try staging.verifyOwner()
      let publish = try TransferWrite(
        .publishCopy(staging.payload, destination), source: staging.payload,
        evidence: fingerprint(staging.payload))
      guard let copied = staging.copied, copied.matches(publish.before) else {
        throw problem("The staged copy changed at " + staging.folder.path)
      }
      writes.append(publish)
      if item.operation == .move {
        writes.append(
          try TransferWrite(.trash(item.source), source: item.source, evidence: staging.beforeCopy))
      }
    } else {
      writes.append(
        try TransferWrite(
          .move(item.source, destination), source: item.source, evidence: fingerprint(item.source)))
    }
    return writes
  }
}

private func validateArchiveInputs(_ inputs: [TransferItem.ArchiveInput]) throws {
  guard !inputs.isEmpty else { throw CocoaError(.fileNoSuchFile) }
  for input in inputs {
    guard let identity = input.identity, try FileEvidence(input.url).sameObject(as: identity) else {
      throw problem("The archive input changed at " + input.url.path)
    }
  }
}

private func firstOffline(_ urls: [URL]) throws -> URL? {
  try urls.first(where: { try requiresDownload($0) })
}

private func targetMatches(_ url: URL, expected: FileEvidence?) throws -> Bool {
  let current = try FileEvidence.existing(url)
  return expected?.matches(current) ?? (current == nil)
}
