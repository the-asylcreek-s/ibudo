import IbudoAppShell
import IbudoStorage
import SwiftUI

/// One titled group of setting rows, shared by every settings page.
struct SettingsSection: View {
  let title: String
  let settings: [ConfigurationSetting]
  var footer: String?
  /// Scroll target placed on the header; defaults to the title.
  var anchor: String?
  let configuration: AppConfigurationOwner
  let navigation: SettingsNavigationModel

  var body: some View {
    Section {
      ForEach(settings) { setting in
        SettingsFieldView(
          setting: setting, configuration: configuration,
          field: navigation.draft(for: setting, configuration: configuration)
        )
        .id(setting)
      }
    } header: {
      Text(title).padding(.top, IbudoTheme.scaledExtra(6)).id(anchor ?? title)
    } footer: {
      if let footer { Text(footer) }
    }
  }
}

/// Fonts and window. The Theme section joins above Fonts when the theme list lands; until then
/// the theme anchor sits on the first section so "Theme" in search scrolls to the top.
struct AppearanceSettingsView: View {
  let configuration: AppConfigurationOwner
  let navigation: SettingsNavigationModel

  var body: some View {
    SettingsSection(
      title: "Fonts",
      settings: [.uiFont, .uiFontSize, .monoFont, .monoFontSize, .monoFontWeight],
      footer: "Interface font changes apply immediately. Monospace changes reload supported local terminals.",
      anchor: SettingsNavigationModel.themesAnchor,
      configuration: configuration, navigation: navigation)
    SettingsSection(
      title: "Window", settings: [.backgroundOpacity, .backgroundGlass],
      footer: "Window changes apply immediately.",
      configuration: configuration, navigation: navigation)
  }
}
