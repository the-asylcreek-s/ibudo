import AppKit
import IbudoCore
import IbudoStorage
import XCTest

/// What the rows of a hosted settings page show and do.
@MainActor
final class SettingsPageRowsTests: SettingsViewTestCase {
  func testEveryCategoryPageShowsItsSettings() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    let all = Set(ConfigurationSetting.allCases.map(\.rawValue))
    for category in ConfigurationSettingCategory.allCases {
      let page = try await settingsPage(category)
      defer { page.window.close() }
      XCTAssertEqual(
        Set(page.elements().keys).intersection(all),
        Set(ConfigurationSetting.allCases.filter { $0.category == category }.map(\.rawValue)),
        category.rawValue)
    }
  }

  func testChoiceRowsShowReadableTitles() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    for (setting, value, title) in [
      (ConfigurationSetting.previewMarkdown, "source", "Source"),
      (.previewMarkdown, "rendered", "Rendered"),
      (.terminalLinkDestination, "embedded_browser", "Embedded Browser"),
      (.pullRequestDestination, "embedded_browser", "Embedded Browser"),
      (.searchEngine, "duckduckgo", "DuckDuckGo"),
    ] {
      try await assertAsync(
        true, await owner.save(setting, value: value, expected: try owner.source()))
      let page = try await settingsPage(setting.category)
      defer { page.window.close() }
      // The view a menu opens from has the same identifier and no value.
      let shown = accessibilityTree(try XCTUnwrap(page.window.contentView))
        .filter { $0.accessibilityIdentifier?() == setting.rawValue }
        .compactMap { ($0 as? NSObject).flatMap(accessibilityText) }
      XCTAssertEqual(shown, [title])
    }
  }

  func testSearchKeepsAHeadingAboveItsCard() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    let navigation = SettingsNavigationModel()
    let page = try await settingsPage(.general, navigation: navigation)
    defer { page.window.close() }
    // General comes first and has no match.
    navigation.search = "opacity"
    func left(_ name: String) -> CGFloat? {
      accessibilityTree(page.window.contentView as Any).first {
        $0.accessibilityLabel?() == name || ($0 as? NSObject).flatMap(accessibilityText) == name
      }?.accessibilityFrame?().minX
    }
    for _ in 0..<400 where left("Background opacity") == nil {
      try await Task.sleep(for: .milliseconds(5))
      page.window.layoutIfNeeded()
    }
    XCTAssertLessThan(
      try XCTUnwrap(left("Appearance")), try XCTUnwrap(left("Background opacity")))
  }

  func testSoundRowIsDisabledWhileNotificationsAreOff() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    func isEnabled(_ identifier: String) async throws -> Bool {
      let page = try await settingsPage(.general)
      defer { page.window.close() }
      let element = try XCTUnwrap(page.elements()[identifier] as AnyObject?)
      return try XCTUnwrap(element.isAccessibilityEnabled?())
    }
    let sound = ConfigurationSetting.notificationSound
    try await assertAsync(true, await isEnabled(sound.rawValue))
    try await assertAsync(
      true, await owner.save(sound, value: "true", expected: try owner.source()))
    try await assertAsync(
      true,
      await owner.save(.notificationsEnabled, value: "false", expected: try owner.source()))
    try await assertAsync(false, await isEnabled(sound.rawValue))
    try await assertAsync(true, await isEnabled("\(sound.rawValue).reset"))
  }

  func testResetIconShowsOnlyOnChangedSettingsAndResetsThem() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    func resettable(_ category: ConfigurationSettingCategory) async throws -> [String] {
      let page = try await settingsPage(category)
      defer { page.window.close() }
      return page.elements().keys.filter { $0.hasSuffix(".reset") }.sorted()
    }
    let defaultGlass = ConfigurationSetting.backgroundGlass.value(in: .defaults)
    for (setting, value) in [
      (ConfigurationSetting.backgroundOpacity, "0.7"), (.backgroundGlass, defaultGlass),
      // Unset follows Ghostty, so an explicit value counts even when it matches the fallback.
      (.shellIntegration, ConfigurationSetting.shellIntegration.value(in: .defaults)),
    ] {
      try await assertAsync(
        true, await owner.save(setting, value: value, expected: try owner.source()))
    }

    let appearance = try await resettable(.appearance)
    XCTAssertEqual(appearance, ["appearance.background_opacity.reset"])
    let terminal = try await resettable(.terminal)
    XCTAssertEqual(terminal, ["terminal.profile.global.shell_integration.reset"])

    let page = try await settingsPage(.appearance)
    defer { page.window.close() }
    let icon = try XCTUnwrap(page.elements()["appearance.background_opacity.reset"] as AnyObject?)
    XCTAssertEqual(icon.accessibilityPerformPress?(), true)
    for _ in 0..<400 where owner.isChanged(.backgroundOpacity) {
      try await Task.sleep(for: .milliseconds(5))
    }
    XCTAssertEqual(
      owner.current.config.appearance.backgroundOpacity,
      IbudoConfig.defaults.appearance.backgroundOpacity)
    XCTAssertFalse(owner.isChanged(.backgroundOpacity))
  }

  func testKeymapFileRowShowsLoadedBrokenAndMissingFiles() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    let keymap = owner.current.paths.keymapURL
    func texts() async throws -> [String] {
      let page = try await settingsPage(.keybindings)
      defer { page.window.close() }
      return accessibilityTree(try XCTUnwrap(page.window.contentView)).flatMap {
        [$0.accessibilityLabel?(), ($0 as? NSObject).flatMap(accessibilityText)].compactMap { $0 }
      }
    }
    let loaded = try await texts()
    XCTAssertTrue(loaded.contains("· loaded"))
    XCTAssertTrue(loaded.contains("Open Keymap"))

    try Data("not JSON".utf8).write(to: keymap)
    _ = await owner.reloadFiles()
    let broken = try await texts()
    XCTAssertTrue(
      broken.contains("Not loaded. ibùdó uses the last valid values, or the defaults."))
    XCTAssertFalse(broken.contains("· loaded"))

    try FileManager.default.removeItem(at: keymap)
    _ = await owner.reloadFiles()
    let missing = try await texts()
    XCTAssertTrue(missing.contains("Create Default File"))
    XCTAssertFalse(missing.contains("Open Keymap"))
  }
}
