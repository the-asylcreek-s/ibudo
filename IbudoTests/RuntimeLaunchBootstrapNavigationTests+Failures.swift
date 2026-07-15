import Bonsplit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapNavigationTests {
  func testNvimTimeoutStopsBeforeTmuxAndIbudoPaneFocus() async throws {
    let traces = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let rpc = NavigationRecordingNvimRPCClient(navigationResult: .failure(.timeout))
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: .available(extraActiveWindowPaneID: "%7", activePaneCurrentCommand: "nvim")
    )
    let (runtime, _) = try makeRuntime(rpc: rpc, tmux: tmux, lineSink: traces.enqueue)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    try registerNvim(runtime, paneID: paneID, capabilities: [.tryMove], tmuxPaneID: "%3")
    try await registerTmux(runtime, tmux, paneID: paneID)
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, paneID)
    assertFailedNavigation(result, diagnosticCode: .failedNvimRPC)
    let commands = await tmux.selectPaneCommands()
    XCTAssertTrue(commands.isEmpty)
    XCTAssertTrue(
      traces.lines.contains { $0.contains(ToolPaneNavigationDiagnosticCase.failedNvimRPC.rawValue) }
    )
  }

  func testStaleNvimSourceStopsBeforeTmuxAndIbudoPaneFocus() async throws {
    let traces = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: .available(extraActiveWindowPaneID: "%7", activePaneCurrentCommand: "nvim")
    )
    let (runtime, _) = try makeRuntime(tmux: tmux, lineSink: traces.enqueue)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    try registerNvim(
      runtime,
      paneID: paneID,
      capabilities: [.tryMove],
      tmuxPaneID: "%3",
      staleAfter: Date().addingTimeInterval(-1).timeIntervalSince1970
    )
    try await registerTmux(runtime, tmux, paneID: paneID)
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, paneID)
    assertUnavailableNavigation(result, diagnosticCode: .rejectedStaleRequest)
    let commands = await tmux.selectPaneCommands()
    XCTAssertTrue(commands.isEmpty)
    XCTAssertTrue(
      traces.lines.contains {
        $0.contains(ToolPaneNavigationDiagnosticCase.rejectedStaleRequest.rawValue)
      })
  }

  func testNvimSourceMismatchStopsBeforeTmuxAndIbudoPaneFocus() async throws {
    let traces = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: .available(extraActiveWindowPaneID: "%7", activePaneCurrentCommand: "nvim")
    )
    let (runtime, _) = try makeRuntime(tmux: tmux, lineSink: traces.enqueue)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    try registerNvim(runtime, paneID: paneID, capabilities: [.tryMove], tmuxPaneID: "%3")
    try await registerTmux(runtime, tmux, paneID: paneID)
    let context = runtime.currentActionContext(focusedWindowID: "window-1")
    try registerNvim(
      runtime,
      paneID: paneID,
      capabilities: [.tryMove],
      instanceID: "replacement",
      tmuxPaneID: "%3"
    )
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_right"),
      context: context
    )

    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, paneID)
    assertUnavailableNavigation(result, diagnosticCode: .rejectedSourceMismatch)
    let commands = await tmux.selectPaneCommands()
    XCTAssertTrue(commands.isEmpty)
    XCTAssertTrue(
      traces.lines.contains {
        $0.contains(ToolPaneNavigationDiagnosticCase.rejectedSourceMismatch.rawValue)
      })
  }

  func testTmuxCommandFailureStopsBeforeIbudoPaneFocus() async throws {
    let traces = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: .available(
        extraActiveWindowPaneID: "%7", selectPaneResult: .failure(.commandFailed(1)))
    )
    let (runtime, _) = try makeRuntime(tmux: tmux, lineSink: traces.enqueue)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    try await registerTmux(runtime, tmux, paneID: paneID)
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, paneID)
    assertFailedNavigation(result, diagnosticCode: .failedTmuxCommand)
    let commands = await tmux.selectPaneCommands()
    XCTAssertEqual(commands.count, 1)
    XCTAssertTrue(
      traces.lines.contains {
        $0.contains(ToolPaneNavigationDiagnosticCase.failedTmuxCommand.rawValue)
      })
  }

  func testTmuxCommandTimeoutStopsBeforeIbudoPaneFocus() async throws {
    let traces = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let suspension = NavigationTmuxCommandSuspension(target: .selectPane)
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: .available(extraActiveWindowPaneID: "%7")
    )
    let (runtime, _) = try makeRuntime(
      tmux: tmux,
      tmuxNavigationWait: suspension.timeoutWait,
      lineSink: traces.enqueue
    )
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    try await registerTmux(runtime, tmux, paneID: paneID)
    await tmux.setSuspension(suspension)
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertNil(suspension.failure)
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, paneID)
    assertFailedNavigation(result, diagnosticCode: .failedTmuxCommand)
    XCTAssertTrue(
      traces.lines.contains {
        $0.contains(ToolPaneNavigationDiagnosticCase.failedTmuxCommand.rawValue)
      })
  }

  func testTmuxPreflightRefreshTimeoutStopsBeforeSelectPaneAndIbudoPaneFocus() async throws {
    let traces = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let suspension = NavigationTmuxCommandSuspension(target: .refresh)
    let tmux = NavigationRecordingTmuxCommandRunner(
      outputs: .available(extraActiveWindowPaneID: "%7")
    )
    let (runtime, _) = try makeRuntime(
      tmux: tmux,
      tmuxNavigationWait: suspension.timeoutWait,
      lineSink: traces.enqueue
    )
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    try await registerTmux(runtime, tmux, paneID: paneID)
    await tmux.setSuspension(suspension)
    await runtime.waitForPendingTmuxWork()
    await tmux.resetCommands()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertNil(suspension.failure)
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, paneID)
    assertFailedNavigation(result, diagnosticCode: .failedTmuxCommand)
    let commands = await tmux.selectPaneCommands()
    XCTAssertTrue(commands.isEmpty)
    XCTAssertTrue(
      traces.lines.contains {
        $0.contains(ToolPaneNavigationDiagnosticCase.failedTmuxCommand.rawValue)
      })
  }

  func testUnavailableSourceEndpointRecordsDiagnosticAndContinuesToIbudoPaneFocus() async throws {
    let traces = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let (runtime, _) = try makeRuntime(lineSink: traces.enqueue)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "pane.focus_right"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus_right")))
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, "pane-2")
    XCTAssertTrue(
      traces.lines.contains {
        $0.contains(ToolPaneNavigationDiagnosticCase.unavailableEndpoint.rawValue)
      })
  }

  private func assertUnavailableNavigation(
    _ result: ActionDispatchResult,
    diagnosticCode: ToolPaneNavigationDiagnosticCase,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    guard case .unavailable(let unavailable) = result else {
      XCTFail("Expected unavailable result, got \(result)", file: file, line: line)
      return
    }
    XCTAssertEqual(unavailable.diagnosticCode, diagnosticCode.rawValue, file: file, line: line)
  }

  private func assertFailedNavigation(
    _ result: ActionDispatchResult,
    diagnosticCode: ToolPaneNavigationDiagnosticCase,
    file: StaticString = #filePath,
    line: UInt = #line
  ) {
    guard case .failed(let failure) = result else {
      XCTFail("Expected failed result, got \(result)", file: file, line: line)
      return
    }
    XCTAssertEqual(
      failure.diagnostic.diagnosticCode, diagnosticCode.rawValue, file: file, line: line)
  }
}

final class NavigationTmuxCommandSuspension: @unchecked Sendable {
  enum Target: Equatable {
    case selectPane
    case refresh
  }

  private let target: Target
  private let entered = DispatchSemaphore(value: 0)
  private let lock = NSLock()
  private var suspendedContinuation: CheckedContinuation<Void, Never>?
  private var shouldRelease = false
  private var waitInvocationCount = 0
  private var waitFailure: String?

  var failure: String? {
    lock.withLock { waitFailure }
  }

  init(target: Target) {
    self.target = target
  }

  func matches(_ command: NavigationTmuxCommand) -> Bool {
    switch target {
    case .selectPane:
      command.commandName == "select-pane"
    case .refresh:
      command.commandName != "select-pane"
    }
  }

  func enterAndWaitForRelease() async {
    entered.signal()
    await withCheckedContinuation { continuation in
      if installSuspendedContinuation(continuation) {
        continuation.resume()
      }
    }
  }

  func timeoutWait(_ semaphore: DispatchSemaphore, _: TimeInterval) -> Bool {
    let invocation = lock.withLock {
      waitInvocationCount += 1
      return waitInvocationCount
    }
    if target == .selectPane, invocation == 1 {
      guard semaphore.wait(timeout: .now() + 10) == .success else {
        recordWaitFailure("Timed out waiting for tmux navigation preflight")
        return false
      }
      return true
    }
    guard entered.wait(timeout: .now() + 10) == .success else {
      recordWaitFailure("Timed out waiting for suspended tmux navigation command")
      releaseSuspension()
      return false
    }
    releaseSuspension()
    return false
  }

  private func installSuspendedContinuation(
    _ continuation: CheckedContinuation<Void, Never>
  ) -> Bool {
    lock.withLock {
      guard !shouldRelease else {
        return true
      }
      suspendedContinuation = continuation
      return false
    }
  }

  private func recordWaitFailure(_ failure: String) {
    lock.withLock {
      waitFailure = failure
    }
  }

  private func releaseSuspension() {
    lock.lock()
    shouldRelease = true
    let suspendedContinuation = suspendedContinuation
    self.suspendedContinuation = nil
    lock.unlock()
    suspendedContinuation?.resume()
  }

}
