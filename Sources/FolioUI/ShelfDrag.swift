import AppKit
import SwiftUI

struct ShelfDrag: NSViewRepresentable {
  let urls: [URL]
  func makeNSView(context: Context) -> Handle { Handle(labelWithString: "Drag Files") }
  func updateNSView(_ view: Handle, context: Context) {
    view.urls = urls
    view.textColor = urls.isEmpty ? .disabledControlTextColor : .linkColor
    view.setAccessibilityLabel("Drag \(urls.count) staged files")
  }
  final class Handle: NSTextField, NSDraggingSource {
    var urls: [URL] = []
    override func mouseDown(with event: NSEvent) {
      guard !urls.isEmpty else { return }
      let point = convert(event.locationInWindow, from: nil)
      let items = urls.map { url in
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let image = NSWorkspace.shared.icon(forFile: url.path)
        item.setDraggingFrame(
          NSRect(x: point.x - 16, y: point.y - 16, width: 32, height: 32), contents: image)
        return item
      }
      beginDraggingSession(with: items, event: event, source: self)
    }
    func draggingSession(
      _ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext
    ) -> NSDragOperation {
      .copy
    }
  }
}
