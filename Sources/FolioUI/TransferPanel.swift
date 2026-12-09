import FolioCore
import SwiftUI

struct TransferPanel: View {
  let queue: TransferQueue
  @State private var apply = false
  @State private var mergePlan: MergeRequest?
  @State private var preparingMerge = false
  @State private var mergeError: String?

  private struct MergeRequest: Identifiable {
    let conflict: TransferConflict
    let items: [TransferItem]
    let remaining: Bool
    var id: UUID { conflict.id }
  }

  var body: some View {
    VStack(alignment: .leading) {
      if let blocked = queue.blocked { Text(blocked).textSelection(.enabled) }
      if let conflict = queue.conflict { collision(conflict) }
      if let url = queue.download {
        HStack {
          Text("Download required for " + url.path)
          Button("Continue") { queue.allowDownload(true) }
          Button("Skip") { queue.allowDownload(false) }
        }
      }
      let pending = queue.jobs.filter { ![.finished, .cancelled].contains($0.state) }
      let past = queue.jobs.filter { [.finished, .cancelled].contains($0.state) }.reversed()
      List(pending + past) { job in
        DisclosureGroup {
          ForEach(job.items) { item in itemRow(item, job: job.id) }
        } label: {
          jobRow(job)
        }
      }.frame(minHeight: 90, idealHeight: 140, maxHeight: 200)
    }
    .padding(.horizontal)
    .sheet(item: $mergePlan) { request in
      TransferReview(title: "Merge Folders", items: request.items) { _ in
        mergePlan = nil
        guard let active = queue.conflict, active.id == request.id,
          active.existing == request.conflict.existing, active.incoming == request.conflict.incoming
        else { return }
        queue.decide(.merge, remaining: request.remaining)
      }
    }
    .alert("Merge Preview Unavailable", isPresented: Binding(
      get: { mergeError != nil }, set: { if !$0 { mergeError = nil } }
    )) { Button("OK") { mergeError = nil } } message: { Text(mergeError ?? "") }
  }

  private func collision(_ conflict: TransferConflict) -> some View {
    VStack(alignment: .leading) {
      Text("Resolve collision").font(.headline)
      conflictDetails("Incoming", conflict.source, conflict.incoming)
      conflictDetails("Existing", conflict.destination, conflict.existing)
      Toggle("Apply choice to remaining collisions of this type", isOn: $apply)
      HStack {
        if preparingMerge { ProgressView().controlSize(.small).accessibilityLabel("Preparing merge") }
        ForEach(conflict.rules, id: \.self) { rule in
          Button(rule == .merge ? "Review Merge…" : rule.rawValue) {
            if rule == .merge { reviewMerge(conflict) }
            else { queue.decide(rule, remaining: apply); apply = false }
          }.disabled(preparingMerge)
        }
      }
    }.id(conflict.id)
  }

  private func reviewMerge(_ conflict: TransferConflict) {
    let remaining = apply
    preparingMerge = true
    Task {
      defer { preparingMerge = false }
      do {
        let items = try await queue.mergePlan(for: conflict)
        guard queue.conflict?.id == conflict.id else { return }
        if items.isEmpty {
          queue.decide(.merge, remaining: remaining)
        } else {
          mergePlan = MergeRequest(conflict: conflict, items: items, remaining: remaining)
        }
        apply = false
      } catch {
        mergeError = error.localizedDescription
      }
    }
  }

  private func conflictDetails(_ label: String, _ url: URL, _ info: FileEvidence) -> some View {
    let size =
      info.directory
      ? "Folder" : ByteCountFormatter.string(fromByteCount: info.size, countStyle: .file)
    return Text(label + "  " + url.path + " · " + size + " · " + info.modified.formatted())
      .textSelection(.enabled)
  }

  private func itemRow(_ item: TransferItem, job: UUID) -> some View {
    VStack(alignment: .leading) {
      ForEach(item.sources, id: \.self) { source in
        Text(item.operation.rawValue.capitalized + " " + source.path)
        if let member = item.archiveMember {
          Text(member.path.joined(separator: "/")).foregroundStyle(.secondary)
        }
      }
      if let dst = item.destination { Text("To " + dst.path) }
      Text(item.state.rawValue.capitalized + (item.note.map { " · " + $0 } ?? ""))
      let applied = queue.completedWrites(for: item)
      if item.state != .completed, applied > 0 { Text("\(applied) changes recorded in history") }
      if item.state == .review && item.stagingPath != nil {
        Text("Staging folder " + item.stagingPath!.path)
      }
      if item.state == .review {
        HStack {
          Button("Retry reviewed item") { queue.reviewed(job: job, item: item.id, retry: true) }
          Button("Skip reviewed item") { queue.reviewed(job: job, item: item.id, retry: false) }
        }.buttonStyle(.borderless)
      }
    }.textSelection(.enabled)
  }

  private func jobRow(_ job: TransferJob) -> some View {
    HStack {
      VStack(alignment: .leading) {
        Text(job.title)
        Text(
          job.created.formatted() + " · " + job.state.rawValue.capitalized
            + " · \(job.completed)/\(job.items.count) completed"
        ).font(.caption)
        let bytes = job.items.filter { $0.state == .completed }.compactMap(\.bytes).reduce(0, +)
        let skipped = job.items.filter { $0.state == .skipped }
        if !skipped.isEmpty {
          Text("\(skipped.count) skipped").font(.caption)
        }
        if queue.copyingJob == job.id {
          let current = job.items.first { $0.state == .writing }
          if let size = current?.bytes, size > 0 {
            ProgressView(value: min(Double(queue.copiedBytes) / Double(size), 1))
              .accessibilityLabel("Current item")
          } else {
            ProgressView().controlSize(.small)
          }
        }
        let written = bytes + (queue.copyingJob == job.id ? queue.copiedBytes : 0)
        if written > 0 {
          Text(ByteCountFormatter.string(fromByteCount: written, countStyle: .file)).font(.caption)
        }
      }
      Spacer()
      if job.state == .waiting { Button("Prioritize") { queue.prioritize(job.id) } }
      if [.waiting, .running, .preparing].contains(job.state) {
        Button("Pause") { queue.pause(job.id) }
      }
      if job.state == .paused && queue.conflict == nil && queue.download == nil {
        Button("Resume") { queue.resume(job.id) }
      }
      if ![.finished, .cancelled].contains(job.state) { Button("Cancel") { queue.cancel(job.id) } }
    }.buttonStyle(.borderless)
  }
}
