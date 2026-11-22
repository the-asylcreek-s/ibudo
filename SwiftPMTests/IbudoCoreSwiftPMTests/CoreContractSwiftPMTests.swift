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
    #expect(!PaneKind.changes.isTerminalLike)
    #expect(!PaneKind.capturedPanel.isTerminalLike)
  }

  @Test
  func diagnosticContractsUseDocumentedDomains() {
    #expect(DiagnosticDomain.storage.rawValue == "storage")
    #expect(DiagnosticSeverity.warning.rawValue == "warning")
    #expect(RecoveryKind.degraded.rawValue == "degraded")
  }
}
