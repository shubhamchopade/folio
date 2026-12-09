import SwiftUI

@MainActor
final class FileDropHover {
  private var folder: URL?
  private var spring: Task<Void, Never>?

  func update(_ info: NSDraggingInfo, folder: URL?, target: URL,
              feedback: (String?) -> Void, open: @escaping (URL) -> Void) {
    let count = info.numberOfValidItemsForDrop
    let items = count > 0 ? count : droppedFiles(info).count
    guard items > 0 else { clear(feedback); return }
    let verb = fileDropMoves(info) ? "Move" : "Copy"
    let name = target.lastPathComponent.isEmpty ? "/" : target.lastPathComponent
    feedback("\(verb) \(items) \(items == 1 ? "item" : "items") → \(name)")
    guard self.folder != folder else { return }
    spring?.cancel()
    self.folder = folder
    if let folder {
      spring = Task {
        guard (try? await Task.sleep(for: .milliseconds(650))) != nil else { return }
        open(folder)
      }
    }
  }

  func clear(_ feedback: (String?) -> Void) {
    spring?.cancel()
    spring = nil
    folder = nil
    feedback(nil)
  }
}
