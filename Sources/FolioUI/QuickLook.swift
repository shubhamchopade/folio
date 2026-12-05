@preconcurrency import Quartz
import SwiftUI

struct QuickLookPanel: NSViewControllerRepresentable {
  @Binding var url: URL?
  func makeNSViewController(context: Context) -> Controller { Controller() }
  func updateNSViewController(_ controller: Controller, context: Context) {
    guard let url else { return }
    Task { @MainActor in
      guard self.url == url else { return }
      controller.show(url)
      self.url = nil
    }
  }
  final class Controller: NSViewController, @preconcurrency QLPreviewPanelDataSource,
    QLPreviewPanelDelegate
  {
    private var item: URL?
    private weak var previous: NSResponder?
    override func loadView() { view = NSView() }
    func show(_ url: URL) {
      guard let window = view.window, let panel = QLPreviewPanel.shared() else { return }
      if panel.isVisible {
        panel.orderOut(nil)
        return
      }
      previous = window.firstResponder
      item = url
      window.makeFirstResponder(self)
      panel.updateController()
      panel.makeKeyAndOrderFront(nil)
      panel.reloadData()
    }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsPreviewPanelControl(_ panel: QLPreviewPanel!) -> Bool {
      MainActor.assumeIsolated { item != nil }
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
        item = nil
        if let previous, view.window?.firstResponder === self { view.window?.makeFirstResponder(previous) }
      }
    }
    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { item == nil ? 0 : 1 }
    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
      item as NSURL?
    }
  }
}
