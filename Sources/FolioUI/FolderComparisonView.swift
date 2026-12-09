import FolioCore
import SwiftUI

struct FolderComparisonView: View {
  @State var left: URL
  @State var right: URL?
  let showHidden: Bool
  let reveal: (URL) -> Void
  @State private var verifyContents = false
  @State private var differencesOnly = true
  @State private var revision = 0
  @State private var rows: [FolderComparison.Row] = []
  @State private var selected: String?
  @State private var running = false
  @State private var stopped = false
  @State private var failure: String?

  private struct Request: Equatable {
    var left: URL
    var right: URL?
    var contents: Bool
    var hidden: Bool
    var revision: Int
    var stopped: Bool
  }

  private var visible: [FolderComparison.Row] {
    differencesOnly ? rows.filter { $0.difference != .same } : rows
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Label("Compare Folders", systemImage: "rectangle.split.2x1").font(.title2.weight(.semibold))
        Spacer()
        if running {
          Button("Cancel") { stopped = true }
        } else {
          Button {
            stopped = false
            revision += 1
          } label: { Label("Refresh", systemImage: "arrow.clockwise") }
            .disabled(right == nil)
        }
      }.padding(.horizontal, 16).padding(.vertical, 12)
      HStack(spacing: 12) {
        folderButton("Left Folder", url: left) { left = $0 }
        folderButton("Right Folder", url: right) { right = $0 }
      }.padding(.horizontal, 16).padding(.bottom, 12)
      HStack(spacing: 16) {
        Toggle("Verify file contents", isOn: $verifyContents)
          .help("Read both files when their sizes match. Online-only files stay offline.")
        Toggle("Differences only", isOn: $differencesOnly)
        Spacer(minLength: 0)
      }.font(.callout).padding(.horizontal, 16).padding(.bottom, 12)
      Divider()
      results.frame(maxWidth: .infinity, maxHeight: .infinity)
      Divider()
      if !rows.isEmpty {
        HStack(spacing: 12) {
          ForEach(FolderComparison.Difference.allCases, id: \.self) { difference in
            let count = rows.filter { $0.difference == difference }.count
            if count > 0 {
              Text("\(count.formatted()) \(difference.rawValue.lowercased())")
            }
          }
          Spacer()
        }.font(.caption.monospacedDigit()).foregroundStyle(.secondary).padding(10)
      }
    }
    .accessibilityIdentifier("folder-comparison")
    .task(id: Request(left: left, right: right, contents: verifyContents,
      hidden: showHidden, revision: revision, stopped: stopped)) {
      await compare()
    }
  }

  @ViewBuilder private var results: some View {
    if running {
      ProgressView("Comparing folders…")
    } else if let failure {
      ContentUnavailableView("Couldn’t Compare Folders", systemImage: "exclamationmark.triangle",
        description: Text(failure))
    } else if stopped {
      ContentUnavailableView("Comparison Stopped", systemImage: "stop.circle",
        description: Text("Select Refresh to compare the two folders again."))
    } else if right == nil {
      ContentUnavailableView("Choose a Second Folder", systemImage: "folder.badge.plus",
        description: Text("Compare files by relative path, size, and modification date."))
    } else if visible.isEmpty {
      ContentUnavailableView(rows.isEmpty ? "Both Folders Are Empty" : "No Differences",
        systemImage: rows.isEmpty ? "folder" : "checkmark.circle")
    } else {
      Table(visible, selection: $selected) {
        TableColumn("Relative Path") { row in
          Text(row.path).lineLimit(1).truncationMode(.middle).help(row.path)
        }.width(min: 125, ideal: 245)
        TableColumn("Left") { row in side(row.left) }.width(min: 70, ideal: 116)
        TableColumn("Right") { row in side(row.right) }.width(min: 70, ideal: 116)
        TableColumn("Status") { row in
          Label(row.difference.rawValue, systemImage: icon(row.difference))
            .font(.caption).foregroundStyle(row.difference == .same ? .secondary : .primary)
        }.width(min: 96, ideal: 120)
      }.contextMenu(forSelectionType: String.self) { selection in
        if selection.count == 1, let row = visible.first(where: { selection.contains($0.id) }) {
          if let left = row.left { Button("Reveal Left Item") { reveal(left.url) } }
          if let right = row.right { Button("Reveal Right Item") { reveal(right.url) } }
        }
      }
    }
  }

  private func folderButton(_ label: String, url: URL?, change: @escaping (URL) -> Void) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(label).font(.caption.weight(.medium)).foregroundStyle(.secondary)
      Button {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = url ?? left
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let folder = panel.url {
          stopped = false
          change(folder)
        }
      } label: {
        HStack {
          Image(systemName: "folder")
          Text(url.map(previewPath) ?? "Choose folder…").lineLimit(1).truncationMode(.middle)
          Spacer(minLength: 0)
        }.padding(.vertical, 3)
      }.help(url?.path ?? label)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }

  private func side(_ value: FolderComparison.Side?) -> some View {
    Text(value?.size.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—")
      .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
      .help(value?.modified?.formatted(date: .abbreviated, time: .standard) ?? "")
  }

  private func icon(_ status: FolderComparison.Difference) -> String {
    switch status {
    case .same: "equal"
    case .changed: "circle.lefthalf.filled"
    case .leftOnly: "arrow.left"
    case .rightOnly: "arrow.right"
    case .unavailable: "icloud.slash"
    }
  }

  private func compare() async {
    rows = []
    selected = nil
    failure = nil
    running = false
    guard let right, !stopped else { return }
    running = true
    let left = left
    let includeHidden = showHidden
    let contents = verifyContents
    let worker = Task.detached {
      try FolderComparison.compare(left, right, includingHidden: includeHidden, verifyContents: contents)
    }
    do {
      let result = try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
      try Task.checkCancellation()
      rows = result
    } catch {
      guard !Task.isCancelled else { return }
      failure = error.localizedDescription
    }
    running = false
  }
}
