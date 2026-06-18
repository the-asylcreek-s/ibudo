import IbudoCore
import Testing

@Suite("CoreContracts")
struct CoreContractSwiftPMTests {
  @Test
  func stableIdentifiersExposeRawValues() {
    #expect(WorkspaceID("workspace-1").rawValue == "workspace-1")
    #expect(WorkspaceTabID("tab-1").rawValue == "tab-1")
    #expect(PaneSlotID("slot-1").rawValue == "slot-1")
    #expect(PaneContentID("pane-1").rawValue == "pane-1")
  }

  @Test
  func paneKindsClassifyTerminalLikeSurfaces() {
    #expect(PaneKind.terminal.isTerminalLike)
    #expect(PaneKind.sshTerminal.isTerminalLike)
    #expect(!PaneKind.browser.isTerminalLike)
    #expect(!PaneKind.filePreview.isTerminalLike)
    #expect(!PaneKind.changes.isTerminalLike)
    #expect(!PaneKind.capturedPanel.isTerminalLike)
  }

  @Test
  func actionRequestsCarryStableActionIdentity() {
    let request = ActionRequest(id: "pane.split_right", payload: ["direction": .string("right")])

    #expect(request.id.rawValue == "pane.split_right")
    #expect(request.payload["direction"] == .string("right"))
  }

  @Test
  func diagnosticContractsUseDocumentedDomains() {
    #expect(DiagnosticDomain.storage.rawValue == "storage")
    #expect(DiagnosticSeverity.warning.rawValue == "warning")
    #expect(RecoveryKind.degraded.rawValue == "degraded")
  }
}
