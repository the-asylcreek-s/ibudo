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

  private func summary(
    _ source: ThemeSourceID, _ name: String, _ appearance: ThemeDefinition.Appearance = .dark
  ) -> ThemeSummary {
    ThemeSummary(
      id: source.qualify(name), name: name, appearance: appearance, source: source,
      swatch: [ThemeColor(hex: "#000000")!])
  }

  /// An applied theme; `id` is picked unless `origin` says the default chain is in use.
  private func resolution(
    _ id: String, origin: ThemeResolution.Origin = .picked,
    _ appearance: ThemeDefinition.Appearance = .dark
  ) -> ThemeResolution {
    var theme = ThemeDefinition.gruvboxDark
    theme.name = String(id.drop { $0 != ":" }.dropFirst())
    theme.appearance = appearance
    return ThemeResolution(
      theme: theme, qualifiedID: id, origin: origin, writesTerminalOverrides: true)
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
      bundled: [
        summary(.bundled, "Gruvbox Dark Hard"), summary(.bundled, "Gruvbox Light Hard", .light),
      ],
      ghostty: [summary(.ghostty, "Dracula"), summary(.ghostty, "Nord"), summary(.ghostty, "Gruvbox")],
      defaultTheme: resolution("ghostty-config:config", origin: .ghosttyConfig))
  }

  private func model(
    activeID: String? = nil, current: (() -> ThemeResolution?)? = nil,
    save: ((ThemePick) async throws -> Bool)? = nil
  ) throws -> ThemePickerModel {
    let listing = try listing()
    let owner = owner!
    let source = InstalledThemeSource(directory: root.appendingPathComponent("themes"))
    let model = ThemePickerModel(
      services: ThemePickerServices(
        list: {
          var live = listing
          live.installed = (try? source.installed()) ?? []
          return live
        }, current: current ?? { activeID.map { self.resolution($0) } },
        pickedID: { owner.current.config.appearance.pickedThemeID },
        save: save ?? { await owner.saveTheme($0, expected: try owner.source()) },
        search: { _ in OpenVSXSearchResults() }, install: { _ in "" }, update: { _ in "" }, reapply: { _ in },
        delete: { try source.remove(localID: $0) }))
    return model
  }

  func testInstalledListsDefaultThenBuiltInAndInstalledByNameAndGhosttyFiltersByQuery() async throws {
    let model = try model()
    await model.load()

    XCTAssertEqual(
      model.rows.map(\.title), ["Default", "Gruvbox Dark", "Gruvbox Dark Hard", "Gruvbox Light Hard"])
    XCTAssertEqual(
      model.rows.map(\.subtitle),
      ["Your Ghostty colours", "ns/ext · MIT", "Built in", "Built in"])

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
    await model.choose(try XCTUnwrap(model.rows.first { $0.title == "Dracula" }))

    XCTAssertEqual(owner.current.config.appearance.themeSource, .ghostty)
    XCTAssertEqual(owner.current.config.appearance.pickedThemeID, "ghostty:Dracula")

    model.tab = .installed
    await model.choose(try XCTUnwrap(model.rows.first { $0.title == "Gruvbox Light Hard" }))
    XCTAssertEqual(owner.current.config.appearance.pickedThemeID, "bundled:Gruvbox Light Hard")

    await model.choose(try XCTUnwrap(model.rows.first))
    XCTAssertNil(owner.current.config.appearance.pickedThemeID)
    XCTAssertNil(owner.current.config.appearance.theme)
    XCTAssertNil(model.error)
  }

  // MARK: - Current theme

  func testCurrentRowNamesTheAppliedThemeAndItsSourceWhateverTheListShows() async throws {
    var applied = resolution("ghostty:Dracula")
    let model = try model(current: { applied })
    try JSONEncoder().encode(ThemeDefinition.gruvboxDark)
      .write(to: root.appendingPathComponent("themes/hand.json"))
    await model.load()
    model.query = "no such theme"

    XCTAssertEqual(model.tab, .installed)
    XCTAssertTrue(model.rows.isEmpty)
    XCTAssertEqual(model.currentRow?.title, "Dracula")
    XCTAssertEqual(model.currentRow?.subtitle, "Ghostty")

    for (id, source) in [
      ("bundled:Gruvbox Dark Hard", "Built in"), ("installed:ns.ext.mine", "ns/ext"),
      ("installed:hand", "Installed"),
    ] {
      applied = resolution(id)
      model.refreshActive()
      XCTAssertEqual(model.currentRow?.subtitle, source, id)
    }

    // The applied default wins over the one resolved when the list was loaded.
    applied = resolution("bundled:Gruvbox Light Hard", origin: .bundledDefault, .light)
    model.refreshActive()
    XCTAssertEqual(model.currentRow?.title, "Default")
    XCTAssertEqual(model.currentRow?.subtitle, "Gruvbox Light Hard (follows macOS)")
    XCTAssertEqual(model.currentRow?.appearance, .light)
  }

  func testOpeningSelectsTheCurrentThemesScopeAndLaterReloadsKeepTheScope() async throws {
    var applied = resolution("ghostty:Dracula")
    let model = try model(current: { applied })
    model.query = "nord"
    model.appearance = .light

    await model.open()

    XCTAssertEqual(model.tab, .ghostty)
    XCTAssertEqual(model.query, "")
    XCTAssertNil(model.appearance)

    model.tab = .installed
    await model.delete(try XCTUnwrap(model.rows.first(where: model.canDelete)))
    XCTAssertTrue(model.listing.installed.isEmpty)
    XCTAssertEqual(model.tab, .installed)

    applied = resolution("bundled:Gruvbox Dark Hard")
    model.tab = .openVSX
    await model.open()
    XCTAssertEqual(model.tab, .installed)
  }

  func testTheAppearanceFilterAppliesToEveryRowIncludingDefault() async throws {
    var applied: ThemeResolution?
    let model = try model(current: { applied })
    await model.load()

    model.appearance = .light
    XCTAssertEqual(model.rows.map(\.title), ["Gruvbox Light Hard"])
    model.appearance = .dark
    XCTAssertEqual(model.rows.map(\.title), ["Default", "Gruvbox Dark", "Gruvbox Dark Hard"])

    applied = resolution("bundled:Gruvbox Light Hard", origin: .bundledDefault, .light)
    model.refreshActive()
    model.appearance = .light
    XCTAssertEqual(model.rows.map(\.title), ["Default", "Gruvbox Light Hard"])

    var light = extensionNamed("light")
    light.variants[0].appearance = .light
    XCTAssertEqual(model.filtered([extensionNamed("dark"), light]).map(\.name), ["light"])
  }

  // MARK: - Arrow keys

  func testSteppingMovesThePickAndStopsAtBothEnds() async throws {
    var applied: String?
    var saves: [ThemePick] = []
    let model = try model(
      current: { applied.map { self.resolution($0) } },
      save: { pick in
        saves.append(pick)
        if case .qualified(let id) = pick { applied = id }
        return true
      })
    await model.load()

    XCTAssertEqual(model.step(by: -1)?.title, "Default")
    XCTAssertEqual(model.step(by: 1)?.title, "Gruvbox Dark")
    try await waitUntil { model.activeID == "installed:ns.ext.mine" }

    applied = "bundled:Gruvbox Light Hard"
    model.refreshActive()
    XCTAssertEqual(model.step(by: 1)?.title, "Gruvbox Light Hard")
    XCTAssertEqual(saves, [.qualified("installed:ns.ext.mine")])

    // The current theme is not in this list, so either arrow starts at the top.
    applied = "ghostty:Dracula"
    model.refreshActive()
    XCTAssertEqual(model.step(by: -1)?.title, "Default")
    try await waitUntil { saves.last == .default }
  }

  func testStepsMadeWhileASaveRunsEndOnTheNewestThemeAndSkipTheRest() async throws {
    var applied: String?
    var saves: [ThemePick] = []
    var release: CheckedContinuation<Void, Never>?
    let model = try model(
      current: { applied.map { self.resolution($0) } },
      save: { pick in
        saves.append(pick)
        if saves.count == 1 { await withCheckedContinuation { release = $0 } }
        if case .qualified(let id) = pick { applied = id }
        return true
      })
    await model.load()

    model.step(by: 1)
    try await waitUntil { release != nil }
    model.step(by: 1)
    XCTAssertEqual(model.step(by: 1)?.title, "Gruvbox Light Hard")
    XCTAssertEqual(saves.count, 1)
    release?.resume()
    try await waitUntil { model.activeID == "bundled:Gruvbox Light Hard" }

    XCTAssertEqual(
      saves, [.qualified("installed:ns.ext.mine"), .qualified("bundled:Gruvbox Light Hard")])
    // The next press starts from the theme that was applied last.
    XCTAssertEqual(model.step(by: -1)?.title, "Gruvbox Dark Hard")
  }

  func testAClickDuringAStepsSaveWinsAndTheNextStepStartsFromIt() async throws {
    var applied: String?
    var release: CheckedContinuation<Void, Never>?
    let model = try model(
      current: { applied.map { self.resolution($0) } },
      save: { pick in
        if release == nil { await withCheckedContinuation { release = $0 } }
        if case .qualified(let id) = pick { applied = id }
        return true
      })
    await model.load()

    model.step(by: 1)
    try await waitUntil { release != nil }
    model.step(by: 1)
    model.pick(try XCTUnwrap(model.rows.last))
    XCTAssertEqual(model.step(by: -1)?.title, "Gruvbox Dark Hard")
    model.pick(try XCTUnwrap(model.rows.last))
    release?.resume()

    try await waitUntil { model.activeID == "bundled:Gruvbox Light Hard" }
  }

  // MARK: - Delete

  func testOnlyOpenVSXInstalledThemesAreDeletable() async throws {
    let model = try model()
    let handWritten = root.appendingPathComponent("themes/hand.json")
    try JSONEncoder().encode(ThemeDefinition.gruvboxDark).write(to: handWritten)
    await model.load()

    XCTAssertTrue(model.rows.contains { $0.id == "installed:hand" })
    XCTAssertEqual(model.rows.filter(model.canDelete).map(\.id), ["installed:ns.ext.mine"])
    XCTAssertFalse(model.canDelete(try XCTUnwrap(model.rows.first)))  // Default
    model.tab = .ghostty
    XCTAssertTrue(model.rows.allSatisfy { !model.canDelete($0) })
  }

  func testDeletingAnInactiveThemeRemovesItAndKeepsTheConfig() async throws {
    let model = try model()
    await model.load()
    await model.choose(try XCTUnwrap(model.rows.first { $0.title == "Gruvbox Light Hard" }))
    let row = try XCTUnwrap(model.rows.first(where: model.canDelete))

    await model.delete(row)

    XCTAssertTrue(model.listing.installed.isEmpty)
    XCTAssertFalse(model.rows.contains(row))
    XCTAssertEqual(owner.current.config.appearance.pickedThemeID, "bundled:Gruvbox Light Hard")
    XCTAssertNil(model.error)
  }

  /// The resolved theme can lag the config (or the pick failed to resolve), so deleting goes by
  /// the config's pick, not the check mark.
  func testDeletingThePickedThemeResetsTheConfigEvenBeforeItResolves() async throws {
    let installedID = "installed:ns.ext.mine"
    let model = try model()
    await model.load()
    let row = try XCTUnwrap(model.rows.first(where: model.canDelete))
    XCTAssertEqual(row.id, installedID)
    XCTAssertFalse(model.isActive(row))
    await model.choose(row)
    XCTAssertEqual(owner.current.config.appearance.pickedThemeID, installedID)

    await model.delete(row)

    XCTAssertTrue(model.listing.installed.isEmpty)
    XCTAssertNil(owner.current.config.appearance.pickedThemeID)
    XCTAssertNil(owner.current.config.appearance.theme)
    XCTAssertNil(model.error)
  }

  // MARK: - Open VSX tab

  private func extensionNamed(_ name: String) -> OpenVSXExtension {
    OpenVSXExtension(
      namespace: "ns", name: name, version: "1", displayName: name, downloadCount: 5, license: "MIT",
      variants: [
        OpenVSXVariant(
          namespace: "ns", extensionName: name, version: "1", displayName: name, license: "MIT",
          downloadCount: 5, label: "Mine", appearance: .dark, path: "./themes/mine.json")
      ])
  }

  private func openVSXModel(
    fake: FakeOpenVSX, installedIn directory: URL? = nil,
    save: ((ThemePick) async throws -> Bool)? = nil,
    update: @escaping (InstalledTheme) async throws -> String = { _ in "" },
    reapply: @escaping (String) async -> Void = { _ in }
  ) -> ThemePickerModel {
    let owner = owner!
    let source = InstalledThemeSource(directory: directory ?? root.appendingPathComponent("themes"))
    let model = ThemePickerModel(
      services: ThemePickerServices(
        list: { ThemeListing(installed: (try? source.installed()) ?? []) },
        current: { nil },
        pickedID: { owner.current.config.appearance.pickedThemeID },
        save: save ?? { await owner.saveTheme($0, expected: try owner.source()) },
        search: { try await OpenVSXSearchResults(extensions: fake.search($0)) },
        install: { variant in
          try await fake.install(variant)
          return try source.install(
            .gruvboxDark,
            origin: InstalledThemeOrigin(
              kind: "openvsx", extensionID: "ns/\(variant.extensionName)", version: "1",
              label: variant.label, license: "MIT"))
        },
        update: update, reapply: reapply,
        delete: { try source.remove(localID: $0) }),
      debounce: .zero)
    model.tab = .openVSX
    return model
  }

  private func waitUntil(_ condition: () async -> Bool) async throws {
    for _ in 0..<1000 {
      if await condition() { return }
      try await Task.sleep(for: .milliseconds(2))
    }
    XCTFail("Condition not met")
  }

  func testBeforeTypingTheInstalledThemesAreGroupedByExtensionAndSteppable() async throws {
    let source = InstalledThemeSource(directory: root.appendingPathComponent("themes"))
    var light = ThemeDefinition.gruvboxDark
    light.name = "Zed Light"
    light.appearance = .light
    _ = try source.install(
      light,
      origin: InstalledThemeOrigin(
        kind: "openvsx", extensionID: "ns/zed", version: "1", label: "Light", license: nil))
    _ = try installMine(version: "1")
    try JSONEncoder().encode(ThemeDefinition.gruvboxDark)
      .write(to: root.appendingPathComponent("themes/hand.json"))
    var saves: [ThemePick] = []
    let fake = FakeOpenVSX()
    let model = openVSXModel(
      fake: fake,
      save: { pick in
        saves.append(pick)
        return true
      })
    await model.load()

    XCTAssertEqual(model.installedExtensions.map(\.id), ["ns/ext", "ns/zed"])
    XCTAssertEqual(
      model.installedExtensions.flatMap(\.rows).map(\.title), ["Gruvbox Dark", "Zed Light"])
    model.appearance = .light
    XCTAssertEqual(model.installedExtensions.map(\.id), ["ns/zed"])

    XCTAssertEqual(model.step(by: 1)?.title, "Zed Light")
    try await waitUntil { saves == [.qualified("installed:ns.zed.light")] }

    // Choosing a search result downloads it, so the arrows leave results alone.
    model.query = "gruv"
    await fake.release("gruv")
    try await waitUntil { model.searchState != .searching }
    XCTAssertNil(model.step(by: 1))
    XCTAssertEqual(saves.count, 1)
  }

  func testARowPickedDuringAnInstallKeepsItsPlace() async throws {
    let fake = FakeOpenVSX()
    let model = openVSXModel(fake: fake)
    await model.load()

    let install = Task { await model.choose(extensionNamed("ext").variants[0]) }
    try await waitUntil { await fake.installs == 1 }
    model.pick(ThemePickerModel.Row(id: "ghostty:Nord", title: "Nord", pick: .ghostty("Nord")))
    try await waitUntil { owner.current.config.appearance.pickedThemeID == "ghostty:Nord" }
    await fake.releaseInstall()
    await install.value

    XCTAssertEqual(owner.current.config.appearance.pickedThemeID, "ghostty:Nord")
    XCTAssertEqual(model.listing.installed.map(\.origin?.extensionID), ["ns/ext"])
  }

  func testAnInstalledResultPickedDuringAnInstallKeepsItsPlace() async throws {
    _ = try installMine(version: "1")
    let fake = FakeOpenVSX()
    let model = openVSXModel(fake: fake)
    await model.load()

    let install = Task { await model.choose(extensionNamed("other").variants[0]) }
    try await waitUntil { await fake.installs == 1 }
    await model.choose(extensionNamed("ext").variants[0])
    XCTAssertEqual(owner.current.config.appearance.pickedThemeID, "installed:ns.ext.mine")
    await fake.releaseInstall()
    await install.value

    XCTAssertEqual(owner.current.config.appearance.pickedThemeID, "installed:ns.ext.mine")
    XCTAssertEqual(model.listing.installed.count, 2)
  }

  func testTheResultClickedLastWinsWhenDownloadsOverlap() async throws {
    for clicks in [["a", "b"], ["c", "d", "c"]] {
      let fake = FakeOpenVSX()
      let model = openVSXModel(fake: fake)
      let tasks = clicks.map { name in
        Task { await model.choose(extensionNamed(name).variants[0]) }
      }
      try await waitUntil { await fake.installs == 2 }
      await fake.releaseInstall()
      for task in tasks { await task.value }

      XCTAssertEqual(
        owner.current.config.appearance.pickedThemeID, "installed:ns.\(clicks.last!).mine")
      XCTAssertTrue(
        Set(clicks.map { "ns/\($0)" }).isSubset(of: model.listing.installed.map(\.origin?.extensionID)))
    }
  }

  func testRowsAndInstalledResultsClickedDuringASaveEndOnTheLastClick() async throws {
    _ = try installMine(version: "1")
    for (clicks, last) in [
      (["Nord", "Dracula", "ext"], ThemePick.qualified("installed:ns.ext.mine")),
      (["Nord", "ext", "Nord"], .ghostty("Nord")),
    ] {
      var saves: [ThemePick] = []
      var release: CheckedContinuation<Void, Never>?
      let model = openVSXModel(
        fake: FakeOpenVSX(),
        save: { pick in
          saves.append(pick)
          if saves.count == 1 { await withCheckedContinuation { release = $0 } }
          return true
        })
      await model.load()

      for click in clicks {
        if click == "ext" {
          await model.choose(extensionNamed(click).variants[0])
        } else {
          model.pick(
            ThemePickerModel.Row(id: "ghostty:\(click)", title: click, pick: .ghostty(click)))
        }
        try await waitUntil { release != nil }
      }
      release?.resume()
      try await waitUntil { !model.isPicking }

      XCTAssertEqual(saves.last, last)
    }
  }

  func testSearchShowsSearchingThenResultsAndNoQueryIsIdle() async throws {
    let fake = FakeOpenVSX()
    let model = openVSXModel(fake: fake)
    XCTAssertEqual(model.searchState, .idle)

    model.query = "gruv"
    XCTAssertEqual(model.searchState, .searching)
    try await waitUntil { await fake.queries == ["gruv"] }
    await fake.release("gruv")
    try await waitUntil { model.searchState != .searching }
    XCTAssertEqual(model.searchState, .results(OpenVSXSearchResults(extensions: [extensionNamed("gruv")])))

    model.query = ""
    XCTAssertEqual(model.searchState, .idle)
  }

  func testANewerQueryCancelsTheOlderSearchAndItsLateResultIsDropped() async throws {
    let fake = FakeOpenVSX()
    let model = openVSXModel(fake: fake)
    model.query = "a"
    try await waitUntil { await fake.queries == ["a"] }
    model.query = "ab"
    try await waitUntil { await fake.queries == ["a", "ab"] }

    await fake.release("ab")
    try await waitUntil { model.searchState != .searching }
    await fake.release("a")
    await fake.finished("a")
    for _ in 0..<20 { await Task.yield() }
    XCTAssertEqual(model.searchState, .results(OpenVSXSearchResults(extensions: [extensionNamed("ab")])))
  }

  func testASearchErrorShowsFailedAndTheNextQueryClearsIt() async throws {
    let fake = FakeOpenVSX()
    await fake.fail("bad")
    let model = openVSXModel(fake: fake)
    model.query = "bad"
    await fake.release("bad")
    try await waitUntil { model.searchState != .searching }
    XCTAssertEqual(model.searchState, .failed(OpenVSXError.network.errorDescription!))

    model.query = "good"
    XCTAssertEqual(model.searchState, .searching)
    await fake.release("good")
    try await waitUntil { model.searchState != .searching }
    XCTAssertEqual(model.searchState, .results(OpenVSXSearchResults(extensions: [extensionNamed("good")])))
  }

  func testChoosingAVariantInstallsSavesRefreshesInstalledAndClearsFetching() async throws {
    let fake = FakeOpenVSX()
    let model = openVSXModel(fake: fake)
    let variant = extensionNamed("ext").variants[0]

    let first = Task { await model.choose(variant) }
    try await waitUntil { model.fetching == [variant.id] }
    await model.choose(variant)  // Ignored while the first is running.
    await fake.releaseInstall()
    await first.value

    let installs = await fake.installs
    XCTAssertEqual(installs, 1)
    XCTAssertTrue(model.fetching.isEmpty)
    XCTAssertNil(model.variantErrors[variant.id])
    XCTAssertEqual(owner.current.config.appearance.pickedThemeID, "installed:ns.ext.mine")
    XCTAssertEqual(model.listing.installed.map(\.summary.id), ["installed:ns.ext.mine"])
  }

  private func installMine(version: String) throws -> String {
    try InstalledThemeSource(directory: root.appendingPathComponent("themes")).install(
      .gruvboxDark,
      origin: InstalledThemeOrigin(
        kind: "openvsx", extensionID: "ns/ext", version: version, label: "Mine", license: "MIT"))
  }

  func testChoosingAnInstalledVariantPicksItWithoutFetchingAgain() async throws {
    let fake = FakeOpenVSX()
    let model = openVSXModel(fake: fake)
    _ = try installMine(version: "0.1")  // The variant below is version 1.
    await model.load()

    await model.choose(extensionNamed("ext").variants[0])

    let installs = await fake.installs
    XCTAssertEqual(installs, 0)
    // Its result row is painted with the installed copy's colours.
    XCTAssertEqual(
      model.swatch(of: extensionNamed("ext").variants[0]),
      ThemeSummary.swatch(of: .gruvboxDark))
    XCTAssertNil(model.swatch(of: extensionNamed("other").variants[0]))
    XCTAssertTrue(model.fetching.isEmpty)
    XCTAssertEqual(owner.current.config.appearance.pickedThemeID, "installed:ns.ext.mine")
  }

  func testUpdatingReinstallsKeepsThePickAndReappliesOnlyAPickedTheme() async throws {
    let fake = FakeOpenVSX()
    var updates = 0
    var reapplied: [String] = []
    let model = openVSXModel(
      fake: fake,
      update: { _ in
        updates += 1
        return try self.installMine(version: "\(updates + 1)")
      },
      reapply: { reapplied.append($0) })
    _ = try installMine(version: "1")
    await model.load()
    model.tab = .installed
    let row = try XCTUnwrap(model.rows.first(where: model.canDelete))

    await model.update(row)
    XCTAssertEqual(model.listing.installed.first?.origin?.version, "2")
    XCTAssertNil(owner.current.config.appearance.pickedThemeID)
    XCTAssertEqual(reapplied, [])

    await model.choose(row)
    await model.update(row)

    XCTAssertEqual(updates, 2)
    XCTAssertEqual(model.listing.installed.map(\.summary.id), ["installed:ns.ext.mine"])
    XCTAssertEqual(model.listing.installed.first?.origin?.version, "3")
    XCTAssertEqual(owner.current.config.appearance.pickedThemeID, "installed:ns.ext.mine")
    XCTAssertEqual(reapplied, ["installed:ns.ext.mine"])
    XCTAssertNil(model.error)
    XCTAssertTrue(model.fetching.isEmpty)
  }

  func testUpdatingAThemeTheExtensionNoLongerHasKeepsTheFileAndShowsTheError() async throws {
    let model = openVSXModel(fake: FakeOpenVSX(), update: { _ in throw OpenVSXError.themeGone })
    _ = try installMine(version: "1")
    await model.load()
    model.tab = .installed

    await model.update(try XCTUnwrap(model.rows.first(where: model.canDelete)))

    XCTAssertEqual(model.error, "This theme is no longer in the extension.")
    XCTAssertEqual(model.listing.installed.first?.origin?.version, "1")
    XCTAssertTrue(model.fetching.isEmpty)
  }

  func testAnInstallFailureLeavesTheConfigAndShowsTheRowError() async throws {
    let fake = FakeOpenVSX()
    await fake.failInstall()
    let model = openVSXModel(fake: fake)
    let variant = extensionNamed("ext").variants[0]
    await fake.releaseInstall()
    await model.choose(variant)

    XCTAssertEqual(model.variantErrors[variant.id], OpenVSXError.badStatus(404).errorDescription)
    XCTAssertNil(owner.current.config.appearance.pickedThemeID)
    XCTAssertTrue(model.fetching.isEmpty)
  }

  func testAFailedSaveAfterInstallShowsItsErrorAndListsTheTheme() async throws {
    let fake = FakeOpenVSX()
    let model = openVSXModel(fake: fake, save: { _ in throw CocoaError(.fileWriteNoPermission) })
    let variant = extensionNamed("ext").variants[0]
    await fake.releaseInstall()
    await model.choose(variant)

    XCTAssertEqual(
      model.variantErrors[variant.id], CocoaError(.fileWriteNoPermission).localizedDescription)
    XCTAssertEqual(model.listing.installed.map(\.summary.id), ["installed:ns.ext.mine"])
    XCTAssertTrue(model.fetching.isEmpty)
  }
}

/// Answers searches and installs only once the test releases them, so ordering is explicit.
private actor FakeOpenVSX {
  private(set) var queries: [String] = []
  private(set) var installs = 0
  private var released: Set<String> = []
  private var waiting: [String: CheckedContinuation<Void, Never>] = [:]
  private var failing: Set<String> = []
  private var installReleased = false
  private var installWaiters: [CheckedContinuation<Void, Never>] = []
  private var installFails = false
  private var completed: [String: CheckedContinuation<Void, Never>] = [:]
  private var completedQueries: Set<String> = []

  func search(_ query: String) async throws -> [OpenVSXExtension] {
    queries.append(query)
    if !released.contains(query) {
      await withCheckedContinuation { waiting[query] = $0 }
    }
    defer {
      completedQueries.insert(query)
      completed.removeValue(forKey: query)?.resume()
    }
    if failing.contains(query) { throw OpenVSXError.network }
    return [
      OpenVSXExtension(
        namespace: "ns", name: query, version: "1", displayName: query, downloadCount: 5,
        license: "MIT",
        variants: [
          OpenVSXVariant(
            namespace: "ns", extensionName: query, version: "1", displayName: query,
            license: "MIT", downloadCount: 5, label: "Mine", appearance: .dark,
            path: "./themes/mine.json")
        ])
    ]
  }

  func release(_ query: String) {
    released.insert(query)
    waiting.removeValue(forKey: query)?.resume()
  }

  /// Returns once the search for `query` has returned its result.
  func finished(_ query: String) async {
    if completedQueries.contains(query) { return }
    await withCheckedContinuation { completed[query] = $0 }
  }

  func fail(_ query: String) { failing.insert(query) }

  func install(_ variant: OpenVSXVariant) async throws {
    installs += 1
    if !installReleased { await withCheckedContinuation { installWaiters.append($0) } }
    if installFails { throw OpenVSXError.badStatus(404) }
  }

  func releaseInstall() {
    installReleased = true
    installWaiters.forEach { $0.resume() }
    installWaiters = []
  }

  func failInstall() { installFails = true }
}
