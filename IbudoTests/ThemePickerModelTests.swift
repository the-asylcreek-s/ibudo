import IbudoAppShell
import IbudoCore
import IbudoStorage
import XCTest

@MainActor
final class ThemePickerModelTests: XCTestCase {
  private var root: URL!
  private var owner: AppConfigurationOwner!
  private var originalFonts: ResolvedFonts!

  override func setUpWithError() throws {
    originalFonts = FontState.shared.fonts
    root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    owner = AppConfigurationOwner(
      configuration: try ConfigurationBootstrapper(pathResolver: .testing(configRootURL: root))
        .bootstrap())
  }

  override func tearDownWithError() throws {
    try FileManager.default.removeItem(at: root)
    AppAppearanceState.shared.apply(opacity: 0.5, glass: "regular")
    owner = nil
    FontState.shared.apply(originalFonts)
  }

  private func summary(_ source: ThemeSourceID, _ name: String) -> ThemeSummary {
    ThemeSummary(
      id: source.qualify(name), name: name, appearance: .dark, source: source,
      swatch: [ThemeColor(hex: "#000000")!])
  }

  private func listing() throws -> ThemeListing {
    let installedDirectory = root.appendingPathComponent("themes", isDirectory: true)
    let source = InstalledThemeSource(directory: installedDirectory)
    _ = try source.install(
      .gruvboxDark,
      origin: InstalledThemeOrigin(
        kind: "openvsx", extensionID: "ns/ext", version: "1", label: "Mine", license: "MIT"))
    return ThemeListing(
      installed: try source.installed(),
      bundled: [summary(.bundled, "Gruvbox Dark Hard"), summary(.bundled, "Gruvbox Light Hard")],
      ghostty: [summary(.ghostty, "Dracula"), summary(.ghostty, "Nord"), summary(.ghostty, "Gruvbox")],
      defaultSummary: "Your Ghostty colours")
  }

  private func model(activeID: String? = nil) throws -> ThemePickerModel {
    let listing = try listing()
    let owner = owner!
    let model = ThemePickerModel(
      services: ThemePickerServices(
        list: { listing }, activeID: { activeID },
        save: { owner.saveTheme($0, expected: try owner.source()) }))
    return model
  }

  func testInstalledListsDefaultThenBuiltInThenInstalledAndGhosttyFiltersByQuery() async throws {
    let model = try model()
    await model.load()

    XCTAssertEqual(
      model.rows.map(\.title), ["Default", "Gruvbox Dark Hard", "Gruvbox Light Hard", "Gruvbox Dark"])
    XCTAssertEqual(
      model.rows.map(\.subtitle),
      ["Your Ghostty colours", "Built in", "Built in", "ns/ext · MIT"])

    model.tab = .ghostty
    model.query = "GR"
    XCTAssertEqual(model.rows.map(\.title), ["Gruvbox"])
  }

  func testTheCheckMarkIsOnDefaultUnlessAThemeIsActive() async throws {
    let defaultModel = try model()
    await defaultModel.load()
    XCTAssertEqual(defaultModel.rows.filter(defaultModel.isActive).map(\.title), ["Default"])

    let picked = try model(activeID: "bundled:Gruvbox Light Hard")
    await picked.load()
    XCTAssertEqual(picked.rows.filter(picked.isActive).map(\.title), ["Gruvbox Light Hard"])
  }

  func testChoosingRowsSavesThePickAndDefaultClearsTheTheme() async throws {
    let model = try model()
    await model.load()
    model.tab = .ghostty
    model.choose(try XCTUnwrap(model.rows.first { $0.title == "Dracula" }))

    XCTAssertEqual(owner.current.config.appearance.themeSource, .ghostty)
    XCTAssertEqual(owner.current.config.appearance.pickedThemeID, "ghostty:Dracula")

    model.tab = .installed
    model.choose(try XCTUnwrap(model.rows.first { $0.title == "Gruvbox Light Hard" }))
    XCTAssertEqual(owner.current.config.appearance.pickedThemeID, "bundled:Gruvbox Light Hard")

    model.choose(try XCTUnwrap(model.rows.first))
    XCTAssertNil(owner.current.config.appearance.pickedThemeID)
    XCTAssertNil(owner.current.config.appearance.theme)
    XCTAssertNil(model.error)
  }
}
