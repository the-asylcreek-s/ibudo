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
      // The grouped form's row padding is fixed, so larger text gets the difference here.
      .padding(.vertical, IbudoTheme.scaledExtra(4))
      .help(setting.help)
      .disabled(
        setting == .notificationSound && !configuration.current.config.notifications.macosEnabled
      )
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
        // The folder and typography pop-ups offer the unset default as an item.
        if setting.allowsRemoval && setting.controlKind != .folder && !setting.isTypography {
          Button(action: remove) {
            Text("Use Ghostty/default").font(IbudoTheme.swiftUIFont(size: 11))
          }
        }
        if field.error != nil {
          Button(action: reloadAndRetry) {
            Text("Reload and retry").font(IbudoTheme.swiftUIFont(size: 11))
          }
        }
      }
    } label: {
      VStack(alignment: .leading, spacing: IbudoTheme.scaled(3)) {
        Text(setting.label)
        Text(rowHelp).font(IbudoTheme.swiftUIFont(size: 11)).foregroundStyle(IbudoTheme.secondaryText)
        // Drawn with the live fonts, so family, style, size and weight changes show at once.
        if setting == .uiFont {
          Text("The quick brown fox jumps over the lazy dog 0123456789")
            .font(IbudoTheme.swiftUIFont(size: 13)).lineLimit(1)
        } else if setting == .monoFont {
          Text(#"0O 1lI {} => let value = "ibudo""#).font(IbudoTheme.swiftUICodeFont()).lineLimit(1)
        }
        // The folder and typography rows' values already say when they are unset.
        if setting.allowsRemoval && setting.controlKind != .folder && !setting.isTypography {
          Text(
            configuration.current.configSourcePresence.contains(setting.rawValue)
              ? "Explicit override" : unsetCaption
          )
          .font(IbudoTheme.swiftUIFont(size: 11)).foregroundStyle(IbudoTheme.secondaryText)
        }
        if setting.applyTiming == .restart || setting.applyTiming == .nextLaunch {
          Text(
            configuration.isPendingRestart(setting)
              ? "Pending restart" : setting.applyTiming.rawValue
          )
          .font(IbudoTheme.swiftUIFont(size: 11))
          .foregroundStyle(configuration.isPendingRestart(setting) ? IbudoTheme.warning : IbudoTheme.secondaryText)
        }
        if let error = field.error {
          Text(error).font(IbudoTheme.swiftUIFont(size: 11)).foregroundStyle(IbudoTheme.error).textSelection(
            .enabled)
        }
      }
    }
  }

  private var unsetCaption: String { "Ghostty/default; shown value is the ibùdó fallback" }

  private var rowHelp: String {
    switch setting {
    case .monoFont: "Override the font supplied by Ghostty."
    case .monoFontSize: "Override the font size in points for terminals and code."
    case .shellIntegration: "Existing shells keep their startup behavior."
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
    case .text, .number:
      TextField(
        setting.label,
        text: Binding(
          get: { field.text },
          set: { value in
            beginEditing()
            field.text = value
            field.removesOverride = false
            field.dirty = true
          })
      )
      .labelsHidden().textFieldStyle(.roundedBorder)
      .frame(width: IbudoTheme.scaled(setting.controlKind == .number ? 80 : 190))
      .focused($focused).onSubmit { commit() }
      .accessibilityIdentifier(setting.rawValue)
    case .folder:
      // Like Safari's download location: one pop-up for the folder, "Ask every time" and Other….
      IbudoPopUpButton(
        selection: field.text,
        options: folderOptions,
        sizesToSelection: true,
        accessibilityLabel: setting.label,
        accessibilityIdentifier: setting.rawValue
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
      ).labelsHidden().toggleStyle(.switch).accessibilityIdentifier(setting.rawValue)
    case .choice(let values):
      IbudoPopUpButton(
        selection: field.text,
        options: values.map { ($0, $0.replacingOccurrences(of: "_", with: " ").capitalized) },
        accessibilityLabel: setting.label,
        accessibilityIdentifier: setting.rawValue
      ) { value in
        beginEditing()
        field.text = value
        field.removesOverride = false
        field.dirty = true
        commit()
      }
      .fixedSize()
    case .opacity(let range):
      let current =
        Double(field.text) ?? Double(setting.value(in: configuration.current.config)) ?? 0
      HStack {
        Slider(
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
            }), in: range, step: 0.01,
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

  /// The unset default is the first item, and choosing saves at once.
  private var typographyMenu: some View {
    let selection = typographySelection
    let items = typographyItems
    var options: [IbudoPopUpOption<String>] = [.option("", title: typographyDefaultLabel)]
    if !selection.isEmpty && !items.contains(where: { $0.value == selection }) {
      options.append(.option(selection, title: selection))
    }
    options += items.map { .option($0.value, title: $0.label) }
    return IbudoPopUpButton(
      selection: selection, options: options, sizesToSelection: true,
      accessibilityLabel: setting.label, accessibilityIdentifier: setting.rawValue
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
