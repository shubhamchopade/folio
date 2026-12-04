import SwiftUI
import FolioCore
import QuickLook

@MainActor @Observable
private final class Pane {
    var folder = FileManager.default.homeDirectoryForCurrentUser
    var rows: [Entry] = []
    var selection: Set<URL> = []
    var problem: String?
    private var watch: DirectoryWatch?
    private var revision = 0

    func load(_ url: URL, hidden: Bool) async {
        revision += 1
        let token = revision
        if folder != url {
            selection = []
            rows = []
            folder = url
        }
        watch = DirectoryWatch(url) { [weak self] in
            Task { @MainActor in
                guard let self, self.revision == token else { return }
                await self.load(url, hidden: hidden)
            }
        }
        do {
            let result = try await Task.detached { try list(url, hidden: hidden) }.value
            guard revision == token else { return }
            rows = result
            selection.formIntersection(result.map(\.url))
            problem = nil
        } catch {
            guard revision == token else { return }
            problem = error.localizedDescription
            rows = []
            selection = []
        }
    }
}

public struct Browser: View {
    @State private var left = Pane()
    @State private var right = Pane()
    @State private var secondary = false
    @State private var split = false
    @State private var history = false
    @State private var stack: [URL] = []
    @State private var journal = Journal()
    @State private var cutChange: Int?
    @State private var failure: String?
    @State private var preview: URL?
    @AppStorage("showHidden") private var hidden = false
    private var active: Pane { secondary && split ? right : left }
    public init() {}

    private func go(_ url: URL, in pane: Pane) {
        Task { await pane.load(url, hidden: hidden) }
    }
    private func attempt(_ operation: () throws -> Void) {
        do { try operation() } catch { failure = error.localizedDescription }
        go(left.folder, in: left)
        if split { go(right.folder, in: right) }
    }
    private func clipboard(cut: Bool) {
        let board = NSPasteboard.general
        board.clearContents()
        board.writeObjects(active.selection.map { $0 as NSURL })
        cutChange = cut ? board.changeCount : nil
    }
    private func transfer(_ urls: [URL], move: Bool) {
        attempt {
            for url in urls {
                let dst = active.folder.appendingPathComponent(url.lastPathComponent)
                try journal.perform(move ? .move(url, dst) : .copy(url, dst))
            }
        }
    }
    private func paneView(_ pane: Pane, second: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button { go(pane.folder.deletingLastPathComponent(), in: pane) } label: {
                    Image(systemName: "arrow.up")
                }.help("Parent folder")
                Text(pane.folder.path(percentEncoded: false)).lineLimit(1).truncationMode(.head)
                Spacer()
                if split && secondary == second { Image(systemName: "circle.fill").font(.system(size: 7)).foregroundStyle(.tint) }
            }.padding(10)
            Divider()
            Table(pane.rows, selection: Binding(get: { pane.selection }, set: {
                pane.selection = $0
                secondary = second
            })) {
                TableColumn("Name") { item in
                    Label(item.url.lastPathComponent, systemImage: item.folder ? "folder" : item.offline ? "icloud" : "doc")
                }
                TableColumn("Size") { item in
                    Text(item.folder ? "—" : item.size.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) } ?? "—")
                }.width(70)
                TableColumn("Modified") { item in
                    Text(item.modified?.formatted(date: .abbreviated, time: .omitted) ?? "—")
                }.width(100)
            }.contextMenu(forSelectionType: URL.self) { _ in
                Button("Add to Drop Stack") { stage(pane.selection) }
            } primaryAction: { ids in
                guard let url = ids.first else { return }
                if pane.rows.first(where: { $0.url == url })?.folder == true { go(url, in: pane) }
                else { NSWorkspace.shared.open(url) }
            }
            .overlay {
                if let problem = pane.problem { Text(problem).padding() }
            }
            Divider()
            Text("\(pane.rows.count) items").font(.caption).foregroundStyle(.secondary).padding(8)
        }
        .simultaneousGesture(TapGesture().onEnded { secondary = second })
        .task(id: hidden) { await pane.load(pane.folder, hidden: hidden) }
    }
    private func stage(_ urls: Set<URL>) {
        stack.append(contentsOf: urls.filter { !stack.contains($0) })
    }
    public var body: some View {
        NavigationSplitView {
            List {
                Section("Favorites") {
                    ForEach(["Home", "Desktop", "Documents", "Downloads"], id: \.self) { name in
                        Button {
                            let home = FileManager.default.homeDirectoryForCurrentUser
                            go(name == "Home" ? home : home.appendingPathComponent(name), in: active)
                        } label: {
                            Label(name, systemImage: ["Desktop":"desktopcomputer", "Documents":"doc",
                                "Downloads":"arrow.down.circle"][name] ?? "house")
                        }.buttonStyle(.plain)
                    }
                }
            }.navigationSplitViewColumnWidth(170)
        } detail: {
            VStack(spacing: 0) {
                HSplitView {
                    paneView(left, second: false)
                    if split { paneView(right, second: true) }
                }
                if !stack.isEmpty {
                    Divider()
                    HStack {
                        Text("Drop Stack · \(stack.count)")
                        Spacer()
                        Button("Copy Here") { transfer(stack, move: false) }
                        Button("Move Here") { transfer(stack, move: true); if failure == nil { stack = [] } }
                        Button("Clear") { stack = [] }
                    }.padding(10)
                }
                if history {
                    Divider()
                    List(journal.history.indices.reversed(), id: \.self) { Text(journal.history[$0]).textSelection(.enabled) }
                        .overlay { if journal.history.isEmpty { Text("No operations yet").foregroundStyle(.secondary) } }
                        .frame(height: 120)
                }
            }
        }
        .toolbar {
            Button { split.toggle(); secondary = false } label: { Label("Split Pane", systemImage: "rectangle.split.2x1") }
                .keyboardShortcut("\\")
            Button { history.toggle() } label: { Label("History", systemImage: "clock.arrow.circlepath") }
                .keyboardShortcut("h", modifiers: [.shift, .command])
            Menu {
                Button("Copy") { clipboard(cut: false) }.keyboardShortcut("c").disabled(active.selection.isEmpty)
                Button("Cut") { clipboard(cut: true) }.keyboardShortcut("x").disabled(active.selection.isEmpty)
                Button("Paste Here") {
                    let board = NSPasteboard.general
                    let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
                    transfer(urls, move: cutChange == board.changeCount)
                    if failure == nil { cutChange = nil }
                }.keyboardShortcut("v")
                Button("New Folder") { attempt { try journal.perform(.folder(active.folder.appendingPathComponent("Untitled Folder"))) } }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Move to Trash") { attempt { for url in active.selection { try journal.perform(.trash(url)) } } }
                    .disabled(active.selection.isEmpty)
                Button("Quick Look") { preview = active.selection.first }.keyboardShortcut(.space, modifiers: [])
                Button("Add to Drop Stack") { stage(active.selection) }
                Divider()
                Button("Undo") { attempt { try journal.undo() } }.keyboardShortcut("z").disabled(!journal.canUndo)
                Button("Redo") { attempt { try journal.redo() } }.keyboardShortcut("z", modifiers: [.command,.shift]).disabled(!journal.canRedo)
                Toggle("Show Hidden Files", isOn: $hidden)
            } label: { Label("File Actions", systemImage: "ellipsis.circle") }
        }
        .quickLookPreview($preview)
        .alert("File operation failed", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK") { failure = nil }
        } message: { Text(failure ?? "") }
    }
}
