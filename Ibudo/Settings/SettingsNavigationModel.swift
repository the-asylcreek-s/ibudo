import AppKit
import IbudoCommands
import IbudoCore
import IbudoStorage
import Observation

@MainActor @Observable
final class SettingsNavigationModel {
  static let filesCategory = "Config & Diagnostics"
  static let serversCategory = "Servers"
  static let programsCategory = "Programs"
  static let categories: [String] = {
    var categories = ConfigurationSettingCategory.allCases.map(\.rawValue)
      + [serversCategory, filesCategory]
    let terminal = categories.firstIndex(of: ConfigurationSettingCategory.terminal.rawValue)!
    categories.insert(programsCategory, at: terminal + 1)
    return categories
  }()
  static let themesAnchor = "appearance.theme"
  var showsAddServer = false
  private(set) var category = ConfigurationSettingCategory.appearance.rawValue {
    // Leaving a page removes its fields without a focus change, so the open row saves here.
    didSet { programDraft?.commit() }
  }
  var search = "" {
    didSet {
      if !search.isEmpty { keybindingsEditor?.leave() }
      if oldValue.isEmpty, !search.isEmpty { programDraft?.commit() }
      changed?()
    }
  }
  /// The Keybindings page's own filter and search.
  var keybindingFilter = KeybindingFilter.all {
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
  /// The open row of the Programs page.
  private(set) var programDraft: ProgramDraft?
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

  /// Opens the page on this program. An id that is not in the config leaves no row open.
  @discardableResult
  func revealProgram(_ id: String?, configuration: AppConfigurationOwner) -> Task<Void, Never>? {
    select(Self.programsCategory)
    guard let id, programDraft?.program.id != id else { return nil }
    guard let program = configuration.current.config.terminal.programs.first(where: { $0.id == id })
    else {
      let closing = closeProgram()
      return Task { _ = await closing.value }
    }
    return openProgram(program, configuration: configuration)
  }

  /// Nil starts a new program.
  @discardableResult
  func openProgram(_ program: TerminalProgram?, configuration: AppConfigurationOwner)
    -> Task<Void, Never>
  {
    let closing = closeProgram()
    return Task {
      guard await closing.value else { return }
      programDraft = ProgramDraft(program, configuration: configuration)
    }
  }

  /// False when the open row's text could not be saved, so the row stays.
  @discardableResult
  func closeProgram() -> Task<Bool, Never> {
    let draft = programDraft
    let saving = draft?.commit()
    return Task {
      guard await saving?.value != false else { return false }
      if programDraft === draft { dropProgramDraft() }
      return true
    }
  }

  @discardableResult
  func removeProgram() -> Task<Void, Never> {
    let draft = programDraft
    // Undoing its last key change would bring back keys for a program that is gone.
    if draft?.saved != nil { keybindingsEditor?.leave() }
    let removing = draft?.remove()
    return Task {
      if await removing?.value == true, programDraft === draft { dropProgramDraft() }
    }
  }

  func discardProgram() {
    programDraft?.discard()
    dropProgramDraft()
  }

  /// No recorder stays open on a form that is gone.
  private func dropProgramDraft() {
    keybindingsEditor?.cancel()
    programDraft = nil
  }

  func programsReloaded(_ programs: [TerminalProgram]) {
    if programDraft?.sync(with: programs) == false { discardProgram() }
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
