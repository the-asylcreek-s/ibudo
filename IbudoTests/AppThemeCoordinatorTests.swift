import AppKit
import IbudoCore
import IbudoStorage
import XCTest

@testable import IbudoAppShell
@testable import IbudoTerminalRuntime

/// Stands in for the bundled themes, which the unhosted test bundle does not carry.
private struct StubBundledThemes: ThemeSource {
  let id = ThemeSourceID.bundled
  static let catalog = ThemeCatalog(sources: [StubBundledThemes()])

  func list() async throws -> [ThemeSummary] { [] }

  func load(id local: String) async throws -> ThemeDefinition {
    var theme = ThemeDefinition.gruvboxDark
    theme.id = ThemeSourceID.bundled.qualify(local)
    if local.contains("light") { theme.appearance = .light }
    return theme
  }
}

@MainActor
final class AppThemeCoordinatorTests: XCTestCase {
  private var originalApplicationAppearance: NSAppearance?
  private var roots: [URL] = []

  override func setUp() {
    super.setUp()
    _ = NSApplication.shared
    originalApplicationAppearance = NSApp.appearance
  }

  override func tearDown() {
    ThemeState.shared.apply(.gruvboxDark, writesTerminalOverrides: false)
    NSApp.appearance = originalApplicationAppearance
    for root in roots { try? FileManager.default.removeItem(at: root) }
    super.tearDown()
  }

  private func configuration(_ toml: String? = nil) throws -> ConfigurationBootstrapResult {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("theme-coordinator-\(UUID().uuidString)", isDirectory: true)
    roots.append(root)
    if let toml {
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      try toml.write(
        to: root.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
    }
    return try ConfigurationBootstrapper(pathResolver: .testing(configRootURL: root)).bootstrap()
  }

  private func waitUntil(_ condition: () -> Bool) async {
    for _ in 0..<1000 where !condition() { try? await Task.sleep(for: .milliseconds(2)) }
  }

  func testBridgeAddsThemeColoursOnlyWhileTheThemeWritesOverrides() {
    var theme = ThemeDefinition.gruvboxDark
    theme.terminal.background = ThemeColor(hex: "#123456")
    let bridge = TerminalConfigRuntimeBridge()

    ThemeState.shared.apply(theme, writesTerminalOverrides: true)
    XCTAssertTrue(bridge.appearanceOverrides().contains(.background("#123456")))

    ThemeState.shared.apply(theme, writesTerminalOverrides: false)
    XCTAssertFalse(bridge.appearanceOverrides().contains(.background("#123456")))
  }

  func testResolveAppliesThePickedThemeAndReloadsTerminalsOnlyWhenItChanges() async throws {
    var reloads = 0
    let coordinator = AppThemeCoordinator(catalog: { _ in StubBundledThemes.catalog })
    coordinator.reloadTerminals = { reloads += 1 }
    let picked = try configuration(
      "[appearance]\ntheme_source = \"vscode\"\ntheme = \"gruvbox-light-hard\"\n")

    let diagnostic = await coordinator.resolveAndApply(picked)
    XCTAssertNil(diagnostic)
    XCTAssertEqual(ThemeState.shared.theme.id, "bundled:gruvbox-light-hard")
    XCTAssertTrue(ThemeState.shared.writesTerminalOverrides)
    XCTAssertEqual(reloads, 1)

    await coordinator.resolveAndApply(picked)
    XCTAssertEqual(reloads, 1)

    // Nothing picked: the terminal keeps the colours its own config gives it.
    await coordinator.resolveAndApply(try configuration())
    XCTAssertFalse(ThemeState.shared.writesTerminalOverrides)
    XCTAssertEqual(reloads, 2)
  }

  func testAPickThatCannotBeLoadedKeepsTheDefaultAndReportsWhy() async throws {
    let coordinator = AppThemeCoordinator(catalog: { _ in ThemeCatalog(sources: []) })
    let diagnostic = await coordinator.resolveAndApply(
      try configuration("[appearance]\ntheme_source = \"ghostty\"\ntheme = \"nope\"\n"))
    XCTAssertEqual(diagnostic?.contains("ghostty:nope"), true)
    XCTAssertFalse(ThemeState.shared.writesTerminalOverrides)
  }

  func testReloadShowsTheThemeDiagnosticAndClearsItOnceThePickResolves() async throws {
    let configuration = try configuration()
    let owner = AppConfigurationOwner(configuration: configuration)
    var summary: String? = "Theme 'ghostty:nope' could not be loaded (not found); using the default."
    owner.resolveTheme = { _ in summary }

    owner.reloadFiles()
    await waitUntil { owner.current.diagnostics.contains { $0.location == "appearance.theme" } }
    let diagnostic = try XCTUnwrap(owner.current.diagnostics.first)
    XCTAssertEqual(diagnostic.domain, .config)
    XCTAssertEqual(diagnostic.summary, summary)

    summary = nil
    owner.reloadFiles()
    await waitUntil { owner.current.diagnostics.isEmpty }
    XCTAssertTrue(owner.current.diagnostics.isEmpty)
  }
}
