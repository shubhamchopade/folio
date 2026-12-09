import AppKit
import FolioCore
import SwiftUI

struct FolderInspectorCard: View {
  let folder: URL
  let hidden: Bool
  var isCurrentFolder: Bool = false
  var showContents: Bool = false
  var itemCountHint: Int? = nil
  var onGetInfo: () -> Void
  var onOpenInTerminal: () -> Void
  var onOpenFolder: ((URL) -> Void)? = nil

  @State private var summary: FolderSizeSummary?
  @State private var calculating = false
  @State private var offline = false
  @State private var entries: [Entry]?
  @State private var refresh = 0

  private var displayName: String {
    let standardized = folder.standardizedFileURL
    return standardized.path == "/" ? "/" : standardized.lastPathComponent
  }

  private var resourceValues: URLResourceValues? {
    try? folder.resourceValues(forKeys: [
      .creationDateKey, .contentModificationDateKey, .addedToDirectoryDateKey,
      .ubiquitousItemDownloadingStatusKey, .isPackageKey,
    ])
  }

  private var subtitleText: String {
    let kind = resourceValues?.isPackage == true ? "Package" : "Folder"
    if offline {
      return "\(kind) · Offline"
    }
    if let summary {
      let size = ByteCountFormatter.string(fromByteCount: summary.bytes, countStyle: .file)
      return "\(kind) · \(size)"
    }
    if calculating {
      return "\(kind) · Calculating…"
    }
    if let itemCountHint {
      return "\(kind) · \(previewItemCount(itemCountHint))"
    }
    return kind
  }

  private struct ContentsKey: Hashable {
    let path: String
    let hidden: Bool
    let showContents: Bool
    let refresh: Int
  }

  var body: some View {
    let values = resourceValues
    VStack(alignment: .leading, spacing: 0) {
      if isCurrentFolder {
        Text("Current Folder")
          .font(.headline)
          .padding(.horizontal, 12)
          .frame(height: 38)
          .frame(maxWidth: .infinity, alignment: .leading)
        Divider()
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          VStack(spacing: 8) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: folder.path))
              .resizable()
              .aspectRatio(contentMode: .fit)
              .frame(width: 88, height: 88)
              .accessibilityHidden(true)

            Text(displayName)
              .font(.title3.weight(.semibold))
              .multilineTextAlignment(.center)
              .lineLimit(1)
              .truncationMode(.middle)
              .textSelection(.enabled)
              .help(displayName)

            Text(subtitleText)
              .font(.callout)
              .foregroundStyle(.secondary)
          }
          .frame(maxWidth: .infinity)
          .padding(.top, isCurrentFolder ? 4 : 10)
          .padding(.bottom, 4)

          Divider()

          VStack(alignment: .leading, spacing: 8) {
            inspectorRow(label: "Size") {
              if offline {
                Text("Offline (iCloud)")
                  .foregroundStyle(.secondary)
              } else if let summary {
                let bytesText = ByteCountFormatter.string(fromByteCount: summary.bytes, countStyle: .file)
                let filesText = "\(summary.fileCount) \(summary.fileCount == 1 ? "file" : "files")"
                Text("\(bytesText) (\(filesText))")
              } else if calculating {
                HStack(spacing: 6) {
                  ProgressView().controlSize(.mini)
                  Text("Calculating…").foregroundStyle(.secondary)
                }
              } else {
                Text("—").foregroundStyle(.secondary)
              }
            }

            if let created = values?.creationDate {
              inspectorRow(label: "Created") {
                Text(created.formatted(date: .abbreviated, time: .shortened))
              }
            }

            if let modified = values?.contentModificationDate {
              inspectorRow(label: "Modified") {
                Text(modified.formatted(date: .abbreviated, time: .shortened))
              }
            }

            if let added = values?.addedToDirectoryDate {
              inspectorRow(label: "Added") {
                Text(added.formatted(date: .abbreviated, time: .shortened))
              }
            }

            inspectorRow(label: "Where") {
              Text(previewPath(parentFolder(of: folder)))
                .lineLimit(2)
                .truncationMode(.head)
            }
          }
          .textSelection(.enabled)

          Divider()

          HStack(spacing: 8) {
            Button {
              onGetInfo()
            } label: {
              Label("Info & Tags", systemImage: "info.circle")
                .frame(maxWidth: .infinity)
            }
            .controlSize(.small)

            Button {
              onOpenInTerminal()
            } label: {
              Label("Terminal", systemImage: "terminal")
                .frame(maxWidth: .infinity)
            }
            .controlSize(.small)
          }

          if showContents, !offline, let entries {
            Divider()
            VStack(alignment: .leading, spacing: 6) {
              Text(previewItemCount(entries.count))
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
              if entries.isEmpty {
                Text(hidden ? "This folder is empty." : "This folder has no visible items.")
                  .font(.callout)
                  .foregroundStyle(.secondary)
              } else {
                LazyVStack(alignment: .leading, spacing: 0) {
                  ForEach(entries.prefix(100)) { entry in
                    PreviewItemRow(url: entry.url, entry: entry, openFolder: onOpenFolder)
                  }
                  if entries.count > 100 {
                    Text("+ \(entries.count - 100) more items")
                      .font(.caption)
                      .foregroundStyle(.secondary)
                      .padding(.top, 4)
                  }
                }
              }
            }
          }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .task(id: folder.standardizedFileURL.path + "-\(refresh)") {
      let target = folder.standardizedFileURL
      offline = isOffline(target, values: try? target.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]))
      guard !offline else {
        summary = nil
        calculating = false
        return
      }
      calculating = true
      do {
        let computed = try await DiskUsageCache.shared.summary(for: target, forceRefresh: refresh > 0)
        guard !Task.isCancelled else { return }
        summary = computed
        calculating = false
      } catch {
        guard !Task.isCancelled else { return }
        calculating = false
      }
    }
    .task(id: ContentsKey(path: folder.standardizedFileURL.path, hidden: hidden, showContents: showContents, refresh: refresh)) {
      guard showContents else {
        entries = nil
        return
      }
      let target = folder.standardizedFileURL
      let includeHidden = hidden
      let worker = Task.detached(priority: .userInitiated) {
        try? list(target, hidden: includeHidden)
      }
      let loaded = await withTaskCancellationHandler {
        await worker.value
      } onCancel: {
        worker.cancel()
      }
      guard !Task.isCancelled else { return }
      entries = loaded
    }
    .task(id: showContents ? folder.standardizedFileURL.path : "") {
      guard showContents else { return }
      let target = folder.standardizedFileURL
      let (changes, events) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
      guard let watch = DirectoryWatch(target, changed: { events.yield() }) else { return }
      defer { withExtendedLifetime(watch) {} }
      for await _ in changes {
        refresh += 1
      }
    }
  }

  private func inspectorRow<Value: View>(label: String, @ViewBuilder value: () -> Value) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Text(label)
        .font(.caption)
        .foregroundStyle(.secondary)
        .frame(width: 64, alignment: .trailing)
      value()
        .font(.caption)
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}
