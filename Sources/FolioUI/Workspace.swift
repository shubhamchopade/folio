import SwiftUI

struct Workspace: Codable, Equatable {
  var tabs: [[URL]]
  var selected: [Int]
  var count: Int
  var horizontal: Bool
  var active: Int
  var selections: [[[URL]]]?
  var offsets: [[Double]]?
  var splits: [String: Double]?
}

struct PaletteItem: Identifiable {
  var id: String { title }
  let title: String
  let action: () -> Void
}

struct Palette: View {
  let items: [PaletteItem]
  var selectAction: ((@escaping () -> Void) -> Void)? = nil
  @Environment(\.dismiss) private var dismiss
  @State private var query = ""
  @State private var selected: String?
  private var matches: [PaletteItem] {
    items.filter { item in
      var remaining = query.lowercased()[...]
      for character in item.title.lowercased() where remaining.first == character {
        remaining = remaining.dropFirst()
      }
      return remaining.isEmpty
    }
  }
  private func choose(_ item: PaletteItem) {
    dismiss()
    if let selectAction { selectAction(item.action) }
    else { item.action() }
  }
  var body: some View {
    VStack {
      TextField("Find an action, folder, or workspace", text: $query)
        .onSubmit {
          if let item = matches.first(where: { $0.id == selected }) ?? matches.first {
            choose(item)
          }
        }
      List(matches, selection: $selected) { item in
        Button(item.title) { choose(item) }.buttonStyle(.plain)
      }
      Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
    }.padding().frame(width: 480, height: 360)
  }
}

struct SpringTab: View {
  let name: String
  let current: Bool
  let activate: () -> Void
  let drop: ([URL]) -> Void
  @State private var hovering = false
  var body: some View {
    Button(name, action: activate)
      .buttonStyle(.borderless)
      .fontWeight(current ? .bold : .regular)
      .dropDestination(for: URL.self) { urls, _ in
        activate()
        drop(urls.filter(\.isFileURL))
        return true
      } isTargeted: {
        hovering = $0
      }
      .task(id: hovering) {
        guard hovering else { return }
        do {
          try await Task.sleep(for: .milliseconds(550))
          activate()
        } catch {}
      }
  }
}

struct QuickAction: Codable, Identifiable {
  var id: UUID = UUID()
  var name: String
  var destination: URL
  var move: Bool
}

struct FolderFavorite: Codable, Identifiable {
  var id = UUID()
  var name: String
  var folder: URL
}

@MainActor
final class WorkspaceScrollView: NSScrollView {
  private var path: URL?
  private var pending: Double?
  private var record: ((Double) -> Void)?

  func updateWorkspacePosition(folder: URL, initial: Double?,
    hasRows: Bool, record: @escaping (Double) -> Void
  ) {
    self.record = record
    if path != folder {
      path = folder
      pending = max(0, initial ?? 0)
    }
    guard let pending, hasRows else { return }
    documentView?.layoutSubtreeIfNeeded()
    contentView.layoutSubtreeIfNeeded()
    let offset = NSPoint(x: contentView.bounds.minX, y: pending)
    contentView.scroll(to: contentView.constrainBoundsRect(NSRect(origin: offset, size: contentView.bounds.size)).origin)
    reflectScrolledClipView(contentView)
    self.pending = nil
    record(contentView.bounds.minY)
  }

  override func reflectScrolledClipView(_ clipView: NSClipView) {
    super.reflectScrolledClipView(clipView)
    if pending == nil { record?(clipView.bounds.minY) }
  }
}

struct WorkspacePaneSplit<First: View, Second: View>: View {
  let axis: Axis
  @ViewBuilder let first: () -> First
  @ViewBuilder let second: () -> Second
  let resized: (Double) -> Void
  @State private var fraction: Double
  @GestureState private var displacement: CGFloat = 0

  init(_ axis: Axis, fraction: Double?, resized: @escaping (Double) -> Void,
    @ViewBuilder first: @escaping () -> First, @ViewBuilder second: @escaping () -> Second
  ) {
    self.axis = axis
    self.first = first
    self.second = second
    self.resized = resized
    _fraction = State(initialValue: fraction.map { $0.isFinite ? min(max(0.05, $0), 0.95) : 0.5 } ?? 0.5)
  }

  var body: some View {
    GeometryReader { geometry in
      let handle: CGFloat = 5
      let span = axis == .horizontal ? geometry.size.width : geometry.size.height
      let available = max(0, span - handle)
      let position = constrained(fraction * available + displacement, in: available)
      if axis == .horizontal {
        HStack(spacing: 0) {
          first().frame(width: position, height: geometry.size.height).clipped()
          divider(available: available).frame(width: handle)
          second().frame(width: available - position, height: geometry.size.height).clipped()
        }
      } else {
        VStack(spacing: 0) {
          first().frame(width: geometry.size.width, height: position).clipped()
          divider(available: available).frame(height: handle)
          second().frame(width: geometry.size.width, height: available - position).clipped()
        }
      }
    }
  }

  private func constrained(_ position: CGFloat, in available: CGFloat) -> CGFloat {
    let minimum = min(axis == .horizontal ? 115 : 70, available / 2)
    return min(max(position, minimum), available - minimum)
  }

  private func commit(_ position: CGFloat, available: CGFloat) {
    guard available > 0 else { return }
    fraction = constrained(position, in: available) / available
    resized(fraction)
  }

  private func divider(available: CGFloat) -> some View {
    Rectangle().fill(.clear).overlay {
      Rectangle().fill(.separator)
        .frame(width: axis == .horizontal ? 1 : nil, height: axis == .vertical ? 1 : nil)
    }.contentShape(Rectangle())
      .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
        .updating($displacement) { value, state, _ in
          state = axis == .horizontal ? value.translation.width : value.translation.height
        }
        .onEnded { value in
          let move = axis == .horizontal ? value.translation.width : value.translation.height
          commit(fraction * available + move, available: available)
        })
      .onHover { hovering in
        if hovering {
          (axis == .horizontal ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).set()
        } else { NSCursor.arrow.set() }
      }
      .accessibilityElement()
      .accessibilityLabel("Resize panes")
      .accessibilityValue(fraction.formatted(.percent.precision(.fractionLength(0))))
      .accessibilityAdjustableAction { direction in
        switch direction {
        case .increment: commit((fraction + 0.05) * available, available: available)
        case .decrement: commit((fraction - 0.05) * available, available: available)
        @unknown default: break
        }
      }
  }
}

@MainActor
final class WorkspaceGeometry {
  var fractions: [String: Double] = [:]
}
