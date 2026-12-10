import Foundation
import Testing

@testable import IbudoCore
@testable import IbudoStorage

@Suite("Appearance font config")
struct AppearanceFontConfigSwiftPMTests {
  private func load(_ source: String) -> IbudoConfigLoadResult {
    IbudoConfigLoader().loadConfig(source: source, sourceURL: URL(fileURLWithPath: "/config.toml"))
  }

  @Test func defaultsLeaveFontsUnsetAndUIFontSizeAtThirteen() {
    let appearance = IbudoConfig.defaults.appearance
    #expect(appearance.uiFont == nil)
    #expect(appearance.uiFontStyle == nil)
    #expect(appearance.monoFontStyle == nil)
    #expect(appearance.uiFontSize == 13)
    #expect(appearance.monoFont == nil)
    #expect(appearance.monoFontSize == nil)
    #expect(appearance.monoFontWeight == nil)
  }

  @Test func newKeysLoadWithPresence() {
    let result = load(
      """
      [appearance]
      ui_font = "Inter"
      ui_font_style = "Light"
      ui_font_size = 15
      mono_font = "Maple Mono"
      mono_font_style = "Italic"
      mono_font_size = 14.5
      mono_font_weight = 500
      """)
    #expect(result.config.appearance.uiFontStyle == "Light")
    #expect(result.config.appearance.monoFontStyle == "Italic")

    #expect(result.state == .loaded)
    #expect(result.config.appearance.uiFont == "Inter")
    #expect(result.config.appearance.uiFontSize == 15)
    #expect(result.config.appearance.monoFont == "Maple Mono")
    #expect(result.config.appearance.monoFontSize == 14.5)
    #expect(result.config.appearance.monoFontWeight == 500)
    for key in [
      "appearance.ui_font", "appearance.ui_font_size", "appearance.mono_font",
      "appearance.mono_font_size", "appearance.mono_font_weight",
      "appearance.ui_font_style", "appearance.mono_font_style",
    ] {
      #expect(result.sourcePresence.contains(key))
    }
  }

  @Test func fontPreferencesCarryEveryAppearanceFontKey() {
    let result = load(
      """
      [appearance]
      ui_font = "Inter"
      ui_font_style = "Light"
      ui_font_size = 15
      mono_font = "Maple Mono"
      mono_font_style = "Italic"
      mono_font_size = 14.5
      mono_font_weight = 500
      """)
    #expect(
      result.config.appearance.fontPreferences
        == FontPreferences(
          uiFamily: "Inter", uiStyle: "Light", uiSize: 15, monoFamily: "Maple Mono",
          monoSize: 14.5, monoWeight: 500, monoStyle: "Italic"))
    #expect(IbudoConfig.defaults.appearance.fontPreferences == FontPreferences())
  }

  @Test(arguments: [
    "ui_font_size = 11", "ui_font_size = 21", "mono_font_size = 9", "mono_font_size = 19",
    "mono_font_weight = 99", "mono_font_weight = 901", "mono_font_weight = 400.5",
    "ui_font = \"\"", "mono_font = \"\"", "ui_font_style = \"\"", "mono_font_style = \"\"",
  ])
  func outOfRangeOrEmptyValuesAreRejected(line: String) {
    let result = load("[appearance]\n\(line)\n")

    #expect(result.state == .defaulted)
    #expect(result.diagnostics.count == 1)
    #expect(result.diagnostics.first?.location?.hasPrefix("appearance.") == true)
  }

  @Test func rangeEdgesAreAccepted() {
    let result = load(
      "[appearance]\nui_font_size = 12\nmono_font_size = 18\nmono_font_weight = 100\n")
    let lower = load("[appearance]\nui_font_size = 20\nmono_font_size = 10\n")

    #expect(result.state == .loaded)
    #expect(result.config.appearance.uiFontSize == 12)
    #expect(result.config.appearance.monoFontSize == 18)
    #expect(result.config.appearance.monoFontWeight == 100)
    #expect(lower.state == .loaded)
    #expect(lower.config.appearance.uiFontSize == 20)
    #expect(lower.config.appearance.monoFontSize == 10)
  }

  @Test func legacyOnlyKeysFillTheNewFieldsAndPresence() {
    let result = load(
      """
      [terminal.profile.global]
      font_family = "Maple Mono"
      font_size = 13.0
      """)

    #expect(result.state == .loaded)
    #expect(result.config.appearance.monoFont == "Maple Mono")
    #expect(result.config.appearance.monoFontSize == 13)
    #expect(result.sourcePresence.contains("appearance.mono_font"))
    #expect(result.sourcePresence.contains("appearance.mono_font_size"))
    #expect(result.sourcePresence.contains("terminal.profile.global.font_family"))
  }

  /// The owner's real file has only the legacy keys; the bridge emits `font-family`/`font-size`
  /// overrides from exactly these presence keys and values, as it did before the rename.
  @Test func ownersLegacyConfigDrivesTheSameTerminalOverrides() {
    let result = load(
      "[terminal.profile.global]\nfont_family = \"Maple Mono\"\nfont_size = 13.0\n")

    #expect(result.sourcePresence.contains("appearance.mono_font"))
    #expect(result.config.appearance.monoFont == "Maple Mono")
    #expect(result.sourcePresence.contains("appearance.mono_font_size"))
    #expect(result.config.appearance.monoFontSize == 13)
    #expect(!result.sourcePresence.contains("appearance.mono_font_weight"))
  }

  @Test func newKeysWinOverLegacyKeys() {
    let result = load(
      """
      [terminal.profile.global]
      font_family = "Legacy Mono"
      font_size = 17

      [appearance]
      mono_font = "New Mono"
      mono_font_size = 11
      """)

    #expect(result.config.appearance.monoFont == "New Mono")
    #expect(result.config.appearance.monoFontSize == 11)
  }

  @Test(arguments: ["font_size = 19", "font_size = 9", "font_family = \"\""])
  func invalidLegacyValuesStillRaiseADiagnostic(line: String) {
    let result = load("[terminal.profile.global]\n\(line)\n")

    #expect(result.state == .defaulted)
    #expect(result.diagnostics.first?.location?.hasPrefix("terminal.profile.global.font_") == true)
  }

  @Test func descriptorsMatchTheTypographyContract() {
    #expect(ConfigurationSetting.monoFont.legacyKey == "terminal.profile.global.font_family")
    #expect(ConfigurationSetting.monoFontSize.legacyKey == "terminal.profile.global.font_size")
    #expect(ConfigurationSetting.uiFont.legacyKey == nil)
    let typography: [ConfigurationSetting] = [
      .uiFont, .uiFontStyle, .uiFontSize, .monoFont, .monoFontStyle, .monoFontSize,
      .monoFontWeight,
    ]
    for setting in typography {
      #expect(setting.category == .appearance)
      #expect(setting.allowsRemoval)
    }
    #expect(ConfigurationSetting.uiFont.applyTiming == .live)
    #expect(ConfigurationSetting.uiFontStyle.applyTiming == .live)
    #expect(ConfigurationSetting.monoFontStyle.applyTiming == .terminalReload)
    #expect(ConfigurationSetting.monoFont.styleCompanion == .monoFontStyle)
    #expect(ConfigurationSetting.uiFont.styleCompanion == .uiFontStyle)
    #expect(ConfigurationSetting.monoFontSize.styleCompanion == nil)
    #expect(ConfigurationSetting.uiFontSize.applyTiming == .live)
    #expect(ConfigurationSetting.monoFont.applyTiming == .terminalReload)
    #expect(ConfigurationSetting.monoFontSize.applyTiming == .terminalReload)
    #expect(ConfigurationSetting.monoFontWeight.applyTiming == .terminalReload)
  }
}
