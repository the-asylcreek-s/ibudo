import Foundation
import Testing

@testable import IbudoStorage

@Suite("TerminalExitPolicyConfig")
struct TerminalExitPolicyConfigSwiftPMTests {
  @Test
  func loadsConfiguredLastPaneExitPolicy() throws {
    let config = try loadConfig(
      """
      [terminal]
      when_last_pane_exits = "close_workspace_tab"
      """)

    #expect(config.terminal.whenLastPaneExits == .closeWorkspaceTab)
  }

  private func loadConfig(_ source: String) throws -> IbudoConfig {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-terminal-exit-policy-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("config.toml")
    try source.write(to: url, atomically: true, encoding: .utf8)

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.state == .loaded)
    #expect(result.diagnostics.isEmpty)
    return result.config
  }
}
