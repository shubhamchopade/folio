import FolioCore
import SwiftUI

extension StorageCategory {
  func tileFill(for scheme: ColorScheme) -> Color {
    switch (self, scheme) {
    case (.folders, .light): Color(red: 0.78, green: 0.90, blue: 0.97)
    case (.folders, .dark): Color(red: 0.14, green: 0.27, blue: 0.36)
    case (.video, .light): Color(red: 0.86, green: 0.82, blue: 0.96)
    case (.video, .dark): Color(red: 0.25, green: 0.20, blue: 0.37)
    case (.images, .light): Color(red: 0.78, green: 0.93, blue: 0.85)
    case (.images, .dark): Color(red: 0.14, green: 0.31, blue: 0.23)
    case (.audio, .light): Color(red: 0.97, green: 0.83, blue: 0.88)
    case (.audio, .dark): Color(red: 0.36, green: 0.18, blue: 0.25)
    case (.archives, .light): Color(red: 0.98, green: 0.88, blue: 0.76)
    case (.archives, .dark): Color(red: 0.37, green: 0.25, blue: 0.14)
    case (.documents, .light): Color(red: 0.84, green: 0.88, blue: 0.94)
    case (.documents, .dark): Color(red: 0.20, green: 0.24, blue: 0.31)
    case (.code, .light): Color(red: 0.77, green: 0.92, blue: 0.91)
    case (.code, .dark): Color(red: 0.13, green: 0.30, blue: 0.29)
    case (.other, .light): Color(red: 0.89, green: 0.89, blue: 0.90)
    case (.other, .dark): Color(red: 0.24, green: 0.24, blue: 0.26)
    @unknown default: Color.secondary.opacity(0.2)
    }
  }

  func tileBorder(for scheme: ColorScheme) -> Color {
    switch (self, scheme) {
    case (.folders, .light): Color(red: 0.54, green: 0.76, blue: 0.89)
    case (.folders, .dark): Color(red: 0.26, green: 0.46, blue: 0.59)
    case (.video, .light): Color(red: 0.68, green: 0.61, blue: 0.86)
    case (.video, .dark): Color(red: 0.43, green: 0.35, blue: 0.62)
    case (.images, .light): Color(red: 0.52, green: 0.80, blue: 0.65)
    case (.images, .dark): Color(red: 0.25, green: 0.52, blue: 0.39)
    case (.audio, .light): Color(red: 0.86, green: 0.61, blue: 0.71)
    case (.audio, .dark): Color(red: 0.58, green: 0.31, blue: 0.42)
    case (.archives, .light): Color(red: 0.88, green: 0.70, blue: 0.50)
    case (.archives, .dark): Color(red: 0.61, green: 0.43, blue: 0.25)
    case (.documents, .light): Color(red: 0.64, green: 0.71, blue: 0.81)
    case (.documents, .dark): Color(red: 0.35, green: 0.41, blue: 0.51)
    case (.code, .light): Color(red: 0.50, green: 0.78, blue: 0.76)
    case (.code, .dark): Color(red: 0.24, green: 0.51, blue: 0.49)
    case (.other, .light): Color(red: 0.73, green: 0.73, blue: 0.75)
    case (.other, .dark): Color(red: 0.38, green: 0.38, blue: 0.41)
    @unknown default: Color.secondary.opacity(0.35)
    }
  }

  var dotColor: Color {
    switch self {
    case .folders: Color(red: 0.22, green: 0.62, blue: 0.88)
    case .video: Color(red: 0.56, green: 0.42, blue: 0.88)
    case .images: Color(red: 0.20, green: 0.72, blue: 0.46)
    case .audio: Color(red: 0.88, green: 0.36, blue: 0.54)
    case .archives: Color(red: 0.90, green: 0.58, blue: 0.22)
    case .documents: Color(red: 0.42, green: 0.54, blue: 0.74)
    case .code: Color(red: 0.16, green: 0.68, blue: 0.64)
    case .other: Color.secondary
    }
  }
}

struct DiskUsageView: View {
  let folder: URL
  let hidden: Bool
  let selection: Set<URL>
  let select: (Set<URL>) -> Void
  let open: (DiskUsageNode) -> Void
  let contextCommands: ([Entry]) -> [PaletteItem]

  @Environment(\.colorScheme) private var colorScheme
  @State private var report: DiskUsageReport?
  @State private var loading = false
  @State private var error: String?
  @State private var refreshToken = 0
  @State private var forceNextRefresh = false
  @State private var hoveredID: String?
  @State private var highlightedCategory: StorageCategory?

  private struct LoadKey: Hashable {
    let path: String
    let hidden: Bool
    let refreshToken: Int
  }

  var body: some View {
    VStack(spacing: 0) {
      treemapContent
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      Divider()
      footerBar
    }
    .background(Color(nsColor: .textBackgroundColor))
    .task(id: LoadKey(path: folder.standardizedFileURL.path, hidden: hidden, refreshToken: refreshToken)) {
      let target = folder.standardizedFileURL
      let includeHidden = hidden
      let force = forceNextRefresh
      forceNextRefresh = false
      error = nil
      highlightedCategory = nil

      if !force, let cached = await DiskUsageCache.shared.cached(for: target, hidden: includeHidden) {
        report = cached
        loading = false
        return
      }

      loading = true
      do {
        let loaded = try await DiskUsageCache.shared.report(
          for: target, hidden: includeHidden, forceRefresh: force
        )
        guard !Task.isCancelled else { return }
        report = loaded
        loading = false
      } catch {
        guard !Task.isCancelled else { return }
        loading = false
        self.error = error.localizedDescription
      }
    }
  }

  @ViewBuilder
  private var treemapContent: some View {
    if let error, report == nil {
      ContentUnavailableView {
        Label("Couldn’t Analyze Disk Usage", systemImage: "exclamationmark.triangle")
      } description: {
        Text(error)
      } actions: {
        Button("Try Again") { triggerRefresh() }
      }
    } else if loading && report == nil {
      VStack(spacing: 10) {
        ProgressView()
          .controlSize(.regular)
        Text("Analyzing \(folder.lastPathComponent.isEmpty ? "/" : folder.lastPathComponent)…")
          .font(.callout)
          .foregroundStyle(.secondary)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else if let report {
      let prepared = SquarifiedTreemap.prepareNodes(report.nodes)
      if prepared.isEmpty {
        ContentUnavailableView(
          "No Measured Storage",
          systemImage: "chart.pie",
          description: Text(hidden ? "This folder is empty or contains only zero-byte items." : "No visible files with non-zero size.")
        )
      } else {
        GeometryReader { proxy in
          let insetBounds = CGRect(
            x: 8, y: 8,
            width: max(0, proxy.size.width - 16),
            height: max(0, proxy.size.height - 16)
          )
          let tiles = SquarifiedTreemap.layout(nodes: prepared, in: insetBounds, padding: 4)
          ZStack(alignment: .topLeading) {
            Color.clear
              .contentShape(Rectangle())
              .onTapGesture {
                select([])
              }
            ForEach(tiles) { tile in
              tileView(tile)
                .frame(width: max(0, tile.rect.width), height: max(0, tile.rect.height))
                .position(x: tile.rect.midX, y: tile.rect.midY)
            }
          }
        }
      }
    } else {
      Color.clear
    }
  }

  @ViewBuilder
  private func tileView(_ tile: TreemapTile) -> some View {
    let node = tile.node
    let isSelected = node.url.map { selection.contains($0) } ?? false
    let isHovered = hoveredID == node.id
    let isDimmed = highlightedCategory != nil && highlightedCategory != node.category
    let sizeText = ByteCountFormatter.string(fromByteCount: node.bytes, countStyle: .file)
    let percentValue = tile.fraction * 100
    let percentText = percentValue >= 1 ? "\(Int(percentValue.rounded()))%" : "<1%"
    let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)

    let tileBody = ZStack(alignment: .topLeading) {
      shape
        .fill(node.category.tileFill(for: colorScheme))
      if isHovered && !isSelected {
        shape
          .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.04))
      }
      shape
        .strokeBorder(
          isSelected ? Color.accentColor : node.category.tileBorder(for: colorScheme),
          lineWidth: isSelected ? 2 : 1
        )

      tileLabel(tile: tile, sizeText: sizeText, percentText: percentText)
        .padding(.horizontal, tile.rect.width >= 90 ? 10 : 6)
        .padding(.vertical, tile.rect.height >= 44 ? 8 : 4)
    }
    .opacity(isDimmed ? 0.28 : 1)
    .contentShape(shape)
    .help(tooltip(for: node, sizeText: sizeText, percentText: percentText))
    .onHover { hovering in
      if hovering {
        hoveredID = node.id
      } else if hoveredID == node.id {
        hoveredID = nil
      }
    }
    .onTapGesture(count: 2) {
      if let url = node.url {
        select([url])
        open(node)
      }
    }
    .onTapGesture(count: 1) {
      if let url = node.url {
        select([url])
      } else {
        select([])
      }
    }

    if let url = node.url {
      tileBody.contextMenu {
        let entry = Entry(
          url: url,
          folder: node.isDirectory,
          size: Int(min(Int64(Int.max), node.bytes)),
          modified: node.modified,
          offline: false
        )
        ForEach(contextCommands([entry])) { command in
          Button(command.title, action: command.action)
        }
      }
    } else {
      tileBody
    }
  }

  @ViewBuilder
  private func tileLabel(tile: TreemapTile, sizeText: String, percentText: String) -> some View {
    let w = tile.rect.width
    let h = tile.rect.height
    let node = tile.node

    if w >= 110 && h >= 48 {
      VStack(alignment: .leading, spacing: 3) {
        HStack(spacing: 5) {
          Image(systemName: node.category.symbolName)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(node.category.dotColor)
          Text(node.name)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.primary)
            .lineLimit(1)
            .truncationMode(.middle)
        }
        Text("\(sizeText) · \(percentText)")
          .font(.system(size: 11))
          .foregroundStyle(.secondary)
          .lineLimit(1)
      }
    } else if w >= 62 && h >= 26 {
      HStack(spacing: 4) {
        if w >= 80 {
          Image(systemName: node.category.symbolName)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(node.category.dotColor)
        }
        Text(node.name)
          .font(.system(size: 11, weight: .medium))
          .foregroundStyle(.primary)
          .lineLimit(1)
          .truncationMode(.tail)
      }
    } else if w >= 24 && h >= 22 {
      Image(systemName: node.category.symbolName)
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(node.category.dotColor)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }
  }

  private func tooltip(for node: DiskUsageNode, sizeText: String, percentText: String) -> String {
    var parts = ["\(node.name) — \(sizeText) (\(percentText))"]
    if node.isDirectory {
      parts.append("\(node.fileCount) \(node.fileCount == 1 ? "file" : "files")")
    }
    if let url = node.url {
      parts.append(url.path)
    }
    return parts.joined(separator: "\n")
  }

  private var footerBar: some View {
    HStack(spacing: 12) {
      if let report, !report.categoryBreakdown.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 6) {
            ForEach(report.categoryBreakdown) { item in
              let active = highlightedCategory == item.category
              Button {
                highlightedCategory = active ? nil : item.category
              } label: {
                HStack(spacing: 5) {
                  Circle()
                    .fill(item.category.dotColor)
                    .frame(width: 7, height: 7)
                  Text(item.category.displayName)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                  Text(ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(
                  Capsule().fill(active ? Color.accentColor.opacity(0.16) : Color.clear)
                )
                .overlay(
                  Capsule().strokeBorder(active ? Color.accentColor.opacity(0.5) : Color.clear, lineWidth: 1)
                )
              }
              .buttonStyle(.plain)
              .help("Click to highlight \(item.category.displayName)")
            }
          }
        }
      } else {
        Text(loading ? "Calculating disk usage…" : "Disk Usage")
          .font(.caption)
          .foregroundStyle(.secondary)
      }

      Spacer(minLength: 8)

      HStack(spacing: 8) {
        if loading {
          ProgressView()
            .controlSize(.mini)
        }
        if let report {
          Text("\(report.nodes.count) \(report.nodes.count == 1 ? "item" : "items")")
            .font(.caption)
            .foregroundStyle(.secondary)
          Text("·")
            .font(.caption)
            .foregroundStyle(.tertiary)
          Text(ByteCountFormatter.string(fromByteCount: report.totalBytes, countStyle: .file))
            .font(.caption.weight(.medium))
            .foregroundStyle(.primary)
          if report.skippedItems > 0 {
            Text("· \(report.skippedItems) skipped")
              .font(.caption)
              .foregroundStyle(.secondary)
              .help("Offline cloud placeholders or restricted items were skipped.")
          }
        }
        Button {
          triggerRefresh()
        } label: {
          Image(systemName: "arrow.clockwise")
            .font(.caption)
        }
        .buttonStyle(.borderless)
        .disabled(loading)
        .help("Refresh disk usage")
      }
    }
    .padding(.horizontal, 12)
    .padding(.vertical, 7)
    .background(Color(nsColor: .windowBackgroundColor))
  }

  private func triggerRefresh() {
    forceNextRefresh = true
    refreshToken += 1
  }
}
