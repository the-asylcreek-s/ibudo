import Foundation
import Testing

@testable import IbudoStorage

@Suite("ConfigurationPathResolver")
struct ConfigurationPathResolverSwiftPMTests {
  @Test
  func productionPathsUseConfigIbudoFolder() throws {
    let resolver = ConfigurationPathResolver.production()
    let paths = try resolver.paths()

    #expect(paths.configURL.lastPathComponent == "config.toml")
    #expect(paths.keymapURL.lastPathComponent == "keymap.jsonc")
    #expect(paths.configURL.deletingLastPathComponent().lastPathComponent == "ibudo")
    #expect(paths.configURL.path.contains("/.config/ibudo/"))
  }

  @Test
  func testingRootUsesInjectedDirectory() throws {
    let root = URL(fileURLWithPath: "/tmp/ibudo-config-test", isDirectory: true)
    let paths = try ConfigurationPathResolver.testing(configRootURL: root).paths()

    #expect(paths.configURL == root.appendingPathComponent("config.toml"))
    #expect(paths.keymapURL == root.appendingPathComponent("keymap.jsonc"))
  }
}
