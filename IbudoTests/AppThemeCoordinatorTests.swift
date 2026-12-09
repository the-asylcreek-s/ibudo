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

  private let ghosttyDefaults = ResolvedTerminalColors(
    background: ThemeColor(hex: "#000000")!, foreground: ThemeColor(hex: "#ffffff")!)

  private func configuration() throws -> ConfigurationBootstrapResult {
    let root = FileManager.default.temporaryDirectory
      .appendingPathComponent("theme-coordinator-\(UUID().uuidString)", isDirectory: true)
    roots.append(root)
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

  func testResolveAppliesTheThemeAndReloadsTerminalsOnlyWhenItChanges() async throws {
    var custom: ResolvedTerminalColors?
    var reloads = 0
    let coordinator = AppThemeCoordinator(
      catalog: { _ in StubBundledThemes.catalog },
      ghosttyColors: { _ in custom }, ghosttyDefaults: { self.ghosttyDefaults },
      systemAppearance: { .dark })
    coordinator.reloadTerminals = { reloads += 1 }
    let configuration = try configuration()

    await coordinator.resolveAndApply(configuration)
    XCTAssertEqual(ThemeState.shared.theme.id, "bundled:gruvbox-dark-hard")
    XCTAssertTrue(ThemeState.shared.writesTerminalOverrides)
    XCTAssertEqual(reloads, 1)

    await coordinator.resolveAndApply(configuration)
    XCTAssertEqual(reloads, 1)

    custom = ResolvedTerminalColors(
      background: ThemeColor(hex: "#123456")!, foreground: ThemeColor(hex: "#ffffff")!)
    await coordinator.resolveAndApply(configuration)
    XCTAssertFalse(ThemeState.shared.writesTerminalOverrides)
    XCTAssertEqual(ThemeState.shared.theme.terminal.background, ThemeColor(hex: "#123456"))
    XCTAssertEqual(reloads, 2)
  }

  func testSystemAppearanceChangeReresolvesOnlyWhileTheBundledDefaultIsActive() async throws {
    var system = ThemeDefinition.Appearance.dark
    var resolves = 0
    let systemCenter = NotificationCenter()
    let coordinator = AppThemeCoordinator(
      catalog: { _ in
        resolves += 1
        return StubBundledThemes.catalog
      },
      ghosttyColors: { _ in nil }, ghosttyDefaults: { self.ghosttyDefaults },
      systemAppearance: { system })
    await coordinator.resolveAndApply(try configuration())
    coordinator.followSystemAppearance(systemCenter: systemCenter, appCenter: NotificationCenter())
    XCTAssertEqual(ThemeState.shared.theme.id, "bundled:gruvbox-dark-hard")

    system = .light
    systemCenter.post(name: SystemAppearanceObserver.notificationName, object: nil)
    await waitUntil { ThemeState.shared.theme.id == "bundled:gruvbox-light-hard" }
    XCTAssertEqual(ThemeState.shared.theme.id, "bundled:gruvbox-light-hard")

    // A picked theme stays put when the system flips back.
    coordinator.apply(
      ThemeResolution(
        theme: .gruvboxDark, qualifiedID: "debug", origin: .picked, writesTerminalOverrides: true))
    let before = resolves
    system = .dark
    systemCenter.post(name: SystemAppearanceObserver.notificationName, object: nil)
    for _ in 0..<50 { await Task.yield() }
    XCTAssertEqual(resolves, before)
    XCTAssertEqual(ThemeState.shared.theme.id, ThemeDefinition.gruvboxDark.id)
  }

  func testObserverReportsAChangeOnceAndAlsoWhenTheAppBecomesActive() async {
    var system = ThemeDefinition.Appearance.dark
    var changes: [ThemeDefinition.Appearance] = []
    let systemCenter = NotificationCenter()
    let appCenter = NotificationCenter()
    let observer = SystemAppearanceObserver(
      systemCenter: systemCenter, appCenter: appCenter, read: { system },
      onChange: { changes.append($0) })
    defer { observer.stop() }

    systemCenter.post(name: SystemAppearanceObserver.notificationName, object: nil)
    system = .light
    systemCenter.post(name: SystemAppearanceObserver.notificationName, object: nil)
    systemCenter.post(name: SystemAppearanceObserver.notificationName, object: nil)
    await waitUntil { !changes.isEmpty }
    XCTAssertEqual(changes, [.light])

    // A missed system notification is caught when the app comes forward.
    system = .dark
    appCenter.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    await waitUntil { changes.count == 2 }
    XCTAssertEqual(changes, [.light, .dark])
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

  /// The loader reports an invalid `theme` at the same location; resolving the kept theme must
  /// not clear that error.
  func testResolvedThemeKeepsTheLoadersInvalidThemeError() async throws {
    let configuration = try configuration()
    let owner = AppConfigurationOwner(configuration: configuration)
    var resolved = false
    owner.resolveTheme = { _ in
      resolved = true
      return nil
    }
    let file = configuration.paths.configURL
    let text = try String(contentsOf: file, encoding: .utf8)
    try text.replacingOccurrences(of: "[appearance]", with: "[appearance]\ntheme = \"\"")
      .write(to: file, atomically: true, encoding: .utf8)

    owner.reloadFiles()
    await waitUntil { resolved }
    await Task.yield()

    XCTAssertTrue(
      owner.current.diagnostics.contains {
        $0.location == "appearance.theme" && $0.severity == .error
      }, "\(owner.current.diagnostics)")
  }

  func testListThemesIncludesGhosttyBuiltInsAndUserFilesShadowThem() async throws {
    let base = FileManager.default.temporaryDirectory
      .appendingPathComponent("theme-listing-\(UUID().uuidString)", isDirectory: true)
    roots.append(base)
    let user = base.appendingPathComponent("ghostty/themes", isDirectory: true)
    let builtIn = base.appendingPathComponent("built-in", isDirectory: true)
    for directory in [user, builtIn] {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    func write(_ directory: URL, _ name: String, background: String) throws {
      try "background = \(background)\nforeground = #ffffff\n"
        .write(to: directory.appendingPathComponent(name), atomically: true, encoding: .utf8)
    }
    try write(user, "Shared", background: "#111111")
    try write(builtIn, "Shared", background: "#222222")
    try write(builtIn, "Dracula", background: "#282a36")

    // Point the Ghostty config at the temp directory, never at the real home.
    let first = try configuration()
    try """
      [ghostty]
      config_path = "\(base.path)/ghostty/config"
      """.write(to: first.paths.configURL, atomically: true, encoding: .utf8)
    let configuration = try ConfigurationBootstrapper(
      pathResolver: .testing(configRootURL: first.paths.configURL.deletingLastPathComponent()))
      .bootstrap()
    let coordinator = AppThemeCoordinator(
      catalog: { AppThemeCoordinator.productionCatalog($0, ghosttyBuiltInThemes: builtIn) },
      ghosttyColors: { _ in nil }, ghosttyDefaults: { self.ghosttyDefaults },
      systemAppearance: { .dark })
    await coordinator.resolveAndApply(configuration)

    let listing = await coordinator.listThemes()
    XCTAssertEqual(listing.ghostty.map(\.name), ["Dracula", "Shared"])
    XCTAssertEqual(listing.ghostty.last?.swatch?.first, ThemeColor(hex: "#111111"))
    XCTAssertFalse(listing.defaultSummary.isEmpty)

    XCTAssertNil(coordinator.activeThemeID)
    let picked = await coordinator.pick("ghostty:Dracula")
    XCTAssertTrue(picked)
    XCTAssertEqual(coordinator.activeThemeID, "ghostty:Dracula")
  }
}
