import AppKit
import IbudoCore
import XCTest

@testable import IbudoTerminalRuntime

@MainActor
final class GhosttyTerminalRuntimeSPMTests: XCTestCase {
  func testGhosttySPMAdapterRetainsRequestedLaunchContext() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty")

    let result = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 2,
        requestedCWD: "/tmp/ghostty-cwd",
        environment: [
          "CUSTOM_FLAG": "1",
          "IBUDO_PANE_ID": paneID.rawValue,
        ],
        profileID: "default"
      )
    )

    XCTAssertEqual(result, .prepared(paneID, state: .pendingSurface))
    XCTAssertEqual(
      adapter.hostView(for: paneID).accessibilityIdentifier(),
      "ibudo-ghostty-terminal-pane-ghostty"
    )
    XCTAssertEqual(adapter.debugSnapshot(for: paneID)?.requestedCWD, "/tmp/ghostty-cwd")
    XCTAssertEqual(
      adapter.debugSnapshot(for: paneID)?.environmentKeys,
      ["CUSTOM_FLAG", "IBUDO_PANE_ID"]
    )
  }

  func testGhosttySPMAdapterRequiresConfirmationBeforeClosingRunningShell() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty")

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    switch adapter.close(paneID, reason: .userRequested) {
    case .requiresConfirmation(let prompt):
      XCTAssertEqual(prompt.id, "terminal-close-pane-ghostty")
      XCTAssertEqual(prompt.title, "Close Terminal?")
    default:
      XCTFail("Expected close confirmation for running Ghostty terminal")
    }
    XCTAssertEqual(adapter.debugSnapshot(for: paneID)?.state, .running)

    XCTAssertEqual(
      adapter.close(paneID, reason: .userConfirmed("terminal-close-pane-ghostty")),
      .closed(paneID)
    )
    XCTAssertEqual(adapter.debugSnapshot(for: paneID)?.state, .closing)
  }

  func testGhosttySPMAdapterReportsSurfaceCreationFailure() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty")
    var lifecycleEvents: [(PaneContentID, TerminalRuntimeState, TerminalRuntimeFailureCode?)] = []
    adapter.lifecycleHandler = { paneContentID, state, failureCode in
      lifecycleEvents.append((paneContentID, state, failureCode))
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )

    adapter.recordSurfaceCreationFailure(
      for: paneID,
      code: .terminalSurfaceCreationFailed
    )

    XCTAssertEqual(adapter.debugSnapshot(for: paneID)?.state, .failed)
    XCTAssertEqual(adapter.debugSnapshot(for: paneID)?.failureCode, .terminalSurfaceCreationFailed)
    XCTAssertEqual(lifecycleEvents.count, 1)
    XCTAssertEqual(lifecycleEvents.first?.0, paneID)
    XCTAssertEqual(lifecycleEvents.first?.1, .failed)
    XCTAssertEqual(lifecycleEvents.first?.2, .terminalSurfaceCreationFailed)
  }

  func testGhosttySPMAdapterReturnsDiagnosticHostAfterSurfaceFailure() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty")

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    let liveHost = adapter.hostView(for: paneID)
    adapter.recordSurfaceCreationFailure(
      for: paneID,
      code: .terminalSurfaceCreationFailed
    )
    let failedHost = adapter.hostView(for: paneID)

    XCTAssertNotIdentical(failedHost, liveHost)
    XCTAssertEqual(
      failedHost.accessibilityIdentifier(),
      "ibudo-ghostty-terminal-failed-pane-ghostty"
    )
    XCTAssertEqual((failedHost as? NSTextField)?.stringValue, "Terminal failed to start")
  }

  func testGhosttySPMAdapterReportsUnknownExitWhenCloseHasNoChildExitMetadata() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty-exit")
    var reports: [(PaneContentID, TerminalProcessExitReport)] = []
    adapter.processExitHandler = { paneContentID, report in
      reports.append((paneContentID, report))
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    adapter.terminalDidClose(paneID, processAlive: false)

    XCTAssertEqual(adapter.debugSnapshot(for: paneID)?.state, .closing)
    XCTAssertEqual(reports.map(\.0), [paneID])
    XCTAssertEqual(
      reports.map(\.1),
      [.unknown(source: .ghosttyCloseWithoutExitMetadata)]
    )
  }

  func testGhosttySPMAdapterReportsUnknownExitAfterConfirmedClose() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty-exit")
    var reports: [TerminalProcessExitReport] = []
    adapter.processExitHandler = { _, report in
      reports.append(report)
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    XCTAssertEqual(
      adapter.close(paneID, reason: .userConfirmed("terminal-close-pane-ghostty-exit")),
      .closed(paneID)
    )
    adapter.terminalDidClose(paneID, processAlive: false)
    adapter.terminalDidClose(paneID, processAlive: false)

    XCTAssertEqual(reports, [.unknown(source: .ghosttyCloseWithoutExitMetadata)])
  }

  func testGhosttySPMAdapterReportsUnknownExitAfterAliveCloseCallback() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty-exit")
    var reports: [TerminalProcessExitReport] = []
    adapter.processExitHandler = { _, report in
      reports.append(report)
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    adapter.terminalDidClose(paneID, processAlive: true)
    adapter.terminalDidClose(paneID, processAlive: false)
    adapter.terminalDidClose(paneID, processAlive: false)

    XCTAssertEqual(reports, [.unknown(source: .ghosttyCloseWithoutExitMetadata)])
  }

  func testGhosttySPMAdapterUsesChildExitMetadataWhenAvailableBeforeClose() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty-exit")
    var reports: [(PaneContentID, TerminalProcessExitReport)] = []
    adapter.processExitHandler = { paneContentID, report in
      reports.append((paneContentID, report))
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    adapter.terminalDidAttachSurface(paneID)
    adapter.terminalDidReceiveChildExit(
      paneID,
      exitCode: 7,
      runtimeMilliseconds: 320
    )

    XCTAssertEqual(reports.count, 0)

    adapter.terminalDidClose(paneID, processAlive: false)

    XCTAssertEqual(reports.map(\.0), [paneID])
    XCTAssertEqual(
      reports.map(\.1),
      [
        TerminalProcessExitReport(
          status: .exited(code: 7),
          runtimeDurationNanos: 320_000_000,
          source: .ghosttyChildExited
        )
      ]
    )
  }

  func testGhosttySPMAdapterUsesChildExitMetadataReceivedAfterConfirmedClose() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty-exit")
    var reports: [TerminalProcessExitReport] = []
    adapter.processExitHandler = { _, report in
      reports.append(report)
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    XCTAssertEqual(
      adapter.close(paneID, reason: .userConfirmed("terminal-close-pane-ghostty-exit")),
      .closed(paneID)
    )
    adapter.terminalDidReceiveChildExit(
      paneID,
      exitCode: 7,
      runtimeMilliseconds: 320
    )

    XCTAssertEqual(reports.count, 0)

    adapter.terminalDidClose(paneID, processAlive: false)

    XCTAssertEqual(
      reports,
      [
        TerminalProcessExitReport(
          status: .exited(code: 7),
          runtimeDurationNanos: 320_000_000,
          source: .ghosttyChildExited
        )
      ]
    )
  }

  func testGhosttySPMAdapterEmitsProcessExitOnlyOnce() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty-exit")
    var reports: [TerminalProcessExitReport] = []
    adapter.processExitHandler = { _, report in
      reports.append(report)
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    adapter.terminalDidClose(paneID, processAlive: false)
    adapter.terminalDidClose(paneID, processAlive: false)

    XCTAssertEqual(reports.count, 1)
    XCTAssertEqual(reports.first, .unknown(source: .ghosttyCloseWithoutExitMetadata))
  }

  func testGhosttySPMAdapterDoesNotReportExitWhenCloseSaysProcessStillAlive() {
    let adapter = GhosttyTerminalRuntimeAdapter()
    let paneID = PaneContentID("pane-ghostty-exit")
    var reports: [TerminalProcessExitReport] = []
    adapter.processExitHandler = { _, report in
      reports.append(report)
    }

    _ = adapter.prepare(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ghostty-cwd"
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    adapter.terminalDidClose(paneID, processAlive: true)

    XCTAssertEqual(adapter.debugSnapshot(for: paneID)?.state, .closing)
    XCTAssertEqual(reports, [])
  }
}
