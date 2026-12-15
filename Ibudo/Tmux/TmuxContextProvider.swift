import Foundation
import IbudoCore

struct TmuxContextRefreshRequest: Sendable, Equatable {
  var workspaceTabID: WorkspaceTabID
  var paneID: PaneContentID
  var paneKind: PaneKind
  var hint: TmuxTerminalIdentityHint?
  var preferredClientTarget: String?
  var previousProvider: TmuxTerminalContextProviderSnapshot
  var now: Date
}

struct TmuxContextProvider {
  var runner: any TmuxCommandRunning
  /// Takes the tmux server PID when known.
  var executableResolver: @Sendable (_ serverPID: Int?) -> URL?
  var timeout: TimeInterval
  var staleAfter: TimeInterval
  var identityStaleAfter: TimeInterval

  init(
    runner: any TmuxCommandRunning = TmuxProcessCommandRunner(),
    executableResolver: @escaping @Sendable (_ serverPID: Int?) -> URL? = {
      TmuxContextProvider.defaultExecutableURL(serverPID: $0)
    },
    timeout: TimeInterval = 0.75,
    staleAfter: TimeInterval = 10,
    identityStaleAfter: TimeInterval = 30
  ) {
    self.runner = runner
    self.executableResolver = executableResolver
    self.timeout = timeout
    self.staleAfter = staleAfter
    self.identityStaleAfter = identityStaleAfter
  }

  func refresh(_ request: TmuxContextRefreshRequest) async -> TmuxTerminalContextProviderSnapshot {
    guard request.paneKind == .terminal else {
      return unavailable(
        .unsupportedPaneKind,
        status: .notApplicable,
        serverPID: request.hint?.serverPID,
        now: request.now
      )
    }
    guard
      let hint = request.hint,
      hint.workspaceTabID == request.workspaceTabID,
      hint.paneContentID == request.paneID
    else {
      return unavailable(
        .identityUnavailable,
        serverPID: request.hint?.serverPID,
        now: request.now
      )
    }
    guard !isStale(hint, now: request.now) else {
      return unavailable(.staleContext, serverPID: hint.serverPID, now: request.now)
    }
    guard let selector = TmuxServerSelector(hint: hint) else {
      return unavailable(.identityUnavailable, serverPID: hint.serverPID, now: request.now)
    }
    guard TmuxPaneID(hint.tmuxPaneID) != nil else {
      return unavailable(
        .identityUnavailable,
        selector: selector,
        serverPID: hint.serverPID,
        now: request.now
      )
    }
    guard let executableURL = executableResolver(hint.serverPID) else {
      return staleFailure(
        .missing,
        previous: request.previousProvider,
        selector: selector,
        serverPID: hint.serverPID,
        now: request.now
      )
    }

    let clientsResult = await run(
      executableURL: executableURL,
      selector: selector,
      command: "list-clients",
      arguments: [
        "-f", "#{==:#{client_control_mode},0}",
        "-F", TmuxFormat.clients(proofSource: hint.focusedTerminalProofSource),
      ]
    )
    guard case .success(let clientsOutput) = clientsResult else {
      return staleFailure(
        diagnosticCode(from: clientsResult),
        previous: request.previousProvider,
        selector: selector,
        serverPID: hint.serverPID,
        now: request.now
      )
    }
    guard let clients = try? TmuxFormatParser.parseClients(clientsOutput) else {
      return staleFailure(
        .parseFailed,
        previous: request.previousProvider,
        selector: selector,
        serverPID: hint.serverPID,
        now: request.now
      )
    }

    let client = provenClient(from: clients, hint: hint)
    let displayClient =
      client
      ?? preferredDisplayClient(
        from: clients,
        preferredClientTarget: request.preferredClientTarget
      )
    let canPublishActivePaneCWD = displayClient != nil
    let displayTarget = TmuxPaneID(displayClient?.paneID) ?? TmuxPaneID(hint.tmuxPaneID)
    guard let displayTarget else {
      return unavailable(
        .identityUnavailable,
        selector: selector,
        serverPID: hint.serverPID,
        now: request.now
      )
    }

    // Everything below hangs off the display target, so it runs as one tmux invocation.
    // list-windows / list-panes accept the pane target and resolve its session / window.
    var batch: [(name: String, argv: [String])] = [
      ("display-message", ["-p", "-t", displayTarget.rawValue, TmuxFormat.activePane])
    ]
    if client != nil {
      batch.append(("list-sessions", ["-F", TmuxFormat.sessions]))
    }
    batch.append(("list-windows", ["-t", displayTarget.rawValue, "-F", TmuxFormat.windows]))
    batch.append(("list-panes", ["-t", displayTarget.rawValue, "-F", TmuxFormat.panes]))
    let batchResult = await runBatch(
      executableURL: executableURL,
      selector: selector,
      commands: batch
    )
    guard case .success(let batchOutput) = batchResult else {
      return staleFailure(
        diagnosticCode(from: batchResult),
        previous: request.previousProvider,
        selector: selector,
        serverPID: hint.serverPID,
        now: request.now
      )
    }
    var sections = TmuxBatchOutput.sections(from: batchOutput)
    guard sections.count == batch.count else {
      return staleFailure(
        .parseFailed,
        previous: request.previousProvider,
        selector: selector,
        serverPID: hint.serverPID,
        now: request.now
      )
    }
    let displayOutput = sections.removeFirst()
    let sessionsOutput = client == nil ? nil : sections.removeFirst()
    let windowsOutput = sections.removeFirst()
    let panesOutput = sections.removeFirst()

    guard let activePane = try? TmuxFormatParser.parsePanes(displayOutput).first else {
      return staleFailure(
        .parseFailed,
        previous: request.previousProvider,
        selector: selector,
        serverPID: hint.serverPID,
        now: request.now
      )
    }
    let activeSessionID = activePane.sessionID
    let activeWindowID = activePane.windowID

    guard
      let windows = try? TmuxFormatParser.parseWindows(windowsOutput),
      let panes = try? TmuxFormatParser.parsePanes(panesOutput)
    else {
      return staleFailure(
        .parseFailed,
        previous: request.previousProvider,
        selector: selector,
        serverPID: hint.serverPID,
        now: request.now
      )
    }
    let sessions: [TmuxSessionSnapshot]
    if let sessionsOutput {
      guard let parsedSessions = try? TmuxFormatParser.parseSessions(sessionsOutput) else {
        return staleFailure(
          .parseFailed,
          previous: request.previousProvider,
          selector: selector,
          serverPID: hint.serverPID,
          now: request.now
        )
      }
      sessions = parsedSessions
    } else {
      sessions = []
    }

    let activeSession = sessions.first { $0.id == activeSessionID }
    let activeWindow = windows.first { $0.id == activeWindowID && $0.sessionID == activeSessionID }
    let capabilities: [TmuxTerminalContextSwitchCapability] =
      client == nil ? [.selectWindow, .selectPane] : [.selectSession, .selectWindow, .selectPane]
    let diagnosticDetails: [String] =
      client == nil ? [TmuxTerminalContextDiagnosticCode.clientIdentityUnavailable.rawValue] : []

    return TmuxTerminalContextProviderSnapshot(
      status: .available,
      socketPath: selector.socketPath,
      socketName: selector.socketName,
      serverPID: hint.serverPID,
      activeSessionID: activeSessionID,
      activeSessionName: activeSession?.name,
      activeWindowID: activeWindowID,
      activeWindowName: activeWindow?.name,
      activePaneID: activePane.id,
      activePaneCWD: canPublishActivePaneCWD ? activePane.cwd : nil,
      activePaneCurrentCommand: activePane.currentCommand,
      activePanePID: activePane.pid,
      selectableSessions: sessions,
      selectableWindows: windows.filter { $0.sessionID == activeSessionID },
      selectablePanes: panes.filter {
        $0.sessionID == activeSessionID && $0.windowID == activeWindowID
      },
      clientIdentity: client,
      lastSeenAt: request.now,
      staleAfter: request.now.addingTimeInterval(staleAfter).timeIntervalSince1970,
      tmuxCapabilities: capabilities,
      toolContext: TerminalToolContextSnapshot(
        providerKind: .tmux,
        displayName: "tmux",
        displayDetails: diagnosticDetails
      ),
      capabilities: [.reportActivePane, .reportRunningProgram, .reportLocalCWD]
    )
  }

  private func provenClient(
    from clients: [TmuxClientSnapshot],
    hint: TmuxTerminalIdentityHint
  ) -> TmuxClientSnapshot? {
    if let proofSource = hint.focusedTerminalProofSource,
      proofSource == "pane_tty" || proofSource == "tty",
      let proofValue = hint.focusedTerminalProofValue,
      !proofValue.isEmpty
    {
      let matches = clients.filter {
        $0.proofSource == proofSource && $0.proofValue == proofValue
      }
      if matches.count == 1 {
        return matches.first
      }
    }
    return nil
  }

  private func preferredDisplayClient(
    from clients: [TmuxClientSnapshot],
    preferredClientTarget: String?
  ) -> TmuxClientSnapshot? {
    guard let preferredClientTarget, !preferredClientTarget.isEmpty else {
      return nil
    }
    let matches = clients.filter { $0.clientTarget == preferredClientTarget }
    if matches.count == 1 {
      return matches.first
    }
    return nil
  }

  private func run(
    executableURL: URL,
    selector: TmuxServerSelector,
    command: String,
    arguments: [String]
  ) async -> TmuxCommandResult {
    await runner.run(
      TmuxCommandRequest(
        executableURL: executableURL,
        argv: selector.argv + [command] + arguments,
        timeout: timeout
      )
    )
  }

  /// Runs several tmux commands in one process (`cmd ; cmd ...`), each followed by a marker line.
  private func runBatch(
    executableURL: URL,
    selector: TmuxServerSelector,
    commands: [(name: String, argv: [String])]
  ) async -> TmuxCommandResult {
    var argv = selector.argv
    for (index, command) in commands.enumerated() {
      if index > 0 {
        argv.append(";")
      }
      argv += [command.name] + command.argv
      argv += [";", "display-message", "-p", TmuxBatchOutput.marker]
    }
    return await runner.run(
      TmuxCommandRequest(executableURL: executableURL, argv: argv, timeout: timeout)
    )
  }

  private func isStale(_ hint: TmuxTerminalIdentityHint, now: Date) -> Bool {
    now.timeIntervalSince(hint.observedAt) > identityStaleAfter
  }

  private func unavailable(
    _ code: TmuxTerminalContextDiagnosticCode,
    status: TerminalContextProviderStatus = .unavailable,
    selector: TmuxServerSelector? = nil,
    serverPID: Int? = nil,
    now: Date
  ) -> TmuxTerminalContextProviderSnapshot {
    TmuxTerminalContextProviderSnapshot(
      status: status,
      socketPath: selector?.socketPath,
      socketName: selector?.socketName,
      serverPID: serverPID,
      lastSeenAt: now,
      toolContext: toolContext(code),
      unavailableReasons: unavailableReasons(for: code)
    )
  }

  private func staleFailure(
    _ code: TmuxTerminalContextDiagnosticCode,
    previous: TmuxTerminalContextProviderSnapshot,
    selector: TmuxServerSelector,
    serverPID: Int?,
    now: Date
  ) -> TmuxTerminalContextProviderSnapshot {
    TmuxTerminalContextProviderSnapshot(
      status: .stale,
      socketPath: selector.socketPath ?? previous.socketPath,
      socketName: selector.socketName ?? previous.socketName,
      serverPID: serverPID ?? previous.serverPID,
      activeSessionID: previous.activeSessionID,
      activeSessionName: previous.activeSessionName,
      activeWindowID: previous.activeWindowID,
      activeWindowName: previous.activeWindowName,
      activePaneID: previous.activePaneID,
      activePaneCurrentCommand: previous.activePaneCurrentCommand,
      activePanePID: previous.activePanePID,
      lastSeenAt: now,
      toolContext: toolContext(code),
      unavailableReasons: [.staleContext]
    )
  }

  private func diagnosticCode(from result: TmuxCommandResult) -> TmuxTerminalContextDiagnosticCode {
    guard case .failure(let error) = result else {
      return .commandFailed
    }
    switch error {
    case .missingExecutable:
      return .missing
    case .serverMissing:
      return .serverMissing
    case .targetMissing:
      return .targetMissing
    case .timeout:
      return .timeout
    case .commandFailed:
      return .commandFailed
    }
  }

  private func toolContext(
    _ code: TmuxTerminalContextDiagnosticCode,
    displayName: String? = nil
  ) -> TerminalToolContextSnapshot {
    TerminalToolContextSnapshot(
      providerKind: .tmux,
      displayName: displayName,
      displayDetails: [code.rawValue]
    )
  }

  private func unavailableReasons(
    for code: TmuxTerminalContextDiagnosticCode
  ) -> [TerminalContextUnavailableReason] {
    switch code {
    case .unsupportedPaneKind:
      return [.unsupportedPaneKind]
    case .staleContext:
      return [.staleContext]
    case .parseFailed, .invalidContext:
      return [.invalidContext]
    case .missing, .serverMissing, .identityUnavailable, .clientIdentityUnavailable,
      .targetMissing, .timeout, .commandFailed:
      return [.providerUnavailable]
    }
  }

  /// The tmux client must be the binary of the running server, so a known server PID wins over
  /// any installed tmux. Nothing is cached: a newly installed tmux is found on the next call.
  static func defaultExecutableURL(serverPID: Int? = nil) -> URL? {
    // A dead server's PID can be reused by another program; never run that as tmux.
    if let serverPID, let url = processExecutableURL(pid: serverPID),
      url.lastPathComponent == "tmux"
    {
      return url
    }
    let environment = ProcessInfo.processInfo.environment
    if let path = environment["TMUX_EXECUTABLE"], !path.isEmpty {
      return URL(fileURLWithPath: path)
    }
    for path in ["/opt/homebrew/bin/tmux", "/usr/local/bin/tmux", "/usr/bin/tmux"] {
      if FileManager.default.isExecutableFile(atPath: path) {
        return URL(fileURLWithPath: path)
      }
    }
    return nil
  }

  static func processExecutableURL(pid: Int) -> URL? {
    guard pid > 0 else { return nil }
    var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
    guard proc_pidpath(Int32(pid), &buffer, UInt32(buffer.count)) > 0 else { return nil }
    let path = String(cString: buffer)
    guard path.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: path) else {
      return nil
    }
    return URL(fileURLWithPath: path)
  }
}

enum TmuxBatchOutput {
  static let marker = "ibudo-section-end"

  /// Splits batched output into one string per command, in command order.
  static func sections(from output: String) -> [String] {
    var sections: [String] = []
    var rows: [Substring] = []
    for line in output.split(separator: "\n", omittingEmptySubsequences: false) {
      if line == marker {
        sections.append(rows.isEmpty ? "" : rows.joined(separator: "\n") + "\n")
        rows = []
      } else {
        rows.append(line)
      }
    }
    return sections
  }
}

private struct TmuxServerSelector: Sendable, Equatable {
  var socketPath: String?
  var socketName: String?

  init?(hint: TmuxTerminalIdentityHint) {
    if let socketPath = hint.socketPath, !socketPath.isEmpty {
      self.socketPath = socketPath
      self.socketName = nil
      return
    }
    if let socketName = hint.socketName, !socketName.isEmpty {
      self.socketPath = nil
      self.socketName = socketName
      return
    }
    return nil
  }

  var argv: [String] {
    if let socketPath {
      return ["-S", socketPath]
    }
    if let socketName {
      return ["-L", socketName]
    }
    return []
  }
}

private struct TmuxPaneID: Sendable, Equatable {
  var rawValue: String

  init?(_ value: String?) {
    guard
      let value,
      value.first == "%",
      !value.dropFirst().isEmpty,
      value.dropFirst().allSatisfy(\.isNumber)
    else {
      return nil
    }
    rawValue = value
  }
}

private enum TmuxFormat {
  static let delimiter = TmuxFormatParser.fieldDelimiter
  static let sessions =
    "#{session_id}\(delimiter)#{session_name}\(delimiter)#{?session_attached,1,0}\(delimiter)#{?session_active,1,0}"
  static let windows =
    "#{session_id}\(delimiter)#{window_id}\(delimiter)#{window_index}\(delimiter)#{window_name}\(delimiter)#{?window_active,1,0}"
  static let panes =
    "#{session_id}\(delimiter)#{window_id}\(delimiter)#{pane_id}\(delimiter)#{pane_index}\(delimiter)#{?pane_active,1,0}\(delimiter)#{pane_current_path}\(delimiter)#{pane_current_command}\(delimiter)#{pane_pid}\(delimiter)#{pane_title}"
  static let activePane = panes

  static func clients(proofSource: String?) -> String {
    "#{socket_path}\(delimiter)#{socket_name}\(delimiter)#{client_name}\(delimiter)#{session_id}\(delimiter)#{window_id}\(delimiter)#{pane_id}\(delimiter)\(proofSource ?? "")\(delimiter)\(clientProofValue(for: proofSource))"
  }

  private static func clientProofValue(for proofSource: String?) -> String {
    switch proofSource {
    case "pane_tty":
      return "#{pane_tty}"
    case "tty":
      return "#{pane_tty}"
    case "pid":
      return "#{client_pid}"
    case "name":
      return "#{client_name}"
    default:
      return "#{client_tty}"
    }
  }
}
