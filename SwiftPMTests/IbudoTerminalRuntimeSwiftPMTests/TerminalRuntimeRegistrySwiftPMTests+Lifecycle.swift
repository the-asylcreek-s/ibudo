import AppKit
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
extension TerminalRuntimeRegistryTests {
  @Test func testFocusingAnotherLiveHandleBlursPreviousHandleFirst() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let first = launchRequest(paneContentID: "pane-1")
    let second = launchRequest(paneContentID: "pane-2")

    _ = registry.prepareLocalTerminal(first)
    _ = registry.prepareLocalTerminal(second)
    registry.focus(first.paneContentID)
    registry.focus(second.paneContentID)

    #expect(adapter.focusedPaneContentIDs == ["pane-1", "pane-2"])
    #expect(adapter.blurredPaneContentIDs == ["pane-1"])
  }

  @Test func testDestroyBlursFocusedHandleBeforeDestroyingIt() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    registry.focus(request.paneContentID)
    registry.destroy(request.paneContentID)

    #expect(adapter.blurredPaneContentIDs == [request.paneContentID])
    #expect(adapter.destroyedPaneContentIDs == [request.paneContentID])
  }

  @Test func testCloseRoutesOnceForLiveHandle() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    let first = registry.close(request.paneContentID, reason: .userRequested)
    let second = registry.close(request.paneContentID, reason: .userRequested)

    #expect(first == .closed(request.paneContentID))
    #expect(second == .closed(request.paneContentID))
    #expect(adapter.closedPaneContentIDs == [request.paneContentID])
    #expect(registry.debugSnapshot(for: request.paneContentID)?.state == .closing)
  }

  @Test func testCancelCloseRestoresLiveHandleWhenPaneCloseIsRejected() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    _ = registry.close(request.paneContentID, reason: .userRequested)
    registry.cancelClose(request.paneContentID)

    #expect(adapter.closedPaneContentIDs == [request.paneContentID])
    #expect(registry.debugSnapshot(for: request.paneContentID)?.state == .running)
    registry.focus(request.paneContentID)
    #expect(adapter.focusedPaneContentIDs == [request.paneContentID])
  }

  @Test func testCancelCloseNotifiesAdapterWhenPaneCloseIsRejected() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    _ = registry.close(request.paneContentID, reason: .userRequested)
    registry.cancelClose(request.paneContentID)

    #expect(adapter.cancelledPaneContentIDs == [request.paneContentID])
  }

  @Test func testFailedCloseUpdatesStateAndFailureCode() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()
    adapter.closeResults[request.paneContentID] = .failed(
      .init(code: .terminalRuntimeUnavailable, paneContentID: request.paneContentID)
    )

    _ = registry.prepareLocalTerminal(request)
    let result = registry.close(request.paneContentID, reason: .userRequested)

    XCTAssertEqual(
      result,
      .failed(.init(code: .terminalRuntimeUnavailable, paneContentID: request.paneContentID))
    )
    #expect(registry.debugSnapshot(for: request.paneContentID)?.state == .failed)
    XCTAssertEqual(
      registry.debugSnapshot(for: request.paneContentID)?.failureCode,
      .terminalRuntimeUnavailable
    )
  }

  @Test func testRepeatedFailedCloseWithMismatchedPaneIDReportsRequestedPaneID() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()
    adapter.closeResults[request.paneContentID] = .failed(
      .init(code: .terminalRuntimeUnavailable, paneContentID: PaneContentID("other-pane"))
    )

    _ = registry.prepareLocalTerminal(request)
    let first = registry.close(request.paneContentID, reason: .userRequested)
    let second = registry.close(request.paneContentID, reason: .userRequested)

    XCTAssertEqual(
      first,
      .failed(.init(code: .terminalHandleMismatch, paneContentID: request.paneContentID))
    )
    #expect(first == second)
    XCTAssertEqual(
      registry.debugSnapshot(for: request.paneContentID)?.failureCode,
      .terminalHandleMismatch
    )
  }

  @Test func testPrepareAfterFailedCloseReportsFailedStateAndFailureCode() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()
    adapter.closeResults[request.paneContentID] = .failed(
      .init(code: .terminalRuntimeUnavailable, paneContentID: request.paneContentID)
    )

    _ = registry.prepareLocalTerminal(request)
    _ = registry.close(request.paneContentID, reason: .userRequested)
    let result = registry.prepareLocalTerminal(request)

    #expect(result.state == .failed)
    #expect(result.failureCode == .terminalRuntimeUnavailable)
  }

  @Test func testDebugSnapshotIncludesRegistryStateFailureAndAdapterState() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    adapter.snapshots[request.paneContentID] = TerminalRuntimeDebugSnapshot(
      paneContentID: request.paneContentID,
      state: .waitingForSize
    )

    let liveSnapshot = registry.debugSnapshot(for: request.paneContentID)

    #expect(liveSnapshot?.paneContentID == request.paneContentID)
    #expect(liveSnapshot?.state == .running)
    #expect(liveSnapshot?.adapterState == .waitingForSize)

    let failedRequest = launchRequest(paneContentID: PaneContentID("pane-failed"))
    adapter.prepareResults[failedRequest.paneContentID] = .failed(
      .init(code: .terminalRuntimeUnavailable, paneContentID: failedRequest.paneContentID)
    )

    let failed = registry.prepareLocalTerminal(failedRequest)

    #expect(failed.state == .failed)
    #expect(failed.failureCode == .terminalRuntimeUnavailable)
    XCTAssertEqual(
      registry.debugSnapshot(for: failedRequest.paneContentID)?.failureCode,
      .terminalRuntimeUnavailable
    )
  }

  @Test func testAdapterLifecycleCallbackUpdatesRegistryStateAndTrace() {
    let adapter = RecordingTerminalRuntimeAdapter()
    var events: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(adapter: adapter) { event in
      events.append(event)
    }
    let request = launchRequest()
    adapter.prepareResults[request.paneContentID] = .prepared(
      request.paneContentID,
      state: .pendingSurface
    )

    let prepared = registry.prepareLocalTerminal(request)
    #expect(prepared.state == .pendingSurface)
    #expect(!registry.isRunning(request.paneContentID))

    events.removeAll()
    adapter.emitLifecycle(request.paneContentID, state: .running)

    #expect(registry.isRunning(request.paneContentID))
    #expect(registry.debugSnapshot(for: request.paneContentID)?.state == .running)
    #expect(registry.prepareLocalTerminal(request).state == .running)
    #expect(events.map(\.name) == ["terminal.lifecycle.surface_created"])
    #expect(events.first?.workspaceTabID == request.workspaceTabID)
    #expect(events.first?.paneContentID == request.paneContentID)
    #expect(events.first?.requestedCWD == request.requestedCWD)
    #expect(events.first?.state == .running)

    events.removeAll()
    adapter.emitLifecycle(request.paneContentID, state: .pendingSurface)

    #expect(!registry.isRunning(request.paneContentID))
    #expect(registry.debugSnapshot(for: request.paneContentID)?.state == .pendingSurface)
    #expect(events.map(\.name) == ["terminal.lifecycle.surface_pending"])
    #expect(events.first?.state == .pendingSurface)
  }

  @Test func testAdapterLifecycleCallbackReportsSurfaceFailure() {
    let adapter = RecordingTerminalRuntimeAdapter()
    var events: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(adapter: adapter) { event in
      events.append(event)
    }
    let request = launchRequest()
    adapter.prepareResults[request.paneContentID] = .prepared(
      request.paneContentID,
      state: .pendingSurface
    )

    _ = registry.prepareLocalTerminal(request)

    events.removeAll()
    adapter.emitLifecycle(
      request.paneContentID,
      state: .failed,
      failureCode: .terminalRuntimeUnavailable
    )

    #expect(!registry.isRunning(request.paneContentID))
    #expect(registry.debugSnapshot(for: request.paneContentID)?.state == .failed)
    XCTAssertEqual(
      registry.debugSnapshot(for: request.paneContentID)?.failureCode,
      .terminalRuntimeUnavailable
    )
    #expect(registry.prepareLocalTerminal(request).state == .failed)
    XCTAssertEqual(
      registry.prepareLocalTerminal(request).failureCode,
      .terminalRuntimeUnavailable
    )
    #expect(events.map(\.name) == ["terminal.lifecycle.surface_failed"])
    #expect(events.first?.failureCode == .terminalRuntimeUnavailable)
  }

  @Test func testAdapterWorkingDirectoryCallbackReportsPaneCWD() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()
    var reports: [(PaneContentID, String)] = []

    registry.bindWorkingDirectoryHandler { paneContentID, cwd in
      reports.append((paneContentID, cwd))
    }
    _ = registry.prepareLocalTerminal(request)

    adapter.emitWorkingDirectory(request.paneContentID, cwd: "/tmp/project/subdir")

    XCTAssertEqual(
      reports.map { "\($0.0.rawValue)|\($0.1)" }, ["pane-terminal|/tmp/project/subdir"])
  }

}
