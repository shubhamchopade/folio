import SwiftTerm
import SwiftUI

/// Local monitoring keeps toolbar shortcuts available while an AppKit pane owns first responder.
struct WindowKeys: NSViewRepresentable {
  var handle: (NSEvent) -> Bool
  func makeNSView(context: Context) -> KeyView { KeyView() }
  func updateNSView(_ view: KeyView, context: Context) { view.handle = handle }
  final class KeyView: NSView {
    var handle: ((NSEvent) -> Bool)?
    var monitor: Any?
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      if let monitor {
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
      }
      guard window != nil else { return }
      monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
        guard let self, let window = self.window,
          (event.window ?? NSApp.keyWindow) === window,
          window.attachedSheet == nil,
          !(window.firstResponder is TerminalView)
        else { return event }
        if window.firstResponder is NSTextView {
          let flags = event.modifierFlags.intersection([.command, .option, .shift, .control])
          guard flags == .command, event.charactersIgnoringModifiers?.lowercased() == "k" else { return event }
        }
        return self.handle?(event) == true ? nil : event
      }
    }
    static func dismantle(_ view: KeyView) {
      if let monitor = view.monitor {
        NSEvent.removeMonitor(monitor)
        view.monitor = nil
      }
    }
  }
  static func dismantleNSView(_ view: KeyView, coordinator: ()) { KeyView.dismantle(view) }
}
