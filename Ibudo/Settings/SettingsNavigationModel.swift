import AppKit
import IbudoCommands
import IbudoStorage
import Observation

@MainActor @Observable
final class SettingsNavigationModel {
  static let filesCategory = "Config & Diagnostics"
  static let serversCategory = "Servers"
  static let categories = ConfigurationSettingCategory.allCases.map(\.rawValue)
    + [serversCategory, filesCategory]
  static let themesAnchor = "appearance.theme"
  var showsAddServer = false
  private(set) var category = ConfigurationSettingCategory.appearance.rawValue
  var search = "" {
    didSet {
      if !search.isEmpty { keybindingsEditor?.leave() }
      changed?()
    }
  }
  /// The Keybindings page's own filter and search.
  var keybindingFilter = KeybindingFilter.withKeybinding {
    didSet { if keybindingFilter != oldValue { keybindingsEditor?.cancel() } }
  }
  var keybindingSearch = "" {
    didSet { if keybindingSearch != oldValue { keybindingsEditor?.cancel() } }
  }
  private(set) var revealedSetting: ConfigurationSetting?
  private(set) var revealsThemes = false
  private(set) var history = [ConfigurationSettingCategory.appearance.rawValue]
  private var historyIndex = 0
  var drafts: [ConfigurationSetting: SettingsFieldDraft] = [:]
  @ObservationIgnored var changed: (() -> Void)?
  let fontFamilies = InstalledFontFamilies()
  @ObservationIgnored private var themePicker: ThemePickerModel?
  @ObservationIgnored private(set) var keybindingsEditor: KeybindingsEditor?
  /// The Settings window, whose keys the Keybindings page records.
  @ObservationIgnored weak var window: NSWindow?

  /// One per Settings window, so the page keeps its note when its views are rebuilt.
  func keybindingsEditor(
    configuration: AppConfigurationOwner, routing: CommandRoutingRuntime?
  ) -> KeybindingsEditor {
    if let keybindingsEditor { return keybindingsEditor }
    let editor = KeybindingsEditor(navigation: self, configuration: configuration, routing: routing)
    keybindingsEditor = editor
    return editor
  }

  /// One per Settings window, so leaving and re-entering Appearance keeps the loaded list.
  func themePicker(configuration: AppConfigurationOwner) -> ThemePickerModel {
    if let themePicker { return themePicker }
    let picker = ThemePickerModel(services: .production(configuration))
    themePicker = picker
    return picker
  }

  /// Settings is shown again. Its content was rebuilt when it closed, so the picker opened then, on
  /// what may be an older theme. Its first open comes from the view.
  func reopenThemePicker() {
    guard let themePicker, themePicker.isLoaded else { return }
    Task { await themePicker.open() }
  }

  var canGoBack: Bool { historyIndex > 0 }
  var canGoForward: Bool { historyIndex + 1 < history.count }
  var title: String { search.isEmpty ? category : "Search Results" }

  func select(_ category: String) {
    guard Self.categories.contains(category) else { return }
    search = ""
    keybindingSearch = ""
    revealedSetting = nil
    revealsThemes = false
    if self.category != category {
      keybindingsEditor?.leave()
      history = Array(history.prefix(historyIndex + 1))
      history.append(category)
      historyIndex = history.count - 1
      self.category = category
    }
    changed?()
  }

  func reveal(_ setting: ConfigurationSetting) {
    select(setting.category.rawValue)
    revealedSetting = setting
  }

  func revealThemes() {
    select(ConfigurationSettingCategory.appearance.rawValue)
    revealsThemes = true
  }

  func goBack() {
    guard canGoBack else { return }
    historyIndex -= 1
    restoreHistoryEntry()
  }

  func goForward() {
    guard canGoForward else { return }
    historyIndex += 1
    restoreHistoryEntry()
  }

  private func restoreHistoryEntry() {
    keybindingsEditor?.leave()
    search = ""
    keybindingSearch = ""
    revealedSetting = nil
    revealsThemes = false
    category = history[historyIndex]
    changed?()
  }

  func draft(for setting: ConfigurationSetting, configuration: AppConfigurationOwner)
    -> SettingsFieldDraft
  {
    if let draft = drafts[setting] { return draft }
    let draft = SettingsFieldDraft(text: setting.value(in: configuration.current.config))
    drafts[setting] = draft
    return draft
  }
}
