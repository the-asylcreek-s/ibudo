import XCTest

@testable import IbudoCore

final class CoreContractTests: XCTestCase {
  func testStableIdentifiersExposeRawValues() {
    XCTAssertEqual(WorkspaceID("workspace-1").rawValue, "workspace-1")
    XCTAssertEqual(WorkspaceTabID("tab-1").rawValue, "tab-1")
    XCTAssertEqual(PaneSlotID("slot-1").rawValue, "slot-1")
    XCTAssertEqual(PaneContentID("pane-1").rawValue, "pane-1")
  }

  func testPaneKindsClassifyTerminalLikeSurfaces() {
    XCTAssertTrue(PaneKind.terminal.isTerminalLike)
    XCTAssertTrue(PaneKind.sshTerminal.isTerminalLike)
    XCTAssertFalse(PaneKind.browser.isTerminalLike)
    XCTAssertFalse(PaneKind.filePreview.isTerminalLike)
    XCTAssertFalse(PaneKind.changes.isTerminalLike)
    XCTAssertFalse(PaneKind.capturedPanel.isTerminalLike)
  }

  func testActionRequestsCarryStableActionIdentity() {
    let request = ActionRequest(id: "pane.split_right", payload: ["direction": .string("right")])

    XCTAssertEqual(request.id.rawValue, "pane.split_right")
    XCTAssertEqual(request.payload["direction"], .string("right"))
  }

  func testDiagnosticContractsUseDocumentedDomains() {
    XCTAssertEqual(DiagnosticDomain.storage.rawValue, "storage")
    XCTAssertEqual(DiagnosticSeverity.warning.rawValue, "warning")
    XCTAssertEqual(RecoveryKind.degraded.rawValue, "degraded")
  }
}
