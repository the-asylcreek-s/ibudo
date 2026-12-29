import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import SwiftUI
import XCTest

@MainActor
final class SettingsConfigurationTests: SettingsViewTestCase {
  func testSettingActionsShareEditorAndRejectStaleSource() async throws {
    let action = owner.settingsAction
    func perform(_ id: ActionID, _ fields: [String: ActionPayload] = [:]) async throws -> ActionDispatchResult {
      let payload = fields.merging(["setting": .string(ConfigurationSetting.backgroundOpacity.rawValue)]) {
        current, _ in current
      }
      return try await action(ActionRequest(id: id, payload: payload), ActionContextSnapshot(), .none) {
        $0()
      }
    }
    guard case .succeeded(let initial) = try await perform("settings.get"),
      case .string(let revision)? = initial.details["revision"]
    else { return XCTFail("Expected an initial settings revision.") }
    guard case .succeeded(let edited) = try await perform(
      "settings.set", ["expected_revision": .string(revision), "value": .number(0.7)]),
      case .string(let newRevision)? = edited.details["revision"]
    else { return XCTFail("Expected a successful save with a new revision.") }
    XCTAssertEqual(owner.current.config.appearance.backgroundOpacity, 0.7)
    guard case .unavailable(let stale) = try await perform(
      "settings.reset", ["expected_revision": .string(revision)])
    else { return XCTFail("Expected a stale revision to be rejected.") }
    XCTAssertEqual(stale.diagnosticCode, "settings_stale_revision")
    guard case .succeeded(let reset) = try await perform(
      "settings.reset", ["expected_revision": .string(newRevision)])
    else { return XCTFail("Expected a successful reset.") }
    XCTAssertEqual(reset.details["explicit"], .bool(false))
    XCTAssertEqual(owner.current.config.appearance.backgroundOpacity, IbudoConfig.defaults.appearance.backgroundOpacity)
  }

  func testSaveSharesAcceptedStateAndOnlyReloadsTerminalChanges() async throws {
    var reloads = 0
    owner.applyTerminals = { _ in
      reloads += 1
      return TerminalConfigReloadSummary(appliedCount: 1)
    }
    try await assertAsync(true, await owner.save(.backgroundOpacity, value: "0.7", expected: try owner.source()))
    XCTAssertEqual(owner.current.config.appearance.backgroundOpacity, 0.7)
    XCTAssertEqual(reloads, 0)
    try await assertAsync(true, await owner.save(.monoFontSize, value: "18", expected: try owner.source()))
    XCTAssertEqual(reloads, 1)
    let provider = TerminalConfigReloadConfigurationProvider(
      configuration: owner.startup, owner: owner)
    XCTAssertEqual(try provider.configurationForReload()?.config.appearance.monoFontSize, 18)
    XCTAssertEqual(
      owner.current.configSourcePresence.contains(ConfigurationSetting.monoFontSize.rawValue), true)
    try await assertAsync(true, await owner.save(.monoFontSize, value: nil, expected: try owner.source()))
    XCTAssertFalse(
      owner.current.configSourcePresence.contains(ConfigurationSetting.monoFontSize.rawValue))
    XCTAssertEqual(reloads, 2)
  }

  func testFadedBarOpacitySaveReachesTheBarAndRejectsValuesAboveItsRange() async throws {
    let preferences = BottomBarPreferences.shared
    let original = (preferences.isFloating, preferences.pinnedSidebar, preferences.fadedOpacity)
    defer {
      preferences.apply(
        floating: original.0, pinnedSidebar: original.1, fadedOpacity: original.2)
    }

    try await assertAsync(true, await owner.save(.bottomBarFadedOpacity, value: "0.4", expected: try owner.source()))
    XCTAssertEqual(preferences.fadedOpacity, 0.4)
    try await assertAsync(false, await owner.save(.bottomBarFadedOpacity, value: "0.5", expected: try owner.source()))
    XCTAssertEqual(owner.current.config.appearance.bottomBarFadedOpacity, 0.4)
  }

  func testUnfocusedSplitDimmingSaveAppliesLive() async throws {
    let preference = PaneTabsPreference.shared
    let original = (preference.isGlass, preference.unfocusedDimming)
    defer { preference.apply(glass: original.0, unfocusedDimming: original.1) }

    try await assertAsync(true, await owner.save(.unfocusedSplitDimming, value: "0.3", expected: try owner.source()))
    XCTAssertEqual(preference.unfocusedDimming, 0.3)
  }

  func testFloatingPaneBlurAndShadowSavesApplyLive() async throws {
    let preference = FloatingPanePreference.shared
    let original = (preference.blur, preference.shadow)
    defer { preference.apply(blur: original.0, shadow: original.1) }

    try await assertAsync(true, await owner.save(.floatingPaneBlur, value: "0.2", expected: try owner.source()))
    try await assertAsync(true, await owner.save(.floatingPaneShadow, value: "0.7", expected: try owner.source()))
    XCTAssertEqual(preference.blur, 0.2)
    XCTAssertEqual(preference.shadow, 0.7)
  }

  func testAuthorPhotosSaveAppliesLive() async throws {
    let preference = GitAuthorPhotosPreference.shared
    let original = preference.showsAuthorPhotos
    defer { preference.apply(showsAuthorPhotos: original) }

    let source = try owner.source()
    try await assertAsync(
      true, await owner.save(.showAuthorPhotos, value: "false", expected: source))
    XCTAssertFalse(preference.showsAuthorPhotos)
  }

  func testSidebarWidthSaveAppliesLive() async throws {
    let preference = SidebarPreference.shared
    let original = Int(preference.width)
    defer { preference.apply(width: original) }

    let source = try owner.source()
    try await assertAsync(true, await owner.save(.sidebarWidth, value: "480", expected: source))
    XCTAssertEqual(preference.width, 480)
  }

  func testNewItemPositionsApplyLiveWithoutReloadingTerminals() async throws {
    var terminalReloads = 0
    var reloadedPane: NewItemPosition?
    var reloadedTab: NewItemPosition?
    owner.applyTerminals = { _ in
      terminalReloads += 1
      return TerminalConfigReloadSummary(appliedCount: 1)
    }
    owner.didReload = {
      reloadedPane = $0.config.terminal.newPanePosition
      reloadedTab = $0.config.terminal.newTabPosition
    }
    for setting in [ConfigurationSetting.newPanePosition, .newTabPosition] {
      XCTAssertEqual(setting.applyTiming, .live)
      XCTAssertEqual(setting.value(in: owner.current.config), "end")
    }

    try await assertAsync(true, await owner.save(.newPanePosition, value: "after_current", expected: try owner.source()))
    try await assertAsync(true, await owner.save(.newTabPosition, value: "after_current", expected: try owner.source()))
    try await assertAsync(false, await owner.save(.newTabPosition, value: "start", expected: try owner.source()))

    XCTAssertEqual(owner.current.config.terminal.newPanePosition, .afterCurrent)
    XCTAssertEqual(owner.current.config.terminal.newTabPosition, .afterCurrent)
    XCTAssertEqual(terminalReloads, 0)
    XCTAssertEqual(reloadedPane, .afterCurrent)
    XCTAssertEqual(reloadedTab, .afterCurrent)
  }

  func testIndependentKeymapFailureDoesNotBlockConfigSave() async throws {
    try Data("not JSON".utf8).write(to: owner.current.paths.keymapURL)
    try await assertAsync(true, await owner.save(.backgroundOpacity, value: "0.8", expected: try owner.source()))
    XCTAssertEqual(owner.current.config.appearance.backgroundOpacity, 0.8)
    XCTAssertEqual(owner.current.keymap, owner.startup.keymap)
    XCTAssertEqual(owner.current.keymapState, .defaulted)
    XCTAssertFalse(owner.current.diagnostics.isEmpty)
  }

  func testKeymapSaveFailsWhenTheReloadFindsAnError() async throws {
    let url = owner.current.paths.keymapURL
    owner.beforeRead = { try? Data("[".utf8).write(to: url) }
    let save = await owner.saveKeymap(KeymapEdit(adding: [newTabOnCmdY]))
    XCTAssertNil(save)
    XCTAssertEqual(owner.saveFailureMessage, "Saved, not applied. Invalid JSONC keymap")
  }

  func testKeymapSaveIgnoresWarningsAndAnEarlierTerminalFailure() async throws {
    let url = owner.current.paths.keymapURL
    let source = #"[{"context":"Pane","bindings":{"cmd-u":"pane.close","cmd-u":"pane.close"}}]"#
    try Data(source.utf8).write(to: url)
    owner.applyTerminals = { _ in TerminalConfigReloadSummary(failedCount: 1) }
    let config = try owner.source()
    try await assertAsync(false, await owner.save(.monoFontSize, value: "18", expected: config))

    let saved = await owner.saveKeymap(KeymapEdit(adding: [newTabOnCmdY]))
    let save = try XCTUnwrap(saved)
    XCTAssertTrue(owner.current.keymap.bindingEntries.contains(newTabOnCmdY))
    XCTAssertEqual(owner.current.diagnostics.map(\.severity), [.warning])
    try await assertAsync(true, await owner.undoKeymap(save))
    XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), source)
    try await assertAsync(false, await owner.undoKeymap(save))
    XCTAssertEqual(
      owner.saveFailureMessage, "The keymap changed after that save, so it can't be undone.")
  }

  private var newTabOnCmdY: KeymapBindingEntry {
    .regular(
      KeymapBinding(
        context: .workspace, shortcut: Shortcut("cmd-y"),
        value: .action("workspace_tab.create", payload: [:])))
  }

  func testInvalidSourceRetainsLastValidValueAndPreviewRollsBack() async throws {
    let snapshot = try owner.source()
    owner.previewOpacity(0.2)
    XCTAssertEqual(AppAppearanceState.shared.opacity, 0.2)
    try Data("[invalid".utf8).write(to: owner.current.paths.configURL)
    try await assertAsync(false, await owner.save(.backgroundOpacity, value: "0.2", expected: snapshot))
    XCTAssertEqual(
      AppAppearanceState.shared.opacity, owner.startup.config.appearance.backgroundOpacity)
    try await assertAsync(false, await owner.reloadFiles())
    XCTAssertEqual(owner.current.config, owner.startup.config)
  }

  func testRestartMarkerClearsWhenStartupValueRestored() async throws {
    try await assertAsync(true, await owner.save(.githubCacheTTL, value: "45", expected: try owner.source()))
    XCTAssertTrue(owner.isPendingRestart(.githubCacheTTL))
    let restored = await owner.save(
      .githubCacheTTL,
      value: ConfigurationSetting.githubCacheTTL.value(in: owner.startup.config),
      expected: try owner.source())
    XCTAssertTrue(restored)
    XCTAssertFalse(owner.isPendingRestart(.githubCacheTTL))
  }

  func testDownloadsDirectoryAppliesLiveClearsToAskAndRejectsRelativePaths() async throws {
    let folder = root.appendingPathComponent("saved")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let chosen = root.appendingPathComponent("from-panel.txt")
    var panelRequests: [String] = []
    var outcomes: [FileDownloadOutcome] = []
    let service = FilePreviewDownloadService(
      config: { [owner] in owner!.current.config.downloads },
      savePanel: { name in
        panelRequests.append(name)
        return chosen
      }, activity: nil, notify: { outcomes.append($0) })
    let reader: FilePreviewDownloadService.ReaderFactory = {
      SSHFileCopyReader(
        basename: "r.txt", size: 2, validate: {}, readChunk: { offset, count in
          Data("ok".utf8).subdata(in: Int(offset)..<Int(offset) + count)
        })
    }
    func download() async {
      await service.download(
        path: "/srv/r.txt", source: "host", context: ActivityEventContext(), reader: reader
      ).value
    }

    XCTAssertFalse(owner.current.configSourcePresence.contains("downloads.directory"))
    try await assertAsync(true, await owner.save(.downloadsDirectory, value: folder.path, expected: try owner.source()))
    XCTAssertFalse(owner.isPendingRestart(.downloadsDirectory))
    await download()
    XCTAssertTrue(panelRequests.isEmpty)
    XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("r.txt").path))

    try await assertAsync(true, await owner.save(.downloadsDirectory, value: nil, expected: try owner.source()))
    XCTAssertNil(owner.current.config.downloads.directory)
    XCTAssertFalse(owner.current.configSourcePresence.contains("downloads.directory"))
    await download()
    XCTAssertEqual(panelRequests, ["r.txt"])
    XCTAssertTrue(FileManager.default.fileExists(atPath: chosen.path))
    XCTAssertEqual(outcomes.count, 2)

    try await assertAsync(false, await owner.save(.downloadsDirectory, value: "Downloads", expected: try owner.source()))
    XCTAssertEqual(owner.operationError, "Use a full path, like ~/Downloads.")
    XCTAssertNil(owner.current.config.downloads.directory)
  }

  func testPaletteNumberHintDelaySavesAndRejectsNegativeValues() async throws {
    try await assertAsync(true, await owner.save(.paletteNumberHintDelay, value: "0", expected: try owner.source()))
    XCTAssertEqual(owner.current.config.keymap.paletteNumberHintDelayMilliseconds, 0)
    XCTAssertFalse(owner.isPendingRestart(.paletteNumberHintDelay))
    try await assertAsync(false, await owner.save(.paletteNumberHintDelay, value: "-1", expected: try owner.source()))
    XCTAssertEqual(owner.current.config.keymap.paletteNumberHintDelayMilliseconds, 0)
  }

  func testAMissingThemeAndAKeymapWarningDoNotFailAnotherSetting() async throws {
    try "[bindings]\n\"cmd+t\" = \"no.such.action\"\n".write(
      to: owner.current.paths.keymapURL, atomically: true, encoding: .utf8)
    owner.resolveTheme = { _ in ThemeOutcome(diagnostic: "Theme 'x' could not be loaded.", changed: false) }
    let saved = try await owner.save(
      .paletteNumberHintDelay, value: "0", expected: try owner.source())
    XCTAssertTrue(owner.current.diagnostics.contains { $0.domain == .keymap })
    XCTAssertTrue(owner.current.diagnostics.contains { $0.domain == .config })
    XCTAssertTrue(saved)
    XCTAssertNil(owner.operationError)

    let picked = try await owner.saveTheme(.qualified("bundled:x"), expected: try owner.source())
    XCTAssertFalse(picked)
    XCTAssertEqual(owner.operationError, "Saved, not applied. Theme 'x' could not be loaded.")
  }

  func testPreviewCancelAndRejectedValueDoNotWrite() async throws {
    let source = try owner.source()
    owner.previewOpacity(0.1)
    owner.cancelPreview()
    XCTAssertEqual(
      AppAppearanceState.shared.opacity, owner.current.config.appearance.backgroundOpacity)
    try await assertAsync(false, await owner.save(.backgroundOpacity, value: "5", expected: source))
    XCTAssertEqual(try owner.source().source, source.source)
    XCTAssertNotNil(owner.operationError)
  }

  func testNewTerminalUsesAcceptedConfigurationAndSurvivesInvalidReload() async throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try TerminalRuntimeBootstrapTests.runtime(
      adapter: adapter, configuration: owner.current)
    let shared = try XCTUnwrap(runtime.settingsConfiguration)
    try await assertAsync(false, await shared.save(.monoFontSize, value: "17", expected: try shared.source()))
    XCTAssertTrue(shared.terminalApplicationPending)
    XCTAssertEqual(shared.current.config.appearance.monoFontSize, 17)
    try Data("[invalid".utf8).write(to: shared.current.paths.configURL)
    try await assertAsync(false, await shared.reloadFiles())
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer())
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    XCTAssertNotNil(
      runtime.workspaceTabStore.splitTestPane(
        from: "pane-1", surface: surface,
        prepare: { runtime.terminalRuntimeBootstrap.prepare($0, in: $1) }))
    let request = try XCTUnwrap(adapter.prepareRequests.last)
    XCTAssertEqual(request.paneContentID, "pane-2")
    XCTAssertTrue(request.effectiveConfiguration?.contents.contains("font-size = 17") == true)
    XCTAssertNotEqual(runtime.configuration?.config.appearance.monoFontSize, 17)
  }

  func testSettingsEventsNeverDispatchWorkspaceBindings() throws {
    let routing = try CommandRoutingLaunchBootstrap.runtime(configuration: owner.current)
    let controller = SettingsWindowController(configuration: owner)
    let window = try XCTUnwrap(controller.window)
    let context = ShortcutRouteContext(
      activeContexts: [.workspace], actionContext: ActionContextSnapshot())
    for (characters, keyCode) in [("w", UInt16(13)), ("t", UInt16(17)), ("c", UInt16(8))] {
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero,
          modifierFlags: .command, timestamp: 0, windowNumber: window.windowNumber,
          context: nil, characters: characters, charactersIgnoringModifiers: characters,
          isARepeat: false, keyCode: keyCode))
      let key = try XCTUnwrap(ShortcutEventAdapter.keyEvent(from: event))
      var dispatched = 0
      let decision = CommandRoutingLaunchBootstrap.dispatchShortcutEvent(
        event: event, keyEvent: key,
        runtime: routing, routeContext: context, postDispatchObserver: { _, _ in dispatched += 1 })
      XCTAssertEqual(decision, .appKitPassthrough)
      XCTAssertEqual(dispatched, 0)
    }
    controller.close()
  }

  func testFailedTerminalApplicationPersistsUntilExplicitRetrySucceeds() async throws {
    var calls = 0
    owner.applyTerminals = { _ in
      calls += 1
      return TerminalConfigReloadSummary(failedCount: calls == 1 ? 1 : 0)
    }
    try await assertAsync(false, await owner.save(.monoFontSize, value: "17", expected: try owner.source()))
    XCTAssertTrue(owner.terminalApplicationPending)
    try await assertAsync(true, await owner.save(.backgroundOpacity, value: "0.6", expected: try owner.source()))
    XCTAssertEqual(calls, 1)
    XCTAssertNotNil(owner.terminalApplicationError)
    try await assertAsync(true, await owner.reloadFiles())
    XCTAssertEqual(calls, 2)
    XCTAssertFalse(owner.terminalApplicationPending)
    XCTAssertNil(owner.terminalApplicationError)
  }

  func testRemovalRetryKeepsRemovalIntentAfterRevisionConflict() async throws {
    try await assertAsync(true, await owner.save(.monoFontSize, value: "17", expected: try owner.source()))
    let draft = SettingsFieldDraft(text: "17")
    draft.expected = try owner.source()
    draft.dirty = true
    draft.removesOverride = true
    try await assertAsync(true, await owner.save(.backgroundOpacity, value: "0.6", expected: try owner.source()))
    try await assertAsync(false, await draft.commit(.monoFontSize, configuration: owner))
    XCTAssertTrue(draft.removesOverride)
    draft.expected = try owner.source()
    try await assertAsync(true, await draft.commit(.monoFontSize, configuration: owner))
    XCTAssertFalse(
      owner.current.configSourcePresence.contains(ConfigurationSetting.monoFontSize.rawValue))
  }

  func testNativeNavigationHistoryAndSearchReveal() {
    let navigation = SettingsNavigationModel()
    XCTAssertFalse(navigation.canGoBack)
    navigation.select("Terminal")
    navigation.select("Browser")
    navigation.goBack()
    XCTAssertEqual(navigation.category, "Terminal")
    XCTAssertTrue(navigation.canGoForward)
    navigation.search = "opacity"
    navigation.reveal(.backgroundOpacity)
    XCTAssertEqual(navigation.category, "Appearance")
    XCTAssertEqual(navigation.search, "")
    XCTAssertEqual(navigation.revealedSetting, .backgroundOpacity)
    XCTAssertFalse(navigation.canGoForward)
    navigation.goBack()
    XCTAssertEqual(navigation.category, "Terminal")
    navigation.goForward()
    XCTAssertEqual(navigation.category, "Appearance")
    navigation.search = "no match"
    navigation.search = ""
    XCTAssertEqual(navigation.category, "Appearance")
    navigation.select("Terminal")
    navigation.revealThemes()
    XCTAssertEqual(navigation.category, "Appearance")
    XCTAssertTrue(navigation.revealsThemes)
    navigation.select("Terminal")
    XCTAssertFalse(navigation.revealsThemes)
  }

  func testAProgramIsWrittenOnceItHasANameAndACommand() async throws {
    let navigation = SettingsNavigationModel()
    await navigation.openProgram(nil, configuration: owner).value
    let draft = try XCTUnwrap(navigation.programDraft)
    draft.edit { $0.name = "Lazygit" }
    try await assertAsync(true, await draft.commit().value)
    XCTAssertEqual(owner.current.config.terminal.programs, [])
    // Another save while the row is half filled must not block it.
    try await assertAsync(
      true, await owner.save(.backgroundOpacity, value: "0.7", expected: try owner.source()))
    navigation.programsReloaded(owner.current.config.terminal.programs)

    draft.edit { $0.command = "lazygit" }
    let saving = draft.commit()
    draft.edit { $0.folder = "~/site" }  // Typed while the first save runs.
    draft.commit()
    try await assertAsync(true, await saving.value)
    try await assertAsync(true, await draft.commit().value)
    XCTAssertEqual(
      owner.current.config.terminal.programs,
      [TerminalProgram(id: "lazygit", name: "Lazygit", command: "lazygit", folder: "~/site")])

    draft.edit { $0.name = "" }
    try await assertAsync(false, await navigation.closeProgram().value)
    XCTAssertEqual(draft.error, "Enter a name.")
    XCTAssertNil(owner.operationError)  // The row shows it.
    XCTAssertTrue(navigation.programDraft === draft)
    XCTAssertEqual(owner.current.config.terminal.programs.map(\.name), ["Lazygit"])
    draft.edit { $0.name = "Lazygit" }
    try await assertAsync(true, await draft.commit().value)
    XCTAssertNil(draft.error)

    draft.edit { $0.name = "Git" }
    try await assertAsync(true, await navigation.closeProgram().value)
    XCTAssertNil(navigation.programDraft)
    XCTAssertEqual(owner.current.config.terminal.programs.map(\.name), ["Git"])
    XCTAssertEqual(owner.current.config.terminal.programs.map(\.id), ["lazygit"])
  }

  func testAProgramSavedButNotAppliedIsNotAddedAgain() async throws {
    try Data("not JSON".utf8).write(to: owner.current.paths.keymapURL)
    owner.applyTerminals = { _ in TerminalConfigReloadSummary(failedCount: 1) }
    owner.reloadTerminalsForTheme()
    let navigation = SettingsNavigationModel()
    await navigation.openProgram(nil, configuration: owner).value
    let draft = try XCTUnwrap(navigation.programDraft)
    draft.edit { $0.name = "Top" }
    draft.edit { $0.command = "top" }

    try await assertAsync(false, await draft.commit().value)
    XCTAssertNotNil(draft.error)
    try await assertAsync(true, await navigation.closeProgram().value)
    XCTAssertEqual(owner.current.config.terminal.programs.map(\.id), ["top"])
  }

  func testProgramRowSavesWhenLeftAndStaysRemoved() async throws {
    let navigation = SettingsNavigationModel()
    navigation.select(SettingsNavigationModel.programsCategory)
    await navigation.openProgram(nil, configuration: owner).value
    let draft = try XCTUnwrap(navigation.programDraft)
    draft.edit { $0.name = "Top" }
    draft.edit { $0.command = "top" }
    navigation.select("Terminal")
    try await assertAsync(true, await draft.commit().value)
    XCTAssertEqual(owner.current.config.terminal.programs.map(\.id), ["top"])

    draft.edit { $0.name = "Htop" }
    let removing = navigation.removeProgram()
    let late = draft.commit()  // A field losing focus as its row goes.
    await removing.value
    _ = await late.value
    XCTAssertNil(navigation.programDraft)
    XCTAssertEqual(owner.current.config.terminal.programs, [])
    XCTAssertNil(owner.operationError)
  }

  func testClosingSettingsSavesTheOpenProgram() async throws {
    let controller = SettingsWindowController(configuration: owner)
    await controller.model.openProgram(nil, configuration: owner).value
    let draft = try XCTUnwrap(controller.model.programDraft)
    draft.edit { $0.name = "Top" }
    draft.edit { $0.command = "top" }

    controller.close()
    try await assertAsync(true, await draft.commit().value)
    XCTAssertEqual(owner.current.config.terminal.programs.map(\.id), ["top"])
  }

  func testRevealProgramOpensItsRowUntilTheProgramIsGone() async throws {
    let program = TerminalProgram(id: "top", name: "Top", command: "top")
    try await assertAsync(
      true, await owner.saveProgram(program, replacing: nil, expected: try owner.source()))
    let navigation = SettingsNavigationModel()
    await navigation.revealProgram("top", configuration: owner)?.value
    XCTAssertEqual(navigation.category, SettingsNavigationModel.programsCategory)
    XCTAssertEqual(navigation.programDraft?.saved, program)

    await navigation.revealProgram("gone", configuration: owner)?.value
    XCTAssertNil(navigation.programDraft)

    await navigation.revealProgram("top", configuration: owner)?.value
    try await assertAsync(true, await owner.removeProgram(id: "top", expected: try owner.source()))
    navigation.programsReloaded(owner.current.config.terminal.programs)
    XCTAssertNil(navigation.programDraft)
  }

  func testRemovingAProgramRemovesItsKeysAndNoOthers() async throws {
    for id in ["top", "htop"] {
      let program = TerminalProgram(id: id, name: id, command: id)
      try await assertAsync(
        true, await owner.saveProgram(program, replacing: nil, expected: try owner.source()))
    }
    try Data(
      """
      [{"context": "Workspace", "bindings": {
        "cmd-e": ["program.open", {"program": "top"}],
        "cmd-u": ["program.open", {"program": "top", "place": "tab"}],
        "cmd-y": ["program.open", {"program": "htop"}]
      }}]
      """.utf8
    ).write(to: owner.current.paths.keymapURL)
    _ = await owner.reloadFiles()

    try await assertAsync(true, await owner.removeProgram(id: "top", expected: try owner.source()))

    XCTAssertEqual(
      owner.current.keymap.bindingEntries.compactMap { $0.value.payload["program"] },
      [.string("htop")])
    XCTAssertNil(owner.operationError)
  }

  func testNativeSplitSidebarAndTrackingToolbarOwnWindowChrome() throws {
    let controller = SettingsWindowController(configuration: owner)
    let window = try XCTUnwrap(controller.window)
    let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
    XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
    XCTAssertEqual(window.toolbarStyle, .unified)
    XCTAssertEqual(split.splitViewItems.count, 2)
    XCTAssertTrue(split.splitViewItems[0].allowsFullHeightLayout)
    XCTAssertEqual(split.splitViewItems[0].behavior, .sidebar)
    let sidebar = try XCTUnwrap(
      split.splitViewItems[0].viewController as? SettingsSidebarController)
    XCTAssertEqual(sidebar.tableView.style, .sourceList)
    XCTAssertEqual(sidebar.tableView.numberOfRows, 10)
    XCTAssertEqual(sidebar.searchField.placeholderString, "Search Settings")
    let separator = window.toolbar?.items.first as? NSTrackingSeparatorToolbarItem
    XCTAssertTrue(separator?.splitView === split.splitView)
    XCTAssertEqual(window.title, "Appearance")
    let navigation = try XCTUnwrap(
      window.toolbar?.items.compactMap { $0 as? NSToolbarItemGroup }.first)
    XCTAssertFalse(navigation.subitems[0].isEnabled)
    XCTAssertFalse(navigation.subitems[1].isEnabled)
    sidebar.tableView.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
    XCTAssertEqual(window.title, "Terminal")
    XCTAssertTrue(navigation.subitems[0].isEnabled)
    navigation.selectedIndex = 0
    NSApp.sendAction(try XCTUnwrap(navigation.action), to: navigation.target, from: navigation)
    XCTAssertEqual(window.title, "Appearance")
    XCTAssertTrue(navigation.subitems[1].isEnabled)
    navigation.selectedIndex = 1
    NSApp.sendAction(try XCTUnwrap(navigation.action), to: navigation.target, from: navigation)
    XCTAssertEqual(window.title, "Terminal")
    controller.close()
  }

  func testThemeRefreshKeepsSelectedCategory() throws {
    let controller = SettingsWindowController(configuration: owner)
    defer { controller.close() }
    let window = try XCTUnwrap(controller.window)
    let split = try XCTUnwrap(window.contentViewController as? NSSplitViewController)
    let sidebar = try XCTUnwrap(
      split.splitViewItems[0].viewController as? SettingsSidebarController)
    let servers = try XCTUnwrap(
      SettingsNavigationModel.categories.firstIndex(of: SettingsNavigationModel.serversCategory))
    sidebar.tableView.selectRowIndexes(IndexSet(integer: servers), byExtendingSelection: false)
    XCTAssertEqual(window.title, "Servers")

    sidebar.tableView.refreshTheme()

    XCTAssertEqual(window.title, "Servers")
    XCTAssertEqual(sidebar.tableView.selectedRow, servers)
    let rowView = try XCTUnwrap(sidebar.tableView.rowView(atRow: servers, makeIfNecessary: true))
    XCTAssertTrue(rowView is SettingsSidebarRowView)
    XCTAssertFalse(rowView.isEmphasized)
  }

  func testScaledSearchFieldKeepsTextCentredBetweenItsGrownIcons() throws {
    let field = SettingsSearchField(frame: NSRect(x: 0, y: 0, width: 240, height: 37))
    field.font = NSFont.systemFont(ofSize: 18.5)
    field.stringValue = "a query"
    let cell = try XCTUnwrap(field.cell as? NSSearchFieldCell)
    let bounds = field.bounds

    let search = cell.searchButtonRect(forBounds: bounds)
    let cancel = cell.cancelButtonRect(forBounds: bounds)
    let text = cell.searchTextRect(forBounds: bounds)

    XCTAssertGreaterThanOrEqual(text.minX, search.maxX)
    XCTAssertLessThanOrEqual(text.maxX, cancel.minX)
    XCTAssertEqual(text.midY, bounds.midY, accuracy: 1)
    XCTAssertEqual(search.midY, bounds.midY, accuracy: 1)
    XCTAssertEqual(cancel.midY, bounds.midY, accuracy: 1)
  }

  func testRepeatedAppearanceChangesDoNotGrowTheWindowMinimumHeight() throws {
    let controller = SettingsWindowController(configuration: owner)
    defer { controller.close() }
    let window = try XCTUnwrap(controller.window)
    controller.present()
    let initial = window.minSize.height

    for step in 0..<60 {
      AppAppearanceState.shared.apply(opacity: step.isMultiple(of: 2) ? 0.6 : 0.7, glass: "regular")
    }

    XCTAssertEqual(window.minSize.height, initial)
  }

  func testReopeningSettingsShowsTheScopeOfAThemeAppliedWhileItWasClosed() async throws {
    let coordinator = AppThemeCoordinator.shared
    // Without an earlier theme, leaves the default in use, which the picker shows the same way.
    let original =
      coordinator.resolution
      ?? ThemeResolution(
        theme: ThemeState.shared.theme, qualifiedID: "bundled:gruvbox-dark-hard",
        origin: .bundledDefault, writesTerminalOverrides: ThemeState.shared.writesTerminalOverrides)
    defer { coordinator.apply(original) }
    func apply(_ id: String) {
      coordinator.apply(
        ThemeResolution(
          theme: .gruvboxDark, qualifiedID: id, origin: .picked, writesTerminalOverrides: true))
    }
    func waitUntil(_ condition: () -> Bool) async throws {
      for _ in 0..<1000 where !condition() { try await Task.sleep(for: .milliseconds(2)) }
      XCTAssertTrue(condition())
    }
    let controller = SettingsWindowController(configuration: owner)
    defer { controller.close() }
    let picker = controller.model.themePicker(configuration: owner)
    apply("bundled:Gruvbox Dark Hard")
    controller.present()
    try await waitUntil { picker.openCount == 1 }
    XCTAssertEqual(picker.tab, .installed)

    controller.close()
    try await waitUntil { picker.openCount == 2 }
    apply("ghostty:Dracula")
    controller.present()

    try await waitUntil { picker.tab == .ghostty }
  }

  func testSettingsWindowOwnershipIsIndependentOfFirstResponder() {
    let controller = SettingsWindowController(configuration: owner)
    XCTAssertTrue(SettingsWindowController.owns(controller.window))
    let panel = controller.window as? NSPanel
    XCTAssertEqual(panel?.isFloatingPanel, true)
    XCTAssertEqual(panel?.level, .floating)
    XCTAssertEqual(panel?.hidesOnDeactivate, true)
    XCTAssertEqual(panel?.becomesKeyOnlyIfNeeded, false)
    XCTAssertEqual(panel?.canBecomeKey, true)
    XCTAssertEqual(panel?.canBecomeMain, false)
    let unrelated = NSWindow()
    XCTAssertFalse(SettingsWindowController.owns(unrelated))
    XCTAssertFalse(SettingsWindowController.owns(nil))
    controller.close()
  }
}
