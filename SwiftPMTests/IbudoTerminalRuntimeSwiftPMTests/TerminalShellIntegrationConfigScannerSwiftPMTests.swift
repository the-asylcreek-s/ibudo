import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

struct TerminalShellIntegrationConfigScannerSwiftPMTests {
  @Test func testReportsNilWhenShellIntegrationIsNotExplicit() {
    let configuration = EffectiveTerminalConfiguration(
      contents: "font-size = 17\n",
      fingerprint: "default",
      layerNames: ["ibudo_toml"]
    )

    #expect(TerminalShellIntegrationConfigScanner.explicitStatus(in: configuration) == nil)
  }

  @Test func testReportsDisabledForExplicitNoneOrFalse() {
    #expect(status(for: "shell-integration = none\n") == .disabled)
    #expect(status(for: "shell-integration = false\n") == .disabled)
  }

  @Test func testReportsRequestedForExplicitDetectOrTrue() {
    #expect(status(for: "shell-integration = detect\n") == .requested)
    #expect(status(for: "shell-integration = true\n") == .requested)
  }

  @Test func testPostRecursiveExplicitValueWinsOverPreRecursiveValue() {
    let configuration = EffectiveTerminalConfiguration(
      contents: "shell-integration = detect\nshell-integration = none\n",
      fingerprint: "sandwich",
      layerNames: ["ibudo_defaults", "runtime_overrides"],
      preRecursiveContents: "shell-integration = none\n",
      postRecursiveContents: "shell-integration = detect\n"
    )

    #expect(TerminalShellIntegrationConfigScanner.explicitStatus(in: configuration) == .requested)
  }

  @Test func testIgnoresConfigFileRecursionWhenScanningShellIntegration() {
    let configuration = EffectiveTerminalConfiguration(
      contents: #"config-file = "/Users/example/.config/ghostty/config""#,
      fingerprint: "import-only",
      layerNames: ["imported_ghostty"],
      preRecursiveContents: #"config-file = "/Users/example/.config/ghostty/config""#,
      postRecursiveContents: ""
    )

    #expect(TerminalShellIntegrationConfigScanner.explicitStatus(in: configuration) == nil)
  }

  private func status(for contents: String) -> TerminalShellIntegrationStatus? {
    TerminalShellIntegrationConfigScanner.explicitStatus(
      in: EffectiveTerminalConfiguration(
        contents: contents,
        fingerprint: "config",
        layerNames: ["ibudo_toml"]
      )
    )
  }
}
