import Foundation
import IbudoStorage
import Testing

@Suite("TerminalConfigSourcePresence")
struct TerminalConfigSourcePresenceSwiftPMTests {
  @Test
  func missingTerminalProfileKeysAreNotExplicitOverrides() throws {
    let url = try writeConfig(
      """
      [ghostty]
      config_path = "~/.config/ghostty/config"
      read_user_config = true
      """)

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(!result.sourcePresence.contains("terminal.profile.global.font_family"))
    #expect(!result.sourcePresence.contains("terminal.profile.global.font_size"))
    #expect(!result.sourcePresence.contains("appearance.mono_font"))
    #expect(!result.sourcePresence.contains("appearance.mono_font_size"))
    #expect(!result.sourcePresence.contains("terminal.profile.global.shell_integration"))
  }

  @Test
  func presentTerminalProfileKeysAreExplicitOverridesEvenWhenTheyEqualDefaults() throws {
    let url = try writeConfig(
      """
      [terminal.profile.global]
      font_family = "Maple Mono"
      font_size = 13
      shell_integration = true
      """)

    let result = IbudoConfigLoader().loadConfig(from: url)

    #expect(result.sourcePresence.contains("terminal.profile.global.font_family"))
    #expect(result.sourcePresence.contains("terminal.profile.global.font_size"))
    #expect(result.sourcePresence.contains("appearance.mono_font"))
    #expect(result.sourcePresence.contains("appearance.mono_font_size"))
    #expect(result.sourcePresence.contains("terminal.profile.global.shell_integration"))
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
