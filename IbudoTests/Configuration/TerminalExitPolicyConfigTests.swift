import XCTest

@testable import IbudoStorage

final class TerminalExitPolicyConfigTests: XCTestCase {
  func testLoadsConfiguredLastPaneExitPolicy() throws {
    let config = try loadConfig(
      """
      [terminal]
      when_last_pane_exits = "close_workspace_tab"
      """)

    XCTAssertEqual(config.terminal.whenLastPaneExits, .closeWorkspaceTab)
  }

  private func loadConfig(_ source: String) throws -> IbudoConfig {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-terminal-exit-policy-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("config.toml")
    try source.write(to: url, atomically: true, encoding: .utf8)

    let result = IbudoConfigLoader().loadConfig(from: url)

    XCTAssertEqual(result.state, .loaded)
    XCTAssertTrue(result.diagnostics.isEmpty)
    return result.config
  }
}
