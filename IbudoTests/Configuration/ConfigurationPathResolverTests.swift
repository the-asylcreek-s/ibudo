import XCTest

@testable import IbudoStorage

final class ConfigurationPathResolverTests: XCTestCase {
  func testProductionPathsUseConfigIbudoFolder() throws {
    let resolver = ConfigurationPathResolver.production()
    let paths = try resolver.paths()

    XCTAssertEqual(paths.configURL.lastPathComponent, "config.toml")
    XCTAssertEqual(paths.keymapURL.lastPathComponent, "keymap.jsonc")
    XCTAssertEqual(paths.configURL.deletingLastPathComponent().lastPathComponent, "ibudo")
    XCTAssertTrue(paths.configURL.path.contains("/.config/ibudo/"))
  }

  func testTestingRootUsesInjectedDirectory() throws {
    let root = URL(fileURLWithPath: "/tmp/ibudo-config-test", isDirectory: true)
    let paths = try ConfigurationPathResolver.testing(configRootURL: root).paths()

    XCTAssertEqual(paths.configURL, root.appendingPathComponent("config.toml"))
    XCTAssertEqual(paths.keymapURL, root.appendingPathComponent("keymap.jsonc"))
  }
}
