import AppKit
import SwiftUI

struct SelectableCodeView: NSViewRepresentable {
  let text: String
  let language: CodeLanguage

  static let fontSize = NSFont.preferredFont(forTextStyle: .callout).pointSize
  static let codeFont = NSFont.monospacedSystemFont(ofSize: fontSize, weight: .regular)

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeNSView(context: Context) -> NSView {
    let view = NSView()
    let scrollView = NSScrollView()
    scrollView.drawsBackground = false
    scrollView.hasVerticalScroller = true
    scrollView.hasHorizontalScroller = true
    scrollView.autohidesScrollers = true
    scrollView.borderType = .noBorder
    scrollView.scrollerStyle = .overlay

    let textView = PreviewTextView(frame: .zero)
    textView.isEditable = false
    textView.isSelectable = true
    textView.isRichText = true
    textView.drawsBackground = false
    textView.allowsUndo = false
    textView.isAutomaticQuoteSubstitutionEnabled = false
    textView.isAutomaticDashSubstitutionEnabled = false
    textView.isAutomaticTextReplacementEnabled = false
    textView.isAutomaticSpellingCorrectionEnabled = false
    textView.isContinuousSpellCheckingEnabled = false
    textView.isGrammarCheckingEnabled = false
    textView.smartInsertDeleteEnabled = false
    textView.usesFindBar = true
    textView.isIncrementalSearchingEnabled = true
    textView.textContainerInset = NSSize(width: 8, height: 8)
    textView.minSize = .zero
    textView.maxSize = NSSize(
      width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    textView.isVerticallyResizable = true
    textView.isHorizontallyResizable = true
    textView.textContainer?.lineFragmentPadding = 0
    textView.textContainer?.widthTracksTextView = false
    textView.textContainer?.containerSize = NSSize(
      width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
    scrollView.documentView = textView
    let menu = NSMenu()
    menu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "").target = textView
    menu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "").target = textView
    textView.menu = menu
    scrollView.menu = menu

    let gutter = LineNumberGutter(textView: textView, clipView: scrollView.contentView)
    gutter.translatesAutoresizingMaskIntoConstraints = false
    scrollView.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(gutter)
    view.addSubview(scrollView)
    NSLayoutConstraint.activate([
      gutter.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      gutter.topAnchor.constraint(equalTo: view.topAnchor),
      gutter.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      scrollView.leadingAnchor.constraint(equalTo: gutter.trailingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      scrollView.topAnchor.constraint(equalTo: view.topAnchor),
      scrollView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
    ])

    context.coordinator.textView = textView
    context.coordinator.gutter = gutter
    context.coordinator.apply(text: text, language: language)
    return view
  }

  func updateNSView(_ view: NSView, context: Context) {
    context.coordinator.apply(text: text, language: language)
  }

  @MainActor
  final class Coordinator {
    var textView: NSTextView?
    var gutter: LineNumberGutter?
    private var appliedText: String?
    private var appliedLanguage: CodeLanguage?

    func apply(text: String, language: CodeLanguage) {
      guard let textView, let gutter, let container = textView.textContainer else { return }
      guard appliedText != text || appliedLanguage != language else { return }
      appliedText = text
      appliedLanguage = language

      let lines = text.components(separatedBy: "\n")
      let font = SelectableCodeView.codeFont
      let paragraph = NSMutableParagraphStyle()
      paragraph.lineSpacing = 1.5

      let attributed = NSMutableAttributedString()
      for (index, line) in lines.enumerated() {
        if index > 0 {
          attributed.append(NSAttributedString(string: "\n", attributes: [.font: font]))
        }
        attributed.append(CodeHighlighter.attributed(line, language: language, font: font))
      }
      attributed.addAttribute(
        .paragraphStyle, value: paragraph, range: NSRange(location: 0, length: attributed.length))

      textView.textStorage?.setAttributedString(attributed)
      textView.layoutManager?.ensureLayout(for: container)
      textView.sizeToFit()
      textView.setSelectedRange(NSRange(location: 0, length: 0))

      gutter.update(lineCount: lines.count)
    }
  }
}

private final class PreviewTextView: NSTextView {
  override func menu(for event: NSEvent) -> NSMenu? { menu }
}

final class LineNumberGutter: NSView {
  private weak var textView: NSTextView?
  private let numberFont = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular)
  private lazy var gutterWidth = widthAnchor.constraint(equalToConstant: 34)

  init(textView: NSTextView, clipView: NSClipView) {
    self.textView = textView
    super.init(frame: .zero)
    clipsToBounds = true
    gutterWidth.isActive = true
    clipView.postsBoundsChangedNotifications = true
    NotificationCenter.default.addObserver(
      self, selector: #selector(clipBoundsChanged), name: NSView.boundsDidChangeNotification,
      object: clipView)
  }

  required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var isFlipped: Bool { true }

  func update(lineCount: Int) {
    let sample = "\(lineCount)" as NSString
    let width = sample.size(withAttributes: [.font: numberFont]).width
    gutterWidth.constant = max(34, ceil(width) + 18)
    needsDisplay = true
  }

  @objc private func clipBoundsChanged() { needsDisplay = true }

  override func draw(_ dirtyRect: NSRect) {
    guard let textView,
      let layoutManager = textView.layoutManager,
      let container = textView.textContainer
    else { return }

    let text = textView.string as NSString
    let origin = textView.textContainerOrigin
    let visible = textView.visibleRect
    let glyphRange = layoutManager.glyphRange(forBoundingRect: NSRect(
      x: 0, y: visible.minY - origin.y,
      width: layoutManager.usedRect(for: container).width, height: visible.height), in: container)
    let gutterOrigin = convert(origin, from: textView)
    let attributes: [NSAttributedString.Key: Any] = [
      .font: numberFont,
      .foregroundColor: NSColor.secondaryLabelColor,
    ]

    layoutManager.enumerateLineFragments(forGlyphRange: glyphRange) {
      lineRect, _, _, fragmentGlyphRange, _ in
      let location =
        layoutManager.characterRange(forGlyphRange: fragmentGlyphRange, actualGlyphRange: nil)
        .location
      let label = "\(LineNumberGutter.lineNumber(for: location, in: text))" as NSString
      let size = label.size(withAttributes: attributes)
      let point = NSPoint(
        x: self.bounds.maxX - size.width - 8,
        y: gutterOrigin.y + lineRect.minY + (lineRect.height - size.height) / 2)
      label.draw(at: point, withAttributes: attributes)
    }
  }

  static func lineNumber(for location: Int, in text: NSString) -> Int {
    guard location > 0 else { return 1 }
    var number = 1
    var index = 0
    let end = min(location, text.length)
    while index < end {
      let match = text.range(
        of: "\n", options: [], range: NSRange(location: index, length: end - index))
      guard match.location != NSNotFound else { break }
      number += 1
      index = match.location + match.length
    }
    return number
  }
}
