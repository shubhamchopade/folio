import Foundation

public func renamedURL(for source: URL, name: String) throws -> URL {
  guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\0") else {
    throw CocoaError(.fileWriteInvalidFileName)
  }
  return source.deletingLastPathComponent().appendingPathComponent(name)
}

public func duplicateURL(for source: URL, beside target: URL? = nil) throws -> URL {
  let target = target ?? source
  let directory = try source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true
  let ext = directory ? "" : source.pathExtension
  let stem =
    ext.isEmpty ? target.lastPathComponent : target.deletingPathExtension().lastPathComponent
  let parent = target.deletingLastPathComponent()
  let names = Set(try FileManager.default.contentsOfDirectory(atPath: parent.path))
  var index = 1
  while true {
    let suffix = index == 1 ? " copy" : " copy \(index)"
    let name = stem + suffix + (ext.isEmpty ? "" : "." + ext)
    let result = parent.appendingPathComponent(name)
    if !names.contains(name), try FileEvidence.existing(result) == nil { return result }
    index += 1
  }
}
