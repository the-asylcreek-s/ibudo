import AppKit
import IbudoCore
import XCTest

@testable import IbudoTerminalRuntime

@MainActor
final class TerminalRuntimeRegistryTests: XCTestCase {
  func testPrepareIsIdempotentForLivePaneContentID() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    let first = registry.prepareLocalTerminal(request)
    let second = registry.prepareLocalTerminal(request)

    XCTAssertEqual(first.handleID, second.handleID)
    XCTAssertEqual(first.state, .running)
    XCTAssertEqual(second.state, .running)
    XCTAssertEqual(adapter.prepareCallCount, 1)
  }

  func testDestroyedHandleIsRetiredAndNotPreparedAgain() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    registry.destroy(request.paneContentID)
    let retired = registry.prepareLocalTerminal(request)

    XCTAssertEqual(retired.handleID, request.paneContentID)
    XCTAssertEqual(retired.state, .destroyed)
    XCTAssertEqual(adapter.prepareCallCount, 1)
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [request.paneContentID])
  }

  func testStaleProcessExitAfterDestroyIsIgnored() {
    let adapter = RecordingTerminalRuntimeAdapter()
    var events: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(adapter: adapter) { event in
      events.append(event)
    }
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    registry.destroy(request.paneContentID)
    events.removeAll()
    registry.processExited(request.paneContentID, status: .exited(code: 0))

    XCTAssertEqual(registry.debugSnapshot(for: request.paneContentID)?.state, .destroyed)
    XCTAssertEqual(adapter.closeCallCount, 0)
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [request.paneContentID])
    XCTAssertEqual(
      events,
      [
        TerminalRuntimeTraceEvent(
          name: "terminal.lifecycle.process_exit_stale",
          workspaceTabID: request.workspaceTabID,
          paneContentID: request.paneContentID,
          requestedCWD: request.requestedCWD,
          state: .destroyed
        )
      ]
    )
  }

  func testStaleProcessExitForMissingPaneIsIgnoredAndTraced() {
    let adapter = RecordingTerminalRuntimeAdapter()
    var events: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(adapter: adapter) { event in
      events.append(event)
    }
    let paneContentID = PaneContentID("missing-pane")

    registry.processExited(paneContentID, status: .exited(code: 0))

    XCTAssertNil(registry.debugSnapshot(for: paneContentID))
    XCTAssertEqual(adapter.closeCallCount, 0)
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [])
    XCTAssertEqual(
      events,
      [
        TerminalRuntimeTraceEvent(
          name: "terminal.lifecycle.process_exit_stale",
          paneContentID: paneContentID,
          state: .destroyed
        )
      ]
    )
  }

  func testHostViewAfterDestroyDoesNotAskAdapterToRecreateHost() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    _ = registry.hostView(for: request.paneContentID)
    registry.destroy(request.paneContentID)
    let retiredHost = registry.hostView(for: request.paneContentID)

    XCTAssertEqual(adapter.hostCreationCount, 1)
    XCTAssertEqual(retiredHost.accessibilityIdentifier(), "ibudo-terminal-retired-pane-terminal")
  }

  func testHostViewAfterProcessExitReturnsRetiredHostInsteadOfCachedLiveHost() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    let liveHost = registry.hostView(for: request.paneContentID)
    registry.processExited(request.paneContentID, status: .exited(code: 0))
    let retiredHost = registry.hostView(for: request.paneContentID)

    XCTAssertEqual(adapter.hostCreationCount, 1)
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [request.paneContentID])
    XCTAssertNotIdentical(retiredHost, liveHost)
    XCTAssertEqual(retiredHost.accessibilityIdentifier(), "ibudo-terminal-retired-pane-terminal")
  }

  func testHostViewAfterSurfaceFailureReturnsAdapterFailedHostInsteadOfCachedLiveHost() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()
    adapter.prepareResults[request.paneContentID] = .prepared(
      request.paneContentID,
      state: .pendingSurface
    )

    _ = registry.prepareLocalTerminal(request)
    let liveHost = registry.hostView(for: request.paneContentID)
    adapter.emitLifecycle(
      request.paneContentID,
      state: .failed,
      failureCode: .terminalSurfaceCreationFailed
    )
    let failedHost = registry.hostView(for: request.paneContentID)

    XCTAssertEqual(adapter.hostViewRequests, [request.paneContentID, request.paneContentID])
    XCTAssertNotIdentical(failedHost, liveHost)
    XCTAssertEqual(failedHost.accessibilityIdentifier(), "ibudo-terminal-failed-pane-terminal")
  }

  func testHostViewForUnpreparedPaneDoesNotAskAdapterOrCacheRetiredHost() {
    let adapter = RecordingTerminalRuntimeAdapter()
    var events: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(adapter: adapter) { event in
      events.append(event)
    }
    let request = launchRequest()

    let retiredHost = registry.hostView(for: request.paneContentID)
    _ = registry.prepareLocalTerminal(request)
    let liveHost = registry.hostView(for: request.paneContentID)

    XCTAssertEqual(retiredHost.accessibilityIdentifier(), "ibudo-terminal-retired-pane-terminal")
    XCTAssertEqual(adapter.hostCreationCount, 1)
    XCTAssertNotIdentical(retiredHost, liveHost)
    XCTAssertEqual(
      events.first,
      TerminalRuntimeTraceEvent(
        name: "terminal.lifecycle.host_view_stale",
        paneContentID: request.paneContentID,
        state: .destroyed
      )
    )
  }

  func testPrepareFailsWhenAdapterReturnsMismatchedHandleID() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()
    adapter.prepareResults[request.paneContentID] = .running(PaneContentID("other-pane"))

    let result = registry.prepareLocalTerminal(request)

    XCTAssertEqual(result.handleID, request.paneContentID)
    XCTAssertEqual(result.state, .failed)
    XCTAssertEqual(result.failureCode, .terminalHandleMismatch)
    XCTAssertFalse(registry.isRunning(request.paneContentID))
    XCTAssertEqual(
      registry.debugSnapshot(for: request.paneContentID)?.failureCode,
      .terminalHandleMismatch
    )
  }

  func testPrepareFailureWithMismatchedPaneIDReportsRequestedPaneID() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()
    adapter.prepareResults[request.paneContentID] = .failed(
      .init(code: .terminalRuntimeUnavailable, paneContentID: PaneContentID("other-pane"))
    )

    let result = registry.prepareLocalTerminal(request)

    XCTAssertEqual(result.handleID, request.paneContentID)
    XCTAssertEqual(result.paneContentID, request.paneContentID)
    XCTAssertEqual(result.state, .failed)
    XCTAssertEqual(result.failureCode, .terminalHandleMismatch)
    XCTAssertEqual(
      registry.debugSnapshot(for: request.paneContentID)?.failureCode,
      .terminalHandleMismatch
    )
  }

  func testPreparePreservesAdapterReadinessStateBeforeRunning() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()
    adapter.prepareResults[request.paneContentID] = .prepared(
      request.paneContentID,
      state: .waitingForWindow
    )

    let result = registry.prepareLocalTerminal(request)

    XCTAssertEqual(result.handleID, request.paneContentID)
    XCTAssertEqual(result.state, .waitingForWindow)
    XCTAssertFalse(result.isRunning)
    XCTAssertFalse(registry.isRunning(request.paneContentID))
    XCTAssertEqual(registry.debugSnapshot(for: request.paneContentID)?.state, .waitingForWindow)
  }

  func testPrepareRejectsInvalidAdapterReadinessState() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()
    adapter.prepareResults[request.paneContentID] = .prepared(
      request.paneContentID,
      state: .destroyed
    )

    let result = registry.prepareLocalTerminal(request)

    XCTAssertEqual(result.handleID, request.paneContentID)
    XCTAssertEqual(result.state, .failed)
    XCTAssertEqual(result.failureCode, .terminalRuntimeUnavailable)
    XCTAssertFalse(registry.isRunning(request.paneContentID))
  }

  func testResizeRoutesToLiveHandleWithoutPreparingAgain() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    registry.resize(request.paneContentID, to: CGSize(width: 800, height: 600), scale: 2)

    XCTAssertEqual(adapter.prepareCallCount, 1)
    XCTAssertEqual(
      adapter.resizeRequests,
      [
        .init(paneContentID: request.paneContentID, size: CGSize(width: 800, height: 600), scale: 2)
      ])
  }

  func testFocusRoutesToLiveHandleWithoutPreparingAgain() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    registry.focus(request.paneContentID)

    XCTAssertEqual(adapter.prepareCallCount, 1)
    XCTAssertEqual(adapter.focusedPaneContentIDs, [request.paneContentID])
  }

  func testFocusingAnotherLiveHandleBlursPreviousHandleFirst() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let first = launchRequest(paneContentID: "pane-1")
    let second = launchRequest(paneContentID: "pane-2")

    _ = registry.prepareLocalTerminal(first)
    _ = registry.prepareLocalTerminal(second)
    registry.focus(first.paneContentID)
    registry.focus(second.paneContentID)

    XCTAssertEqual(adapter.focusedPaneContentIDs, ["pane-1", "pane-2"])
    XCTAssertEqual(adapter.blurredPaneContentIDs, ["pane-1"])
  }

  func testDestroyBlursFocusedHandleBeforeDestroyingIt() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    registry.focus(request.paneContentID)
    registry.destroy(request.paneContentID)

    XCTAssertEqual(adapter.blurredPaneContentIDs, [request.paneContentID])
    XCTAssertEqual(adapter.destroyedPaneContentIDs, [request.paneContentID])
  }

  func testCloseRoutesOnceForLiveHandle() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    let first = registry.close(request.paneContentID, reason: .userRequested)
    let second = registry.close(request.paneContentID, reason: .userRequested)

    XCTAssertEqual(first, .closed(request.paneContentID))
    XCTAssertEqual(second, .closed(request.paneContentID))
    XCTAssertEqual(adapter.closedPaneContentIDs, [request.paneContentID])
    XCTAssertEqual(registry.debugSnapshot(for: request.paneContentID)?.state, .closing)
  }

  func testCancelCloseRestoresLiveHandleWhenPaneCloseIsRejected() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    _ = registry.close(request.paneContentID, reason: .userRequested)
    registry.cancelClose(request.paneContentID)

    XCTAssertEqual(adapter.closedPaneContentIDs, [request.paneContentID])
    XCTAssertEqual(registry.debugSnapshot(for: request.paneContentID)?.state, .running)
    registry.focus(request.paneContentID)
    XCTAssertEqual(adapter.focusedPaneContentIDs, [request.paneContentID])
  }

  func testCancelCloseNotifiesAdapterWhenPaneCloseIsRejected() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    _ = registry.close(request.paneContentID, reason: .userRequested)
    registry.cancelClose(request.paneContentID)

    XCTAssertEqual(adapter.cancelledPaneContentIDs, [request.paneContentID])
  }

  func testFailedCloseUpdatesStateAndFailureCode() {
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
    XCTAssertEqual(registry.debugSnapshot(for: request.paneContentID)?.state, .failed)
    XCTAssertEqual(
      registry.debugSnapshot(for: request.paneContentID)?.failureCode,
      .terminalRuntimeUnavailable
    )
  }

  func testHostViewAfterFailedCloseReturnsAdapterFailedHostInsteadOfCachedLiveHost() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()
    adapter.closeResults[request.paneContentID] = .failed(
      .init(code: .terminalRuntimeUnavailable, paneContentID: request.paneContentID)
    )

    _ = registry.prepareLocalTerminal(request)
    let liveHost = registry.hostView(for: request.paneContentID)
    _ = registry.close(request.paneContentID, reason: .userRequested)
    let failedHost = registry.hostView(for: request.paneContentID)

    XCTAssertEqual(adapter.hostViewRequests, [request.paneContentID, request.paneContentID])
    XCTAssertNotIdentical(failedHost, liveHost)
    XCTAssertEqual(failedHost.accessibilityIdentifier(), "ibudo-terminal-failed-pane-terminal")
  }

  func testRepeatedFailedCloseWithMismatchedPaneIDReportsRequestedPaneID() {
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
    XCTAssertEqual(first, second)
    XCTAssertEqual(
      registry.debugSnapshot(for: request.paneContentID)?.failureCode,
      .terminalHandleMismatch
    )
  }

  func testPrepareAfterFailedCloseReportsFailedStateAndFailureCode() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()
    adapter.closeResults[request.paneContentID] = .failed(
      .init(code: .terminalRuntimeUnavailable, paneContentID: request.paneContentID)
    )

    _ = registry.prepareLocalTerminal(request)
    _ = registry.close(request.paneContentID, reason: .userRequested)
    let result = registry.prepareLocalTerminal(request)

    XCTAssertEqual(result.state, .failed)
    XCTAssertEqual(result.failureCode, .terminalRuntimeUnavailable)
  }

  func testDebugSnapshotIncludesRegistryStateFailureAndAdapterState() {
    let adapter = RecordingTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    adapter.snapshots[request.paneContentID] = TerminalRuntimeDebugSnapshot(
      paneContentID: request.paneContentID,
      state: .waitingForSize
    )

    let liveSnapshot = registry.debugSnapshot(for: request.paneContentID)

    XCTAssertEqual(liveSnapshot?.paneContentID, request.paneContentID)
    XCTAssertEqual(liveSnapshot?.state, .running)
    XCTAssertEqual(liveSnapshot?.adapterState, .waitingForSize)

    let failedRequest = launchRequest(paneContentID: PaneContentID("pane-failed"))
    adapter.prepareResults[failedRequest.paneContentID] = .failed(
      .init(code: .terminalRuntimeUnavailable, paneContentID: failedRequest.paneContentID)
    )

    let failed = registry.prepareLocalTerminal(failedRequest)

    XCTAssertEqual(failed.state, .failed)
    XCTAssertEqual(failed.failureCode, .terminalRuntimeUnavailable)
    XCTAssertEqual(
      registry.debugSnapshot(for: failedRequest.paneContentID)?.failureCode,
      .terminalRuntimeUnavailable
    )
  }

  func testTraceRecorderReceivesLifecycleEvents() {
    let adapter = RecordingTerminalRuntimeAdapter()
    var events: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(adapter: adapter) { event in
      events.append(event)
    }
    let request = launchRequest()

    _ = registry.prepareLocalTerminal(request)
    registry.focus(request.paneContentID)
    registry.resize(request.paneContentID, to: CGSize(width: 400, height: 300), scale: 1)
    _ = registry.close(request.paneContentID, reason: .userRequested)
    registry.destroy(request.paneContentID)

    XCTAssertEqual(
      events.map(\.name),
      [
        "terminal.lifecycle.prepare",
        "terminal.lifecycle.surface_created",
        "terminal.lifecycle.focus",
        "terminal.lifecycle.resize",
        "terminal.lifecycle.blur",
        "terminal.lifecycle.close",
        "terminal.lifecycle.destroy",
      ]
    )
    XCTAssertEqual(events.map(\.paneContentID), Array(repeating: request.paneContentID, count: 7))
    XCTAssertEqual(events.map(\.workspaceTabID), Array(repeating: request.workspaceTabID, count: 7))
    XCTAssertEqual(events.map(\.requestedCWD), Array(repeating: request.requestedCWD, count: 7))
  }

  func testPrepareTraceMapsSurfaceLifecycleStates() {
    let adapter = RecordingTerminalRuntimeAdapter()
    var events: [TerminalRuntimeTraceEvent] = []
    let registry = TerminalRuntimeRegistry(adapter: adapter) { event in
      events.append(event)
    }
    let pendingRequest = launchRequest(paneContentID: PaneContentID("pane-pending"))
    let runningRequest = launchRequest(paneContentID: PaneContentID("pane-running"))
    let failedRequest = launchRequest(paneContentID: PaneContentID("pane-failed"))
    adapter.prepareResults[pendingRequest.paneContentID] = .prepared(
      pendingRequest.paneContentID,
      state: .waitingForWindow
    )
    adapter.prepareResults[runningRequest.paneContentID] = .running(runningRequest.paneContentID)
    adapter.prepareResults[failedRequest.paneContentID] = .failed(
      .init(code: .terminalRuntimeUnavailable, paneContentID: failedRequest.paneContentID)
    )

    _ = registry.prepareLocalTerminal(pendingRequest)
    _ = registry.prepareLocalTerminal(runningRequest)
    _ = registry.prepareLocalTerminal(failedRequest)

    XCTAssertEqual(
      events.map(\.name),
      [
        "terminal.lifecycle.prepare",
        "terminal.lifecycle.surface_pending",
        "terminal.lifecycle.prepare",
        "terminal.lifecycle.surface_created",
        "terminal.lifecycle.prepare",
        "terminal.lifecycle.surface_failed",
      ]
    )
    XCTAssertEqual(events[1].workspaceTabID, pendingRequest.workspaceTabID)
    XCTAssertEqual(events[1].requestedCWD, "/tmp/project")
    XCTAssertEqual(events[5].failureCode, .terminalRuntimeUnavailable)
  }

  func testAdapterLifecycleCallbackUpdatesRegistryStateAndTrace() {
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
    XCTAssertEqual(prepared.state, .pendingSurface)
    XCTAssertFalse(registry.isRunning(request.paneContentID))

    events.removeAll()
    adapter.emitLifecycle(request.paneContentID, state: .running)

    XCTAssertTrue(registry.isRunning(request.paneContentID))
    XCTAssertEqual(registry.debugSnapshot(for: request.paneContentID)?.state, .running)
    XCTAssertEqual(registry.prepareLocalTerminal(request).state, .running)
    XCTAssertEqual(events.map(\.name), ["terminal.lifecycle.surface_created"])
    XCTAssertEqual(events.first?.workspaceTabID, request.workspaceTabID)
    XCTAssertEqual(events.first?.paneContentID, request.paneContentID)
    XCTAssertEqual(events.first?.requestedCWD, request.requestedCWD)
    XCTAssertEqual(events.first?.state, .running)

    events.removeAll()
    adapter.emitLifecycle(request.paneContentID, state: .pendingSurface)

    XCTAssertFalse(registry.isRunning(request.paneContentID))
    XCTAssertEqual(registry.debugSnapshot(for: request.paneContentID)?.state, .pendingSurface)
    XCTAssertEqual(events.map(\.name), ["terminal.lifecycle.surface_pending"])
    XCTAssertEqual(events.first?.state, .pendingSurface)
  }

  func testAdapterLifecycleCallbackReportsSurfaceFailure() {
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

    XCTAssertFalse(registry.isRunning(request.paneContentID))
    XCTAssertEqual(registry.debugSnapshot(for: request.paneContentID)?.state, .failed)
    XCTAssertEqual(
      registry.debugSnapshot(for: request.paneContentID)?.failureCode,
      .terminalRuntimeUnavailable
    )
    XCTAssertEqual(registry.prepareLocalTerminal(request).state, .failed)
    XCTAssertEqual(
      registry.prepareLocalTerminal(request).failureCode,
      .terminalRuntimeUnavailable
    )
    XCTAssertEqual(events.map(\.name), ["terminal.lifecycle.surface_failed"])
    XCTAssertEqual(events.first?.failureCode, .terminalRuntimeUnavailable)
  }

  func testAdapterWorkingDirectoryCallbackReportsPaneCWD() {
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

  func testTraceEventAttributesExcludeTerminalPayloads() {
    let request = launchRequest()
    let event = TerminalRuntimeTraceEvent(
      name: "terminal.lifecycle.prepare",
      workspaceTabID: request.workspaceTabID,
      paneContentID: request.paneContentID,
      requestedCWD: request.requestedCWD,
      state: .running,
      failureCode: nil
    )

    XCTAssertEqual(event.workspaceTabID, request.workspaceTabID)
    XCTAssertEqual(event.paneContentID, request.paneContentID)
    XCTAssertEqual(event.requestedCWD, request.requestedCWD)
    XCTAssertNil(event.attributes["terminal_output"])
    XCTAssertNil(event.attributes["byte_stream"])
    XCTAssertNil(event.attributes["environment"])
    XCTAssertNil(event.attributes["GITHUB_TOKEN"])
  }

  func testUnavailableAdapterFailsPrepareWithoutRunningShell() {
    let adapter = UnavailableTerminalRuntimeAdapter()
    let request = launchRequest()

    let result = adapter.prepare(request)

    XCTAssertEqual(
      result,
      .failed(.init(code: .terminalRuntimeUnavailable, paneContentID: request.paneContentID))
    )
    XCTAssertFalse(result.isRunning)
  }

  func testUnavailableAdapterHostIsDeterministic() {
    let adapter = UnavailableTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-terminal")

    let firstHost = adapter.hostView(for: paneID)
    let secondHost = adapter.hostView(for: paneID)

    XCTAssertIdentical(firstHost, secondHost)
    XCTAssertEqual(firstHost.accessibilityIdentifier(), "ibudo-terminal-unavailable-pane-terminal")
    XCTAssertEqual((firstHost as? NSTextField)?.stringValue, "Terminal runtime unavailable")
  }

  func testRegistryDoesNotCountUnavailablePrepareAsRunning() {
    let registry = TerminalRuntimeRegistry(adapter: UnavailableTerminalRuntimeAdapter())
    let request = launchRequest()

    let result = registry.prepare(request)

    XCTAssertFalse(result.isRunning)
    XCTAssertFalse(registry.isRunning(request.paneContentID))
    XCTAssertEqual(registry.debugSnapshot(for: request.paneContentID)?.state, .failed)
  }

  func testGhosttyAdapterDoesNotUseProcessGlobalEnvironmentMutation() throws {
    let root = repositoryRoot()
    let adapterPath = root.appendingPathComponent(
      "IbudoTerminalRuntime/Adapters/GhosttyTerminalRuntimeAdapter.swift"
    )
    let contents = try String(contentsOf: adapterPath, encoding: .utf8)

    let bannedPatterns = [
      #"\bTerminalLaunchEnvironmentScope\b"#,
      #"\bsetenv\s*\("#,
      #"\bunsetenv\s*\("#,
      #"\bputenv\s*\("#,
    ]

    XCTAssertEqual(
      bannedPatterns.filter { pattern in
        contents.range(of: pattern, options: .regularExpression) != nil
      },
      []
    )
  }

  private func repositoryRoot() -> URL {
    URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
  }

  private func launchRequest(
    paneContentID: PaneContentID = PaneContentID("pane-terminal")
  ) -> LocalTerminalLaunchRequest {
    return LocalTerminalLaunchRequest(
      workspaceTabID: WorkspaceTabID("tab-1"),
      paneContentID: paneContentID,
      paneIndex: 0,
      requestedCWD: "/tmp/project",
      environment: ["TERM": "xterm-256color"],
      profileID: "default"
    )
  }
}

@MainActor
private final class RecordingTerminalRuntimeAdapter: TerminalRuntimeAdapter,
  TerminalLifecycleReportingAdapter,
  TerminalWorkingDirectoryReportingAdapter,
  TerminalCloseCancellationAdapter
{
  var prepareCallCount = 0
  var closeCallCount = 0
  var hostCreationCount = 0
  var lifecycleHandler:
    (@MainActor (PaneContentID, TerminalRuntimeState, TerminalRuntimeFailureCode?) -> Void)?
  var workingDirectoryHandler: (@MainActor (PaneContentID, String) -> Void)?
  var prepareResults: [PaneContentID: TerminalAdapterPrepareResult] = [:]
  var closeResults: [PaneContentID: TerminalClosePolicyResult] = [:]
  var snapshots: [PaneContentID: TerminalRuntimeDebugSnapshot] = [:]
  var focusedPaneContentIDs: [PaneContentID] = []
  var blurredPaneContentIDs: [PaneContentID] = []
  var resizeRequests: [ResizeRequest] = []
  var hostViewRequests: [PaneContentID] = []
  var closedPaneContentIDs: [PaneContentID] = []
  var cancelledPaneContentIDs: [PaneContentID] = []
  var destroyedPaneContentIDs: [PaneContentID] = []
  private var hosts: [PaneContentID: NSView] = [:]
  private var failedPaneContentIDs: Set<PaneContentID> = []
  private var failedHosts: [PaneContentID: NSView] = [:]

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    prepareCallCount += 1
    return prepareResults[request.paneContentID] ?? .running(request.paneContentID)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    hostViewRequests.append(paneContentID)
    if failedPaneContentIDs.contains(paneContentID) {
      return failedHost(for: paneContentID)
    }
    if let host = hosts[paneContentID] {
      return host
    }

    let host = NSView()
    hosts[paneContentID] = host
    hostCreationCount += 1
    return host
  }

  func focus(_ paneContentID: PaneContentID) {
    focusedPaneContentIDs.append(paneContentID)
  }

  func blur(_ paneContentID: PaneContentID) {
    blurredPaneContentIDs.append(paneContentID)
  }

  func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {
    resizeRequests.append(.init(paneContentID: paneContentID, size: size, scale: scale))
  }

  func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    closeCallCount += 1
    closedPaneContentIDs.append(paneContentID)
    let result = closeResults[paneContentID] ?? .closed(paneContentID)
    if case .failed = result {
      failedPaneContentIDs.insert(paneContentID)
    }
    return result
  }

  func destroy(_ paneContentID: PaneContentID) {
    destroyedPaneContentIDs.append(paneContentID)
  }

  func cancelClose(_ paneContentID: PaneContentID) {
    cancelledPaneContentIDs.append(paneContentID)
  }

  func emitLifecycle(
    _ paneContentID: PaneContentID,
    state: TerminalRuntimeState,
    failureCode: TerminalRuntimeFailureCode? = nil
  ) {
    if state == .failed {
      failedPaneContentIDs.insert(paneContentID)
    } else {
      failedPaneContentIDs.remove(paneContentID)
    }
    lifecycleHandler?(paneContentID, state, failureCode)
  }

  func emitWorkingDirectory(_ paneContentID: PaneContentID, cwd: String) {
    workingDirectoryHandler?(paneContentID, cwd)
  }

  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    snapshots[paneContentID]
  }

  private func failedHost(for paneContentID: PaneContentID) -> NSView {
    if let host = failedHosts[paneContentID] {
      return host
    }
    let host = NSView()
    host.setAccessibilityIdentifier("ibudo-terminal-failed-\(paneContentID.rawValue)")
    failedHosts[paneContentID] = host
    return host
  }
}

private struct ResizeRequest: Equatable {
  var paneContentID: PaneContentID
  var size: CGSize
  var scale: CGFloat
}
