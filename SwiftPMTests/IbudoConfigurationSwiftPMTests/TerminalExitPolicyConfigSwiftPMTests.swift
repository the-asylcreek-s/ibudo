import Foundation
import Testing

@testable import IbudoStorage

@Suite("TerminalExitPolicyConfig")
struct TerminalExitPolicyConfigSwiftPMTests {
  @Test
  func lastPaneExitClosesTheTabUnlessConfigured() throws {
    #expect(try loadConfig("[terminal]").terminal.whenLastPaneExits == .closeWorkspaceTab)

    let config = try loadConfig(
      """
      [terminal]
      when_last_pane_exits = "new_terminal"
      """)

    #expect(config.terminal.whenLastPaneExits == .newTerminal)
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
  func toolDiscoveryDefaultsOnAndEachToolCanBeTurnedOff() throws {
    let defaults = try loadConfig("[terminal]").terminal
    #expect(defaults.nvimDiscovery && defaults.tmuxDiscovery)
    let noNvim = try loadConfig("[terminal]\nnvim_discovery = false").terminal
    #expect(!noNvim.nvimDiscovery && noNvim.tmuxDiscovery)
    let noTmux = try loadConfig("[terminal]\ntmux_discovery = false").terminal
    #expect(noTmux.nvimDiscovery && !noTmux.tmuxDiscovery)
  }

  @Test
  func resizeStepDefaultsToThirtyAndTakesTheOfferedDistances() throws {
    #expect(try loadConfig("[terminal]").terminal.paneResizeStep == 30)
    #expect(try loadConfig("[terminal]\npane_resize_step = 60").terminal.paneResizeStep == 60)
  }

  @Test(arguments: [
    ("new_pane_position", "\"start\""), ("new_tab_position", "\"start\""), ("pane_resize_step", "25"),
  ])
  func rejectsAValueThatIsNotOffered(key: String, value: String) throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-new-item-position-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("config.toml")
    try "[terminal]\n\(key) = \(value)\n".write(to: url, atomically: true, encoding: .utf8)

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
