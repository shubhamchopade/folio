import SwiftUI

struct Workspace: Codable {
  var tabs: [[URL]]
  var selected: [Int]
  var count: Int
  var horizontal: Bool
  var active: Int
}

struct PaletteItem: Identifiable {
  var id: String { title }
  let title: String
  let action: () -> Void
}

struct Palette: View {
  let items: [PaletteItem]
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
    item.action()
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
