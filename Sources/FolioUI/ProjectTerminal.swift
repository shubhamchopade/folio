import FolioCore
import SwiftTerm
import SwiftUI

@MainActor @Observable final class ProjectTerminal: @preconcurrency LocalProcessTerminalViewDelegate {
  private static var sessions: [URL: ProjectTerminal] = [:]

  static func session(for project: Project) -> ProjectTerminal {
    let key = project.root.standardizedFileURL
    if let session = sessions[key] { return session }
    let session = ProjectTerminal(project)
    sessions[key] = session
    return session
  }

  let root: URL
  let name: String
  let view = LocalProcessTerminalView(frame: CGRect(x: 0, y: 0, width: 640, height: 220))
  var owner: UUID?
  private(set) var running = false
  private var startupDeadline: ContinuousClock.Instant?
  private var dispatching = false

  private init(_ project: Project) {
    root = project.root
    name = project.name
    view.processDelegate = self
    view.configureNativeColors()
    view.setAccessibilityLabel("Project Terminal")
  }

  func start() throws {
    guard !running else { return }
    let folder = try root.resourceValues(forKeys: [.isDirectoryKey, .ubiquitousItemDownloadingStatusKey])
    guard folder.isDirectory == true, !isOffline(root, values: folder) else {
      throw Failure("The project folder is unavailable.")
    }
    view.startProcess(executable: "/bin/zsh", args: ["-il"], currentDirectory: root.path)
    running = view.process.running
    guard running else { throw Failure("Couldn’t start the project terminal.") }
    startupDeadline = ContinuousClock.now + .seconds(5)
  }

  func run(_ script: URL) async throws {
    let target = script.resolvingSymlinksInPath()
    let values = try target.resourceValues(forKeys: [
      .isRegularFileKey, .isExecutableKey, .ubiquitousItemDownloadingStatusKey,
    ])
    guard values.isRegularFile == true else {
      throw Failure("\(script.lastPathComponent) is not a regular file.")
    }
    guard !isOffline(target, values: values) else {
      throw Failure("Download \(script.lastPathComponent) before running it.")
    }
    let arguments = values.isExecutable == true ? [script.path] : ["/bin/bash", script.path]
    try await run(arguments, in: root)
  }

  func run(_ arguments: [String], in folder: URL) async throws {
    guard !arguments.isEmpty else { return }
    guard !dispatching else { throw busy }
    dispatching = true
    defer { dispatching = false }

    try start()
    if let deadline = startupDeadline {
      while running, !atShellPrompt, ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(25))
      }
      startupDeadline = nil
    }
    guard atShellPrompt else { throw busy }

    let command = "(builtin cd " + shellArgument(folder.path) + " && "
      + arguments.map(shellArgument).joined(separator: " ") + ")"
    // Replace the prompt's input, paste one command, then submit it.
    view.process.send(data: Array("\u{15}\u{1B}[200~\(command)\u{1B}[201~\r".utf8)[...])
    try await Task.sleep(for: .milliseconds(150))
  }

  private var atShellPrompt: Bool {
    guard running, view.terminal.bracketedPasteMode else { return false }
    // On macOS the PTY master reports its own process group. The shell's
    // process info identifies the group that actually owns the keyboard.
    var info = proc_bsdinfo()
    let size = Int32(MemoryLayout<proc_bsdinfo>.size)
    return proc_pidinfo(view.process.shellPid, PROC_PIDTBSDINFO, 0, &info, size) == size
      && info.e_tpgid == info.pbi_pgid
  }

  private func shellArgument(_ path: String) -> String {
    var argument = "$'"
    for scalar in path.unicodeScalars {
      switch scalar {
      case "'", "\\": argument += "\\" + String(scalar)
      case "\u{1}"..."\u{1F}", "\u{7F}"..."\u{9F}":
        argument += String(format: "\\u%04X", scalar.value)
      default: argument.unicodeScalars.append(scalar)
      }
    }
    return argument + "'"
  }

  private var busy: Failure {
    Failure("The project terminal is busy. Try again when the shell prompt is available.")
  }

  func processTerminated(source: TerminalView, exitCode: Int32?) { running = false }
  func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
  func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
  func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

  private struct Failure: LocalizedError {
    let message: String
    var errorDescription: String? { message }

    init(_ message: String) { self.message = message }
  }
}

struct ProjectTerminalPane: View {
  let session: ProjectTerminal
  let owner: UUID
  let focusRequest: UUID?
  let open: () -> Void
  let hide: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Label("Terminal", systemImage: "terminal").font(.headline)
        Text(session.name).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
          .help(session.root.path)
        Spacer(minLength: 0)
        if session.owner == owner && !session.running {
          Button("Restart Shell", action: open)
        }
        Button(action: hide) {
          Label("Hide Terminal", systemImage: "xmark").labelStyle(.iconOnly)
        }.buttonStyle(.borderless).help("Hide Terminal")
      }
      .padding(.horizontal, 12).frame(height: 38)
      .background(Color(nsColor: .controlBackgroundColor))
      Divider()
      if session.owner == owner {
        TerminalHost(terminal: session.view, focusRequest: focusRequest)
      } else {
        VStack(spacing: 8) {
          if session.owner != nil {
            Text("Terminal is open in another window.").foregroundStyle(.secondary)
          }
          Button(session.owner == nil ? "Show Terminal Here" : "Move Terminal Here", action: open)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .accessibilityIdentifier("project-terminal")
  }
}

private struct TerminalHost: NSViewRepresentable {
  let terminal: LocalProcessTerminalView
  let focusRequest: UUID?

  func makeNSView(context: Context) -> Host { Host() }

  func updateNSView(_ host: Host, context: Context) {
    if terminal.superview !== host {
      terminal.removeFromSuperview()
      host.addSubview(terminal)
      terminal.translatesAutoresizingMaskIntoConstraints = false
      NSLayoutConstraint.activate([
        terminal.leadingAnchor.constraint(equalTo: host.leadingAnchor),
        terminal.trailingAnchor.constraint(equalTo: host.trailingAnchor),
        terminal.topAnchor.constraint(equalTo: host.topAnchor),
        terminal.bottomAnchor.constraint(equalTo: host.bottomAnchor),
      ])
    }
    if let focusRequest, host.focusRequest != focusRequest {
      host.focusRequest = focusRequest
      DispatchQueue.main.async { [weak host, weak terminal] in
        guard let host, let terminal, terminal.superview === host else { return }
        host.window?.makeFirstResponder(terminal)
      }
    }
  }

  final class Host: NSView {
    var focusRequest: UUID?
  }
}
