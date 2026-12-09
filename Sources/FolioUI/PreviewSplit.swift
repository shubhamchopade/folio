import SwiftUI

struct PreviewWidthPreference: PreferenceKey {
  static let defaultValue: CGFloat? = nil

  static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
    value = value ?? nextValue()
  }
}

struct PreviewSplit<ListContent: View, PreviewContent: View>: View {
  let showPreview: Bool
  let minimumListWidth: CGFloat
  let idealListWidth: CGFloat
  var savedWidth: CGFloat?
  var resized: (Double) -> Void = { _ in }
  @ViewBuilder let list: () -> ListContent
  @ViewBuilder let preview: () -> PreviewContent
  @State private var initialWidth: CGFloat?

  var body: some View {
    HSplitView {
      list().frame(
        minWidth: showPreview ? minimumListWidth : nil, idealWidth: idealListWidth,
        maxWidth: .infinity, maxHeight: .infinity)
      if showPreview {
        preview()
          .frame(minWidth: 260, idealWidth: savedWidth ?? initialWidth ?? 326, maxWidth: .infinity)
          .background { PreviewDivider(width: savedWidth ?? initialWidth, minimumListWidth: minimumListWidth) }
          .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width in
            if width > 0 { resized(width) }
          }
          .layoutPriority(-1)
      }
    }
    .onPreferenceChange(PreviewWidthPreference.self) { width in
      if savedWidth == nil, initialWidth == nil { initialWidth = width }
    }
  }
}

// HSplitView uses its ideal width when creating a pane. Move the existing divider
// once when the first preview finishes loading, then let AppKit manage it.
private struct PreviewDivider: NSViewRepresentable {
  let width: CGFloat?
  let minimumListWidth: CGFloat

  func makeNSView(context: Context) -> DividerAnchor { DividerAnchor() }

  func updateNSView(_ view: DividerAnchor, context: Context) {
    view.width = width
    view.minimumListWidth = minimumListWidth
    view.applyWhenLaidOut()
  }

  final class DividerAnchor: NSView {
    var width: CGFloat?
    var minimumListWidth: CGFloat = 0
    private var applied = false

    override func layout() {
      super.layout()
      applyWhenLaidOut()
    }

    func applyWhenLaidOut() {
      guard width != nil, !applied else { return }
      DispatchQueue.main.async { [weak self] in self?.applyWidth() }
    }

    private func applyWidth() {
      guard let width, !applied, window != nil else { return }
      var pane: NSView = self
      while let parent = pane.superview {
        if let split = parent as? NSSplitView, split.isVertical,
          let index = split.arrangedSubviews.firstIndex(of: pane), index > 0 {
          let usable = split.bounds.width - split.dividerThickness
          let maximum = max(260, min(usable * 0.58, usable - minimumListWidth))
          guard usable >= minimumListWidth + 260 else { return }
          applied = true
          split.setPosition(usable - min(max(260, width), maximum), ofDividerAt: index - 1)
          return
        }
        pane = parent
      }
    }
  }
}
