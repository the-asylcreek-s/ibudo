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
  var executableResolver: @Sendable () -> URL?
  var timeout: TimeInterval
  var staleAfter: TimeInterval

  init(
    runner: any TmuxCommandRunning = TmuxProcessCommandRunner(),
    executableResolver: @escaping @Sendable () -> URL? = TmuxContextProvider.defaultExecutableURL,
    timeout: TimeInterval = 0.75,
    staleAfter: TimeInterval = 10
  ) {
    self.runner = runner
    self.executableResolver = executableResolver
    self.timeout = timeout
    self.staleAfter = staleAfter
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
    guard let executableURL = executableResolver() else {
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
      arguments: ["-F", TmuxFormat.clients(proofSource: hint.focusedTerminalProofSource)]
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

    let displayResult = await run(
      executableURL: executableURL,
      selector: selector,
      command: "display-message",
      arguments: ["-p", "-t", displayTarget.rawValue, TmuxFormat.activePane]
    )
    guard case .success(let displayOutput) = displayResult else {
      return staleFailure(
        diagnosticCode(from: displayResult),
        previous: request.previousProvider,
        selector: selector,
        serverPID: hint.serverPID,
        now: request.now
      )
    }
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

    let sessionsResult: TmuxCommandResult? =
      client == nil
      ? nil
      : await run(
        executableURL: executableURL,
        selector: selector,
        command: "list-sessions",
        arguments: ["-F", TmuxFormat.sessions]
      )
    let windowsResult = await run(
      executableURL: executableURL,
      selector: selector,
      command: "list-windows",
      arguments: ["-t", activeSessionID, "-F", TmuxFormat.windows]
    )
    let panesResult = await run(
      executableURL: executableURL,
      selector: selector,
      command: "list-panes",
      arguments: ["-t", activeWindowID, "-F", TmuxFormat.panes]
    )
    let activeWindowPanesResult = await run(
      executableURL: executableURL,
      selector: selector,
      command: "list-panes",
      arguments: ["-t", activeWindowID, "-F", TmuxFormat.activeWindowPanes]
    )

    guard case .success(let windowsOutput) = windowsResult,
      case .success(let panesOutput) = panesResult,
      case .success(let activeWindowPanesOutput) = activeWindowPanesResult
    else {
      return staleFailure(
        diagnosticCode(
          from: [
            displayResult, sessionsResult, windowsResult, panesResult, activeWindowPanesResult,
          ]
          .compactMap { $0 }),
        previous: request.previousProvider,
        selector: selector,
        serverPID: hint.serverPID,
        now: request.now
      )
    }

    guard
      let windows = try? TmuxFormatParser.parseWindows(windowsOutput),
      let panes = try? TmuxFormatParser.parsePanes(panesOutput),
      let activeWindowPanes = try? TmuxFormatParser.parseActiveWindowPanes(
        activeWindowPanesOutput)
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
    if let sessionsResult, case .success(let sessionsOutput) = sessionsResult {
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
      activeWindowPanes: activeWindowPanes.filter { $0.windowID == activeWindowID },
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

  private func isStale(_ hint: TmuxTerminalIdentityHint, now: Date) -> Bool {
    now.timeIntervalSince(hint.observedAt) > staleAfter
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

  private func diagnosticCode(from results: [TmuxCommandResult])
    -> TmuxTerminalContextDiagnosticCode
  {
    for result in results {
      if case .failure = result {
        return diagnosticCode(from: result)
      }
    }
    return .commandFailed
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

  static func defaultExecutableURL() -> URL? {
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
  static let activeWindowPanes =
    "#{window_id}\(delimiter)#{pane_id}\(delimiter)#{pane_left}\(delimiter)#{pane_top}\(delimiter)#{pane_width}\(delimiter)#{pane_height}\(delimiter)#{?pane_active,1,0}\(delimiter)#{?window_zoomed_flag,1,0}"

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
