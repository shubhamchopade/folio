import FolioCore
import SwiftUI

struct AssistantSheet: View {
  let context: AgentContext
  let onApply: ([AgentPlannedAction]) -> Void
  let onSelect: ([URL]) -> Void

  @Environment(\.dismiss) private var dismiss
  @State private var prompt = ""
  @State private var runningTask: Task<Void, Never>?
  @State private var runID: UUID?
  @State private var result: AgentResult?
  @State private var selectedActionIDs: Set<UUID> = []
  @State private var errorMessage: String?

  private var availability: SiriAIAvailability { SiriAgent.availability() }
  private var isRunning: Bool { runningTask != nil }

  private var suggestions: [String] {
    var items = [
      "Summarize what is in this folder",
      "Group loose files into subfolders by type",
      "Find the largest files here",
    ]
    if !context.selection.isEmpty {
      items.insert("Propose cleaner filenames for the selected items", at: 0)
    }
    return items
  }

  private func send(_ text: String? = nil) {
    let query = (text ?? prompt).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty, availability.isAvailable else { return }
    prompt = query
    run { try await SiriAgent.run(prompt: query, context: context) }
  }

  private func organize(_ workflow: LocalOrganizer) {
    let scope = context
    run {
      let worker = Task.detached { try workflow.plan(in: scope) }
      return try await withTaskCancellationHandler { try await worker.value } onCancel: { worker.cancel() }
    }
  }

  private func run(_ action: @escaping () async throws -> AgentResult) {
    cancelRun()
    errorMessage = nil
    result = nil
    selectedActionIDs = []
    let id = UUID()
    runID = id
    runningTask = Task {
      defer {
        if runID == id { runningTask = nil; runID = nil }
      }
      do {
        let reply = try await action()
        guard runID == id, !Task.isCancelled else { return }
        result = reply
        selectedActionIDs = Set(reply.plannedActions.map(\.id))
      } catch is CancellationError {
      } catch {
        if runID == id { errorMessage = error.localizedDescription }
      }
    }
  }

  private func cancelRun() {
    runningTask?.cancel()
    runningTask = nil
    runID = nil
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      header
      contextBar

      HStack(spacing: 8) {
        TextField("Ask Apple Intelligence about this folder…", text: $prompt)
          .textFieldStyle(.roundedBorder)
          .disabled(!availability.isAvailable || isRunning)
          .onSubmit { send() }

        if isRunning {
          Button("Stop", action: cancelRun)
        } else {
          Button("Ask") { send() }
            .keyboardShortcut(.defaultAction)
            .disabled(!availability.isAvailable || prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }

      if !isRunning {
        HStack(spacing: 8) {
          ForEach(LocalOrganizer.allCases) { workflow in
            Button(workflow.rawValue) { organize(workflow) }.controlSize(.small)
          }
        }
      }
      if result == nil && !isRunning && errorMessage == nil && availability.isAvailable {
        suggestionsView
      }

      if isRunning {
        HStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text("Preparing on-device…")
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 8)
      }

      if let errorMessage {
        Label(errorMessage, systemImage: "exclamationmark.triangle")
          .foregroundStyle(.red)
          .font(.callout)
      }

      if let result {
        resultView(result)
      }

      Spacer(minLength: 0)

      HStack {
        Text("Plans stay on this Mac. Reviewed changes support ⌘Z.")
          .font(.caption)
          .foregroundStyle(.secondary)
        Spacer()
        Button("Close") {
          cancelRun()
          dismiss()
        }
        .keyboardShortcut(.cancelAction)
      }
    }
    .padding(16)
    .frame(width: 580, height: 460)
    .onDisappear { cancelRun() }
  }

  private var header: some View {
    HStack {
      Label("File Organizer", systemImage: "sparkles")
        .font(.headline)
      Spacer()
      HStack(spacing: 6) {
        Circle()
          .fill(availability.isAvailable ? Color.green : Color.orange)
          .frame(width: 8, height: 8)
        Text(availability.label)
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
  }

  private var contextBar: some View {
    HStack(spacing: 8) {
      Label(context.folder.lastPathComponent, systemImage: "folder")
        .font(.caption)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(.quaternary, in: Capsule())
        .help(context.folder.path)

      if !context.selection.isEmpty {
        Label("\(context.selection.count) selected", systemImage: "checkmark.circle")
          .font(.caption)
          .padding(.horizontal, 8)
          .padding(.vertical, 3)
          .background(.quaternary, in: Capsule())
      }

      if let target = context.targetFolder, target != context.folder {
        Label("Other pane: \(target.lastPathComponent)", systemImage: "rectangle.split.2x1")
          .font(.caption)
          .padding(.horizontal, 8)
          .padding(.vertical, 3)
          .background(.quaternary, in: Capsule())
          .help(target.path)
      }
      Spacer()
    }
  }

  private var suggestionsView: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Suggestions")
        .font(.caption)
        .foregroundStyle(.secondary)
      ForEach(suggestions, id: \.self) { item in
        Button {
          send(item)
        } label: {
          HStack {
            Image(systemName: "sparkle")
              .foregroundStyle(.secondary)
            Text(item)
            Spacer()
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
        .disabled(!availability.isAvailable)
      }
    }
    .padding(.top, 4)
  }

  @ViewBuilder
  private func resultView(_ result: AgentResult) -> some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        if !result.toolLog.isEmpty {
          ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
              ForEach(result.toolLog.indices, id: \.self) { index in
                Text(result.toolLog[index])
                  .font(.caption2)
                  .foregroundStyle(.secondary)
                  .padding(.horizontal, 7)
                  .padding(.vertical, 2)
                  .background(.quaternary, in: Capsule())
              }
            }
          }
        }

        if !result.answer.isEmpty {
          Text(result.answer)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        }

        if !result.highlightedURLs.isEmpty {
          HStack {
            Label("\(result.highlightedURLs.count) matching item(s)", systemImage: "doc.text.magnifyingglass")
              .font(.callout)
            Spacer()
            Button("Select in Pane") {
              onSelect(result.highlightedURLs)
              dismiss()
            }
          }
          .padding(10)
          .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        }

        if !result.plannedActions.isEmpty {
          VStack(alignment: .leading, spacing: 8) {
            HStack {
              Text("Planned Changes (\(selectedActionIDs.count)/\(result.plannedActions.count))")
                .font(.subheadline.weight(.semibold))
              Spacer()
              Button("Discard") {
                selectedActionIDs = []
              }
              .disabled(selectedActionIDs.isEmpty)
              Button("Review Selected…") {
                let chosen = result.plannedActions.filter { selectedActionIDs.contains($0.id) }
                guard !chosen.isEmpty else { return }
                onApply(chosen)
                dismiss()
              }
              .buttonStyle(.borderedProminent)
              .disabled(selectedActionIDs.isEmpty)
            }

            ForEach(result.plannedActions) { action in
              Toggle(isOn: Binding(
                get: { selectedActionIDs.contains(action.id) },
                set: { included in
                  if included { selectedActionIDs.insert(action.id) }
                  else { selectedActionIDs.remove(action.id) }
                }
              )) {
                VStack(alignment: .leading, spacing: 2) {
                  Text(action.summary)
                    .font(.callout)
                  if let destination = action.destination {
                    Text(previewPath(action.source) + " → " + previewPath(destination))
                      .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                  } else if action.kind == .trash || action.kind == .createFolder {
                    Text(previewPath(action.source)).font(.caption).foregroundStyle(.secondary)
                  }
                  if let reason = action.reason, !reason.isEmpty {
                    Text(reason)
                      .font(.caption)
                      .foregroundStyle(.secondary)
                  }
                }
              }
            }
          }
          .padding(10)
          .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}
