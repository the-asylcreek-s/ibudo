import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
extension TerminalRuntimeClosePolicyTests {

  func testPrepareExistingTerminalsCanDeferRestoredSessionLaunches() {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/tmp/ibudo-close-policy"
    )
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let bootstrap = TerminalRuntimeBootstrap(
      registry: registry,
      defaultTerminalCWD: "/tmp/ibudo-close-policy"
    )

    bootstrap.prepareExistingTerminals(in: store, launchMode: .deferRestoredSession)

    XCTAssertEqual(adapter.prepareRequests, [])
  }

  func testMissingOwnerProcessExitRecordsRegistryExitWithoutCrashing() throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let lines = InMemoryTraceLineSink()
    let runtime = try Self.runtime(adapter: adapter, lineSink: lines.enqueue)

    adapter.emitProcessExit("missing-pane", status: .exited(code: 0))

    XCTAssertNil(runtime.terminalRuntimeRegistry.debugSnapshot(for: "missing-pane"))
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [])
    XCTAssertEqual(
      runtime.selectedWorkspaceTabStore.selectedTab?.paneContents.map(\.id), ["pane-1"])
    XCTAssertTrue(lines.lines.contains { $0.contains("terminal.lifecycle.process_exit_stale") })
  }
}

private final class InMemoryTraceLineSink: @unchecked Sendable {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }
}
