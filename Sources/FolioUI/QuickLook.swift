@preconcurrency import Quartz
import SwiftUI

@MainActor
protocol FileSelectionPreviewing: AnyObject {
  func previewCurrentSelection()
}

struct QuickLookPanel: NSViewRepresentable {
  @Binding var request: [URL]?

  func makeNSView(context: Context) -> Anchor { Anchor() }

  func updateNSView(_ view: Anchor, context: Context) {
    guard let request, !request.isEmpty else { return }
    Task { @MainActor in
      guard self.request == request else { return }
      view.show(request)
      self.request = nil
    }
  }

  static func dismantleNSView(_ view: Anchor, coordinator: ()) { view.closeIfOwned() }

  final class Anchor: NSView, @preconcurrency QLPreviewPanelDataSource, @preconcurrency QLPreviewPanelDelegate {
    private var items: [URL] = []
    private weak var previous: NSResponder?

    override var acceptsFirstResponder: Bool { true }

    func show(_ urls: [URL]) {
      guard let window, let panel = QLPreviewPanel.shared() else { return }
      if panel.isVisible, panel.dataSource === self {
        if items == urls {
          panel.orderOut(nil)
        } else {
          items = urls
          panel.reloadData()
          panel.currentPreviewItemIndex = 0
        }
        return
      }
      previous = window.firstResponder
      items = urls
      guard window.makeFirstResponder(self) else {
        items = []
        return
      }
      panel.updateController()
      if panel.dataSource !== self {
        panel.dataSource = self
        panel.delegate = self
      }
      panel.reloadData()
      panel.makeKeyAndOrderFront(nil)
      panel.currentPreviewItemIndex = 0
    }

    func closeIfOwned() {
      guard QLPreviewPanel.sharedPreviewPanelExists(), let panel = QLPreviewPanel.shared(),
        panel.dataSource === self else { return }
      panel.orderOut(nil)
      panel.dataSource = nil
      panel.delegate = nil
    }

    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
      MainActor.assumeIsolated { !items.isEmpty }
    }

    override func beginPreviewPanelControl(_ panel: QLPreviewPanel!) {
      MainActor.assumeIsolated {
        panel.dataSource = self
        panel.delegate = self
      }
    }

    override func endPreviewPanelControl(_ panel: QLPreviewPanel!) {
      MainActor.assumeIsolated {
        panel.dataSource = nil
        panel.delegate = nil
        items = []
        if let previous, window?.firstResponder === self { window?.makeFirstResponder(previous) }
      }
    }

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { items.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
      items.indices.contains(index) ? items[index] as NSURL : nil
    }

    @MainActor func previewPanel(_ panel: QLPreviewPanel!, handle event: NSEvent!) -> Bool {
      guard event.type == .keyDown, event.keyCode == 49,
        event.modifierFlags.intersection([.command, .option, .shift, .control]).isEmpty else { return false }
      panel.orderOut(nil)
      return true
    }
  }
}
