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

  @Test
  func loadsNewItemPositionsAndDefaultsToEnd() throws {
    let defaults = try loadConfig("[terminal]")
    #expect(defaults.terminal.newPanePosition == .end)
    #expect(defaults.terminal.newTabPosition == .end)

    let config = try loadConfig(
      """
      [terminal]
      new_pane_position = "after_current"
      new_tab_position = "after_current"
      """)
    #expect(config.terminal.newPanePosition == .afterCurrent)
    #expect(config.terminal.newTabPosition == .afterCurrent)
  }

  @Test
  func toolDiscoveryDefaultsOnAndCanBeTurnedOff() throws {
    #expect(try loadConfig("[terminal]").terminal.toolDiscovery)
    #expect(try loadConfig("[terminal]\ntool_discovery = false").terminal.toolDiscovery == false)
  }

  @Test(arguments: ["new_pane_position", "new_tab_position"])
  func rejectsAnInvalidNewItemPosition(key: String) throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-new-item-position-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("config.toml")
    try "[terminal]\n\(key) = \"start\"\n".write(to: url, atomically: true, encoding: .utf8)

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.state != .loaded)
    #expect(result.diagnostics.contains { $0.location == "terminal.\(key)" })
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
