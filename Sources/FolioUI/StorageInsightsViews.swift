import AppKit
import FolioCore
import SwiftUI

enum InsightsScope: Hashable {
  case activeFolder
  case home
  case custom(URL)

  func resolvedURL(activeFolder: URL) -> URL {
    switch self {
    case .activeFolder: activeFolder.standardizedFileURL
    case .home: FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL
    case .custom(let url): url.standardizedFileURL
    }
  }

  func label(activeFolder: URL) -> String {
    switch self {
    case .activeFolder:
      let name = activeFolder.lastPathComponent
      return name.isEmpty ? "/" : name
    case .home:
      return "Home (~)"
    case .custom(let url):
      let name = url.lastPathComponent
      return name.isEmpty ? "/" : name
    }
  }
}

@MainActor
private func pickScopeFolder(startingAt initial: URL) -> URL? {
  let panel = NSOpenPanel()
  panel.canChooseFiles = false
  panel.canChooseDirectories = true
  panel.allowsMultipleSelection = false
  panel.directoryURL = initial
  panel.prompt = "Scan Folder"
  return panel.runModal() == .OK ? panel.url?.standardizedFileURL : nil
}

private func relativeParentPath(of url: URL, root: URL) -> String {
  let parent = url.deletingLastPathComponent().standardizedFileURL.path
  let rootPath = root.standardizedFileURL.path
  if parent == rootPath { return "." }
  let prefix = rootPath.hasSuffix("/") ? rootPath : rootPath + "/"
  if parent.hasPrefix(prefix) {
    return String(parent.dropFirst(prefix.count))
  }
  return previewPath(url.deletingLastPathComponent())
}

struct LargeFilesView: View {
  let activeFolder: URL
  let hidden: Bool
  @Binding var selection: Set<URL>
  let reveal: (URL) -> Void
  let quickLook: (Set<URL>) -> Void
  let trash: (Set<URL>) -> Void
  let commands: (Set<URL>) -> [PaletteItem]

  @State private var scope: InsightsScope = .activeFolder
  @State private var thresholdMB: Int = 50
  @State private var report: LargeFilesReport?
  @State private var loading = false
  @State private var error: String?
  @State private var refreshToken = 0
  @State private var scanTask: Task<Void, Never>?

  private let thresholdsMB = [10, 50, 100, 500, 1024]

  private var scanRoot: URL {
    scope.resolvedURL(activeFolder: activeFolder)
  }

  private struct ScanKey: Hashable {
    let path: String
    let thresholdMB: Int
    let hidden: Bool
    let refreshToken: Int
  }

  var body: some View {
    VStack(spacing: 0) {
      headerBar
      Divider()
      content
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      Divider()
      footerBar
    }
    .background(Color(nsColor: .textBackgroundColor))
    .task(id: ScanKey(path: scanRoot.path, thresholdMB: thresholdMB, hidden: hidden, refreshToken: refreshToken)) {
      startScan()
    }
    .onDisappear {
      scanTask?.cancel()
    }
  }

  private func startScan() {
    scanTask?.cancel()
    let target = scanRoot
    let minBytes = Int64(thresholdMB) * 1024 * 1024
    let includeHidden = hidden
    loading = true
    error = nil

    scanTask = Task {
      let worker = Task.detached(priority: .utility) {
        try StorageInsights.largeFiles(in: target, minBytes: minBytes, limit: 200, hidden: includeHidden)
      }
      do {
        let result = try await withTaskCancellationHandler {
          try await worker.value
        } onCancel: {
          worker.cancel()
        }
        guard !Task.isCancelled else { return }
        report = result
        selection.formIntersection(result.items.map(\.url))
        loading = false
      } catch {
        guard !Task.isCancelled else { return }
        loading = false
        self.error = error.localizedDescription
      }
    }
  }

  private var headerBar: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 10) {
        Label("Large Files", systemImage: "gauge.with.dots.needle.67percent")
          .font(.headline)

        Menu {
          Button {
            scope = .activeFolder
          } label: {
            Label("Active Folder (\(activeFolder.lastPathComponent.isEmpty ? "/" : activeFolder.lastPathComponent))", systemImage: "folder")
          }
          Button {
            scope = .home
          } label: {
            Label("Home (~)", systemImage: "house")
          }
          Divider()
          Button("Choose Folder…") {
            if let chosen = pickScopeFolder(startingAt: scanRoot) {
              scope = .custom(chosen)
            }
          }
        } label: {
          HStack(spacing: 4) {
            Image(systemName: "folder")
              .foregroundStyle(.secondary)
            Text(scope.label(activeFolder: activeFolder))
              .lineLimit(1)
              .truncationMode(.middle)
          }
        }
        .menuStyle(.borderedButton)
        .controlSize(.small)
        .help(scanRoot.path)

        Spacer()

        if !selection.isEmpty {
          Button {
            quickLook(selection)
          } label: {
            Label("Quick Look", systemImage: "eye")
          }
          .controlSize(.small)

          if selection.count == 1, let first = selection.first {
            Button {
              reveal(first)
            } label: {
              Label("Reveal", systemImage: "arrow.right.circle")
            }
            .controlSize(.small)
          }

          Button(role: .destructive) {
            trash(selection)
          } label: {
            Label("Move to Trash", systemImage: "trash")
          }
          .controlSize(.small)
        }

        if loading {
          Button("Cancel") {
            scanTask?.cancel()
            loading = false
          }
          .controlSize(.small)
        } else {
          Button {
            refreshToken += 1
          } label: {
            Image(systemName: "arrow.clockwise")
          }
          .controlSize(.small)
          .help("Rescan for large files")
        }
      }

      HStack(spacing: 6) {
        Text("Minimum size:")
          .font(.caption)
          .foregroundStyle(.secondary)
        ForEach(thresholdsMB, id: \.self) { mb in
          let active = thresholdMB == mb
          Button(mb >= 1024 ? "\(mb / 1024) GB" : "\(mb) MB") {
            thresholdMB = mb
          }
          .buttonStyle(.plain)
          .font(.caption.weight(active ? .semibold : .regular))
          .padding(.horizontal, 8)
          .padding(.vertical, 3)
          .background(
            Capsule().fill(active ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.1))
          )
          .overlay(
            Capsule().strokeBorder(active ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 1)
          )
        }
        Spacer()
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .background(Color(nsColor: .windowBackgroundColor))
  }

  @ViewBuilder
  private var content: some View {
    if let error, report == nil {
      ContentUnavailableView {
        Label("Scan Failed", systemImage: "exclamationmark.triangle")
      } description: {
        Text(error)
      } actions: {
        Button("Try Again") { refreshToken += 1 }
      }
    } else if loading && report == nil {
      VStack(spacing: 10) {
        ProgressView()
        Text("Scanning \(scope.label(activeFolder: activeFolder)) for files ≥ \(thresholdMB >= 1024 ? "\(thresholdMB / 1024) GB" : "\(thresholdMB) MB")…")
          .font(.callout)
          .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if let report {
      if report.items.isEmpty {
        ContentUnavailableView(
          "No Large Files Found",
          systemImage: "checkmark.circle",
          description: Text("No files ≥ \(thresholdMB >= 1024 ? "\(thresholdMB / 1024) GB" : "\(thresholdMB) MB") in \(scope.label(activeFolder: activeFolder)).")
        )
      } else {
        let maxBytes = max(Int64(1), report.items.first?.bytes ?? 1)
        List(selection: $selection) {
          ForEach(report.items) { item in
            largeFileRow(item, maxBytes: maxBytes, root: report.root)
              .tag(item.url)
              .contextMenu {
                Button("Reveal in Folder") { reveal(item.url) }
                Divider()
                ForEach(commands(selection.contains(item.url) ? selection : [item.url])) { command in
                  Button(command.title, action: command.action)
                }
              }
          }
        }
        .listStyle(.inset(alternatesRowBackgrounds: true))
      }
    } else {
      Color.clear
    }
  }

  private func largeFileRow(_ item: LargeFileItem, maxBytes: Int64, root: URL) -> some View {
    let ratio = Double(item.bytes) / Double(maxBytes)
    return HStack(spacing: 10) {
      Image(nsImage: NSWorkspace.shared.icon(forFile: item.url.path))
        .resizable()
        .aspectRatio(contentMode: .fit)
        .frame(width: 24, height: 24)
        .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          Text(item.url.lastPathComponent)
            .font(.body.weight(.medium))
            .lineLimit(1)
            .truncationMode(.middle)
          Text(item.category.displayName)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(item.category.dotColor.opacity(0.16)))
            .foregroundStyle(item.category.dotColor)
        }
        Text(relativeParentPath(of: item.url, root: root))
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.head)
      }

      Spacer(minLength: 8)

      GeometryReader { geo in
        ZStack(alignment: .leading) {
          Capsule()
            .fill(Color.secondary.opacity(0.12))
          Capsule()
            .fill(item.category.dotColor.opacity(0.72))
            .frame(width: max(4, geo.size.width * ratio))
        }
      }
      .frame(width: 72, height: 6)

      VStack(alignment: .trailing, spacing: 2) {
        Text(ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file))
          .font(.callout.monospacedDigit().weight(.medium))
        if let modified = item.modified {
          Text(modified.formatted(date: .abbreviated, time: .omitted))
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
      }
      .frame(minWidth: 84, alignment: .trailing)
    }
    .padding(.vertical, 3)
  }

  private var footerBar: some View {
    HStack(spacing: 10) {
      if loading {
        ProgressView().controlSize(.mini)
        Text("Scanning…").font(.caption).foregroundStyle(.secondary)
      } else if let report {
        let totalBytes = report.items.reduce(Int64(0)) { $0 + $1.bytes }
        Text("\(report.items.count) \(report.items.count == 1 ? "file" : "files") · \(ByteCountFormatter.string(fromByteCount: totalBytes, countStyle: .file))")
          .font(.caption)
          .foregroundStyle(.secondary)
        Text("· \(report.scannedFiles) scanned")
          .font(.caption)
          .foregroundStyle(.tertiary)
        if report.skippedItems > 0 {
          Text("· \(report.skippedItems) skipped")
            .font(.caption)
            .foregroundStyle(.secondary)
            .help("Offline cloud placeholders or restricted items were skipped.")
        }
      }
      Spacer()
      if !selection.isEmpty {
        Text("\(selection.count) selected")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 7)
    .background(Color(nsColor: .windowBackgroundColor))
  }
}

struct DuplicatesView: View {
  let activeFolder: URL
  let hidden: Bool
  @Binding var selection: Set<URL>
  let reveal: (URL) -> Void
  let quickLook: (Set<URL>) -> Void
  let trash: (Set<URL>) -> Void
  let commands: (Set<URL>) -> [PaletteItem]

  @State private var scope: InsightsScope = .activeFolder
  @State private var minMB: Int = 1
  @State private var report: DuplicatesReport?
  @State private var loading = false
  @State private var error: String?
  @State private var refreshToken = 0
  @State private var scanTask: Task<Void, Never>?

  private let sizesMB = [1, 10, 50]

  private var scanRoot: URL {
    scope.resolvedURL(activeFolder: activeFolder)
  }

  private struct ScanKey: Hashable {
    let path: String
    let minMB: Int
    let hidden: Bool
    let refreshToken: Int
  }

  var body: some View {
    VStack(spacing: 0) {
      headerBar
      Divider()
      content
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      Divider()
      footerBar
    }
    .background(Color(nsColor: .textBackgroundColor))
    .task(id: ScanKey(path: scanRoot.path, minMB: minMB, hidden: hidden, refreshToken: refreshToken)) {
      startScan()
    }
    .onDisappear {
      scanTask?.cancel()
    }
  }

  private func startScan() {
    scanTask?.cancel()
    let target = scanRoot
    let minBytes = Int64(minMB) * 1024 * 1024
    let includeHidden = hidden
    loading = true
    error = nil

    scanTask = Task {
      let worker = Task.detached(priority: .utility) {
        try StorageInsights.duplicates(in: target, minBytes: minBytes, hidden: includeHidden)
      }
      do {
        let result = try await withTaskCancellationHandler {
          try await worker.value
        } onCancel: {
          worker.cancel()
        }
        guard !Task.isCancelled else { return }
        report = result
        let allURLs = Set(result.groups.flatMap { $0.files.map(\.url) })
        selection.formIntersection(allURLs)
        loading = false
      } catch {
        guard !Task.isCancelled else { return }
        loading = false
        self.error = error.localizedDescription
      }
    }
  }

  private func selectOlderCopies() {
    guard let report else { return }
    var older: Set<URL> = []
    for group in report.groups {
      // `group.files` is sorted newest-first; keep index 0 and select the rest.
      for copy in group.files.dropFirst() {
        older.insert(copy.url)
      }
    }
    selection = older
  }

  private var headerBar: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 10) {
        Label("Duplicates", systemImage: "doc.on.doc")
          .font(.headline)

        Menu {
          Button {
            scope = .activeFolder
          } label: {
            Label("Active Folder (\(activeFolder.lastPathComponent.isEmpty ? "/" : activeFolder.lastPathComponent))", systemImage: "folder")
          }
          Button {
            scope = .home
          } label: {
            Label("Home (~)", systemImage: "house")
          }
          Divider()
          Button("Choose Folder…") {
            if let chosen = pickScopeFolder(startingAt: scanRoot) {
              scope = .custom(chosen)
            }
          }
        } label: {
          HStack(spacing: 4) {
            Image(systemName: "folder")
              .foregroundStyle(.secondary)
            Text(scope.label(activeFolder: activeFolder))
              .lineLimit(1)
              .truncationMode(.middle)
          }
        }
        .menuStyle(.borderedButton)
        .controlSize(.small)
        .help(scanRoot.path)

        if let report, !report.groups.isEmpty {
          Text("\(report.groups.count) \(report.groups.count == 1 ? "group" : "groups") · \(ByteCountFormatter.string(fromByteCount: report.totalReclaimableBytes, countStyle: .file)) reclaimable")
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.orange.opacity(0.14)))
            .foregroundStyle(.orange)
        }

        Spacer()

        if let report, !report.groups.isEmpty {
          Button("Select Older Copies") {
            selectOlderCopies()
          }
          .controlSize(.small)
        }

        if !selection.isEmpty {
          Button(role: .destructive) {
            trash(selection)
          } label: {
            Label("Move Selected to Trash (\(selection.count))", systemImage: "trash")
          }
          .controlSize(.small)
        }

        if loading {
          Button("Cancel") {
            scanTask?.cancel()
            loading = false
          }
          .controlSize(.small)
        } else {
          Button {
            refreshToken += 1
          } label: {
            Image(systemName: "arrow.clockwise")
          }
          .controlSize(.small)
          .help("Rescan for duplicates")
        }
      }

      HStack(spacing: 6) {
        Text("Minimum size:")
          .font(.caption)
          .foregroundStyle(.secondary)
        ForEach(sizesMB, id: \.self) { mb in
          let active = minMB == mb
          Button("\(mb) MB") {
            minMB = mb
          }
          .buttonStyle(.plain)
          .font(.caption.weight(active ? .semibold : .regular))
          .padding(.horizontal, 8)
          .padding(.vertical, 3)
          .background(
            Capsule().fill(active ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.1))
          )
          .overlay(
            Capsule().strokeBorder(active ? Color.accentColor.opacity(0.55) : Color.clear, lineWidth: 1)
          )
        }
        Spacer()
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .background(Color(nsColor: .windowBackgroundColor))
  }

  @ViewBuilder
  private var content: some View {
    if let error, report == nil {
      ContentUnavailableView {
        Label("Scan Failed", systemImage: "exclamationmark.triangle")
      } description: {
        Text(error)
      } actions: {
        Button("Try Again") { refreshToken += 1 }
      }
    } else if loading && report == nil {
      VStack(spacing: 10) {
        ProgressView()
        Text("Finding duplicate files in \(scope.label(activeFolder: activeFolder))…")
          .font(.callout)
          .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if let report {
      if report.groups.isEmpty {
        ContentUnavailableView(
          "No Duplicates Found",
          systemImage: "checkmark.seal",
          description: Text("No byte-identical files ≥ \(minMB) MB found in \(scope.label(activeFolder: activeFolder)).")
        )
      } else {
        List(selection: $selection) {
          ForEach(report.groups) { group in
            Section {
              ForEach(Array(group.files.enumerated()), id: \.element.id) { index, file in
                duplicateRow(file, isNewest: index == 0, root: report.root)
                  .tag(file.url)
                  .contextMenu {
                    Button("Reveal in Folder") { reveal(file.url) }
                    Button("Quick Look") { quickLook([file.url]) }
                    Divider()
                    ForEach(commands(selection.contains(file.url) ? selection : [file.url])) { command in
                      Button(command.title, action: command.action)
                    }
                  }
              }
            } header: {
              HStack(spacing: 8) {
                Circle()
                  .fill(group.category.dotColor)
                  .frame(width: 7, height: 7)
                Text(group.files.first?.url.lastPathComponent ?? "Duplicate Group")
                  .font(.subheadline.weight(.semibold))
                  .lineLimit(1)
                  .truncationMode(.middle)
                Spacer()
                Text("\(group.files.count) copies · \(ByteCountFormatter.string(fromByteCount: group.bytes, countStyle: .file)) each · \(ByteCountFormatter.string(fromByteCount: group.reclaimableBytes, countStyle: .file)) reclaimable")
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
            }
          }
        }
        .listStyle(.inset(alternatesRowBackgrounds: true))
      }
    } else {
      Color.clear
    }
  }

  private func duplicateRow(_ file: DuplicateFile, isNewest: Bool, root: URL) -> some View {
    HStack(spacing: 10) {
      Image(nsImage: NSWorkspace.shared.icon(forFile: file.url.path))
        .resizable()
        .aspectRatio(contentMode: .fit)
        .frame(width: 20, height: 20)
        .accessibilityHidden(true)

      VStack(alignment: .leading, spacing: 2) {
        HStack(spacing: 6) {
          Text(file.url.lastPathComponent)
            .font(.body)
            .lineLimit(1)
            .truncationMode(.middle)
          if isNewest {
            Text("Newest")
              .font(.caption2.weight(.medium))
              .padding(.horizontal, 6)
              .padding(.vertical, 1)
              .background(Capsule().fill(Color.green.opacity(0.15)))
              .foregroundStyle(.green)
          }
        }
        Text(relativeParentPath(of: file.url, root: root))
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.head)
      }

      Spacer()

      if let modified = file.modified {
        Text(modified.formatted(date: .abbreviated, time: .shortened))
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      Button {
        reveal(file.url)
      } label: {
        Image(systemName: "arrow.right.circle")
          .foregroundStyle(.secondary)
      }
      .buttonStyle(.borderless)
      .help("Reveal in folder")
    }
    .padding(.vertical, 2)
  }

  private var footerBar: some View {
    HStack(spacing: 10) {
      if loading {
        ProgressView().controlSize(.mini)
        Text("Hashing candidate files…").font(.caption).foregroundStyle(.secondary)
      } else if let report {
        Text("\(report.scannedFiles) files scanned")
          .font(.caption)
          .foregroundStyle(.secondary)
        if report.skippedItems > 0 {
          Text("· \(report.skippedItems) skipped")
            .font(.caption)
            .foregroundStyle(.secondary)
            .help("Offline cloud placeholders or restricted items were skipped.")
        }
      }
      Spacer()
      if !selection.isEmpty {
        Text("\(selection.count) selected")
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 7)
    .background(Color(nsColor: .windowBackgroundColor))
  }
}
