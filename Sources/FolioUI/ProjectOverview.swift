import AppKit
import FolioCore
import SwiftUI

struct ProjectOverviewView: View {
  let project: Project
  let siblings: [Project]
  let ports: [Projects.ProjectPort]
  let switchCheckout: (URL) -> Void
  let browse: (URL) -> Void
  let editor: (URL) -> Void
  let changes: () -> Void
  let sessions: () -> Void
  var openFile: (URL) -> Void = { _ in }
  var openChange: (URL) -> Void = { _ in }
  var openTerminal: () -> Void = {}

  @State private var result: Result<[ProjectDetail], Error>?
  @State private var copiedPath = false
  @State private var showAllChanges = false

  private var gitChanges: [Projects.Change] {
    Projects.changes(in: project)
  }

  private var loadedSections: [ProjectDetail] {
    (try? result?.get()) ?? []
  }

  private var gitDetail: ProjectDetail? {
    loadedSections.first { $0.title == "Git" }
  }

  private var projectFilesDetail: ProjectDetail? {
    loadedSections.first { $0.title == "Project Files" }
  }

  private var extraSections: [ProjectDetail] {
    let handled: Set<String> = ["Project", "Project Files", "Git", "Working Tree"]
    return loadedSections.filter { !handled.contains($0.title) }
  }

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 12) {
        heroCard

        if let session = project.sessions.first {
          latestSessionCard(session)
        }

        if !ports.isEmpty {
          portsCard
        }

        if siblings.count > 1 {
          worktreesCard
        }

        if project.isGit {
          gitCard
          workingTreeCard
        }

        projectInfoCard

        if case .failure(let error) = result {
          OverviewCard {
            HStack(spacing: 8) {
              Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
              VStack(alignment: .leading, spacing: 2) {
                Text("Some project details couldn’t be loaded")
                  .font(.callout.weight(.medium))
                Text(error.localizedDescription)
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
            }
          }
        }

        ForEach(extraSections) { section in
          CollapsibleDetailCard(section: section)
        }
      }
      .padding(14)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .accessibilityIdentifier("project-overview")
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .task {
      let worker = Task.detached { Result { try Projects.details(project) } }
      let loaded = await withTaskCancellationHandler { await worker.value } onCancel: {
        worker.cancel()
      }
      if !Task.isCancelled { result = loaded }
    }
  }

  // MARK: - Hero Card

  private var heroCard: some View {
    OverviewCard {
      VStack(alignment: .leading, spacing: 12) {
        HStack(alignment: .top, spacing: 10) {
          ZStack {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
              .fill(Color.primary.opacity(0.06))
              .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                  .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
              )
            if project.available {
              Image(nsImage: NSWorkspace.shared.icon(forFile: project.root.path))
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: 24, height: 24)
            } else {
              Image(systemName: "folder.badge.questionmark")
                .font(.system(size: 16, weight: .medium))
                .foregroundStyle(.orange)
            }
          }
          .frame(width: 36, height: 36)
          .accessibilityHidden(true)

          VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
              Text(project.name)
                .font(.title3.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)
              if !project.available {
                OverviewPill(text: "Unavailable", tint: .orange)
              }
            }
            HStack(spacing: 4) {
              Text((project.root.path as NSString).abbreviatingWithTildeInPath)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(project.root.path)
              Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(project.root.path, forType: .string)
                copiedPath = true
                Task {
                  try? await Task.sleep(for: .seconds(1.4))
                  copiedPath = false
                }
              } label: {
                Image(systemName: copiedPath ? "checkmark" : "doc.on.doc")
                  .font(.caption2)
                  .foregroundStyle(copiedPath ? Color.green : Color.secondary)
              }
              .buttonStyle(.plain)
              .help("Copy project path")
            }
          }
          Spacer(minLength: 0)
        }

        // Status & metadata pills
        OverviewFlowLayout(spacing: 6, lineSpacing: 6) {
          if project.isGit && !project.branch.isEmpty {
            OverviewPill(
              text: project.branch,
              systemImage: "arrow.triangle.branch",
              tint: .indigo,
              monospaced: true
            )
          }

          if project.isGit {
            let count = gitChanges.count
            Button(action: changes) {
              OverviewPill(
                text: count == 0 ? "Clean" : "\(count) changed",
                systemImage: count == 0 ? "checkmark.circle.fill" : "circle.fill",
                tint: count == 0 ? .green : .orange,
                monospaced: count > 0
              )
            }
            .buttonStyle(.plain)
            .help(count == 0 ? "Working tree is clean" : "Inspect \(count) changed files")
          }

          if !ports.isEmpty {
            OverviewPill(
              text: ports.count == 1
                ? ":\(String(ports[0].port))"
                : "\(ports.count) ports live",
              systemImage: "dot.radiowaves.left.and.right",
              tint: .green,
              monospaced: true
            )
          }

          if let activity = project.activity {
            HStack(spacing: 4) {
              Image(systemName: "clock")
                .font(.caption2)
              Text(activity, style: .relative)
                .font(.caption)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(Color.primary.opacity(0.045), in: Capsule())
            .help("Last activity: \(activity.formatted(date: .abbreviated, time: .shortened))")
          }
        }

        // Quick actions
        OverviewFlowLayout(spacing: 7, lineSpacing: 7) {
          if project.available {
            OverviewActionButton(
              title: "Editor",
              systemImage: "arrow.up.right.square",
              prominent: true
            ) { editor(project.root) }

            OverviewActionButton(
              title: "Files",
              systemImage: "folder"
            ) { browse(project.root) }

            OverviewActionButton(
              title: "Terminal",
              systemImage: "terminal"
            ) { openTerminal() }
          }

          if project.isGit {
            OverviewActionButton(
              title: "Changes",
              systemImage: "arrow.triangle.branch",
              badge: gitChanges.isEmpty ? nil : "\(gitChanges.count)",
              action: changes
            )
          }
        }
      }
    }
  }

  // MARK: - Latest Session Card

  private func latestSessionCard(_ session: ProjectSession) -> some View {
    OverviewCard {
      VStack(alignment: .leading, spacing: 9) {
        OverviewSectionHeader(
          title: "Latest Session",
          systemImage: "bubble.left.and.bubble.right"
        ) {
          if project.sessions.count > 1 {
            Button(action: sessions) {
              HStack(spacing: 3) {
                Text("All \(project.sessions.count)")
                Image(systemName: "chevron.right")
                  .font(.caption2.weight(.semibold))
              }
              .font(.caption.weight(.medium))
              .foregroundStyle(Color.accentColor)
            }
            .buttonStyle(.plain)
          }
        }

        Button(action: sessions) {
          HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
              Text(session.title.flatMap { $0.isEmpty ? nil : $0 } ?? session.source.rawValue)
                .font(.callout.weight(.medium))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

              OverviewFlowLayout(spacing: 6, lineSpacing: 4) {
                SourceBadge(source: session.source)
                if let date = session.activity {
                  HStack(spacing: 3) {
                    Image(systemName: "clock")
                      .font(.caption2)
                    Text(date, style: .relative)
                      .font(.caption)
                  }
                  .foregroundStyle(.secondary)
                }
                if let model = session.model, !model.isEmpty {
                  Text(model)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.05), in: Capsule())
                }
              }
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right")
              .font(.caption.weight(.semibold))
              .foregroundStyle(.tertiary)
          }
          .padding(9)
          .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
          .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
              .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
          )
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    }
  }

  // MARK: - Listening Ports Card

  private var portsCard: some View {
    OverviewCard {
      VStack(alignment: .leading, spacing: 9) {
        OverviewSectionHeader(
          title: "Listening Ports",
          systemImage: "network",
          count: ports.count,
          accentDot: .green
        )

        OverviewFlowLayout(spacing: 7, lineSpacing: 7) {
          ForEach(ports) { listener in
            PortChip(listener: listener, browse: browse)
          }
        }
      }
    }
  }

  // MARK: - Worktrees Card

  private var worktreesCard: some View {
    let availableCount = siblings.filter(\.available).count
    return OverviewCard {
      VStack(alignment: .leading, spacing: 8) {
        OverviewSectionHeader(
          title: "Worktrees",
          systemImage: "arrow.triangle.branch",
          count: availableCount
        )

        VStack(spacing: 4) {
          ForEach(siblings) { checkout in
            let isCurrent = checkout.root == project.root
            let count = Projects.changes(in: checkout).count
            Button { switchCheckout(checkout.root) } label: {
              HStack(spacing: 8) {
                Image(systemName: isCurrent ? "checkmark.circle.fill" : "arrow.triangle.branch")
                  .font(.caption)
                  .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)
                  .frame(width: 14)
                VStack(alignment: .leading, spacing: 1) {
                  Text(checkout.branch.isEmpty ? checkout.name : checkout.branch)
                    .font(.callout.weight(isCurrent ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                  Text((checkout.root.path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                }
                Spacer(minLength: 4)
                if count > 0 {
                  OverviewPill(text: "\(count)", tint: .orange, monospaced: true)
                }
              }
              .padding(.horizontal, 8)
              .padding(.vertical, 6)
              .background(
                isCurrent ? Color.accentColor.opacity(0.1) : Color.primary.opacity(0.03),
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
              )
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(checkout.root.path)
            .disabled(!checkout.available)
          }
        }
      }
    }
  }

  // MARK: - Git Card

  private var gitCard: some View {
    let parsed = ParsedGitDetail(detail: gitDetail, fallbackBranch: project.branch)
    return OverviewCard {
      VStack(alignment: .leading, spacing: 10) {
        OverviewSectionHeader(title: "Git", systemImage: "point.3.connected.trianglepath.dotted") {
          if !parsed.branch.isEmpty {
            OverviewPill(text: parsed.branch, systemImage: "arrow.triangle.branch", tint: .indigo, monospaced: true)
          }
        }

        if result == nil {
          HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text("Loading repository details…")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          .padding(.vertical, 4)
        } else {
          if let commit = parsed.commit {
            VStack(alignment: .leading, spacing: 5) {
              HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text(commit.hash)
                  .font(.system(.caption, design: .monospaced).weight(.semibold))
                  .foregroundStyle(Color.accentColor)
                  .padding(.horizontal, 6)
                  .padding(.vertical, 2)
                  .background(Color.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                Text(commit.subject)
                  .font(.callout.weight(.medium))
                  .foregroundStyle(.primary)
                  .lineLimit(2)
              }
              if let meta = commit.meta {
                Text(meta)
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
            }
            .padding(9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
              RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
            )
            .textSelection(.enabled)
          }

          if !parsed.remotes.isEmpty || !parsed.worktrees.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
              ForEach(parsed.remotes, id: \.self) { remote in
                OverviewKeyValueRow(label: remote.name, value: remote.url, monospaced: true)
              }
              ForEach(parsed.worktrees, id: \.self) { path in
                OverviewKeyValueRow(
                  label: "Worktree",
                  value: (path as NSString).abbreviatingWithTildeInPath,
                  monospaced: true,
                  tooltip: path
                )
              }
            }
            .textSelection(.enabled)
          }
        }
      }
    }
  }

  // MARK: - Working Tree Card

  private var workingTreeCard: some View {
    let allChanges = gitChanges
    let previewLimit = 8
    let displayed = showAllChanges ? allChanges : Array(allChanges.prefix(previewLimit))
    let counts = changeCounts(allChanges)

    return OverviewCard {
      VStack(alignment: .leading, spacing: 9) {
        OverviewSectionHeader(title: "Working Tree", systemImage: "doc.badge.gearshape") {
          HStack(spacing: 5) {
            ForEach(counts, id: \.badge) { item in
              Text("\(item.count) \(item.badge)")
                .font(.system(.caption2, design: .monospaced).weight(.semibold))
                .foregroundStyle(gitBadgeColor(item.badge))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(gitBadgeColor(item.badge).opacity(0.14), in: Capsule())
            }
            if !allChanges.isEmpty {
              Button("Inspect", action: changes)
                .font(.caption.weight(.medium))
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .padding(.leading, 4)
            }
          }
        }

        if allChanges.isEmpty {
          HStack(spacing: 7) {
            Image(systemName: "checkmark.circle.fill")
              .foregroundStyle(.green)
            Text("Working tree is clean")
              .font(.callout)
              .foregroundStyle(.secondary)
          }
          .padding(.vertical, 2)
        } else {
          VStack(spacing: 2) {
            ForEach(displayed) { change in
              let url = change.url(in: project)
              let parentDir = (change.path as NSString).deletingLastPathComponent
              Button { openChange(url) } label: {
                HStack(spacing: 8) {
                  OverviewGitBadge(badge: change.badge)
                  Text(url.lastPathComponent)
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                  if !parentDir.isEmpty {
                    Text(parentDir)
                      .font(.caption.monospaced())
                      .foregroundStyle(.secondary)
                      .lineLimit(1)
                      .truncationMode(.head)
                  }
                  Spacer(minLength: 4)
                  if change.isStaged && change.isUnstaged {
                    Text("Staged+")
                      .font(.caption2)
                      .foregroundStyle(.secondary)
                  } else if change.isStaged {
                    Text("Staged")
                      .font(.caption2)
                      .foregroundStyle(.green)
                  }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 5)
                .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
              }
              .buttonStyle(.plain)
              .help(change.path)
            }
          }

          if allChanges.count > previewLimit {
            HStack {
              Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                  showAllChanges.toggle()
                }
              } label: {
                HStack(spacing: 4) {
                  Image(systemName: showAllChanges ? "chevron.up" : "chevron.down")
                    .font(.caption2.weight(.semibold))
                  Text(showAllChanges ? "Show fewer" : "Show all \(allChanges.count) changed files")
                    .font(.caption.weight(.medium))
                }
                .foregroundStyle(Color.accentColor)
              }
              .buttonStyle(.plain)
              Spacer()
            }
            .padding(.top, 2)
          }
        }
      }
    }
  }

  private struct BadgeCount {
    let badge: String
    let count: Int
  }

  private func changeCounts(_ changes: [Projects.Change]) -> [BadgeCount] {
    let order = ["M", "A", "D", "R", "?"]
    let grouped = Dictionary(grouping: changes, by: \.badge)
    let ordered = order.compactMap { badge -> BadgeCount? in
      guard let items = grouped[badge], !items.isEmpty else { return nil }
      return BadgeCount(badge: badge, count: items.count)
    }
    let rest = grouped.keys.filter { !order.contains($0) }.sorted().compactMap { badge -> BadgeCount? in
      guard let items = grouped[badge], !items.isEmpty else { return nil }
      return BadgeCount(badge: badge, count: items.count)
    }
    return ordered + rest
  }

  // MARK: - Project Info & Manifests Card

  private var projectInfoCard: some View {
    let parsedFiles = ParsedProjectFiles(detail: projectFilesDetail)
    return OverviewCard {
      VStack(alignment: .leading, spacing: 11) {
        OverviewSectionHeader(title: "Project", systemImage: "info.circle")

        if !project.sources.isEmpty {
          OverviewFlowLayout(spacing: 6, lineSpacing: 6) {
            ForEach(project.sources, id: \.self) { source in
              SourceBadge(source: source)
            }
          }
        }

        if !parsedFiles.manifests.isEmpty {
          VStack(alignment: .leading, spacing: 6) {
            Text("Manifests")
              .font(.caption.weight(.medium))
              .foregroundStyle(.secondary)
            OverviewFlowLayout(spacing: 6, lineSpacing: 6) {
              ForEach(parsedFiles.manifests, id: \.self) { filename in
                let fileURL = project.root.appendingPathComponent(filename)
                Button { openFile(fileURL) } label: {
                  HStack(spacing: 5) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: fileURL.path))
                      .resizable()
                      .aspectRatio(contentMode: .fit)
                      .frame(width: 14, height: 14)
                    Text(filename)
                      .font(.caption.monospaced())
                      .foregroundStyle(.primary)
                      .lineLimit(1).truncationMode(.middle)
                  }
                  .padding(.horizontal, 8)
                  .padding(.vertical, 4)
                  .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                  .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                      .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                  )
                }
                .buttonStyle(.plain)
                .help("Preview \(filename)")
              }
            }
          }
        }

        VStack(alignment: .leading, spacing: 6) {
          if !project.aliases.isEmpty && (project.aliases.count > 1 || project.aliases.first != project.name) {
            OverviewKeyValueRow(label: "Names", value: project.aliases.joined(separator: ", "))
          }
          if let date = project.activity {
            OverviewKeyValueRow(
              label: "Activity",
              value: date.formatted(date: .abbreviated, time: .shortened)
            )
          }
          ForEach(parsedFiles.metadata, id: \.key) { item in
            OverviewKeyValueRow(label: item.key, value: item.value)
          }
          if !parsedFiles.dependencySummaries.isEmpty {
            OverviewKeyValueRow(
              label: "Packages",
              value: parsedFiles.dependencySummaries.joined(separator: " · ")
            )
          }
          if let errorText = projectFilesDetail?.text {
            Text(errorText)
              .font(.caption)
              .foregroundStyle(.orange)
          }
        }
        .textSelection(.enabled)
      }
    }
  }
}

// MARK: - Collapsible Detail Cards

private struct CollapsibleDetailCard: View {
  let section: ProjectDetail
  @State private var expanded = false

  private var iconName: String {
    let lower = section.title.lowercased()
    if lower.contains("diff") { return "doc.text.magnifyingglass" }
    if lower.contains("readme") { return "book" }
    if lower.contains("script") { return "terminal" }
    if lower.contains("dependenc") { return "shippingbox" }
    return "doc.plaintext"
  }

  private var isDiff: Bool {
    section.title.lowercased().contains("diff")
  }

  private var countHint: String? {
    if !section.rows.isEmpty { return "\(section.rows.count)" }
    if let text = section.text {
      let lines = text.split(separator: "\n", omittingEmptySubsequences: false).count
      return "\(lines) lines"
    }
    return nil
  }

  var body: some View {
    OverviewCard {
      VStack(alignment: .leading, spacing: 0) {
        Button {
          withAnimation(.easeInOut(duration: 0.16)) {
            expanded.toggle()
          }
        } label: {
          HStack(spacing: 7) {
            Image(systemName: iconName)
              .font(.caption.weight(.semibold))
              .foregroundStyle(.secondary)
              .frame(width: 14)
            Text(section.title)
              .font(.callout.weight(.semibold))
              .foregroundStyle(.primary)
            Spacer(minLength: 4)
            if let countHint {
              Text(countHint)
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(0.06), in: Capsule())
            }
            Image(systemName: "chevron.right")
              .font(.caption2.weight(.semibold))
              .foregroundStyle(.tertiary)
              .rotationEffect(.degrees(expanded ? 90 : 0))
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

        if expanded {
          Divider()
            .padding(.vertical, 9)

          VStack(alignment: .leading, spacing: 6) {
            if !section.rows.isEmpty {
              ForEach(Array(section.rows.enumerated()), id: \.offset) { _, row in
                if row.contains("\n") {
                  let parts = row.split(separator: "\n", maxSplits: 1).map(String.init)
                  VStack(alignment: .leading, spacing: 3) {
                    Text(parts[0])
                      .font(.callout.weight(.medium))
                    if parts.count > 1 {
                      Text(verbatim: parts[1])
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }
                  }
                } else if let range = row.range(of: "  ") {
                  let key = String(row[..<range.lowerBound])
                  let value = String(row[range.upperBound...]).trimmingCharacters(in: .whitespaces)
                  HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(key)
                      .font(.callout)
                      .lineLimit(1)
                      .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text(value)
                      .font(.system(.caption, design: .monospaced))
                      .foregroundStyle(.secondary)
                      .lineLimit(1)
                  }
                } else {
                  Text(row)
                    .font(.callout)
                }
              }
            }

            if let text = section.text {
              if isDiff {
                DiffBlockView(text: text)
              } else {
                ScrollView(.horizontal, showsIndicators: true) {
                  Text(verbatim: text)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.primary.opacity(0.9))
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(9)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
              }
            }
          }
          .textSelection(.enabled)
        }
      }
    }
  }
}

private struct DiffBlockView: View {
  let text: String

  private var lines: [String] {
    text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
  }

  var body: some View {
    ScrollView(.horizontal, showsIndicators: true) {
      LazyVStack(alignment: .leading, spacing: 1) {
        ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
          Text(verbatim: line.isEmpty ? " " : line)
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(foreground(for: line))
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(background(for: line))
        }
      }
      .padding(.vertical, 6)
    }
    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
  }

  private func foreground(for line: String) -> Color {
    if line.hasPrefix("+") && !line.hasPrefix("+++") { return .green }
    if line.hasPrefix("-") && !line.hasPrefix("---") { return .red }
    if line.hasPrefix("@@") { return .cyan }
    if line.hasPrefix("diff ") || line.hasPrefix("index ") || line.hasPrefix("+++") || line.hasPrefix("---") {
      return .secondary
    }
    return .primary.opacity(0.88)
  }

  private func background(for line: String) -> Color {
    if line.hasPrefix("+") && !line.hasPrefix("+++") { return .green.opacity(0.10) }
    if line.hasPrefix("-") && !line.hasPrefix("---") { return .red.opacity(0.10) }
    if line.hasPrefix("@@") { return .cyan.opacity(0.08) }
    return .clear
  }
}

// MARK: - Sessions View

struct ProjectSessionsView: View {
  let project: Project
  let browse: (URL) -> Void
  let resume: ([String], URL) -> Void

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 10) {
        HStack {
          Text("\(project.sessions.count) \(project.sessions.count == 1 ? "Session" : "Sessions")")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
          Spacer()
        }
        .padding(.horizontal, 2)

        ForEach(project.sessions) { session in
          OverviewCard {
            VStack(alignment: .leading, spacing: 8) {
              HStack(alignment: .center, spacing: 6) {
                SourceBadge(source: session.source)
                if session.archived {
                  OverviewPill(text: "Archived", tint: .secondary)
                }
                Spacer(minLength: 4)
                if let activity = session.activity {
                  Text(activity.formatted(date: .abbreviated, time: .shortened))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
              }

              Text(session.title.flatMap { $0.isEmpty ? nil : $0 } ?? "Untitled Session")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.primary)
                .textSelection(.enabled)

              if (session.model?.isEmpty == false) || (session.branch?.isEmpty == false) {
                OverviewFlowLayout(spacing: 6, lineSpacing: 4) {
                  if let branch = session.branch, !branch.isEmpty {
                    OverviewPill(text: branch, systemImage: "arrow.triangle.branch", tint: .indigo, monospaced: true)
                  }
                  if let model = session.model, !model.isEmpty {
                    OverviewPill(text: model, systemImage: "cpu", tint: .secondary, monospaced: true)
                  }
                }
              }

              HStack(spacing: 7) {
                OverviewActionButton(title: "Open Checkout", systemImage: "folder") {
                  browse(checkout(for: session))
                }
                if let arguments = resumeArguments(session) {
                  OverviewActionButton(title: "Resume in Terminal", systemImage: "terminal", prominent: true) {
                    resume(arguments, checkout(for: session))
                  }
                }
              }
              .padding(.top, 2)
            }
          }
          .contextMenu {
            Button("Copy Session ID") {
              NSPasteboard.general.clearContents()
              NSPasteboard.general.setString(session.identifier, forType: .string)
            }
          }
        }
      }
      .padding(14)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .accessibilityIdentifier("project-sessions")
  }

  private func checkout(for session: ProjectSession) -> URL {
    let folder = session.directory
    guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return project.root }
    return Projects.repository(containing: folder) ?? folder
  }

  private func resumeArguments(_ session: ProjectSession) -> [String]? {
    guard !session.archived, !session.identifier.isEmpty, session.identifier.first != "-",
      !session.identifier.contains(where: { $0.isWhitespace || $0.isNewline }) else { return nil }
    switch session.source {
    case .claude: return ["claude", "--resume", session.identifier]
    case .codex: return ["codex", "resume", session.identifier]
    case .openCode: return ["opencode", "--session", session.identifier]
    case .copilot: return ["copilot", "--resume=" + session.identifier]
    case .gemini: return ["gemini", "--resume", session.identifier]
    default: return nil
    }
  }
}

// MARK: - Reusable Overview Components

private struct OverviewCard<Content: View>: View {
  @ViewBuilder let content: Content

  var body: some View {
    content
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(
        Color(nsColor: .textBackgroundColor).opacity(0.45),
        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 10, style: .continuous)
          .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
      )
  }
}

private struct OverviewSectionHeader<Trailing: View>: View {
  let title: String
  let systemImage: String
  var count: Int? = nil
  var accentDot: Color? = nil
  @ViewBuilder var trailing: Trailing

  init(
    title: String,
    systemImage: String,
    count: Int? = nil,
    accentDot: Color? = nil,
    @ViewBuilder trailing: () -> Trailing = { EmptyView() }
  ) {
    self.title = title
    self.systemImage = systemImage
    self.count = count
    self.accentDot = accentDot
    self.trailing = trailing()
  }

  var body: some View {
    HStack(spacing: 6) {
      if let accentDot {
        Circle()
          .fill(accentDot)
          .frame(width: 6, height: 6)
      } else {
        Image(systemName: systemImage)
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
      }
      Text(title)
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .textCase(.uppercase)
        .accessibilityAddTraits(.isHeader)
      if let count {
        Text("\(count)")
          .font(.caption2.monospacedDigit().weight(.semibold))
          .foregroundStyle(.secondary)
          .padding(.horizontal, 5)
          .padding(.vertical, 1)
          .background(Color.primary.opacity(0.07), in: Capsule())
      }
      Spacer(minLength: 4)
      trailing
    }
  }
}

private struct OverviewPill: View {
  let text: String
  var systemImage: String? = nil
  let tint: Color
  var monospaced: Bool = false

  var body: some View {
    HStack(spacing: 4) {
      if let systemImage {
        Image(systemName: systemImage)
          .font(.system(size: 9, weight: .semibold))
      }
      Text(text)
        .font(monospaced ? .system(.caption, design: .monospaced).weight(.medium) : .caption.weight(.medium))
        .lineLimit(1)
    }
    .foregroundStyle(tint)
    .padding(.horizontal, 7)
    .padding(.vertical, 3)
    .background(tint.opacity(0.13), in: Capsule())
  }
}

private struct OverviewActionButton: View {
  let title: String
  let systemImage: String
  var badge: String? = nil
  var prominent: Bool = false
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(spacing: 5) {
        Image(systemName: systemImage)
          .font(.caption.weight(.medium))
        Text(title)
          .font(.callout.weight(.medium))
        if let badge {
          Text(badge)
            .font(.caption2.monospacedDigit().weight(.semibold))
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Color.primary.opacity(0.12), in: Capsule())
        }
      }
      .foregroundStyle(prominent ? Color.accentColor : Color.primary)
      .padding(.horizontal, 10)
      .padding(.vertical, 5)
      .background(
        prominent ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.055),
        in: RoundedRectangle(cornerRadius: 7, style: .continuous)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 7, style: .continuous)
          .strokeBorder(
            prominent ? Color.accentColor.opacity(0.28) : Color.primary.opacity(0.09),
            lineWidth: 0.75
          )
      )
    }
    .buttonStyle(.plain)
  }
}

private struct PortChip: View {
  let listener: Projects.ProjectPort
  let browse: (URL) -> Void

  var body: some View {
    let portText = String(listener.port)
    HStack(spacing: 6) {
      Link(destination: URL(string: "http://localhost:\(portText)")!) {
        HStack(spacing: 5) {
          Circle()
            .fill(Color.green)
            .frame(width: 6, height: 6)
          Text(":\(portText)")
            .font(.system(.callout, design: .monospaced).weight(.semibold))
            .foregroundStyle(.primary)
          if !listener.name.isEmpty {
            Text(listener.name)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
        }
      }
      .buttonStyle(.plain)
      .help("Open http://localhost:\(portText) (\(listener.name))")

      Button { browse(listener.directory) } label: {
        Image(systemName: "folder")
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
      .buttonStyle(.plain)
      .help("Browse \(listener.directory.path)")
    }
    .padding(.horizontal, 9)
    .padding(.vertical, 5)
    .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    .overlay(
      RoundedRectangle(cornerRadius: 7, style: .continuous)
        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
    )
  }
}

private struct SourceBadge: View {
  let source: ProjectSource

  private var tint: Color {
    switch source {
    case .t3: .indigo
    case .claude: .orange
    case .codex: .green
    case .openCode: .teal
    case .copilot: .purple
    case .gemini: .blue
    case .vsCode, .vsCodeInsiders, .vsCodium: .cyan
    case .cursor, .windsurf: .mint
    case .git: .secondary
    case .folder: .secondary
    }
  }

  private var icon: String {
    switch source {
    case .git: "arrow.triangle.branch"
    case .folder: "folder"
    case .vsCode, .vsCodeInsiders, .vsCodium, .cursor, .windsurf: "chevron.left.forwardslash.chevron.right"
    default: "sparkles"
    }
  }

  var body: some View {
    OverviewPill(text: source.rawValue, systemImage: icon, tint: tint)
  }
}

private struct OverviewKeyValueRow: View {
  let label: String
  let value: String
  var monospaced: Bool = false
  var tooltip: String? = nil

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Text(label)
        .font(.caption.weight(.medium))
        .foregroundStyle(.secondary)
        .frame(width: 74, alignment: .leading)
      Text(value)
        .font(monospaced ? .system(.caption, design: .monospaced) : .callout)
        .foregroundStyle(.primary)
        .lineLimit(2)
        .truncationMode(.middle)
        .help(tooltip ?? value)
      Spacer(minLength: 0)
    }
  }
}

private struct OverviewGitBadge: View {
  let badge: String

  var body: some View {
    let color = gitBadgeColor(badge)
    Text(badge)
      .font(.system(.caption2, design: .monospaced).weight(.bold))
      .foregroundStyle(color)
      .frame(width: 18, height: 18)
      .background(color.opacity(0.16), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
  }
}

private func gitBadgeColor(_ badge: String) -> Color {
  switch badge {
  case "A": .green
  case "D": .red
  case "?": .blue
  case "R": .purple
  default: .orange
  }
}

// MARK: - Detail Parsers

private struct ParsedGitDetail {
  struct Commit {
    let hash: String
    let subject: String
    let meta: String?
  }

  struct Remote: Hashable {
    let name: String
    let url: String
  }

  let branch: String
  let commit: Commit?
  let remotes: [Remote]
  let worktrees: [String]

  init(detail: ProjectDetail?, fallbackBranch: String) {
    guard let rows = detail?.rows, !rows.isEmpty else {
      self.branch = fallbackBranch
      self.commit = nil
      self.remotes = []
      self.worktrees = []
      return
    }

    self.branch = rows.first.flatMap { $0.isEmpty ? nil : $0 } ?? fallbackBranch
    var parsedCommit: Commit?
    var parsedRemotes: [Remote] = []
    var seenRemotes = Set<String>()
    var parsedWorktrees: [String] = []

    for row in rows.dropFirst() {
      if row.hasPrefix("Worktree  ") {
        parsedWorktrees.append(String(row.dropFirst("Worktree  ".count)))
      } else if row.contains("\n") && parsedCommit == nil {
        let lines = row.split(separator: "\n", maxSplits: 1).map(String.init)
        let firstLine = lines[0]
        if let space = firstLine.firstIndex(of: " ") {
          let hash = String(firstLine[..<space])
          let subject = String(firstLine[firstLine.index(after: space)...])
          parsedCommit = Commit(hash: hash, subject: subject, meta: lines.count > 1 ? lines[1] : nil)
        } else {
          parsedCommit = Commit(hash: firstLine, subject: "", meta: lines.count > 1 ? lines[1] : nil)
        }
      } else if let range = row.range(of: "  ") {
        let name = String(row[..<range.lowerBound])
        let rest = String(row[range.upperBound...])
        let url = rest.split(separator: " ").first.map(String.init) ?? rest
        let key = name + "|" + url
        if seenRemotes.insert(key).inserted {
          parsedRemotes.append(Remote(name: name, url: url))
        }
      }
    }

    self.commit = parsedCommit
    self.remotes = parsedRemotes
    self.worktrees = parsedWorktrees
  }
}

private struct ParsedProjectFiles {
  struct MetadataItem {
    let key: String
    let value: String
  }

  let manifests: [String]
  let metadata: [MetadataItem]
  let dependencySummaries: [String]

  init(detail: ProjectDetail?) {
    guard let rows = detail?.rows else {
      self.manifests = []
      self.metadata = []
      self.dependencySummaries = []
      return
    }
    var manifests: [String] = []
    var metadata: [MetadataItem] = []
    var deps: [String] = []
    for row in rows {
      if let range = row.range(of: "  ") {
        let key = String(row[..<range.lowerBound])
        let value = String(row[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        metadata.append(MetadataItem(key: key, value: value))
      } else if row.contains(" dependencies") {
        deps.append(row)
      } else {
        manifests.append(row)
      }
    }
    self.manifests = manifests
    self.metadata = metadata
    self.dependencySummaries = deps
  }
}

// MARK: - Flow Layout

private struct OverviewFlowLayout: Layout {
  var spacing: CGFloat = 6
  var lineSpacing: CGFloat = 6

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let maxWidth = proposal.width ?? .infinity
    var x: CGFloat = 0
    var y: CGFloat = 0
    var lineHeight: CGFloat = 0
    var totalWidth: CGFloat = 0

    for subview in subviews {
      let size = subview.sizeThatFits(.unspecified)
      if x > 0 && x + size.width > maxWidth {
        x = 0
        y += lineHeight + lineSpacing
        lineHeight = 0
      }
      totalWidth = max(totalWidth, x + size.width)
      x += size.width + spacing
      lineHeight = max(lineHeight, size.height)
    }

    return CGSize(width: min(maxWidth, totalWidth), height: y + lineHeight)
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    var x = bounds.minX
    var y = bounds.minY
    var lineHeight: CGFloat = 0

    for subview in subviews {
      let size = subview.sizeThatFits(.unspecified)
      if x > bounds.minX && x + size.width > bounds.maxX {
        x = bounds.minX
        y += lineHeight + lineSpacing
        lineHeight = 0
      }
      subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
      x += size.width + spacing
      lineHeight = max(lineHeight, size.height)
    }
  }
}
