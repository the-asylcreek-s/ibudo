import IbudoCore
import Testing

@Suite("CoreContracts")
struct CoreContractSwiftPMTests {

  @Test
  func paneKindsClassifyTerminalLikeSurfaces() {
    #expect(PaneKind.terminal.isTerminalLike)
    #expect(PaneKind.sshTerminal.isTerminalLike)
    #expect(!PaneKind.browser.isTerminalLike)
    #expect(!PaneKind.filePreview.isTerminalLike)
    #expect(!PaneKind.diff.isTerminalLike)
    #expect(!PaneKind.capturedPanel.isTerminalLike)
  }

  @Test
  func storedPaneKindsReadThePreRenameDiffKind() {
    #expect(PaneKind.diff.rawValue == "diff")
    #expect(PaneKind(persistedRawValue: "changes") == .diff)
    #expect(PaneKind(persistedRawValue: "diff") == .diff)
    #expect(PaneKind(persistedRawValue: "terminal") == .terminal)
    #expect(PaneKind(persistedRawValue: "unknown") == nil)
    #expect(PaneKind(rawValue: "changes") == nil)
  }

  @Test
  func diagnosticContractsUseDocumentedDomains() {
    #expect(DiagnosticDomain.storage.rawValue == "storage")
    #expect(DiagnosticSeverity.warning.rawValue == "warning")
    #expect(RecoveryKind.degraded.rawValue == "degraded")
  }
}
