import AppKit
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@testable import IbudoAppShell
@testable import IbudoTerminalRuntime

/// Every reload trigger runs one ordered pass: files, Ghostty cache, fonts, theme, one pane reload.
@MainActor
final class ConfigurationReloadPassTests: XCTestCase {
  private var root: URL!
  private var ghosttyFile: URL!
  private var originalFonts: ResolvedFonts!
  private var configuration: ConfigurationBootstrapResult!

  override func setUpWithError() throws {
    originalFonts = FontState.shared.fonts
    root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    ghosttyFile = root.appendingPathComponent("ghostty.conf")
    try "font-size = 19\n".write(to: ghosttyFile, atomically: true, encoding: .utf8)
    let paths = try ConfigurationPathResolver.testing(configRootURL: root).paths()
    try """
      [ghostty]
      config_path = "\(ghosttyFile.path)"
      read_user_config = true
      """.write(to: paths.configURL, atomically: true, encoding: .utf8)
    configuration = try ConfigurationBootstrapper(pathResolver: .testing(configRootURL: root))
      .bootstrap()
    GhosttyTerminalRuntimeAdapter.invalidateResolvedConfigurationCache()
  }

  override func tearDownWithError() throws {
    try FileManager.default.removeItem(at: root)
    AppAppearanceState.shared.apply(opacity: 0.5, glass: "regular")
    ThemeState.shared.apply(.gruvboxDark, writesTerminalOverrides: false)
    FontState.shared.apply(originalFonts)
    GhosttyTerminalRuntimeAdapter.invalidateResolvedConfigurationCache()
  }

  private func makeOwner(
    _ harness: TerminalConfigReloadHarness, theme: AppThemeCoordinator? = nil
  ) -> AppConfigurationOwner {
    let owner = AppConfigurationOwner(
      configuration: configuration,
      ghosttyFonts: { TerminalConfigRuntimeBridge().ghosttyFontDefaults(configuration: $0) })
    owner.applyTerminals = { harness.coordinator.reload(configuration: $0) }
    if let theme { owner.resolveTheme = { await theme.resolveAndApply($0) } }
    return owner
  }

  private func makeThemeCoordinator() -> AppThemeCoordinator {
    AppThemeCoordinator(
      catalog: { _ in StubBundledThemes.catalog }, ghosttyColors: { _ in nil },
      ghosttyDefaults: { nil }, systemAppearance: { .dark })
  }

  func testThemeAndGhosttyFontEditsApplyInOnePassWithOneReload() async throws {
    let harness = try TerminalConfigReloadHarness.make(configuration: configuration)
    let theme = makeThemeCoordinator()
    let owner = makeOwner(harness, theme: theme)
    XCTAssertEqual(owner.defaultFonts.monoSize, 19)

    try "font-size = 21\n".write(to: ghosttyFile, atomically: true, encoding: .utf8)
    let saved = await owner.saveTheme(.qualified("bundled:blue"), expected: try owner.source())
    XCTAssertTrue(saved)
    // Saves do not force, so a Ghostty file edit alone is not read yet.
    XCTAssertEqual(owner.defaultFonts.monoSize, 19)
    XCTAssertEqual(harness.adapter.reloadCallCount, 1)

    let reloaded = await owner.reloadFiles(forceTerminalReload: true)
    XCTAssertTrue(reloaded)
    XCTAssertEqual(harness.adapter.reloadCallCount, 2)
    XCTAssertEqual(owner.defaultFonts.monoSize, 21)
    let accepted = try XCTUnwrap(harness.adapter.lastAcceptedContents)
    XCTAssertTrue(accepted.contains("#123456"), accepted)
    XCTAssertTrue(accepted.contains("21"), accepted)
  }

  func testGhosttyFileEditsReachTheTerminalsOnlyThroughOneForcedPass() async throws {
    let harness = try TerminalConfigReloadHarness.make(configuration: configuration)
    let owner = makeOwner(harness)

    try "font-size = 23\n".write(to: ghosttyFile, atomically: true, encoding: .utf8)
    let reloaded = await owner.reloadFiles(forceTerminalReload: true)

    XCTAssertTrue(reloaded)
    XCTAssertEqual(harness.adapter.reloadCallCount, 1)
    XCTAssertEqual(owner.defaultFonts.monoSize, 23)
  }

  func testThemeOnlyChangeFailingOnATerminalIsSurfaced() async throws {
    let harness = try TerminalConfigReloadHarness.make(
      configuration: configuration,
      reloadResult: .failed(
        TerminalConfigReloadFailure(
          paneContentID: "pane-1", diagnosticCode: "terminal_config_reload_unsupported",
          message: "Unsupported reload")))
    let owner = makeOwner(harness, theme: makeThemeCoordinator())

    let saved = await owner.saveTheme(.qualified("bundled:blue"), expected: try owner.source())

    XCTAssertFalse(saved)
    XCTAssertEqual(harness.adapter.reloadCallCount, 1)
    XCTAssertTrue(owner.terminalApplicationPending)
    XCTAssertNotNil(owner.terminalApplicationError)
  }

  func testThemeChangesOutsideAPassReachTerminalApplicationState() async throws {
    let harness = try TerminalConfigReloadHarness.make(
      configuration: configuration,
      reloadResult: .failed(
        TerminalConfigReloadFailure(
          paneContentID: "pane-1", diagnosticCode: "terminal_config_reload_unsupported",
          message: "Unsupported reload")))
    let owner = makeOwner(harness)

    owner.reloadTerminalsForTheme()

    XCTAssertTrue(owner.terminalApplicationPending)
  }

  func testOverlappingPassesRunInOrderAndTheForcedOneIsNotLost() async throws {
    let harness = try TerminalConfigReloadHarness.make(configuration: configuration)
    let owner = makeOwner(harness)
    var events: [String] = []
    var gate: CheckedContinuation<Void, Never>?
    var first = true
    owner.resolveTheme = { _ in
      events.append("start")
      if first {
        first = false
        await withCheckedContinuation { gate = $0 }
      }
      events.append("end")
      return ThemeOutcome(diagnostic: nil, changed: false)
    }

    let forced = Task { await owner.reloadFiles(forceTerminalReload: true) }
    for _ in 0..<1000 where gate == nil { try await Task.sleep(for: .milliseconds(2)) }
    XCTAssertNotNil(gate)
    let plain = Task { await owner.reloadFiles() }
    for _ in 0..<20 { await Task.yield() }
    XCTAssertEqual(events, ["start"])

    gate?.resume()
    let forcedOK = await forced.value
    let plainOK = await plain.value

    XCTAssertTrue(forcedOK)
    XCTAssertTrue(plainOK)
    XCTAssertEqual(events, ["start", "end", "start", "end"])
    XCTAssertEqual(harness.adapter.reloadCallCount, 1)
  }

  func testKeymapDiagnosticFailsTheReloadAndIsReported() async throws {
    let harness = try TerminalConfigReloadHarness.make(configuration: configuration)
    let owner = makeOwner(harness)
    try Data("not JSON".utf8).write(to: owner.current.paths.keymapURL)

    let reloaded = await owner.reloadFiles()

    XCTAssertFalse(reloaded)
    let keymapSummary = try XCTUnwrap(
      owner.current.diagnostics.first { $0.domain == .keymap }?.summary)
    XCTAssertEqual(owner.reloadFailureMessage, keymapSummary)
  }

  func testUnresolvableThemeDoesNotFailAnUnrelatedSave() async throws {
    let harness = try TerminalConfigReloadHarness.make(configuration: configuration)
    let owner = makeOwner(harness)
    owner.resolveTheme = { _ in
      ThemeOutcome(diagnostic: "Theme 'ghostty:nope' could not be loaded.", changed: false)
    }

    let saved = await owner.save(.backgroundOpacity, value: "0.7", expected: try owner.source())

    XCTAssertTrue(saved)
    XCTAssertEqual(owner.current.config.appearance.backgroundOpacity, 0.7)
    XCTAssertTrue(owner.current.diagnostics.contains { $0.location == "appearance.theme" })
  }

  func testEveryPassCallsBeforeReadFirstAndThemeFileEditsReloadTheTerminals() async throws {
    let harness = try TerminalConfigReloadHarness.make(configuration: configuration)
    let owner = makeOwner(harness)
    var calls: [String] = []
    owner.beforeRead = { calls.append("beforeRead") }
    owner.didReload = { _ in calls.append("didReload") }

    await owner.reloadFiles()
    XCTAssertEqual(harness.adapter.reloadCallCount, 0)
    await owner.filesChangedOnDisk(themes: true, ghostty: false)
    XCTAssertEqual(harness.adapter.reloadCallCount, 1)
    await owner.filesChangedOnDisk(themes: false, ghostty: true)
    XCTAssertEqual(harness.adapter.reloadCallCount, 2)

    XCTAssertEqual(
      calls, ["beforeRead", "didReload", "beforeRead", "didReload", "beforeRead", "didReload"])
    XCTAssertEqual(owner.themeFilesRevision, 1)
  }
}
