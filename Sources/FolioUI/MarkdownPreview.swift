import cmark_gfm
import cmark_gfm_extensions
import FolioCore
import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct MarkdownPreview: View {
  let text: String
  let html: String
  let url: URL
  let truncated: Bool
  @State private var mode = Mode.rendered

  private enum Mode: Hashable { case rendered, source }

  var body: some View {
    VStack(spacing: 0) {
      Picker("Markdown display", selection: $mode) {
        Text("Markdown Preview").tag(Mode.rendered)
        Text("Source").tag(Mode.source)
      }
      .pickerStyle(.segmented)
      .labelsHidden()
      .fixedSize()
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 12)
      .padding(.vertical, 6)
      Divider()
      switch mode {
      case .rendered:
        MarkdownDocument(html: html, folder: url.deletingLastPathComponent())
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        if truncated {
          Divider()
          Text("Showing the first 256 KB")
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      case .source:
        CodePreviewView(text: text, url: url, truncated: truncated)
      }
    }
  }

  nonisolated static func isMarkdown(_ url: URL) -> Bool {
    CodeLanguage.detect(for: url) == .markdown
  }

  private nonisolated static let registerExtensions: Void = cmark_gfm_core_extensions_ensure_registered()

  nonisolated static func render(_ source: String) -> String? {
    _ = registerExtensions
    let options = CMARK_OPT_FOOTNOTES
    guard let parser = cmark_parser_new(options) else { return nil }
    defer { cmark_parser_free(parser) }
    for name in ["table", "strikethrough", "autolink", "tasklist"] {
      if let rule = cmark_find_syntax_extension(name) {
        cmark_parser_attach_syntax_extension(parser, rule)
      }
    }
    source.withCString { cmark_parser_feed(parser, $0, source.utf8.count) }
    guard let document = cmark_parser_finish(parser) else { return nil }
    defer { cmark_node_free(document) }
    guard let html = cmark_render_html(document, options, cmark_parser_get_syntax_extensions(parser))
    else { return nil }
    defer { free(html) }
    return String(cString: html)
  }
}

private struct MarkdownDocument: NSViewRepresentable {
  let html: String
  let folder: URL

  func makeCoordinator() -> Coordinator { Coordinator(folder: folder) }

  func makeNSView(context: Context) -> WKWebView {
    let configuration = WKWebViewConfiguration()
    configuration.websiteDataStore = .nonPersistent()
    configuration.defaultWebpagePreferences.allowsContentJavaScript = false
    configuration.setURLSchemeHandler(context.coordinator, forURLScheme: "folio-markdown")
    let view = WKWebView(frame: .zero, configuration: configuration)
    view.navigationDelegate = context.coordinator
    view.setValue(false, forKey: "drawsBackground")
    view.setAccessibilityLabel("Rendered Markdown")
    return view
  }

  func updateNSView(_ view: WKWebView, context: Context) {
    let coordinator = context.coordinator
    guard coordinator.html != html else { return }
    coordinator.html = html
    view.load(URLRequest(url: Coordinator.documentURL))
  }

  @MainActor
  final class Coordinator: NSObject, WKURLSchemeHandler, WKNavigationDelegate {
    static let documentURL = URL(string: "folio-markdown://preview/")!
    let folder: URL
    var html: String?

    init(folder: URL) { self.folder = folder }

    func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
      guard let url = task.request.url else {
        task.didFailWithError(URLError(.badURL))
        return
      }
      if url == Self.documentURL, let html {
        let data = Data(page(html).utf8)
        task.didReceive(URLResponse(
          url: url, mimeType: "text/html", expectedContentLength: data.count, textEncodingName: "utf-8"))
        task.didReceive(data)
        task.didFinish()
      } else if let asset = localFile(url),
        let type = UTType(filenameExtension: asset.pathExtension), type.conforms(to: .image),
        let mime = type.preferredMIMEType,
        let values = try? asset.resourceValues(forKeys: [
          .isRegularFileKey, .fileSizeKey, .ubiquitousItemDownloadingStatusKey
        ]), values.isRegularFile == true, let size = values.fileSize, size <= 8 * 1024 * 1024,
        !isOffline(asset, values: values),
        let handle = try? FileHandle(forReadingFrom: asset) {
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: size + 1), data.count == size else {
          task.didFailWithError(URLError(.cannotDecodeContentData))
          return
        }
        task.didReceive(URLResponse(
          url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: nil))
        task.didReceive(data)
        task.didFinish()
      } else {
        task.didFailWithError(URLError(.fileDoesNotExist))
      }
    }

    func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}

    func webView(
      _ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
      decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
      guard let url = action.request.url else { decisionHandler(.cancel); return }
      if url == Self.documentURL || (url.scheme == "folio-markdown" && url.host == "preview"
        && url.path == "/" && url.fragment != nil) {
        decisionHandler(.allow)
      } else {
        decisionHandler(.cancel)
        guard action.navigationType == .linkActivated else { return }
        if ["https", "http", "mailto"].contains(url.scheme ?? "") {
          NSWorkspace.shared.open(url)
        } else if let file = localFile(url), FileManager.default.fileExists(atPath: file.path) {
          NSWorkspace.shared.activateFileViewerSelecting([file])
        }
      }
    }

    private func localFile(_ url: URL) -> URL? {
      guard url.scheme == "folio-markdown", url.host == "preview", url.path.starts(with: "/")
      else { return nil }
      let root = folder.resolvingSymlinksInPath().standardizedFileURL
      let candidate = root.appendingPathComponent(String(url.path.dropFirst()))
        .resolvingSymlinksInPath().standardizedFileURL
      return candidate.pathComponents.starts(with: root.pathComponents) ? candidate : nil
    }

    private func page(_ body: String) -> String {
      """
      <!doctype html>
      <html>
      <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width, initial-scale=1">
      <meta http-equiv="Content-Security-Policy"
        content="default-src 'none'; style-src 'unsafe-inline'; img-src folio-markdown:; base-uri 'none'">
      <style>
        :root { color-scheme: light dark; }
        body {
          margin: 0; padding: 16px;
          color: CanvasText; font: 13px/1.55 -apple-system, sans-serif;
          overflow-wrap: anywhere;
        }
        article { max-width: 72ch; margin-inline: auto; }
        h1, h2, h3, h4, h5, h6 { margin: 1.25em 0 .4em; line-height: 1.2; }
        article > :first-child { margin-top: 0; }
        p, ul, ol, pre, blockquote, table { margin: 0 0 1em; }
        ul, ol { padding-inline-start: 1.8em; }
        a { color: LinkText; text-underline-offset: .14em; }
        img { max-width: 100%; height: auto; }
        code { font-family: ui-monospace, monospace; }
        pre, :not(pre) > code { background: color-mix(in srgb, CanvasText 8%, transparent); }
        pre { padding: 10px; border-radius: 6px; overflow-x: auto; }
        :not(pre) > code { padding: .1em .3em; border-radius: 3px; }
        blockquote { border-inline-start: 1px solid GrayText; padding-inline-start: 12px; }
        table { border-collapse: collapse; }
        th, td {
          padding: 5px 8px; border: 1px solid color-mix(in srgb, CanvasText 24%, transparent);
        }
        th { background: color-mix(in srgb, CanvasText 8%, transparent); }
        hr { border: 0; border-top: 1px solid GrayText; }
      </style>
      </head>
      <body><article>\(body)</article></body>
      </html>
      """
    }
  }
}
