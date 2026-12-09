import FolioCore
import SwiftUI

struct TransferReview: View {
  let title: String
  let items: [TransferItem]
  let start: ([TransferItem]) -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var preview: Result<[TransferReviewLine], Error>?
  @State private var revision = 0

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        VStack(alignment: .leading, spacing: 4) {
          Text(title).font(.headline)
          Text("\(items.count.formatted()) planned changes · One undo step")
            .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
        Spacer()
        Button {
          preview = nil
          revision += 1
        } label: {
          Label("Refresh Plan", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
        }
      }
      Group {
        switch preview {
        case .none:
          ProgressView("Checking files and destinations").controlSize(.small)
        case .failure(let error):
          ContentUnavailableView("Plan Unavailable", systemImage: "exclamationmark.triangle",
            description: Text(error.localizedDescription))
        case .success(let lines):
          List(lines) { line in
            VStack(alignment: .leading, spacing: 4) {
              Label(operationLabel(line.item), systemImage: line.blocksStart ? "exclamationmark.triangle" : "arrow.right")
                .font(.callout.weight(.medium))
              ForEach(line.item.sources, id: \.self) { url in
                Text(line.item.archiveMember.map { url.lastPathComponent + " / " + $0.path.joined(separator: "/") } ?? previewPath(url))
                  .lineLimit(1).truncationMode(.middle).help(url.path)
              }
              if let destination = line.proposedDestination, destination != line.item.source {
                Text("To " + previewPath(destination)).lineLimit(1).truncationMode(.middle).help(destination.path)
              }
              if let detail = line.detail {
                Text(detail).foregroundStyle(line.blocksStart ? Color.red : Color.secondary)
              }
            }.font(.caption).padding(.vertical, 3).textSelection(.enabled)
          }.listStyle(.inset)
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
      HStack {
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Apply Changes") {
          guard let lines = try? preview?.get(), !lines.contains(where: \.blocksStart) else { return }
          start(lines.map(\.item))
        }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
          .disabled((try? preview?.get().contains(where: \.blocksStart)) != false)
      }
    }
    .padding(16).frame(width: 580, height: 365)
    .task(id: revision) {
      let entries = items
      let worker = Task.detached(priority: .userInitiated) { Result { try TransferReviewLine.prepare(entries) } }
      let value = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
      if !Task.isCancelled { preview = value }
    }
  }

  private func operationLabel(_ item: TransferItem) -> String {
    switch item.operation {
    case .copy: "Copy"
    case .move: item.destination?.deletingLastPathComponent() == item.source.deletingLastPathComponent() ? "Rename" : "Move"
    case .duplicate: "Duplicate"
    case .archive: "Compress"
    case .extract: "Extract"
    case .trash: "Move to Trash"
    case .emptyFolder: "Remove Empty Folder"
    case .file: "Create File"
    case .folder: "Create Folder"
    }
  }
}
