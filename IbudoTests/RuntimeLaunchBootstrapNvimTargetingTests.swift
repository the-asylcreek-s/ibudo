import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@testable import IbudoAppShell

@MainActor
final class RuntimeLaunchBootstrapNvimTargetingTests: XCTestCase {
  func makeRuntime(
    rpc: NvimTargetingRecordingRPCClient = NvimTargetingRecordingRPCClient(),
    tmux: NvimTargetingTmuxCommandRunner = NvimTargetingTmuxCommandRunner(),
    lineSink: @escaping @Sendable (String) -> Void = { _ in }
  ) throws -> IbudoRuntime {
    try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lineSink),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      nvimRPCClient: rpc,
      tmuxCommandRunner: tmux
    )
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
  }

}

final class NvimTargetingRecordingRPCClient: NvimRPCClient, @unchecked Sendable {
  private(set) var openFileRequests: [NvimRPCOpenFileRequest] = []

  func openFile(_ request: NvimRPCOpenFileRequest) -> Result<Void, NvimRPCOpenFileFailure> {
    openFileRequests.append(request)
    return .success(())
  }
}

actor NvimTargetingTmuxCommandRunner: TmuxCommandRunning {
  private var outputs: NvimTargetingTmuxOutputs

  init(
    outputs: NvimTargetingTmuxOutputs = .available()
  ) {
    self.outputs = outputs
  }

  func setClientPaneID(_ paneID: String) {
    outputs.clientPaneID = paneID
  }

  func run(_ request: TmuxCommandRequest) async -> TmuxCommandResult {
    .success(TmuxBatchTestArgv.output(for: request.argv, single: outputs.output(for:)))
  }
}

struct NvimTargetingTmuxOutputs {
  var socketPath = "/private/tmp/tmux-501/default"
  var serverPID = 12345
  var clients: [String]?
  var clientSessionID = "$1"
  var clientWindowID = "@2"
  var clientPaneID = "%3"
  var extraActiveWindowPaneID: String?
  var activePaneCurrentCommand = "zsh"

  static func available(
    clients: [String]? = nil,
    extraActiveWindowPaneID: String? = nil,
    activePaneCurrentCommand: String = "zsh"
  ) -> NvimTargetingTmuxOutputs {
    NvimTargetingTmuxOutputs(
      clients: clients,
      extraActiveWindowPaneID: extraActiveWindowPaneID,
      activePaneCurrentCommand: activePaneCurrentCommand
    )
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
        paneID: clientPaneID,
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

}
