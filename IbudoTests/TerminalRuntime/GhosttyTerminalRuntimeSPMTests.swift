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
}
