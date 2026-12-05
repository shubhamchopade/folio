import Foundation

public enum Archive {
  /// The caller owns the returned temporary directory and removes it after importing the ZIP.
  public static func prepare(_ sources: [URL]) throws -> URL {
    guard !sources.isEmpty else { throw CocoaError(.fileNoSuchFile) }
    let fm = FileManager.default
    let temporary = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: temporary, withIntermediateDirectories: false)
    let archive = temporary.appendingPathComponent("Archive.zip")
    do {
      try build(sources, at: archive, control: TransferControl())
      return archive
    } catch {
      try? fm.removeItem(at: temporary)
      throw error
    }
  }

  static func build(_ sources: [URL], at archive: URL, control: TransferControl) throws {
    let fm = FileManager.default
    let stage = fm.temporaryDirectory.appendingPathComponent("FolioArchive-" + UUID().uuidString)
    try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    defer { try? fm.removeItem(at: stage) }
    for source in sources {
      var target = stage.appendingPathComponent(source.lastPathComponent)
      if try FileEvidence.existing(target) != nil {
        target = try duplicateURL(for: source, beside: target)
      }
      try transferCopy(source, target, control: control)
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    process.arguments = ["-c", "-k", "--sequesterRsrc", stage.path, archive.path]
    try process.run()
    while process.isRunning && !control.isCancelled { Thread.sleep(forTimeInterval: 0.05) }
    if control.isCancelled && process.isRunning { process.terminate() }
    process.waitUntilExit()
    if control.isCancelled { throw CancellationError() }
    guard process.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
  }
}
