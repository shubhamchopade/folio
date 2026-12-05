import FolioCore
import SwiftUI

struct ProjectWorkspace: View {
  @Binding var showPreview: Bool
  let showHidden: Bool
  let browse: (URL) -> Void

  private enum Scope: String, CaseIterable, Identifiable {
    case checkouts = "Projects", filenames = "Filenames", contents = "Contents", port = "Port"
    var id: Self { self }

    var prompt: String {
      switch self {
      case .checkouts: "Filter by name, path, branch or source"
      case .filenames: "Search filenames"
      case .contents: "Search file contents"
      case .port: "Find a listening port"
      }
    }
  }

  private enum Report: Hashable {
    case changes, diskUsage, allDiskUsage

    var title: String {
      switch self {
      case .changes: "Git Changes"
      case .diskUsage, .allDiskUsage: "Disk Usage"
      }
    }
  }

  private struct FolderRequest: Equatable {
    let url: URL
    let hidden: Bool
    let revision: Int
  }

  private struct SearchRequest: Equatable {
    let scope: Scope
    let query: String
    let ignored: Bool
    let revision: Int
  }

  private enum SearchResult {
    case files([URL], capped: Bool)
    case listeners([Projects.Listener])
    case failed(String)
  }

  @AppStorage("projectDirectory") private var directory = ""
  @AppStorage("projectEditor") private var editor = ""
  @State private var projects: [Project] = []
  @State private var selected: URL?
  @State private var folder: URL?
  @State private var file: URL?
  @State private var scope = Scope.checkouts
  @State private var query = ""
  @State private var includeIgnored = false
  @FocusState private var searchFocused: Bool
  @State private var revision = 0
  @State private var discovering = true
  @State private var discoveryIssues: [String] = []
  @State private var showingDiscoveryIssues = false
  @State private var sourceFilter: ProjectSource?
  @State private var showSessions = false
  @State private var loadedFolder: Result<[Entry], Error>?
  @State private var expandedFolders: Set<URL> = []
  @State private var folderChildren: [URL: [Entry]] = [:]
  @State private var loadingFolders: Set<URL> = []
  @State private var request: SearchRequest?
  @State private var searchResult: SearchResult?
  @State private var report: Report?
  @State private var showChangedOnly = false
  @State private var problem: String?

  private var project: Project? { projects.first { $0.root == selected } }
  private var projectChanges: [Projects.Change] {
    project.map { Projects.changes(in: $0) } ?? []
  }
  private var changeByPath: [String: Projects.Change] {
    guard let project else { return [:] }
    return Dictionary(
      projectChanges.map { ($0.url(in: project).standardizedFileURL.path, $0) },
      uniquingKeysWith: { first, _ in first })
  }
  private var currentFolder: URL? {
    guard let project, project.available else { return nil }
    return folder ?? project.root
  }

  private var visibleProjects: [Project] {
    guard let sourceFilter else { return projects }
    return projects.filter { $0.sources.contains(sourceFilter) }
  }
  private var folderRequest: FolderRequest? {
    currentFolder.map { FolderRequest(url: $0, hidden: showHidden, revision: revision) }
  }
  private var matchingProjects: [Project] {
    guard scope == .checkouts, !query.isEmpty else { return visibleProjects }
    return visibleProjects.filter { project in
      let terms = [project.name, project.root.path, project.branch] + project.aliases
        + project.sources.map(\.rawValue)
      return terms.contains { $0.localizedCaseInsensitiveContains(query) }
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider()
      if projects.isEmpty && !discovering {
        ContentUnavailableView {
          Label("No Projects Found", systemImage: "folder")
        } description: {
          Text("Folio checks local developer apps and common projects folders. Choose a folder to add another location.")
        } actions: {
          Button("Choose Folder…", action: chooseDirectory)
        }
      } else {
        HSplitView {
          checkouts.frame(minWidth: 184, idealWidth: 204, maxWidth: 264)
            .layoutPriority(-1)
          workArea
        }.accessibilityIdentifier("project-workspace")
      }
    }
    .task(id: revision) { await discover() }
    .task(id: folderRequest) { await loadFolder(folderRequest) }
    .task(id: request) { await search(request) }
    .onChange(of: scope) {
      query = ""
      selectFile(nil)
      clearSearch()
    }
    .onChange(of: query) {
      clearSearch()
      if scope == .checkouts && !matchingProjects.contains(where: { $0.root == selected }) {
        selectCheckout(matchingProjects.first?.root)
      }
    }
    .onChange(of: sourceFilter) {
      if !matchingProjects.contains(where: { $0.root == selected }) {
        selectCheckout(matchingProjects.first?.root)
      }
      if request != nil && scope != .port {
        clearSearch()
        submitSearch()
      }
    }
    .onChange(of: includeIgnored) { if request != nil { submitSearch() } }
    .background {
      WindowKeys { event in
        guard event.modifierFlags.intersection([.command, .option, .shift, .control]) == .command,
          event.charactersIgnoringModifiers?.lowercased() == "f" else { return false }
        searchFocused = true
        return true
      }.frame(width: 0, height: 0)
    }
    .alert("Project Action Failed", isPresented: Binding(
      get: { problem != nil }, set: { if !$0 { problem = nil } }
    )) { Button("OK") { problem = nil } } message: { Text(problem ?? "") }
  }

  private var header: some View {
    HStack(spacing: 10) {
      VStack(alignment: .leading, spacing: 4) {
        Text("Developer Projects").font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
        if !directory.isEmpty {
          Text((directory as NSString).abbreviatingWithTildeInPath)
            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
            .help(directory)
        }
      }
      Spacer(minLength: 0)
      if discovering { ProgressView().controlSize(.small).accessibilityLabel("Finding projects") }
      if !discoveryIssues.isEmpty {
        Button { showingDiscoveryIssues.toggle() } label: {
          Label("Discovery Issues", systemImage: "exclamationmark.triangle")
            .labelStyle(.iconOnly)
        }.help("Some project records couldn’t be loaded")
          .popover(isPresented: $showingDiscoveryIssues) {
            VStack(alignment: .leading, spacing: 8) {
              Text("Discovery Issues").font(.headline)
              ForEach(discoveryIssues, id: \.self) { Text($0).font(.callout) }
            }.padding(14).frame(maxWidth: 320)
          }
      }
      Menu {
        Button(directory.isEmpty ? "Choose Projects Folder…" : "Change Projects Folder…", action: chooseDirectory)
        if !directory.isEmpty {
          Button("Remove Projects Folder") {
            directory = ""
            revision += 1
          }
        }
      } label: {
        Label("Projects Folder", systemImage: "folder").labelStyle(.iconOnly)
      }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("Manage the folder Folio scans")
      Button { revision += 1 } label: {
        Label("Refresh Projects", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
      }.help("Refresh discovered projects and files")
    }.padding(.horizontal, 16).padding(.vertical, 12)
  }

  private var checkouts: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack {
        Text("Projects").font(.headline).accessibilityAddTraits(.isHeader)
        Spacer(minLength: 4)
        Text(matchingProjects.count.formatted())
          .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        let sources = ProjectSource.allCases.filter { source in
          projects.contains { $0.sources.contains(source) } || source == sourceFilter
        }
        Menu {
          Picker("Source", selection: $sourceFilter) {
            Text("All Sources").tag(nil as ProjectSource?)
            ForEach(sources, id: \.self) { source in
              Text(source.rawValue).tag(Optional(source))
            }
          }.pickerStyle(.inline)
        } label: {
          Label("Filter by Source", systemImage: sourceFilter == nil
            ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
            .labelStyle(.iconOnly)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
          .help(sourceFilter.map { "Source: " + $0.rawValue } ?? "Filter by source")
      }.padding(.horizontal, 12).frame(height: 38)
      Divider()
      List(matchingProjects, selection: Binding(get: { selected }, set: { selectCheckout($0) })) { checkout in
        HStack(alignment: .top, spacing: 8) {
          Image(systemName: checkout.isGit ? "arrow.triangle.branch" : "folder")
            .frame(width: 14).accessibilityHidden(true).padding(.top, 2)
          VStack(alignment: .leading, spacing: 3) {
            Text(checkout.name).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
            let sources = checkout.sources.filter { $0 != .git && $0 != .folder }
            if !sources.isEmpty {
              Text(sources.map(\.rawValue).joined(separator: ", ")).lineLimit(1).font(.caption)
            }
            if !checkout.branch.isEmpty {
              Text(checkout.branch).lineLimit(1).font(.caption)
            }
            HStack(spacing: 4) {
              if !checkout.available {
                Text("Folder unavailable")
              } else if checkout.isGit {
                let count = checkout.status.split(separator: "\n").count
                Text(count == 0 ? "Clean" : "\(count) changed")
              } else if sources.isEmpty {
                Text("Local folder")
              }
              if let date = checkout.activity {
                Text(date, style: .relative).lineLimit(1)
              }
            }.font(.caption2).foregroundStyle(.secondary)
          }
          Spacer(minLength: 0)
        }
        .padding(.vertical, 4)
        .tag(checkout.root)
        .help(checkout.root.path)
      }
      .listStyle(.plain)
      .accessibilityIdentifier("project-checkouts")
      .overlay {
        if matchingProjects.isEmpty && !discovering {
          Text("No matching projects")
            .font(.callout).foregroundStyle(.secondary).padding(12)
        }
      }
    }.background(Color(nsColor: .controlBackgroundColor))
  }

  private var workArea: some View {
    VStack(spacing: 0) {
      searchBar
      Divider()
      HSplitView {
        filesPane.frame(minWidth: 224, idealWidth: 356, maxWidth: .infinity, maxHeight: .infinity)
        if showPreview {
          inspector.frame(minWidth: 260, idealWidth: 326, maxWidth: .infinity)
            .layoutPriority(-1)
        }
      }.frame(maxHeight: .infinity)
    }.frame(minWidth: showPreview ? 485 : 224, maxWidth: .infinity, maxHeight: .infinity)
  }

  private var searchBar: some View {
    HStack(spacing: 8) {
      Picker("Search by", selection: $scope) {
        ForEach(Scope.allCases) { Text($0.rawValue).tag($0) }
      }.labelsHidden().fixedSize()
      HStack(spacing: 6) {
        Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
        TextField(scope.prompt, text: $query)
          .textFieldStyle(.plain)
          .focused($searchFocused)
          .accessibilityLabel(scope.prompt)
          .onSubmit(submitSearch)
        if !query.isEmpty {
          Button { query = ""; searchFocused = true } label: {
            Label("Clear Search", systemImage: "xmark.circle.fill").labelStyle(.iconOnly)
          }.buttonStyle(.borderless).foregroundStyle(.secondary)
        }
      }
      .padding(.horizontal, 8).frame(height: 24)
      .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 5))
      if scope != .checkouts {
        Button(action: submitSearch) {
          Label(scope == .port ? "Find Port" : "Search Files", systemImage: "arrow.right.circle")
            .labelStyle(.iconOnly)
        }.buttonStyle(.borderless).disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          .help("Run search")
      }
      if scope == .filenames || scope == .contents {
        Menu {
          Toggle("Include Ignored Files", isOn: $includeIgnored)
        } label: {
          Label("Search Options", systemImage: includeIgnored
            ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
            .labelStyle(.iconOnly)
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
      }
    }
    .padding(.horizontal, 12).frame(height: 38)
  }

  private var filesPane: some View {
    VStack(spacing: 0) {
      if scope == .checkouts, let project, let currentFolder {
        HStack(spacing: 8) {
          if !showChangedOnly && currentFolder != project.root {
            Button { enterFolder(currentFolder.deletingLastPathComponent()) } label: {
              Label("Parent Folder", systemImage: "arrow.up").labelStyle(.iconOnly)
            }.buttonStyle(.borderless).help("Go to the parent folder")
          }
          Text(showChangedOnly ? "Git Changes" : currentFolder.lastPathComponent)
            .font(.headline).lineLimit(1)
            .truncationMode(.middle).help(currentFolder.path).accessibilityAddTraits(.isHeader)
          Spacer(minLength: 0)
          if !projectChanges.isEmpty {
            Button {
              showChangedOnly.toggle()
              if showChangedOnly, let first = projectChanges.first {
                file = first.url(in: project)
                report = .changes
                showPreview = true
              }
            } label: {
              HStack(spacing: 4) {
                Image(systemName: "plusminus.circle")
                Text("\(projectChanges.count)")
                  .font(.caption.monospacedDigit().weight(.semibold))
              }
              .padding(.horizontal, 7)
              .padding(.vertical, 3)
              .background(
                showChangedOnly ? Color.accentColor.opacity(0.22) : Color.secondary.opacity(0.14),
                in: Capsule())
              .foregroundStyle(showChangedOnly ? Color.accentColor : .primary)
            }
            .buttonStyle(.plain)
            .help(showChangedOnly ? "Show folder files" : "Show all \(projectChanges.count) changed files")
          }
          Button { browse(currentFolder) } label: {
            Label("Browse in Files", systemImage: "folder").labelStyle(.iconOnly)
          }.buttonStyle(.borderless).help("Browse this folder in Files")
          checkoutActions(project)
        }.padding(.horizontal, 12).frame(height: 38)
        Divider()
        Group {
          if showChangedOnly {
            changedFilesList(project)
          } else {
            switch loadedFolder {
            case .none:
              loading("Loading files")
            case .failure(let error):
              ContentUnavailableView("Couldn’t Read Folder", systemImage: "exclamationmark.circle",
                description: Text(error.localizedDescription))
            case .success(let rows):
              if rows.isEmpty {
                ContentUnavailableView("Empty Folder", systemImage: "folder")
              } else {
                fileTree(rows)
              }
            }
          }
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if scope == .checkouts {
        if let project {
          HStack {
            Text(project.name).font(.headline).lineLimit(1).help(project.root.path)
            Spacer()
            checkoutActions(project)
          }.padding(.horizontal, 12).frame(height: 38)
          Divider()
          ContentUnavailableView("Folder Unavailable", systemImage: "folder.badge.questionmark",
            description: Text((project.root.path as NSString).abbreviatingWithTildeInPath))
        } else if discovering {
          loading("Finding projects")
        } else {
          ContentUnavailableView("Select a Project", systemImage: "folder")
        }
      } else {
        resultsPane
      }
    }
  }

  private func checkoutActions(_ project: Project) -> some View {
    Menu {
      Button("Project Overview") {
        selectFile(nil)
        report = nil
        showSessions = false
        showPreview = true
      }
      if project.available {
        Button("Open in Editor") { launch(project.root, inEditor: true) }
          .keyboardShortcut(.return, modifiers: .command)
        Button("Open in Terminal") { launch(project.root, inEditor: false) }
        Divider()
        Button("Project Disk Usage") { show(.diskUsage) }
        Button("Compare Project Sizes") { show(.allDiskUsage) }
        Divider()
      }
      Button("Copy Project Path") { copy(project.root.path) }
      if project.available {
        Button("Choose Different Editor…") {
          editor = ""
          launch(project.root, inEditor: true)
        }
      }
    } label: {
      Label("Project Actions", systemImage: "ellipsis.circle").labelStyle(.iconOnly)
    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
  }

  @ViewBuilder private var resultsPane: some View {
    switch searchResult {
    case .none:
      if request != nil {
        loading(scope == .port ? "Finding listeners" : "Searching files")
      } else {
        ContentUnavailableView(
          scope == .port ? "Search by Port" : scope.prompt,
          systemImage: scope == .port ? "network" : "magnifyingglass")
      }
    case .failed(let message):
      ContentUnavailableView("Search Failed", systemImage: "exclamationmark.circle",
        description: Text(message))
    case .listeners(let listeners):
      if listeners.isEmpty {
        ContentUnavailableView("No Listeners Found", systemImage: "network")
      } else {
        List(listeners) { listener in
          VStack(alignment: .leading, spacing: 4) {
            Text("\(listener.name) · PID \(listener.pid)").font(.headline)
            if let folder = listener.directory {
              Button { browse(folder) } label: {
                Text(folder.path).lineLimit(1).truncationMode(.head)
              }.buttonStyle(.link).help(folder.path)
            }
          }.padding(.vertical, 4)
        }.listStyle(.plain)
      }
    case .files(let urls, let capped):
      if urls.isEmpty {
        ContentUnavailableView.search(text: request?.query ?? query)
      } else {
        HStack {
          Text(capped ? "First \(urls.count) results" : "\(urls.count) results")
            .font(.caption).foregroundStyle(.secondary)
          Spacer()
        }.padding(.horizontal, 12).frame(height: 30)
        Divider()
        fileList(urls, folders: [], showPath: true)
      }
    }
  }

  private func gitBadge(_ change: Projects.Change) -> some View {
    let color: Color = switch change.badge {
    case "A": .green
    case "D": .red
    case "?": .blue
    case "R": .purple
    default: .orange
    }
    return Text(change.badge)
      .font(.system(.caption2, design: .monospaced).weight(.bold))
      .foregroundStyle(color)
      .frame(width: 18, height: 18)
      .background(color.opacity(0.16), in: RoundedRectangle(cornerRadius: 4))
  }

  private func changedFilesList(_ project: Project) -> some View {
    let changes = projectChanges
    return Group {
      if changes.isEmpty {
        ContentUnavailableView("Working Tree Clean", systemImage: "checkmark.circle")
      } else {
        List(changes, selection: Binding(
          get: { file },
          set: { next in
            file = next
            if next != nil {
              report = .changes
              showPreview = true
            }
          }
        )) { change in
          let url = change.url(in: project)
          HStack(spacing: 8) {
            gitBadge(change)
            VStack(alignment: .leading, spacing: 2) {
              Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
              Text(change.path)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.head)
            }
            Spacer(minLength: 0)
            if change.isStaged && change.isUnstaged {
              Text("Staged + Unstaged")
                .font(.caption2)
                .foregroundStyle(.secondary)
            } else if change.isStaged {
              Text("Staged")
                .font(.caption2)
                .foregroundStyle(.green)
            } else if change.isUntracked {
              Text("Untracked")
                .font(.caption2)
                .foregroundStyle(.blue)
            }
          }
          .padding(.vertical, 3)
          .tag(url)
          .help(url.path)
        }
        .listStyle(.plain)
        .accessibilityIdentifier("project-changes")
      }
    }
  }

  private struct TreeRow: Identifiable {
    let url: URL
    let entry: Entry
    let depth: Int
    var id: URL { url }
  }

  private func normalizedURL(for entry: Entry) -> URL {
    entry.url.deletingLastPathComponent()
      .appendingPathComponent(entry.url.lastPathComponent, isDirectory: entry.folder)
  }

  private func flattenedTree(_ entries: [Entry], depth: Int = 0) -> [TreeRow] {
    var result: [TreeRow] = []
    for entry in entries {
      let url = normalizedURL(for: entry)
      let key = url.standardizedFileURL
      result.append(TreeRow(url: url, entry: entry, depth: depth))
      if entry.folder && expandedFolders.contains(key), let children = folderChildren[key] {
        result.append(contentsOf: flattenedTree(children, depth: depth + 1))
      }
    }
    return result
  }

  private func toggleFolder(_ url: URL) {
    let key = url.standardizedFileURL
    if expandedFolders.contains(key) {
      expandedFolders.remove(key)
    } else {
      expandedFolders.insert(key)
      loadSubfolder(url)
    }
  }

  private func loadSubfolder(_ url: URL) {
    let key = url.standardizedFileURL
    let includeHidden = showHidden
    loadingFolders.insert(key)
    Task {
      let entries = (try? await Task.detached { try list(url, hidden: includeHidden) }.value) ?? []
      loadingFolders.remove(key)
      if expandedFolders.contains(key) {
        folderChildren[key] = entries
      }
    }
  }

  private func entry(for url: URL) -> Entry? {
    let target = url.standardizedFileURL
    if let match = try? loadedFolder?.get().first(where: { $0.url.standardizedFileURL == target }) {
      return match
    }
    for entries in folderChildren.values {
      if let match = entries.first(where: { $0.url.standardizedFileURL == target }) {
        return match
      }
    }
    return nil
  }

  private func fileTree(_ rows: [Entry]) -> some View {
    let treeRows = flattenedTree(rows)
    let statusMap = changeByPath
    let hasFolders = treeRows.contains { $0.entry.folder }
    let folders = Set(treeRows.filter(\.entry.folder).map(\.url))
    return List(treeRows, selection: Binding(
      get: { file },
      set: { next in
        selectFile(next)
        if let next, folders.contains(next) {
          let key = next.standardizedFileURL
          if !expandedFolders.contains(key) {
            toggleFolder(next)
          }
        }
      }
    )) { row in
      let url = row.url
      let key = url.standardizedFileURL
      let isExpanded = expandedFolders.contains(key)
      HStack(spacing: 6) {
        if hasFolders || row.depth > 0 {
          if row.entry.folder {
            Button {
              toggleFolder(url)
            } label: {
              if loadingFolders.contains(key) {
                ProgressView().controlSize(.mini).frame(width: 14, height: 14)
              } else {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                  .font(.caption2.weight(.semibold))
                  .foregroundStyle(.secondary)
                  .frame(width: 14, height: 14)
              }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isExpanded ? "Collapse \(url.lastPathComponent)" : "Expand \(url.lastPathComponent)")
          } else {
            Color.clear.frame(width: 14, height: 14)
          }
        }
        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
          .resizable().aspectRatio(contentMode: .fit).frame(width: 18, height: 18)
          .accessibilityHidden(true)
        Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
        Spacer(minLength: 0)
        if let change = statusMap[key.path] {
          gitBadge(change)
        }
      }
      .padding(.leading, CGFloat(row.depth) * 16)
      .padding(.vertical, 2)
      .tag(url)
      .help(url.path)
    }
    .listStyle(.plain)
    .accessibilityIdentifier("project-files")
    .contextMenu(forSelectionType: URL.self) { selection in
      if let url = selection.first {
        if folders.contains(url) {
          let isExpanded = expandedFolders.contains(url.standardizedFileURL)
          Button(isExpanded ? "Collapse Folder" : "Expand Folder") { toggleFolder(url) }
          Button("Open Folder") { enterFolder(url) }
        } else {
          Button("Open") { NSWorkspace.shared.open(url) }
        }
        Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        Button("Copy File Path") { copy(url.path) }
        if let checkout = containingCheckout(url) {
          Button("Copy Repository-relative Path") {
            copy(String(url.path.dropFirst(checkout.root.path.count + 1)))
          }
          if !folders.contains(url) {
            Button("Show Git Changes") { selectFile(url); show(.changes) }
          }
        }
      }
    } primaryAction: { selection in
      if let url = selection.first { open(url, folders: folders) }
    }
  }

  private func fileList(_ urls: [URL], folders: Set<URL>, showPath: Bool) -> some View {
    let statusMap = changeByPath
    return List(urls, id: \.self, selection: Binding(get: { file }, set: { selectFile($0) })) { url in
      HStack(spacing: 8) {
        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
          .resizable().aspectRatio(contentMode: .fit).frame(width: 20, height: 20)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 3) {
          Text(url.lastPathComponent).lineLimit(1).truncationMode(.middle)
          if showPath {
            Text((url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
              .font(.caption).lineLimit(1).truncationMode(.head)
          }
        }
        Spacer(minLength: 0)
        if let change = statusMap[url.standardizedFileURL.path] {
          gitBadge(change)
        }
        if folders.contains(url) {
          Image(systemName: "chevron.right").font(.caption2).accessibilityHidden(true)
        }
      }.padding(.vertical, 3).tag(url).help(url.path)
    }
    .listStyle(.plain)
    .accessibilityIdentifier("project-files")
    .contextMenu(forSelectionType: URL.self) { selection in
      if let url = selection.first {
        Button(folders.contains(url) ? "Open Folder" : "Open") { open(url, folders: folders) }
        Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        Button("Copy File Path") { copy(url.path) }
        if let checkout = containingCheckout(url) {
          Button("Copy Repository-relative Path") {
            copy(String(url.path.dropFirst(checkout.root.path.count + 1)))
          }
          if !folders.contains(url) {
            Button("Show Git Changes") { selectFile(url); show(.changes) }
          }
        }
      }
    } primaryAction: { selection in
      if let url = selection.first { open(url, folders: folders) }
    }
  }

  private var inspector: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 10) {
        if let report, report != .changes {
          Text(report.title).font(.headline)
          Spacer(minLength: 0)
          Button { self.report = nil } label: {
            Label("Return to Preview", systemImage: "xmark").labelStyle(.iconOnly)
          }.buttonStyle(.borderless).help("Return to file preview")
        } else if let file, containingCheckout(file) != nil,
                  !file.hasDirectoryPath {
          Picker("Preview Detail", selection: Binding(
            get: { report == .changes },
            set: { report = $0 ? .changes : nil }
          )) {
            Text("Preview").tag(false)
            Text("Git Changes").tag(true)
          }.pickerStyle(.segmented).labelsHidden().fixedSize()
          Spacer(minLength: 0)
        } else if file == nil, let project, !project.sessions.isEmpty {
          Picker("Project Details", selection: $showSessions) {
            Text("Overview").tag(false)
            Text("Sessions").tag(true)
          }.pickerStyle(.segmented).labelsHidden().fixedSize()
          Spacer(minLength: 0)
        } else {
          Text(file == nil && project != nil ? "Overview" : "Preview").font(.headline)
          Spacer(minLength: 0)
        }
      }.padding(.horizontal, 12).frame(height: 38)
      Divider()
      Group {
        if let report, let work = reportWork(report) {
          ProjectReport(
            work: work,
            isDiff: report == .changes,
            fileURL: report == .changes ? file : nil
          ).id(ReportRequest(report: report, project: selected, file: file, revision: revision))
        } else if let file {
          let modified = scope == .checkouts ? entry(for: file)?.modified : nil
          FilePreview(url: file, hidden: showHidden, modified: modified) { folder in
            if scope == .checkouts { enterFolder(folder) }
            else { browse(folder) }
          }.id(file)
        } else if let project {
          if showSessions && !project.sessions.isEmpty {
            ProjectSessionsView(project: project).id(project.id)
          } else {
            ProjectOverviewView(project: project).id(OverviewRequest(project: project.id, revision: revision))
          }
        } else {
          ContentUnavailableView(
            "Select a Project or File", systemImage: "doc.text.magnifyingglass",
            description: Text("Choose a project for its overview or a file to see its preview."))
        }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(Color(nsColor: .controlBackgroundColor))
  }

  private struct OverviewRequest: Hashable {
    let project: URL
    let revision: Int
  }

  private struct ReportRequest: Hashable {
    let report: Report
    let project: URL?
    let file: URL?
    let revision: Int
  }

  private func loading(_ title: String) -> some View {
    ProgressView(title).controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func selectCheckout(_ url: URL?) {
    guard selected != url else { return }
    selected = url
    folder = nil
    loadedFolder = nil
    expandedFolders = []
    folderChildren = [:]
    loadingFolders = []
    showChangedOnly = false
    showSessions = false
    report = nil
    if scope == .checkouts { selectFile(nil) }
  }

  private func selectFile(_ url: URL?) {
    guard file != url else { return }
    file = url
    report = nil
  }

  private func enterFolder(_ url: URL) {
    guard currentFolder != url else { return }
    folder = url
    loadedFolder = nil
    expandedFolders = []
    folderChildren = [:]
    loadingFolders = []
    selectFile(nil)
  }

  private func open(_ url: URL, folders: Set<URL>) {
    if folders.contains(url) { enterFolder(url) }
    else { NSWorkspace.shared.open(url) }
  }

  private func clearSearch() {
    if request != nil || scope != .checkouts { selectFile(nil) }
    request = nil
    searchResult = nil
  }

  private func submitSearch() {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if scope == .checkouts {
      selectCheckout(matchingProjects.first?.root)
    } else if !term.isEmpty {
      let next = SearchRequest(scope: scope, query: term, ignored: includeIgnored, revision: revision)
      guard request != next else { return }
      selectFile(nil)
      searchResult = nil
      request = next
    }
  }

  private func chooseDirectory() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    if !directory.isEmpty { panel.directoryURL = URL(fileURLWithPath: directory, isDirectory: true) }
    if panel.runModal() == .OK, let url = panel.url {
      if directory != url.path {
        directory = url.path
        clearSearch()
      }
      revision += 1
    }
  }

  private func discover() async {
    discovering = true
    discoveryIssues = []
    let root = directory.isEmpty ? nil : URL(fileURLWithPath: directory, isDirectory: true)
    let worker = Task.detached { try Projects.discoverAutomatically(additionalFolder: root) }
    do {
      let found = try await withTaskCancellationHandler { try await worker.value } onCancel: {
        worker.cancel()
      }
      guard !Task.isCancelled else { return }
      projects = found.projects
      discoveryIssues = found.issues
      if !matchingProjects.contains(where: { $0.root == selected }) {
        let first = matchingProjects.first { $0.sources.contains(.folder) } ?? matchingProjects.first
        selectCheckout(first?.root)
      }
      if request != nil { submitSearch() }
    } catch {
      guard !Task.isCancelled else { return }
      discoveryIssues = [error.localizedDescription]
    }
    discovering = false
  }

  private func loadFolder(_ request: FolderRequest?) async {
    guard let request else { return }
    let result = await Task.detached {
      Result { try list(request.url, hidden: request.hidden) }
    }.value
    guard !Task.isCancelled else { return }
    loadedFolder = result
    for expanded in expandedFolders {
      if FileManager.default.fileExists(atPath: expanded.path) {
        loadSubfolder(expanded)
      } else {
        expandedFolders.remove(expanded)
        folderChildren.removeValue(forKey: expanded)
      }
    }
    if scope == .checkouts, !showChangedOnly, let file,
      !FileManager.default.fileExists(atPath: file.path) {
      selectFile(nil)
    }
  }

  private func search(_ request: SearchRequest?) async {
    guard let request else { return }
    let projects = visibleProjects
    let worker = Task.detached {
      if request.scope == .port {
        return SearchResult.listeners(try Projects.listeners(Int(request.query) ?? 0))
      }
      let urls = try Projects.search(request.query, projects: projects,
        contents: request.scope == .contents, ignored: request.ignored)
      return .files(urls, capped: urls.count >= 1000)
    }
    do {
      let result = try await withTaskCancellationHandler { try await worker.value } onCancel: {
        worker.cancel()
      }
      if !Task.isCancelled { searchResult = result }
    } catch {
      if !Task.isCancelled { searchResult = .failed(error.localizedDescription) }
    }
  }

  private func containingCheckout(_ url: URL) -> Project? {
    projects.filter { $0.isGit && url.path.hasPrefix($0.root.path + "/") }
      .max { $0.root.path.count < $1.root.path.count }
  }

  private func show(_ report: Report) {
    self.report = report
    showPreview = true
  }

  private func reportWork(_ report: Report) -> (@Sendable () throws -> String)? {
    switch report {
    case .changes:
      guard let file, let checkout = containingCheckout(file) else { return nil }
      return {
        let target = file.resolvingSymlinksInPath()
        let values = try? target.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
        guard !isOffline(target, values: values) else {
          return "Download the file to view its Git changes."
        }
        return try Projects.diff(file, in: checkout)
      }
    case .diskUsage, .allDiskUsage:
      let roots = report == .allDiskUsage ? visibleProjects.filter(\.available).map(\.root) : [selected].compactMap { $0 }
      return { try Self.usage(roots) }
    }
  }

  private func launch(_ root: URL, inEditor: Bool) {
    let application: URL?
    if inEditor {
      if !editor.isEmpty {
        application = URL(fileURLWithPath: editor)
      } else {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowedContentTypes = [.applicationBundle]
        if panel.runModal() == .OK, let url = panel.url {
          editor = url.path
          application = url
        } else { application = nil }
      }
    } else {
      application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
    }
    if let application {
      NSWorkspace.shared.open([root], withApplicationAt: application, configuration: .init()) {
        _, error in
        if let error { Task { @MainActor in problem = error.localizedDescription } }
      }
    }
  }

  private func copy(_ text: String) {
    let board = NSPasteboard.general
    board.clearContents()
    board.setString(text, forType: .string)
  }

  private nonisolated static func usage(_ roots: [URL]) throws -> String {
    var reports: [(Int64, String)] = []
    for root in roots {
      var lines: [(String, Int64)] = []
      for item in try list(root, hidden: true) where !item.offline {
        try Task.checkCancellation()
        if try item.url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
          continue
        }
        let bytes = item.folder ? try FolderScan.bytes(in: item.url) : Int64(item.size ?? 0)
        lines.append((item.url.lastPathComponent, bytes))
      }
      let total = lines.reduce(Int64(0)) { $0 + $1.1 }
      func format(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
      }
      let breakdown = lines.sorted { $0.1 > $1.1 }.map { name, bytes in
        let category: String
        switch name {
        case "node_modules", ".venv", "vendor", "Pods": category = "Dependencies"
        case ".build", "dist", "target", "build", ".next": category = "Build output"
        case ".cache", ".turbo", "__pycache__": category = "Cache"
        default: category = "Source and other files"
        }
        return category + " · " + name + "    " + format(bytes)
      }
      reports.append(
        (total, ([root.path + "    " + format(total)] + breakdown).joined(separator: "\n")))
    }
    return reports.sorted { $0.0 > $1.0 }.map(\.1).joined(separator: "\n\n")
  }
}

private struct ProjectReport: View {
  let work: @Sendable () throws -> String
  var isDiff: Bool = false
  var fileURL: URL? = nil
  @State private var result: Result<String, Error>?

  var body: some View {
    Group {
      switch result {
      case .none:
        ProgressView().controlSize(.small).accessibilityLabel("Loading report")
      case .success(let text):
        if isDiff {
          GitDiffView(rawDiff: text, fileURL: fileURL)
        } else {
          let minContentWidth = measuredCodeWidth(for: text.components(separatedBy: "\n"), extraPadding: 48)
          GeometryReader { geo in
            let contentWidth = max(geo.size.width, minContentWidth)
            ScrollView([.vertical, .horizontal]) {
              Text(text).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                .fixedSize(horizontal: true, vertical: false)
                .padding(12)
                .frame(width: contentWidth, alignment: .leading)
            }
            .defaultScrollAnchor(.topLeading)
          }
        }
      case .failure(let error):
        ContentUnavailableView("Couldn’t Load Report", systemImage: "exclamationmark.circle",
          description: Text(error.localizedDescription))
      }
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
      .task {
        let worker = Task.detached { Result(catching: work) }
        let loaded = await withTaskCancellationHandler { await worker.value } onCancel: {
          worker.cancel()
        }
        if !Task.isCancelled { result = loaded }
      }
  }
}
