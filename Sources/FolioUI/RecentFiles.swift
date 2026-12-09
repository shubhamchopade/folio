import SwiftUI

@MainActor @Observable
private final class RecentSearch {
  private let query = NSMetadataQuery()
  private var observer: NSObjectProtocol?
  var files: [URL] = []
  var searching = true
  func start() {
    query.searchScopes = [NSMetadataQueryLocalComputerScope]
    query.predicate = NSPredicate(
      format: "%K >= %@ AND ANY %K == %@", NSMetadataItemLastUsedDateKey,
      Date.now.addingTimeInterval(-30 * 86400) as NSDate, "kMDItemContentTypeTree", "public.content"
    )
    query.sortDescriptors = [NSSortDescriptor(key: NSMetadataItemLastUsedDateKey, ascending: false)]
    observer = NotificationCenter.default.addObserver(
      forName: .NSMetadataQueryDidFinishGathering, object: query, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self else { return }
        self.query.disableUpdates()
        self.files = (0..<min(300, self.query.resultCount)).compactMap { i in
          guard let item = self.query.result(at: i) as? NSMetadataItem,
            let path = item.value(forAttribute: NSMetadataItemPathKey) as? String
          else { return nil }
          return URL(fileURLWithPath: path)
        }
        self.searching = false
        self.query.stop()
      }
    }
    searching = query.start()
  }
  func stop() {
    query.stop()
    if let observer {
      NotificationCenter.default.removeObserver(observer)
      self.observer = nil
    }
  }
}

struct RecentFiles: View {
  var reveal: (URL) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var search = RecentSearch()
  var body: some View {
    VStack(alignment: .leading) {
      Text("Recently Opened Files").font(.headline)
      List(search.files, id: \.self) { url in
        Button {
          dismiss()
          reveal(url)
        } label: {
          VStack(alignment: .leading) {
            Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle).help(url.path)
            Text(url.deletingLastPathComponent().path).font(.caption).foregroundStyle(.secondary)
              .lineLimit(1).truncationMode(.middle).help(url.path)
          }
        }.buttonStyle(.plain)
      }.overlay {
        if search.searching {
          ProgressView()
        } else if search.files.isEmpty {
          Text("No recently opened files found")
        }
      }
      Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
    }.padding().frame(width: 520, height: 390).onAppear { search.start() }.onDisappear {
      search.stop()
    }
  }
}
