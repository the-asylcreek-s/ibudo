import IbudoCore
import Testing

@Suite("TerminalPaneContractSwiftPMTests")
struct TerminalPaneContractSwiftPMTests {
  @Test
  func terminalPaneContextUsesRequestedCWDAsEffectiveCWDUntilReportedCWDExists() {
    let context = TerminalPaneContext(requestedCWD: "/tmp/project")

    #expect(context.reportedCWD == nil)
    #expect(context.effectiveCWD == "/tmp/project")
  }

  @Test
  func lastPaneExitPolicyDefaultsToNewTerminal() {
    #expect(TerminalLastPaneExitPolicy.default == .newTerminal)
  }
}
