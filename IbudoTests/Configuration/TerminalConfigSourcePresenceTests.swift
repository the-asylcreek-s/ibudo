import IbudoStorage
import XCTest

final class TerminalConfigSourcePresenceTests: XCTestCase {
  func testMissingTerminalProfileKeysAreNotExplicitOverrides() throws {
    let url = try writeConfig(
      """
      [ghostty]
      config_path = "~/.config/ghostty/config"
      read_user_config = true
      """)

    let result = IbudoConfigLoader().loadConfig(from: url)

    XCTAssertFalse(result.sourcePresence.contains("terminal.profile.global.font_family"))
    XCTAssertFalse(result.sourcePresence.contains("terminal.profile.global.font_size"))
    XCTAssertFalse(result.sourcePresence.contains("terminal.profile.global.shell_integration"))
  }

  func testPresentTerminalProfileKeysAreExplicitOverridesEvenWhenTheyEqualDefaults() throws {
    let url = try writeConfig(
      """
      [terminal.profile.global]
      font_family = "Maple Mono"
      font_size = 13
      shell_integration = true
      """)

    let result = IbudoConfigLoader().loadConfig(from: url)

    XCTAssertTrue(result.sourcePresence.contains("terminal.profile.global.font_family"))
    XCTAssertTrue(result.sourcePresence.contains("terminal.profile.global.font_size"))
    XCTAssertTrue(result.sourcePresence.contains("terminal.profile.global.shell_integration"))
  }

  private func writeConfig(_ source: String) throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(
        "ibudo-terminal-config-presence-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("config.toml")
    try source.write(to: url, atomically: true, encoding: .utf8)
    return url
  }
}
