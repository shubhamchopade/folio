import FolioCore
import Foundation

@MainActor
func run() async throws {
  let args = CommandLine.arguments
  guard args.count == 5 else { throw Failure("Expected a phase, source, destination, and state directory.") }
  let source = URL(fileURLWithPath: args[2], isDirectory: true)
  let destination = URL(fileURLWithPath: args[3], isDirectory: true)
  let storage = URL(fileURLWithPath: args[4], isDirectory: true)
  let queue = TransferQueue(folder: storage)
  let first = source.appendingPathComponent("notes.txt")
  let second = source.appendingPathComponent("payload.bin")
  let firstTarget = destination.appendingPathComponent(first.lastPathComponent)
  let secondTarget = destination.appendingPathComponent(second.lastPathComponent)
  let fm = FileManager.default
  guard queue.blocked == nil else { throw Failure(queue.blocked ?? "Queue blocked.") }

  switch args[1] {
  case "start":
    queue.submit("Recoverable move", [
      TransferItem(.move, first, to: firstTarget), TransferItem(.move, second, to: secondTarget),
    ])
    try await wait { !queue.busy }
    throw Failure("The move finished before the test could interrupt it.")
  case "offline":
    guard let job = queue.jobs.first, job.state == .paused, job.completed == 1 else {
      throw Failure("Expected one completed item and an interrupted job after restart.")
    }
    queue.resume(job.id)
    try await wait { !queue.busy }
    guard queue.jobs.first?.state == .review, fm.fileExists(atPath: second.path) else {
      throw Failure("Resuming with the destination disconnected must retain the source and require review.")
    }
    print("Restarted with the disk disconnected. The outstanding source is intact.")
  case "resume":
    guard let job = queue.jobs.first, let item = job.items.first(where: { $0.state == .review }) else {
      throw Failure("Expected the outstanding item to be in review.")
    }
    queue.reviewed(job: job.id, item: item.id, retry: true)
    try await wait { !queue.busy }
    guard let result = queue.jobs.first, result.state == .finished, result.completed == 2 else {
      throw Failure(queue.jobs.first?.items.last?.note ?? "The resumed job did not finish.")
    }
    guard Set(try fm.contentsOfDirectory(atPath: destination.path)) == ["notes.txt", "payload.bin"],
      queue.journal.history.count == 1,
      !fm.fileExists(atPath: first.path), !fm.fileExists(atPath: second.path) else {
      throw Failure("Unexpected transfer output, duplicate, or history entry.")
    }
    print("Reconnected and completed both items as one undoable job.")
  case "undo":
    guard queue.journal.canUndo else { throw Failure("The move was not undoable after a second restart.") }
    queue.reverse(redo: false)
    try await wait { !queue.busy }
    guard queue.undoReview == nil, queue.error == nil,
      (try fm.contentsOfDirectory(atPath: destination.path)).isEmpty,
      try String(contentsOf: first, encoding: .utf8) == "Folio recovery test\n",
      try FileEvidence(second).size == 268_435_456 else {
      throw Failure(queue.error ?? "Undo failed to restore the originals.")
    }
    for item in queue.journal.trashedItems where
      item.original.deletingLastPathComponent().standardizedFileURL.path == destination.standardizedFileURL.path {
      try? fm.removeItem(at: item.location)
    }
    print("Undo after a second restart restored both originals and cleared the destination.")
  default:
    throw Failure("Unknown recovery phase.")
  }
}

struct Failure: LocalizedError {
  let errorDescription: String?
  init(_ description: String) { errorDescription = description }
}

@MainActor
func wait(until condition: () -> Bool) async throws {
  let deadline = ContinuousClock.now + .seconds(40)
  while !condition() {
    guard ContinuousClock.now < deadline else { throw Failure("Timed out waiting for the transfer queue.") }
    try await Task.sleep(for: .milliseconds(15))
  }
}

do {
  try await run()
} catch {
  FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
  exit(1)
}
