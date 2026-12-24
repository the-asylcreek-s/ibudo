import IbudoAppShell
import IbudoStorage
import SwiftUI

/// One titled group of setting rows, shared by every settings page.
struct SettingsSection: View {
  let title: String
  let settings: [ConfigurationSetting]
  var footer: String?
  let configuration: AppConfigurationOwner
  let navigation: SettingsNavigationModel

  var body: some View {
    Section {
      ForEach(settings) { setting in
        SettingsFieldView(
          setting: setting, configuration: configuration,
          field: navigation.draft(for: setting, configuration: configuration),
          fontFamilies: navigation.fontFamilies
        )
        .id(setting)
      }
    } header: {
      Text(title).padding(.top, IbudoTheme.scaledExtra(6)).id(title)
    } footer: {
      if let footer { Text(footer) }
    }
  }
}

/// Theme, fonts and window.
struct AppearanceSettingsView: View {
  let configuration: AppConfigurationOwner
  let navigation: SettingsNavigationModel

  var body: some View {
    Section {
      ThemePickerView(
        model: navigation.themePicker(configuration: configuration), configuration: configuration)
    } header: {
      // On the header, so revealing the themes shows the section title too.
      Text("Theme").padding(.top, IbudoTheme.scaledExtra(6))
        .id(SettingsNavigationModel.themesAnchor)
    } footer: {
      Text("Theme changes apply immediately to the app and to local terminals.")
    }
    SettingsSection(
      title: "Fonts",
      settings: [
        .uiFont, .uiFontStyle, .uiFontSize, .monoFont, .monoFontStyle, .monoFontSize,
        .monoFontWeight,
      ],
      footer:
        "Interface font changes apply immediately. Monospace changes reload supported local terminals.",
      configuration: configuration, navigation: navigation
    )
    .task { await navigation.fontFamilies.refresh() }
    SettingsSection(
      title: "Window",
      settings: [
        .backgroundOpacity, .backgroundGlass, .bottomBar, .bottomBarPinnedSidebar,
        .bottomBarFadedOpacity, .paneTabs, .unfocusedSplitDimming, .sidebarWidth,
      ],
      footer: "Window changes apply immediately.",
      configuration: configuration, navigation: navigation)
  }
}
