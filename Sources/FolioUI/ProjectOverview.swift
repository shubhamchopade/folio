import FolioCore
import SwiftUI

struct ProjectOverviewView: View {
  let project: Project
  @State private var result: Result<[ProjectDetail], Error>?

  var body: some View {
    Group {
      switch result {
      case .none:
        ProgressView("Loading project details").controlSize(.small)
      case .failure(let error):
        ContentUnavailableView("Couldn’t Load Project Details", systemImage: "exclamationmark.circle",
          description: Text(error.localizedDescription))
      case .success(let sections):
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(sections) { section in
              ProjectOverviewSection(section: section).padding(12)
              if section.id != sections.last?.id { Divider() }
            }
          }.frame(maxWidth: .infinity, alignment: .leading)
        }.accessibilityIdentifier("project-overview")
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
      .task {
        let worker = Task.detached { Result { try Projects.details(project) } }
        let loaded = await withTaskCancellationHandler { await worker.value } onCancel: {
          worker.cancel()
        }
        if !Task.isCancelled { result = loaded }
      }
  }
}

private struct ProjectOverviewSection: View {
  let section: ProjectDetail
  @State private var expanded = false

  var body: some View {
    if section.expanded {
      VStack(alignment: .leading, spacing: 6) {
        Text(section.title).font(.headline).accessibilityAddTraits(.isHeader)
        content
      }
    } else {
      DisclosureGroup(section.title, isExpanded: $expanded) {
        content.padding(.top, 6)
      }.font(.headline)
    }
  }

  private var content: some View {
    VStack(alignment: .leading, spacing: 5) {
      ForEach(Array(section.rows.enumerated()), id: \.offset) { _, row in
        Text(row).font(.callout)
      }
      if let text = section.text {
        Text(verbatim: text).font(.system(.callout, design: .monospaced))
      }
    }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct ProjectSessionsView: View {
  let project: Project

  var body: some View {
    List {
      Section {
        ForEach(project.sessions) { session in
          VStack(alignment: .leading, spacing: 4) {
            Text(session.title.flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled Session")
              .fontWeight(.medium)
            Text(session.source.rawValue + (session.archived ? " · Archived" : ""))
            if let activity = session.activity {
              Text(activity.formatted(date: .abbreviated, time: .shortened))
            }
            if let model = session.model, !model.isEmpty { Text(model) }
            if let branch = session.branch, !branch.isEmpty { Text(branch) }
          }.font(.callout).padding(.vertical, 4)
            .textSelection(.enabled)
            .contextMenu {
              Button("Copy Session ID") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(session.identifier, forType: .string)
              }
            }
        }
      } header: {
        Text("\(project.sessions.count) Sessions")
      }
    }.listStyle(.plain).accessibilityIdentifier("project-sessions")
  }
}
