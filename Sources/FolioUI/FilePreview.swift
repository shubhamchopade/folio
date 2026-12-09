import FolioCore
import ImageIO
@preconcurrency import Quartz
import SwiftUI
import UniformTypeIdentifiers

struct FilePreview: View {
  let url: URL
  let hidden: Bool
  var modified: Date? = nil
  var openFolder: ((URL) -> Void)? = nil
  var extract: ((TransferItem) -> Void)? = nil
  var showGitDiff = false
  @State private var gitDiff = false
  @State private var allowDownload = false
  @State private var refresh = 0
  @State private var result: Result<PreviewFile, Error>?

  private struct Request: Hashable {
    let url: URL
    let modified: Date?
    let hidden: Bool
    let allowDownload: Bool
    let refresh: Int
  }

  private var file: PreviewFile? { try? result?.get() }

  var body: some View {
    let request = Request(
      url: url, modified: modified, hidden: hidden, allowDownload: allowDownload, refresh: refresh)
    VStack(alignment: .leading, spacing: 0) {
      header
      Divider()
      Group {
        if gitDiff {
          InlineGitDiff(url: url, modified: modified)
        } else {
          previewContent(request: request)
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .preference(key: PreviewWidthPreference.self, value: file?.idealWidth)
    .task(id: request) {
      let worker = Task.detached(priority: .userInitiated) {
        Result { try PreviewFile(request.url, hidden: request.hidden, allowDownload: request.allowDownload) }
      }
      let loaded = await withTaskCancellationHandler {
        await worker.value
      } onCancel: {
        worker.cancel()
      }
      if !Task.isCancelled { result = loaded }
    }
    .task(id: file?.watchedFolder) {
      guard let folder = file?.watchedFolder else { return }
      let (changes, events) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
      guard let watch = DirectoryWatch(folder, changed: { events.yield() }) else { return }
      defer { withExtendedLifetime(watch) {} }
      for await _ in changes { refresh += 1 }
    }
  }

  @ViewBuilder private func previewContent(request: Request) -> some View {
    switch result {
    case nil:
      ProgressView().controlSize(.small).accessibilityLabel("Loading preview")
    case .failure(let error):
      details {
        message("Preview Unavailable", description: error.localizedDescription)
        retryButton
      }
    case .success(let file):
      switch file.content {
      case .offline:
        details {
          message(
            file.isDirectory ? "Folder Is Offline" : "File Is Offline",
            description: "Download this item to preview its contents.")
          Button("Download and Preview") {
            result = nil
            allowDownload = true
          }
        }
      case .folder(let entries):
        details {
          Text(previewItemCount(entries.count))
            .font(.subheadline.weight(.semibold)).accessibilityAddTraits(.isHeader)
          if entries.isEmpty {
            Text(hidden ? "This folder is empty." : "This folder has no visible items.")
              .font(.callout).foregroundStyle(.secondary)
          } else {
            LazyVStack(alignment: .leading, spacing: 0) {
              ForEach(entries) { entry in
                PreviewItemRow(url: entry.url, entry: entry, openFolder: openFolder)
              }
            }
          }
        }
      case .database(let summary):
        VStack(spacing: 0) {
          SQLitePreviewView(url: file.url, summary: summary)
            .frame(maxHeight: .infinity)
          Divider()
          facts.padding(12)
        }
      case .details:
        details { message("No Inline Preview") }
      case .empty:
        details { message("Empty File") }
      case .unavailable(let description):
        details {
          message(
            file.isDirectory ? "Couldn’t Read Folder" : "Preview Unavailable",
            description: description)
          retryButton
        }
      case .text(let text, let truncated):
        CodePreviewView(text: text, url: file.url, truncated: truncated)
      case .archive(let members, let evidence):
        ArchiveBrowser(url: file.url, members: members, evidence: evidence, extract: extract).id(request)
      case .table(let table, let source):
        TabularView(data: table, source: source, url: file.url)
      case .media(let metadata):
        VStack(spacing: 0) {
          EmbeddedQuickLook(url: file.url).id(request).frame(maxHeight: .infinity)
          Divider()
          details {
            Text("Image Metadata").font(.headline)
            ForEach(metadata.indices, id: \.self) { index in
              PreviewFact(label: metadata[index].label, value: metadata[index].value)
            }
          }.frame(maxHeight: 180)
        }
      case .markdown(let text, let html, let truncated):
        MarkdownPreview(text: text, html: html, url: file.url, truncated: truncated)
          .id(file.url)
      case .quickLook:
        VStack(spacing: 0) {
          EmbeddedQuickLook(url: file.url).id(request)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
          Divider()
          facts.padding(12)
        }
      }
    }
  }

  private var header: some View {
    HStack(spacing: 8) {
      Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
        .resizable().aspectRatio(contentMode: .fit).frame(width: 28, height: 28)
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 3) {
        Text(url.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle)
        if let file {
          Text(file.label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
      }
      Spacer(minLength: 0)
      if showGitDiff && file?.isDirectory == false {
        Toggle(isOn: $gitDiff) { Label("Git Diff", systemImage: "arrow.triangle.branch").labelStyle(.iconOnly) }
          .toggleStyle(.button).help("Show Git changes for this file")
      }
      if let file, file.isDirectory, let openFolder {
        Button { openFolder(url) } label: {
          Label("Open Folder", systemImage: "arrow.right.circle").labelStyle(.iconOnly)
        }.buttonStyle(.borderless).help("Open folder in Folio")
      } else {
        Button { NSWorkspace.shared.open(url) } label: {
          Label("Open File", systemImage: "arrow.up.right.square").labelStyle(.iconOnly)
        }.buttonStyle(.borderless).help("Open in the default app")
      }
    }
    .padding(12)
    .contentShape(Rectangle())
    .contextMenu {
      FileLocationActions(url: url) {
        if file?.isDirectory == true, let openFolder { openFolder(url) }
        else { NSWorkspace.shared.open(url) }
      }
    }
    .help(url.path)
  }

  private var facts: some View {
    VStack(alignment: .leading, spacing: 5) {
      PreviewFact(label: "Location", value: previewPath(url.deletingLastPathComponent()))
      if let modified = file?.modified {
        PreviewFact(label: "Modified", value: modified.formatted(date: .abbreviated, time: .shortened))
      }
      if let created = file?.created {
        PreviewFact(label: "Created", value: created.formatted(date: .abbreviated, time: .shortened))
      }
      if let target = file?.linkTarget {
        PreviewFact(label: "Link Target", value: previewPath(target))
      }
    }
  }

  private func details<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        facts
        Divider()
        content()
      }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
    }
  }

  private func message(_ title: String, description: String? = nil) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(.subheadline.weight(.semibold))
      if let description {
        Text(description).font(.callout).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  private var retryButton: some View {
    Button("Try Again") {
      result = nil
      refresh += 1
    }
  }
}

struct PreviewFact: View {
  let label: String
  let value: String

  var body: some View {
    LabeledContent(label) {
      Text(value).lineLimit(1).truncationMode(.middle).help(value)
    }.font(.caption)
  }
}

struct PreviewItemRow: View {
  let url: URL
  var entry: Entry? = nil
  var openFolder: ((URL) -> Void)? = nil

  var body: some View {
    let folder = entry?.folder ?? url.hasDirectoryPath
    HStack(spacing: 8) {
      Image(systemName: folder ? "folder" : "doc")
        .foregroundStyle(.secondary).frame(width: 16)
        .accessibilityLabel(folder ? "Folder" : "File")
      Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
      Spacer(minLength: 4)
      if entry?.offline == true {
        Image(systemName: "icloud").foregroundStyle(.secondary).accessibilityLabel("Offline")
      } else if !folder, let size = entry?.size {
        Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))
          .font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
    }.font(.callout).padding(.vertical, 4)
      .contentShape(Rectangle())
      .contextMenu {
        FileLocationActions(url: url) {
          if folder, let openFolder { openFolder(url) } else { NSWorkspace.shared.open(url) }
        }
      }
      .help(url.path)
  }
}

func previewPath(_ url: URL) -> String {
  (url.path as NSString).abbreviatingWithTildeInPath
}

func previewItemCount(_ count: Int) -> String {
  count == 1 ? "1 item" : "\(count.formatted()) items"
}

private struct PreviewFile: Sendable {
  enum Content: Sendable {
    case offline, details, empty, quickLook
    case folder([Entry])
    case database(SQLiteSummary)
    case archive([Archive.Member], FileEvidence)
    case table(TabularPreview, source: String?)
    case media([ImageFact])
    case text(String, truncated: Bool)
    case markdown(String, html: String, truncated: Bool)
    case unavailable(String)
  }

  let url: URL
  let label: String
  let isDirectory: Bool
  let created: Date?
  let modified: Date?
  let linkTarget: URL?
  let content: Content

  var watchedFolder: URL? {
    if case .folder = content { return url }
    return nil
  }

  @MainActor var idealWidth: CGFloat? {
    let width: CGFloat
    switch content {
    case .text(let text, _):
      width = Self.lineWidth(text, font: SelectableCodeView.codeFont) + 58
    case .markdown(let text, _, _):
      width = Self.lineWidth(text, font: NSFont.systemFont(ofSize: 13)) + 32
    case .folder(let entries):
      let font = NSFont.preferredFont(forTextStyle: .callout)
      width = (entries.prefix(100).map {
        ($0.url.lastPathComponent as NSString).size(withAttributes: [.font: font]).width
      }.max() ?? 0) + 112
    case .database, .archive, .table, .media, .quickLook:
      width = 460
    case .offline, .details, .empty, .unavailable:
      return nil
    }
    let nameWidth = (url.lastPathComponent as NSString).size(
      withAttributes: [.font: NSFont.preferredFont(forTextStyle: .headline)]).width + 88
    return min(600, max(300, width, nameWidth))
  }

  @MainActor private static func lineWidth(_ text: String, font: NSFont) -> CGFloat {
    text.split(maxSplits: 200, whereSeparator: \.isNewline).prefix(200).map {
      (String($0.prefix(140)) as NSString).size(withAttributes: [.font: font]).width
    }.max() ?? 0
  }

  init(_ file: URL, hidden: Bool, allowDownload: Bool) throws {
    let isLink = try file.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true
    let target = file.resolvingSymlinksInPath()
    // Discard cached values from the enclosing directory listing.
    let fresh = URL(fileURLWithPath: target.path)
    let values = try fresh.resourceValues(forKeys: [
      .contentTypeKey, .fileSizeKey, .isDirectoryKey, .isPackageKey, .isRegularFileKey,
      .creationDateKey, .contentModificationDateKey, .ubiquitousItemDownloadingStatusKey,
    ])
    url = fresh
    isDirectory = values.isDirectory == true && values.isPackage != true
    created = values.creationDate
    modified = values.contentModificationDate
    linkTarget = isLink ? fresh : nil
    let type = values.contentType
    let isMarkdown = MarkdownPreview.isMarkdown(file) || MarkdownPreview.isMarkdown(fresh)
    let kind = isDirectory ? "Folder" : type?.localizedDescription ?? "File"
    let size = values.isRegularFile == true ? values.fileSize.map {
      ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file)
    } : nil
    label = [kind, size].compactMap { $0 }.joined(separator: " · ")

    do {
      if isOffline(fresh, values: values) && !allowDownload {
        content = .offline
      } else if isDirectory {
        content = .folder(try list(fresh, hidden: hidden, allowDownload: allowDownload))
      } else if values.isPackage == true {
        content = .quickLook
      } else if values.isRegularFile != true {
        content = .details
      } else if values.fileSize == 0 && !isOffline(fresh, values: values) {
        content = .empty
      } else if Archive.supportsBrowsing(fresh) {
        let evidence = try FileEvidence(fresh)
        let contents = try Archive.contents(of: fresh)
        guard try evidence == FileEvidence(fresh) else {
          content = .unavailable("The archive changed while its entries were being read. Try again.")
          return
        }
        content = .archive(contents, evidence)
      } else if fresh.pathExtension.lowercased() == "parquet" {
        content = .table(try TabularPreview.parquet(fresh), source: nil)
      } else if ["csv", "tsv", "json"].contains(fresh.pathExtension.lowercased()),
        let source = try Self.text(in: fresh, isMarkdown: false) {
        if case .text(let text, let truncated) = source {
          switch fresh.pathExtension.lowercased() {
          case "csv", "tsv":
            let separator: Character = fresh.pathExtension.lowercased() == "csv" ? "," : "\t"
            content = (try? TabularPreview.delimited(text, separator: separator, truncated: truncated))
              .map { .table($0, source: text) } ?? source
          case "json" where !truncated:
            content = (try? TabularPreview.json(Data(text.utf8))).map { .table($0, source: text) } ?? source
          default: content = source
          }
        } else { content = source }
      } else if type?.conforms(to: .image) == true, let metadata = Self.imageMetadata(fresh), !metadata.isEmpty {
        content = .media(metadata)
      } else if ["db", "db3", "sqlite", "sqlite3"].contains(fresh.pathExtension.lowercased()),
                SQLiteInspector.isSQLiteFile(at: fresh) {
        content = .database(try SQLiteInspector.inspect(fresh))
      } else if (isMarkdown || Self.shouldReadText(type)),
                let text = try Self.text(in: fresh, isMarkdown: isMarkdown) {
        content = text
      } else if type == nil || type == .data || type == .item || type?.isDynamic == true {
        content = .details
      } else {
        content = .quickLook
      }
    } catch {
      content = .unavailable(error.localizedDescription)
    }
  }

  struct ImageFact: Sendable {
    let label: String
    let value: String
  }

  private static func imageMetadata(_ url: URL) -> [ImageFact]? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
      let values = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [String: Any] else { return nil }
    let exif = values[kCGImagePropertyExifDictionary as String] as? [String: Any] ?? [:]
    let tiff = values[kCGImagePropertyTIFFDictionary as String] as? [String: Any] ?? [:]
    var facts: [ImageFact] = []
    if let width = values[kCGImagePropertyPixelWidth as String], let height = values[kCGImagePropertyPixelHeight as String] {
      facts.append(ImageFact(label: "Dimensions", value: "\(width) × \(height)"))
    }
    for (name, value) in [
      ("Camera", tiff[kCGImagePropertyTIFFModel as String]),
      ("Lens", exif[kCGImagePropertyExifLensModel as String]),
      ("Captured", exif[kCGImagePropertyExifDateTimeOriginal as String]),
      ("Aperture", (exif[kCGImagePropertyExifFNumber as String] as? NSNumber).map { "ƒ/\($0)" }),
      ("Exposure", (exif[kCGImagePropertyExifExposureTime as String] as? NSNumber).map { "\($0) s" }),
      ("Focal Length", (exif[kCGImagePropertyExifFocalLength as String] as? NSNumber).map { "\($0) mm" }),
      ("ISO", (exif[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber])?.first),
      ("Color Profile", values[kCGImagePropertyProfileName as String]),
    ] {
      if let value { facts.append(ImageFact(label: name, value: String(describing: value))) }
    }
    return facts
  }

  private static func shouldReadText(_ type: UTType?) -> Bool {
    guard let type else { return true }
    if type.conforms(to: .rtf) || type.conforms(to: .html) { return false }
    return type.conforms(to: .text) || type == .data || type == .item || type.isDynamic
  }

  private static func text(in url: URL, isMarkdown: Bool) throws -> Content? {
    let limit = 256 * 1024
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    let bytes = try handle.read(upToCount: limit + 1) ?? Data()
    let truncated = bytes.count > limit
    let prefix = bytes.prefix(limit)
    let text: String?
    if prefix.starts(with: [0xFF, 0xFE]) || prefix.starts(with: [0xFE, 0xFF]) {
      text = String(data: prefix.prefix(prefix.count - prefix.count % 2), encoding: .utf16)
    } else {
      text = (0...(truncated ? 3 : 0)).lazy.compactMap {
        String(data: prefix.dropLast($0), encoding: .utf8)
      }.first
    }
    guard let text, !text.unicodeScalars.contains(where: {
      $0.value < 32 && ![9, 10, 12, 13].contains($0.value)
    }) else { return nil }
    if text.isEmpty { return .empty }
    if isMarkdown, let html = MarkdownPreview.render(text) {
      return .markdown(text, html: html, truncated: truncated)
    }
    return .text(text, truncated: truncated)
  }
}

struct EmbeddedQuickLook: NSViewRepresentable {
  let url: URL

  func makeNSView(context: Context) -> NSView {
    guard let view = QLPreviewView(frame: .zero, style: .compact) else {
      let icon = NSImageView(image: NSWorkspace.shared.icon(forFile: url.path))
      icon.imageScaling = .scaleProportionallyDown
      return icon
    }
    view.shouldCloseWithWindow = false
    view.autostarts = false
    return view
  }

  func updateNSView(_ nativeView: NSView, context: Context) {
    guard let view = nativeView as? QLPreviewView else { return }
    if view.previewItem?.previewItemURL != url { view.previewItem = url as NSURL }
  }

  static func dismantleNSView(_ view: NSView, coordinator: ()) { (view as? QLPreviewView)?.close() }
}

private struct InlineGitDiff: View {
  let url: URL
  let modified: Date?
  @State private var diff: Result<String, Error>?

  var body: some View {
    Group {
      switch diff {
      case nil: ProgressView("Loading Git changes").controlSize(.small)
      case .failure(let error):
        ContentUnavailableView("Git Diff Unavailable", systemImage: "arrow.triangle.branch",
          description: Text(error.localizedDescription))
      case .success(let text):
        GitDiffView(rawDiff: text, fileURL: url)
      }
    }.task(id: modified) {
      let target = url
      let work = Task.detached {
        Result {
          guard !isOffline(target) else { return "Download the file to view its Git changes." }
          return try Projects.diff(target)
        }
      }
      let value = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
      if !Task.isCancelled { diff = value }
    }
  }
}
