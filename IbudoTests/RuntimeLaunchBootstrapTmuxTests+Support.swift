import Bonsplit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage
import Observation
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapTmuxTests {
  static func identityHint(
    tabID: WorkspaceTabID,
    paneID: PaneContentID,
    socketPath: String? = "/private/tmp/tmux-501/default",
    socketName: String? = nil,
    tmuxPaneID: String? = "%3",
    focusedTerminalProofSource: String? = "pane_tty",
    focusedTerminalProofValue: String? = "/dev/ttys001",
    observedAt: Date
  ) -> TmuxTerminalIdentityHint {
    TmuxTerminalIdentityHint(
      workspaceTabID: tabID,
      paneContentID: paneID,
      socketPath: socketPath,
      socketName: socketName,
      tmuxPaneID: tmuxPaneID,
      serverPID: 12345,
      focusedTerminalProofSource: focusedTerminalProofSource,
      focusedTerminalProofValue: focusedTerminalProofValue,
      observedAt: observedAt
    )
  }

  static func paletteRowIDs(_ runtime: IbudoRuntime) -> [String] {
    runtime.commandPaletteController.results.sections.flatMap(\.rows).map(\.id)
  }

  static let tmuxRefreshCommandNames: [String?] = [
    "list-clients",
    "display-message",
    "list-sessions",
    "list-windows",
    "list-panes",
    "list-panes",
  ]

  static func containsTmuxRefreshCommandSequence(_ commandNames: [String?]) -> Bool {
    guard commandNames.count >= tmuxRefreshCommandNames.count else {
      return false
    }
    return commandNames.indices.contains { start in
      let end = start + tmuxRefreshCommandNames.count
      guard end <= commandNames.endIndex else {
        return false
      }
      return Array(commandNames[start..<end]) == tmuxRefreshCommandNames
    }
  }

  static func availableProvider(
    socketPath: String? = "/private/tmp/tmux-501/default"
  ) -> TmuxTerminalContextProviderSnapshot {
    TmuxTerminalContextProviderSnapshot(
      status: .available,
      socketPath: socketPath,
      activeSessionID: "$1",
      activeWindowID: "@2",
      activePaneID: "%3",
      selectableSessions: [
        TmuxSessionSnapshot(id: "$1", name: "main", isActive: true),
        TmuxSessionSnapshot(id: "$2", name: "other", isActive: false),
      ],
      selectableWindows: [
        TmuxWindowSnapshot(sessionID: "$1", id: "@2", index: 0, name: "editor", isActive: true),
        TmuxWindowSnapshot(sessionID: "$1", id: "@5", index: 1, name: "logs", isActive: false),
        TmuxWindowSnapshot(sessionID: "$2", id: "@9", index: 0, name: "other", isActive: true),
      ],
      selectablePanes: [
        TmuxPaneSnapshot(sessionID: "$1", windowID: "@2", id: "%3", index: 0, isActive: true),
        TmuxPaneSnapshot(sessionID: "$1", windowID: "@4", id: "%8", index: 1, isActive: false),
      ],
      clientIdentity: TmuxClientSnapshot(
        socketPath: socketPath,
        clientTarget: "client-1",
        sessionID: "$1",
        windowID: "@2",
        paneID: "%3",
        proofSource: "pane_tty",
        proofValue: "/dev/ttys001"
      ),
      lastSeenAt: Date(),
      staleAfter: Date().addingTimeInterval(30).timeIntervalSince1970,
      tmuxCapabilities: [.selectSession, .selectWindow, .selectPane],
      capabilities: [.reportActivePane, .reportLocalCWD]
    )
  }

  func assertNativeTmuxMovement(
    _ command: RecordingTmuxCommand?,
    sourceTarget: String,
    directionFlag: String,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    guard let command else {
      XCTFail("Expected native tmux movement command", file: file, line: line)
      return
    }
    XCTAssertTrue(command.argv.contains("if-shell"), file: file, line: line)
    XCTAssertTrue(command.argv.contains(sourceTarget), file: file, line: line)
    XCTAssertTrue(
      command.argv.contains {
        $0.contains("select-pane -t \(sourceTarget) \(directionFlag)")
      },
      file: file,
      line: line
    )
  }

}

extension ActionDispatchResult {
  var failureDiagnosticCode: String? {
    guard case .failed(let failure) = self else {
      return nil
    }
    return failure.diagnostic.diagnosticCode
  }
}

extension RuntimeLaunchBootstrapTests {
  static func runtime(tmuxCommandRunner: any TmuxCommandRunning) throws -> IbudoRuntime {
    try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: migratedDatabase(),
      runtimeTraceRecorder: testTraceRecorder(),
      copyToPasteboard: { _ in },
      tmuxCommandRunner: tmuxCommandRunner
    )
  }

  static func runtimeWithSplitSurface(
    tmuxCommandRunner: any TmuxCommandRunning
  ) throws -> (runtime: IbudoRuntime, surface: BonsplitWorkspaceTabSurface) {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: migratedDatabase(),
      runtimeTraceRecorder: testTraceRecorder(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      tmuxCommandRunner: tmuxCommandRunner
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      onPaneContentClosed: { paneID in
        runtime.removeTerminalContextProviders(for: paneID)
      }
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    let rootPaneID = try XCTUnwrap(surface.controller.focusedPaneId)
    _ = surface.performSplitRight(targetPaneContentID: "pane-1")
    surface.controller.focusPane(rootPaneID)
    return (runtime, surface)
  }
}

actor RecordingTmuxCommandRunner: TmuxCommandRunning {
  private struct Waiter {
    let continuation: CheckedContinuation<Void, any Error>
    let timeoutTask: Task<Void, Never>
  }

  var outputs = RecordingTmuxOutputs.available(socketPath: "/private/tmp/tmux-501/default")
  var error: TmuxCommandExecutionError?
  var selectPaneError: TmuxCommandExecutionError?
  private(set) var commands: [RecordingTmuxCommand] = []
  private var suspendAllCommands = false
  private var suspendedCommandNames: Set<String> = []
  private var releasedCommandNames: Set<String> = []
  private var enteredCommandNames: Set<String> = []
  private var commandEntryWaiters: [String: [UUID: Waiter]] = [:]
  private var commandReleaseWaiters: [String: [CheckedContinuation<Void, Never>]] = [:]

  func setOutputs(_ outputs: RecordingTmuxOutputs) {
    self.outputs = outputs
  }

  func setError(_ error: TmuxCommandExecutionError?) {
    self.error = error
  }

  func setSelectPaneError(_ error: TmuxCommandExecutionError?) {
    selectPaneError = error
  }

  func suspendNextCommand(named commandName: String) {
    releasedCommandNames.remove(commandName)
    suspendedCommandNames.insert(commandName)
  }

  func setCommandDelay(nanoseconds: UInt64) {
    suspendAllCommands = nanoseconds > 0
    guard !suspendAllCommands else {
      return
    }
    let waiters = commandReleaseWaiters.values.flatMap { $0 }
    commandReleaseWaiters.removeAll()
    for waiter in waiters {
      waiter.resume()
    }
  }

  func commandSnapshot() -> [RecordingTmuxCommand] {
    commands
  }

  func resetCommands() {
    commands = []
    enteredCommandNames = []
  }

  func waitForCommandEntry(named commandName: String, timeout: TimeInterval = 10) async throws {
    if enteredCommandNames.contains(commandName) {
      return
    }
    let waiterID = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, any Error>) in
        let timeoutTask = commandWaitTimeoutTask(
          commandName: commandName,
          waiterID: waiterID,
          timeout: timeout
        )
        commandEntryWaiters[commandName, default: [:]][waiterID] = Waiter(
          continuation: continuation,
          timeoutTask: timeoutTask
        )
      }
    } onCancel: {
      Task {
        await self.cancelCommandWait(
          commandName: commandName,
          waiterID: waiterID
        )
      }
    }
  }

  func waitForCommand(named commandName: String) async throws {
    try await waitForCommandEntry(named: commandName)
  }

  func releaseCommand(named commandName: String) {
    let wasArmed = suspendedCommandNames.remove(commandName) != nil
    let waiters = commandReleaseWaiters.removeValue(forKey: commandName) ?? []
    if waiters.isEmpty, !wasArmed {
      releasedCommandNames.insert(commandName)
    }
    for waiter in waiters {
      waiter.resume()
    }
  }

  func run(_ request: TmuxCommandRequest) async -> TmuxCommandResult {
    let command = RecordingTmuxCommand(request: request)
    commands.append(command)
    if let commandName = command.commandName {
      enteredCommandNames.insert(commandName)
      let entryWaiters =
        commandEntryWaiters.removeValue(forKey: commandName).map { Array($0.values) } ?? []
      for waiter in entryWaiters {
        waiter.timeoutTask.cancel()
        waiter.continuation.resume()
      }
      if suspendedCommandNames.remove(commandName) != nil || suspendAllCommands {
        await withCheckedContinuation { continuation in
          if releasedCommandNames.remove(commandName) != nil {
            continuation.resume()
          } else {
            commandReleaseWaiters[commandName, default: []].append(continuation)
          }
        }
      }
    }
    if let error {
      return .failure(error)
    }
    if request.argv.contains(where: { $0.contains("select-pane") }), let selectPaneError {
      return .failure(selectPaneError)
    }
    if request.argv.contains("select-window"), let target = target(in: request.argv) {
      outputs.clientWindowID = target
    }
    if request.argv.contains("if-shell"), let directionFlag = directionFlag(in: request.argv) {
      let activePaneID = outputs.clientPaneID
      outputs.movePane(from: target(in: request.argv), directionFlag: directionFlag)
      let outcome = outputs.clientPaneID == activePaneID ? "edge" : "moved"
      return .success("\(outcome)|\(outputs.clientPaneID)\n")
    }
    if request.argv.contains("select-pane") {
      let directionFlag = directionFlag(in: request.argv)
      if let directionFlag {
        outputs.movePane(from: target(in: request.argv), directionFlag: directionFlag)
      } else if let target = target(in: request.argv) {
        outputs.clientPaneID = target
      }
    }
    return .success(outputs.output(for: request.argv))
  }

  private func commandWaitTimeoutTask(
    commandName: String,
    waiterID: UUID,
    timeout: TimeInterval
  ) -> Task<Void, Never> {
    Task.detached { [weak self] in
      try? await Task.sleep(for: .seconds(timeout))
      guard !Task.isCancelled else {
        return
      }
      await self?.timeoutCommandWait(
        commandName: commandName,
        waiterID: waiterID
      )
    }
  }

  private func timeoutCommandWait(
    commandName: String,
    waiterID: UUID
  ) {
    let waiter = removeCommandWaiter(commandName: commandName, waiterID: waiterID)
    guard let waiter else {
      return
    }
    releaseCommand(named: commandName)
    waiter.continuation.resume(
      throwing: DeterministicTmuxTestWaitError.timedOut(
        "tmux command entry: \(commandName)"
      ))
  }

  private func cancelCommandWait(
    commandName: String,
    waiterID: UUID
  ) {
    let waiter = removeCommandWaiter(commandName: commandName, waiterID: waiterID)
    guard let waiter else {
      return
    }
    waiter.timeoutTask.cancel()
    releaseCommand(named: commandName)
    waiter.continuation.resume(throwing: CancellationError())
  }

  private func removeCommandWaiter(
    commandName: String,
    waiterID: UUID
  ) -> Waiter? {
    commandEntryWaiters[commandName]?.removeValue(forKey: waiterID)
  }

  private func target(in argv: [String]) -> String? {
    guard let index = argv.firstIndex(of: "-t"), argv.indices.contains(index + 1) else {
      return nil
    }
    return argv[index + 1]
  }

  private func directionFlag(in argv: [String]) -> String? {
    if let index = argv.firstIndex(of: "select-pane") {
      return argv.dropFirst(index + 1).first { ["-L", "-R", "-U", "-D"].contains($0) }
    }
    return argv.lazy
      .filter { $0.contains("select-pane") }
      .flatMap { $0.split(separator: " ").map(String.init) }
      .first { ["-L", "-R", "-U", "-D"].contains($0) }
  }
}

private enum DeterministicTmuxTestWaitError: Error {
  case timedOut(String)
  case missingResult(String)
}

struct RecordingTmuxCommand: Equatable {
  var argv: [String]
  var selector: RecordingTmuxSelector?
  var commandName: String?
  var target: String?
  var clientTarget: String?

  init(request: TmuxCommandRequest) {
    argv = request.argv
    if let index = argv.firstIndex(of: "-S"), argv.indices.contains(index + 1) {
      selector = .socketPath(argv[index + 1])
    } else if let index = argv.firstIndex(of: "-L"), argv.indices.contains(index + 1) {
      selector = .socketName(argv[index + 1])
    }
    commandName =
      ["display-message", "list-sessions", "list-windows", "list-panes", "list-clients"]
      .first { argv.contains($0) }
      ?? ["switch-client", "select-window", "select-pane"].first { commandName in
        argv.contains(where: { $0.contains(commandName) })
      }
    if let index = argv.firstIndex(of: "-t"), argv.indices.contains(index + 1) {
      target = argv[index + 1]
    }
    if let index = argv.firstIndex(of: "-c"), argv.indices.contains(index + 1) {
      clientTarget = argv[index + 1]
    }
  }
}

enum RecordingTmuxSelector: Equatable {
  case socketPath(String)
  case socketName(String)
}

struct RecordingTmuxOutputs {
  var socketPath: String
  var clients: [String]
  var clientRows: [String]?
  var clientSessionID = "$1"
  var clientWindowID = "@2"
  var clientPaneID = "%3"
  var clientTarget = "client-1"
  var helperPaneID = "%3"
  var extraActiveWindowPaneID: String?
  var proofValuesByPaneID: [String: String]?
  var activePaneCWD = "/repo"
  var listedPaneCWD = "/repo"
  var staleDisplayPaneAfterMove = false
  var isZoomed = false
  var parseFailure = false

  static func available(
    socketPath: String,
    clients: [String] = ["pane_tty\u{1F}/dev/ttys001"],
    clientRows: [String]? = nil,
    clientSessionID: String = "$1",
    clientWindowID: String = "@2",
    clientPaneID: String = "%3",
    clientTarget: String = "client-1",
    helperPaneID: String = "%3",
    extraActiveWindowPaneID: String? = nil,
    proofValuesByPaneID: [String: String]? = nil,
    activePaneCWD: String = "/repo",
    listedPaneCWD: String = "/repo",
    staleDisplayPaneAfterMove: Bool = false,
    isZoomed: Bool = false
  ) -> RecordingTmuxOutputs {
    RecordingTmuxOutputs(
      socketPath: socketPath,
      clients: clients,
      clientRows: clientRows,
      clientSessionID: clientSessionID,
      clientWindowID: clientWindowID,
      clientPaneID: clientPaneID,
      clientTarget: clientTarget,
      helperPaneID: helperPaneID,
      extraActiveWindowPaneID: extraActiveWindowPaneID,
      proofValuesByPaneID: proofValuesByPaneID,
      activePaneCWD: activePaneCWD,
      listedPaneCWD: listedPaneCWD,
      staleDisplayPaneAfterMove: staleDisplayPaneAfterMove,
      isZoomed: isZoomed
    )
  }

  private var displayPaneID: String {
    staleDisplayPaneAfterMove ? "%3" : clientPaneID
  }

  static func parseFailure(socketPath: String) -> RecordingTmuxOutputs {
    RecordingTmuxOutputs(socketPath: socketPath, clients: [], parseFailure: true)
  }

  func output(for argv: [String]) -> String {
    if parseFailure {
      return "malformed\n"
    }
    if argv.contains("display-message") {
      let target = target(in: argv)
      if !staleDisplayPaneAfterMove, target == helperPaneID, helperPaneID != clientPaneID {
        return paneRow(
          sessionID: "$9", windowID: "@9", paneID: helperPaneID, cwd: "/helper", isActive: true)
      }
      return paneRow(
        sessionID: clientSessionID,
        windowID: clientWindowID,
        paneID: displayPaneID,
        cwd: activePaneCWD,
        isActive: true
      )
    }
    if argv.contains("list-sessions") {
      return "$1\u{1F}main\u{1F}1\u{1F}1\n$2\u{1F}other\u{1F}0\u{1F}0\n"
    }
    if argv.contains("list-windows") {
      return
        "$1\u{1F}@2\u{1F}0\u{1F}editor\u{1F}1\n$1\u{1F}@5\u{1F}1\u{1F}logs\u{1F}0\n$2\u{1F}@9\u{1F}0\u{1F}other\u{1F}1\n"
    }
    if argv.contains("list-panes") {
      if argv.contains(where: { $0.contains("#{pane_left}") }) {
        var rows = [
          activeWindowPaneRow(
            windowID: clientWindowID,
            paneID: "%3",
            left: 0,
            top: 0,
            width: 80,
            height: 24,
            isActive: clientPaneID == "%3",
            isZoomed: isZoomed
          )
        ]
        if let extraActiveWindowPaneID, extraActiveWindowPaneID != "%3" {
          rows.append(
            activeWindowPaneRow(
              windowID: clientWindowID,
              paneID: extraActiveWindowPaneID,
              left: 80,
              top: 0,
              width: 80,
              height: 24,
              isActive: clientPaneID == extraActiveWindowPaneID,
              isZoomed: isZoomed
            )
          )
        }
        return rows.joined(separator: "\n") + "\n"
      }
      var rows = [
        paneRow(
          sessionID: "$1",
          windowID: clientWindowID,
          paneID: clientPaneID,
          cwd: listedPaneCWD,
          isActive: true
        )
      ]
      if let extraActiveWindowPaneID, extraActiveWindowPaneID != clientPaneID {
        rows.append(
          paneRow(
            sessionID: "$1",
            windowID: clientWindowID,
            paneID: extraActiveWindowPaneID,
            cwd: "/repo/extra",
            isActive: false
          )
        )
      }
      rows.append(
        contentsOf: [
          paneRow(
            sessionID: "$1", windowID: "@4", paneID: "%8", cwd: "/repo/other", isActive: false),
          paneRow(sessionID: "$2", windowID: "@9", paneID: "%9", cwd: "/elsewhere", isActive: true),
        ]
      )
      return rows.joined(separator: "\n") + "\n"
    }
    if argv.contains("list-clients") {
      if let clientRows {
        return clientRows.joined(separator: "\n") + (clientRows.isEmpty ? "" : "\n")
      }
      let renderedClients =
        proofValuesByPaneID.map {
          ["pane_tty\u{1F}\($0[clientPaneID] ?? "")"]
        } ?? clients
      return renderedClients.map { client in
        let parts = client.components(separatedBy: "\u{1F}")
        return
          "\(socketPath)\u{1F}default\u{1F}\(clientTarget)\u{1F}\(clientSessionID)\u{1F}\(clientWindowID)\u{1F}\(clientPaneID)\u{1F}\(parts[0])\u{1F}\(parts[1])"
      }.joined(separator: "\n") + (renderedClients.isEmpty ? "" : "\n")
    }
    return ""
  }

  mutating func movePane(from target: String?, directionFlag: String) {
    guard let extraActiveWindowPaneID else {
      return
    }
    let sourcePaneID = target?.hasPrefix("@") == true ? clientPaneID : target ?? clientPaneID
    switch directionFlag {
    case "-R" where sourcePaneID == helperPaneID:
      clientPaneID = extraActiveWindowPaneID
    case "-D" where sourcePaneID == helperPaneID:
      clientPaneID = extraActiveWindowPaneID
    case "-L" where sourcePaneID == extraActiveWindowPaneID:
      clientPaneID = helperPaneID
    case "-U" where sourcePaneID == extraActiveWindowPaneID:
      clientPaneID = helperPaneID
    default:
      break
    }
  }

  private func target(in argv: [String]) -> String? {
    guard let index = argv.firstIndex(of: "-t"), argv.indices.contains(index + 1) else {
      return nil
    }
    return argv[index + 1]
  }

  private func paneRow(
    sessionID: String,
    windowID: String,
    paneID: String,
    cwd: String,
    isActive: Bool
  ) -> String {
    "\(sessionID)\u{1F}\(windowID)\u{1F}\(paneID)\u{1F}0\u{1F}\(isActive ? "1" : "0")\u{1F}\(cwd)\u{1F}zsh\u{1F}4321\u{1F}editor"
  }

  private func activeWindowPaneRow(
    windowID: String,
    paneID: String,
    left: Int,
    top: Int,
    width: Int,
    height: Int,
    isActive: Bool,
    isZoomed: Bool
  ) -> String {
    "\(windowID)\u{1F}\(paneID)\u{1F}\(left)\u{1F}\(top)\u{1F}\(width)\u{1F}\(height)\u{1F}\(isActive ? "1" : "0")\u{1F}\(isZoomed ? "1" : "0")"
  }
}
