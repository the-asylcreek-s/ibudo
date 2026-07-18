import Bonsplit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@testable import IbudoAppShell

@MainActor
final class RuntimeLaunchBootstrapNavigationTests: XCTestCase {
  func makeRuntime(
    rpc: NavigationRecordingNvimRPCClient = NavigationRecordingNvimRPCClient(),
    tmux: NavigationRecordingTmuxCommandRunner = NavigationRecordingTmuxCommandRunner(),
    tmuxNavigationWait: @escaping @Sendable (DispatchSemaphore, TimeInterval) -> Bool = {
      semaphore, timeout in
      semaphore.wait(timeout: .now() + timeout) == .success
    },
    lineSink: @escaping @Sendable (String) -> Void = { _ in }
  ) throws -> (runtime: IbudoRuntime, surface: BonsplitWorkspaceTabSurface) {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lineSink),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      nvimRPCClient: rpc,
      tmuxCommandRunner: tmux,
      tmuxNavigationWait: tmuxNavigationWait
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    let rootPaneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    _ = surface.performSplitRight(targetPaneContentID: "pane-1")
    _ = surface.performFocus(paneContentID: rootPaneID)
    return (runtime, surface)
  }

  func registerNvim(
    _ runtime: IbudoRuntime,
    paneID: PaneContentID,
    capabilities: [NvimTerminalContextCapability],
    instanceID: String? = nil,
    tmuxPaneID: String? = nil,
    directory: URL? = nil,
    staleAfter: TimeInterval? = nil
  ) throws {
    let directory = try directory ?? runtimeTemporaryDirectory()
    let surfaceIdentity: NvimTerminalSurfaceIdentity =
      tmuxPaneID.map {
        .tmux(
          NvimTmuxTerminalSurfaceIdentity(
            socketPath: "/private/tmp/tmux-501/default",
            serverPID: 12345,
            tmuxPaneID: $0
          )
        )
      } ?? .local
    runtime.recordNvimTerminalContextProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: directory.path,
        instanceID: instanceID ?? "nvim-\(paneID.rawValue)",
        bufferFilePaths: [directory.appendingPathComponent("buffer.swift").path],
        rpcAddress: "/tmp/ibudo-\(paneID.rawValue)-nvim.sock",
        tmuxPaneID: tmuxPaneID,
        surfaceIdentity: surfaceIdentity,
        supportedOpenModes: [.currentWindow, .verticalSplit, .horizontalSplit],
        nvimCapabilities: capabilities,
        lastSeenAt: Date(),
        staleAfter: staleAfter ?? Date().addingTimeInterval(60).timeIntervalSince1970
      ),
      for: paneID
    )
  }

  func registerTmux(
    _ runtime: IbudoRuntime,
    _ tmux: NavigationRecordingTmuxCommandRunner,
    paneID: PaneContentID
  ) async throws {
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTabID)
    XCTAssertTrue(
      runtime.recordTmuxIdentityHint(
        TmuxTerminalIdentityHint(
          workspaceTabID: tabID,
          paneContentID: paneID,
          socketPath: "/private/tmp/tmux-501/default",
          tmuxPaneID: "%3",
          serverPID: 12345,
          focusedTerminalProofSource: "pane_tty",
          focusedTerminalProofValue: "/dev/ttys001",
          observedAt: Date()
        ),
        instanceID: "tmux-\(paneID.rawValue)"
      )
    )
    await runtime.refreshFocusedTmuxTerminalContext()
    XCTAssertEqual(
      runtime.terminalContextProviderSnapshot().tmuxProvider(for: paneID).status,
      .available
    )
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()
  }

  func assertNativeTmuxMovement(
    _ command: NavigationTmuxCommand?,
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

final class NavigationRecordingNvimRPCClient: NvimRPCClient, @unchecked Sendable {
  private let navigationResult: Result<NvimRPCNavigationOutcome, NvimRPCNavigationFailure>
  private(set) var openFileRequests: [NvimRPCOpenFileRequest] = []
  private(set) var navigationRequests: [NvimRPCNavigationRequest] = []

  init(
    navigationResult: Result<NvimRPCNavigationOutcome, NvimRPCNavigationFailure> = .success(
      .unavailable)
  ) {
    self.navigationResult = navigationResult
  }

  func openFile(_ request: NvimRPCOpenFileRequest) -> Result<Void, NvimRPCOpenFileFailure> {
    openFileRequests.append(request)
    return .success(())
  }

  func navigate(_ request: NvimRPCNavigationRequest)
    -> Result<NvimRPCNavigationOutcome, NvimRPCNavigationFailure>
  {
    navigationRequests.append(request)
    return navigationResult
  }
}

actor NavigationRecordingTmuxCommandRunner: TmuxCommandRunning {
  private var outputs: NavigationTmuxOutputs
  private var suspension: NavigationTmuxCommandSuspension?
  private var commands: [NavigationTmuxCommand] = []

  init(
    outputs: NavigationTmuxOutputs = .available(),
    suspension: NavigationTmuxCommandSuspension? = nil
  ) {
    self.outputs = outputs
    self.suspension = suspension
  }

  func commandSnapshot() -> [NavigationTmuxCommand] {
    commands
  }

  func selectPaneCommands() -> [NavigationTmuxCommand] {
    commands.filter { command in
      command.argv.contains(where: { $0.contains("select-pane") })
    }
  }

  func resetCommands() {
    commands = []
  }

  func setClientPaneID(_ paneID: String) {
    outputs.clientPaneID = paneID
  }

  func setSuspension(_ suspension: NavigationTmuxCommandSuspension) {
    self.suspension = suspension
  }

  func run(_ request: TmuxCommandRequest) async -> TmuxCommandResult {
    let command = NavigationTmuxCommand(request: request)
    commands.append(command)
    if let suspension, suspension.matches(command) {
      await suspension.enterAndWaitForRelease()
      return .failure(.timeout)
    }
    if request.argv.contains(where: { $0.contains("select-pane") }) {
      if let selectPaneResult = outputs.selectPaneResult {
        return selectPaneResult
      }
      if request.argv.contains("if-shell"), let directionFlag = directionFlag(in: request.argv) {
        let activePaneID = outputs.clientPaneID
        outputs.movePane(from: target(in: request.argv), directionFlag: directionFlag)
        let outcome = outputs.clientPaneID == activePaneID ? "edge" : "moved"
        return .success("\(outcome)|\(outputs.clientPaneID)\n")
      }
      if let directionFlag = directionFlag(in: request.argv) {
        outputs.movePane(from: target(in: request.argv), directionFlag: directionFlag)
      } else if outputs.exactSelectPaneUpdatesActivePane, let target = target(in: request.argv) {
        outputs.clientPaneID = target
      }
    }
    return .success(outputs.output(for: request.argv))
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

struct NavigationTmuxCommand: Equatable {
  let argv: [String]
  let commandName: String?

  init(request: TmuxCommandRequest) {
    argv = request.argv
    let requestArgv = request.argv
    commandName =
      ["display-message", "list-sessions", "list-windows", "list-panes", "list-clients"]
      .first { requestArgv.contains($0) }
      ?? ["switch-client", "select-window", "select-pane"].first { commandName in
        requestArgv.contains(where: { $0.contains(commandName) })
      }
  }
}

struct NavigationTmuxOutputs {
  var socketPath = "/private/tmp/tmux-501/default"
  var serverPID = 12345
  var clients: [String]?
  var clientSessionID = "$1"
  var clientWindowID = "@2"
  var clientPaneID = "%3"
  var extraActiveWindowPaneID: String?
  var extraPaneIsLeftEdge = false
  var movesOnSelectPane = true
  var exactSelectPaneUpdatesActivePane = true
  var staleDisplayPaneAfterMove = false
  var nativeDirectionalPaneID: String?
  var activePaneCurrentCommand = "zsh"
  var isZoomed = false
  var selectPaneResult: TmuxCommandResult?

  static func available(
    clients: [String]? = nil,
    extraActiveWindowPaneID: String? = nil,
    extraPaneIsLeftEdge: Bool = false,
    movesOnSelectPane: Bool = true,
    exactSelectPaneUpdatesActivePane: Bool = true,
    staleDisplayPaneAfterMove: Bool = false,
    nativeDirectionalPaneID: String? = nil,
    activePaneCurrentCommand: String = "zsh",
    isZoomed: Bool = false,
    selectPaneResult: TmuxCommandResult? = nil
  ) -> NavigationTmuxOutputs {
    NavigationTmuxOutputs(
      clients: clients,
      extraActiveWindowPaneID: extraActiveWindowPaneID,
      extraPaneIsLeftEdge: extraPaneIsLeftEdge,
      movesOnSelectPane: movesOnSelectPane,
      exactSelectPaneUpdatesActivePane: exactSelectPaneUpdatesActivePane,
      staleDisplayPaneAfterMove: staleDisplayPaneAfterMove,
      nativeDirectionalPaneID: nativeDirectionalPaneID,
      activePaneCurrentCommand: activePaneCurrentCommand,
      isZoomed: isZoomed,
      selectPaneResult: selectPaneResult
    )
  }

  private var displayPaneID: String {
    staleDisplayPaneAfterMove ? "%3" : clientPaneID
  }

  func output(for argv: [String]) -> String {
    if argv.contains("#{pid}|#{pane_id}"),
      let targetIndex = argv.firstIndex(of: "-t"),
      argv.indices.contains(targetIndex + 1)
    {
      return "\(serverPID)|\(argv[targetIndex + 1])\n"
    }
    if argv.contains("display-message") {
      return paneRow(
        sessionID: clientSessionID,
        windowID: clientWindowID,
        paneID: displayPaneID,
        isActive: true
      )
    }
    if argv.contains("list-sessions") {
      return "\(clientSessionID)\u{1F}main\u{1F}1\u{1F}1\n"
    }
    if argv.contains("list-windows") {
      return "\(clientSessionID)\u{1F}\(clientWindowID)\u{1F}0\u{1F}editor\u{1F}1\n"
    }
    if argv.contains("list-panes") {
      if argv.contains(where: { $0.contains("#{pane_left}") }) {
        let clientLeft = extraPaneIsLeftEdge ? 80 : 0
        let extraLeft = extraPaneIsLeftEdge ? 0 : 80
        var rows = [
          activeWindowPaneRow(
            paneID: "%3",
            left: clientLeft,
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
              paneID: extraActiveWindowPaneID,
              left: extraLeft,
              top: 0,
              width: 80,
              height: 24,
              isActive: clientPaneID == extraActiveWindowPaneID,
              isZoomed: isZoomed
            ))
        }
        return rows.joined(separator: "\n") + "\n"
      }
      var rows = [
        paneRow(
          sessionID: clientSessionID,
          windowID: clientWindowID,
          paneID: clientPaneID,
          isActive: true
        )
      ]
      if let extraActiveWindowPaneID, extraActiveWindowPaneID != clientPaneID {
        rows.append(
          paneRow(
            sessionID: clientSessionID,
            windowID: clientWindowID,
            paneID: extraActiveWindowPaneID,
            isActive: false
          ))
      }
      return rows.joined(separator: "\n") + "\n"
    }
    if argv.contains("list-clients") {
      if let clients {
        return clients.joined(separator: "\n") + (clients.isEmpty ? "" : "\n")
      }
      return
        "\(socketPath)\u{1F}default\u{1F}client-1\u{1F}\(clientSessionID)\u{1F}\(clientWindowID)\u{1F}\(clientPaneID)\u{1F}pane_tty\u{1F}/dev/ttys001\n"
    }
    return ""
  }

  mutating func movePane(from target: String?, directionFlag: String) {
    guard movesOnSelectPane else {
      return
    }
    if let nativeDirectionalPaneID {
      clientPaneID = nativeDirectionalPaneID
      return
    }
    guard let extraActiveWindowPaneID else {
      return
    }
    let sourcePaneID = target?.hasPrefix("@") == true ? clientPaneID : target ?? clientPaneID
    switch directionFlag {
    case "-R" where sourcePaneID == "%3":
      clientPaneID = extraActiveWindowPaneID
    case "-L" where sourcePaneID == extraActiveWindowPaneID:
      clientPaneID = "%3"
    default:
      break
    }
  }

  private func paneRow(
    sessionID: String,
    windowID: String,
    paneID: String,
    isActive: Bool
  ) -> String {
    let command = paneID == clientPaneID ? activePaneCurrentCommand : "zsh"
    return
      "\(sessionID)\u{1F}\(windowID)\u{1F}\(paneID)\u{1F}0\u{1F}\(isActive ? "1" : "0")\u{1F}/repo\u{1F}\(command)\u{1F}4321\u{1F}editor"
  }

  private func activeWindowPaneRow(
    paneID: String,
    left: Int,
    top: Int,
    width: Int,
    height: Int,
    isActive: Bool,
    isZoomed: Bool
  ) -> String {
    "\(clientWindowID)\u{1F}\(paneID)\u{1F}\(left)\u{1F}\(top)\u{1F}\(width)\u{1F}\(height)\u{1F}\(isActive ? "1" : "0")\u{1F}\(isZoomed ? "1" : "0")"
  }
}
