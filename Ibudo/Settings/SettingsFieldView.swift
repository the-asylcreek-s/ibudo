import AppKit
import IbudoAppShell
import IbudoCore
import IbudoStorage
import Observation
import SwiftUI

@MainActor @Observable
final class SettingsFieldDraft {
  var text: String
  var expected: ConfigurationSourceSnapshot?
  var error: String?
  var dirty = false
  var removesOverride = false
  /// Set by the view before it starts the save task, so a second commit in the same turn waits.
  var saving = false
  /// A commit asked for while a save ran; it runs once that save finishes.
  var commitPending = false
  init(text: String) { self.text = text }

  func commit(_ setting: ConfigurationSetting, configuration: AppConfigurationOwner) async -> Bool {
    defer { saving = false }
    guard dirty, let expected else { return false }
    let saved = await configuration.save(
      setting, value: removesOverride ? nil : text, expected: expected)
    if !saved {
      error = configuration.saveFailureMessage
    }
    return saved
  }
}

struct SettingsFieldView: View {
  let setting: ConfigurationSetting
  let configuration: AppConfigurationOwner
  @Bindable var field: SettingsFieldDraft
  let fontFamilies: InstalledFontFamilies
  @FocusState private var focused: Bool

  var body: some View {
    row
      .help(help)
      .onAppear { if !field.dirty { reset() } }
      .onChange(of: focused) { _, focused in
        if focused { beginEditing() } else if field.dirty { commit() }
      }
      .onChange(of: configuration.revision) { _, _ in if !field.dirty { reset() } }
      .onExitCommand {
        reset()
        configuration.cancelPreview()
      }
  }

  @ViewBuilder private var row: some View {
    if setting.controlKind == .names {
      SettingsNamesRow(
        setting: setting, names: ConfigurationSetting.names(in: field.text), error: field.error,
        edit: editNames, resetToDefault: resetNames, retry: reloadAndRetry, discard: reset)
    } else {
      labeledRow
    }
  }

  private var labeledRow: some View {
    LabeledContent {
      VStack(alignment: .trailing, spacing: IbudoTheme.scaled(6)) {
        control
          .disabled(
            setting == .notificationSound
              && !configuration.current.config.notifications.macosEnabled)
        if field.error != nil {
          Button(action: reloadAndRetry) {
            Text("Reload and retry").font(IbudoTheme.swiftUIFont(size: 11))
          }
        }
      }
    } label: {
      VStack(alignment: .leading, spacing: IbudoTheme.scaled(3)) {
        HStack(spacing: IbudoTheme.scaled(4)) {
          Text(rowLabel)
          if configuration.isChanged(setting) {
            SettingsResetButton(setting: setting, action: remove)
          }
        }
        if let note { SettingsHelpText(note) }
        if configuration.isPendingRestart(setting) {
          SettingsHelpText("Pending restart", color: IbudoTheme.warning)
        }
        if let error = field.error {
          SettingsHelpText(error, color: IbudoTheme.error).textSelection(.enabled)
        }
      }
    }
  }

  /// The font sections name the font, so their rows only name the part they change.
  private var rowLabel: String {
    switch setting {
    case .uiFont, .monoFont: "Family"
    case .uiFontStyle, .monoFontStyle: "Style"
    case .uiFontSize, .monoFontSize: "Size"
    case .monoFontWeight: "Weight"
    case .ghosttyConfigPath: "Config path"
    case .paneTabs: "Tabs"
    default: setting.label
    }
  }

  /// Only what someone needs before they choose. The rest shows on hover.
  private var note: String? {
    switch setting {
    case .notificationsEnabled: "When off, they wait in the bell."
    case .monoFontWeight: "Variable fonts only, such as Maple Mono."
    case .shellIntegration: "Shells already open keep how they started."
    case .tmuxDiscovery: "Also needed for Neovim inside tmux."
    default: nil
    }
  }

  private var help: String {
    switch setting {
    case .uiFont: "Unset uses the system font."
    case .uiFontStyle: "Heavier text, like titles, keeps its weight and only follows italic."
    case .uiFontSize: "In points. The interface scales with it."
    case .monoFont:
      "Unset follows Ghostty, then the system monospaced font. Changes reload open terminals, including SSH and forwarded ones."
    case .monoFontStyle: "On variable fonts the weight setting overrides the weight of the face."
    case .monoFontSize: "In points, for terminals and code."
    case .shellIntegration:
      "Follows Ghostty until you change it. Changes reload open terminals, including SSH and forwarded ones."
    default: setting.help
    }
  }

  @ViewBuilder private var control: some View {
    if setting.isTypography {
      typographyMenu
    } else {
      standardControl
    }
  }

  @ViewBuilder private var standardControl: some View {
    switch setting.controlKind {
    case .names:
      EmptyView()  // Drawn by `SettingsNamesRow`, across the whole row.
    case .text:
      textField.frame(width: IbudoTheme.scaled(220))
    case .number:
      HStack(spacing: IbudoTheme.scaled(9)) {
        textField.multilineTextAlignment(.trailing).frame(width: IbudoTheme.scaled(58))
          // Saved on release, so a held key writes the file once.
          .onKeyPress(keys: [.upArrow, .downArrow], phases: .all) { press in
            // macOS sends no key release while ⌘ is down, so the step would not be saved.
            guard !press.modifiers.contains(.command) else { return .ignored }
            if press.phase == .up { commit() } else { step(up: press.key == .upArrow) }
            return .handled
          }
        // As wide as the longest unit in the section, so the boxes line up.
        Text(setting == .runtimeLogRetention ? "minutes" : setting.unit(for: "") ?? "").hidden()
          .overlay(alignment: .leading) { Text(setting.unit(for: field.text) ?? "").fixedSize() }
      }
    case .folder:
      // Like Safari's download location: one pop-up for the folder, "Ask every time" and Other….
      SettingsPopUp(
        selection: field.text, options: folderOptions, label: setting.label,
        identifier: setting.rawValue
      ) { value in
        if value.isEmpty { remove() } else if value != field.text { choose(value) }
      }
      // Hugs the folder name like the other pop-ups.
      .fixedSize()
      .help(field.text)
    case .toggle:
      Toggle(
        setting.label,
        isOn: Binding(
          get: { field.text == "true" },
          set: { value in
            beginEditing()
            field.text = String(value)
            field.removesOverride = false
            field.dirty = true
            commit()
          })
      ).labelsHidden().accessibilityIdentifier(setting.rawValue)
    case .choice(let values):
      popUp(
        values.map {
          .option(
            $0,
            title: $0 == BrowserSearchEngine.duckDuckGo.rawValue
              ? "DuckDuckGo" : $0.replacingOccurrences(of: "_", with: " ").capitalized)
        })
    case .points(let values):
      popUp(values.map { .option(String($0), title: "\($0) points") })
    case .opacity(let range):
      let current =
        Double(field.text) ?? Double(setting.value(in: configuration.current.config)) ?? 0
      HStack {
        SettingsSlider(
          value: Binding(
            get: { current },
            set: { raw in
              // Whole percents: a stepped float like 0.4000000000000001 would fail the range check.
              let value = min(max((raw * 100).rounded() / 100, range.lowerBound), range.upperBound)
              beginEditing()
              field.text = String(value)
              field.removesOverride = false
              field.dirty = true
              // Only the window background has a live preview; other sliders apply on release.
              if setting == .backgroundOpacity { configuration.previewOpacity(value) }
            }), range: range,
          onEditingChanged: { editing in
            if editing { beginEditing() } else if field.dirty { commit() }
          }
        ).frame(
          minWidth: IbudoTheme.scaled(100), idealWidth: IbudoTheme.scaled(150),
          maxWidth: IbudoTheme.scaled(180))
          .accessibilityLabel(setting.label)
          .accessibilityValue("\(Int((current * 100).rounded())) percent")
          .accessibilityIdentifier(setting.rawValue)
        Text("\(Int((current * 100).rounded()))%")
          .monospacedDigit().frame(width: IbudoTheme.scaled(45), alignment: .trailing)
      }.accessibilityElement(children: .contain)
    }
  }

  private var textField: some View {
    TextField(
      setting.label,
      text: Binding(
        get: { field.text },
        set: { value in
          beginEditing()
          field.text = value
          field.removesOverride = false
          field.dirty = true
        }), prompt: Text(verbatim: "")
    )
    .labelsHidden().settingsField()
    .focused($focused).onSubmit { commit() }
    .accessibilityIdentifier(setting.rawValue)
  }

  private func step(up: Bool) {
    let saved = setting.value(in: configuration.current.config)
    guard let value = Int(field.text) ?? Int(saved),
      let next = setting.stepped(value, up: up)
    else { return }
    beginEditing()
    field.text = String(next)
    field.removesOverride = false
    field.dirty = true
  }

  /// Choosing saves at once.
  private func popUp(_ options: [IbudoPopUpOption<String>]) -> some View {
    SettingsPopUp(
      selection: field.text, options: options, label: setting.label, identifier: setting.rawValue
    ) { value in
      beginEditing()
      field.text = value
      field.removesOverride = false
      field.dirty = true
      commit()
    }
    .fixedSize()
  }

  /// The unset default is the first item, and choosing saves at once.
  private var typographyMenu: some View {
    let selection = typographySelection
    let items = typographyItems
    var options: [IbudoPopUpOption<String>] = [.option("", title: typographyDefaultLabel)]
    if !selection.isEmpty && !items.contains(where: { $0.value == selection }) {
      options.append(.option(selection, title: selection))
    }
    options += items.map { .option($0.value, title: $0.label) }
    return SettingsPopUp(
      selection: selection, options: options, label: setting.label, identifier: setting.rawValue
    ) { $0.isEmpty ? remove() : choose($0) }
    // Hugs the selected title like the other pop-ups instead of the longest family name.
    .fixedSize()
  }

  private var folderOptions: [IbudoPopUpOption<String>] {
    var options: [IbudoPopUpOption<String>] = []
    if !field.text.isEmpty { options.append(.option(field.text, title: folderName)) }
    options.append(.option("", title: "Ask every time"))
    options.append(.separator)
    options.append(.action(title: "Other…", perform: chooseFolder))
    return options
  }

  /// "" when the key is not in the config file. Sizes read as whole points when they are.
  private var typographySelection: String {
    guard configuration.current.configSourcePresence.contains(setting.rawValue) else { return "" }
    switch setting {
    case .uiFontSize, .monoFontSize: return Double(field.text).map(FontMenu.sizeText) ?? field.text
    default: return field.text
    }
  }

  private var typographyDefaultLabel: String {
    let defaults = configuration.defaultFonts
    return switch setting {
    case .uiFont: "System"
    case .monoFont: FontMenu.defaultMonoFontLabel(defaults)
    case .uiFontSize: FontMenu.defaultSizeLabel(defaults.uiSize)
    case .monoFontSize: FontMenu.defaultSizeLabel(defaults.monoSize)
    case .uiFontStyle: "Default (Regular)"
    // Whether Ghostty's own style applies depends on the family in use, not the unset defaults.
    case .monoFontStyle: FontMenu.defaultMonoStyleLabel(FontState.shared.fonts)
    case .monoFontWeight: "Default (\(FontMenu.weightName(defaults.monoWeight)))"
    default: ""
    }
  }

  private var typographyItems: [(value: String, label: String)] {
    switch setting {
    case .uiFont: fontFamilies.all.map { ($0, $0) }
    case .monoFont: systemMonoItems + fontFamilies.fixedPitch.map { ($0, $0) }
    case .uiFontSize: FontMenu.uiSizes.map { (String($0), String($0)) }
    case .monoFontSize: FontMenu.monoSizes.map { (String($0), String($0)) }
    case .uiFontStyle: Self.faceNames(ofFamily: styleFamily, hidingCondensed: true).map { ($0, $0) }
    case .monoFontStyle: Self.faceNames(ofFamily: styleFamily, hidingCondensed: false).map { ($0, $0) }
    case .monoFontWeight: FontMenu.weights.map { (String($0.value), $0.name) }
    default: []
    }
  }

  /// The family whose faces a style row lists: the one in use, including Ghostty's and the system's.
  private var styleFamily: String {
    let fonts = FontState.shared.fonts
    switch setting == .uiFontStyle ? fonts.ui : fonts.mono {
    case .named(let name): return name
    case .system:
      return setting == .uiFontStyle ? ".AppleSystemUIFont" : FontResolver.systemMonospacedFamily
    }
  }

  private static func faceNames(ofFamily family: String, hidingCondensed: Bool) -> [String] {
    let names = (NSFontManager.shared.availableMembers(ofFontFamily: family) ?? [])
      .compactMap { $0.count > 1 ? $0[1] as? String : nil }
    return hidingCondensed ? FontMenu.uiStyleNames(names) : names
  }

  /// "System monospace" when Ghostty supplies a family, and kept while chosen so a saved choice
  /// never shows as the raw family name.
  private var systemMonoItems: [(value: String, label: String)] {
    if let choice = FontMenu.systemMonoChoice(configuration.defaultFonts) { return [choice] }
    guard field.text == FontResolver.systemMonospacedFamily else { return [] }
    return [(FontResolver.systemMonospacedFamily, "System monospace")]
  }

  private func choose(_ value: String) {
    beginEditing()
    field.text = value
    field.removesOverride = false
    field.dirty = true
    commit()
  }

  /// Edits the draft as it is now, so a second edit made while the first saves keeps both.
  private func editNames(_ edit: ([String]) -> [String]) {
    choose(ConfigurationSetting.namesText(edit(ConfigurationSetting.names(in: field.text))))
  }

  private func resetNames() {
    // Shown before the save lands, so an edit made meanwhile starts from the default list.
    field.text = setting.value(in: .defaults)
    remove()
  }

  private func reloadAndRetry() {
    Task {
      await configuration.reloadFiles()
      do {
        field.expected = try configuration.source()
        commit()
      } catch { field.error = error.localizedDescription }
    }
  }

  private func beginEditing() {
    guard field.expected == nil else { return }
    do { field.expected = try configuration.source() } catch {
      field.error = error.localizedDescription
    }
  }

  private func commit() {
    guard field.dirty else { return }
    guard !field.saving else {
      field.commitPending = true
      return
    }
    guard field.expected != nil else {
      configuration.cancelPreview()
      return
    }
    let text = field.text
    let removesOverride = field.removesOverride
    field.saving = true
    Task {
      if await field.commit(setting, configuration: configuration) {
        if !field.dirty || (field.text == text && field.removesOverride == removesOverride) {
          reset()
        } else {
          // Edited while saving: keep the edit, against the file as saved.
          do { field.expected = try configuration.source() } catch {
            field.commitPending = false
            field.error = error.localizedDescription
            return
          }
          if field.commitPending {
            field.commitPending = false
            commit()
          }
        }
      } else {
        field.commitPending = false  // "Reload and retry" commits the latest text.
        field.error = configuration.saveFailureMessage
      }
    }
  }

  private var folderName: String { (field.text as NSString).lastPathComponent }

  private func chooseFolder() {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.allowsMultipleSelection = false
    panel.prompt = "Choose"
    panel.directoryURL = URL(
      fileURLWithPath: field.text.isEmpty
        ? NSHomeDirectory() : NSString(string: field.text).expandingTildeInPath,
      isDirectory: true)
    guard panel.runModal() == .OK, let url = panel.url else { return }
    beginEditing()
    field.text = ConfigurationSetting.storedFolderPath(url.path)
    field.removesOverride = false
    field.dirty = true
    commit()
  }

  private func remove() {
    beginEditing()
    field.removesOverride = true
    field.dirty = true
    commit()
  }

  private func reset() {
    field.commitPending = false
    field.text = setting.value(in: configuration.current.config)
    field.expected = nil
    field.error = nil
    field.dirty = false
    field.removesOverride = false
  }
}
