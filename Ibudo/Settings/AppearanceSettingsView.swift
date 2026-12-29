import IbudoAppShell
import IbudoStorage
import SwiftUI

/// One titled group of setting rows, shared by every settings page.
struct SettingsSection: View {
  /// Nil when it would only repeat the page title.
  let title: String?
  var preview: SettingsFontPreview?
  let settings: [ConfigurationSetting]
  var footer: String?
  let configuration: AppConfigurationOwner
  let navigation: SettingsNavigationModel

  var body: some View {
    Section {
      if let preview { preview }
      ForEach(settings) { setting in
        SettingsFieldView(
          setting: setting, configuration: configuration,
          field: navigation.draft(for: setting, configuration: configuration),
          fontFamilies: navigation.fontFamilies
        )
        .id(setting)
      }
    } header: {
      if let title { SettingsSectionHeader(title) }
    } footer: {
      if let footer { SettingsHelpText(footer) }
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
      SettingsSectionHeader("Theme").id(SettingsNavigationModel.themesAnchor)
    }
    // The previews use the live fonts, so family, style, size and weight changes show at once.
    SettingsSection(
      title: "Interface font",
      preview: SettingsFontPreview(
        sample: "The quick brown fox jumps over the lazy dog 0123456789",
        font: IbudoTheme.swiftUIFont(size: 13)),
      settings: [.uiFont, .uiFontStyle, .uiFontSize],
      configuration: configuration, navigation: navigation
    )
    .task { await navigation.fontFamilies.refresh() }
    SettingsSection(
      title: "Monospace font",
      preview: SettingsFontPreview(
        sample: #"0O 1lI {} => let value = "ibudo""#, font: IbudoTheme.swiftUICodeFont()),
      settings: [.monoFont, .monoFontStyle, .monoFontSize, .monoFontWeight],
      footer: "Changes reload open terminals, including SSH and forwarded ones.",
      configuration: configuration, navigation: navigation
    )
    SettingsSection(
      title: "Window",
      settings: [
        .backgroundOpacity, .backgroundGlass, .bottomBar, .bottomBarPinnedSidebar,
        .bottomBarFadedOpacity, .paneTabs, .unfocusedSplitDimming, .floatingPaneBlur,
        .floatingPaneShadow, .sidebarWidth,
      ],
      configuration: configuration, navigation: navigation)
  }
}
