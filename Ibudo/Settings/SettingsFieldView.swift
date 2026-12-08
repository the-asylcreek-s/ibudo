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
  init(text: String) { self.text = text }

  func commit(_ setting: ConfigurationSetting, configuration: AppConfigurationOwner) -> Bool {
    guard dirty, let expected else { return false }
    let saved = configuration.save(setting, value: removesOverride ? nil : text, expected: expected)
    if !saved {
      error = configuration.operationError ?? "Saved, not applied. Review Files & Diagnostics."
    }
    return saved
  }
}

struct SettingsFieldView: View {
  let setting: ConfigurationSetting
  let configuration: AppConfigurationOwner
  @Bindable var field: SettingsFieldDraft
  @FocusState private var focused: Bool

  var body: some View {
    LabeledContent {
      VStack(alignment: .trailing, spacing: 6) {
        control
        // The folder and typography pop-ups offer the unset default as an item.
        if setting.allowsRemoval && setting.controlKind != .folder && !setting.isTypography {
          Button(action: remove) {
            Text("Use Ghostty/default").font(IbudoTheme.swiftUIFont(size: 11))
          }
        }
        if field.error != nil {
          Button {
            configuration.reloadFiles()
            do {
              field.expected = try configuration.source()
              commit()
            } catch { field.error = error.localizedDescription }
          } label: {
            Text("Reload and retry").font(IbudoTheme.swiftUIFont(size: 11))
          }
        }
      }
    } label: {
      VStack(alignment: .leading, spacing: 3) {
        Text(setting.label)
        Text(rowHelp).font(IbudoTheme.swiftUIFont(size: 11)).foregroundStyle(IbudoTheme.secondaryText)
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
    .help(setting.help)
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

  private var unsetCaption: String { "Ghostty/default; shown value is the Ibudo fallback" }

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
      .frame(width: setting.controlKind == .number ? 80 : 190)
      .focused($focused).onSubmit { commit() }
      .accessibilityIdentifier(setting.rawValue)
    case .folder:
      // Like Safari's download location: one pop-up for the folder, "Ask every time" and Other….
      Menu {
        Picker("", selection: Binding(get: { field.text }, set: { if $0.isEmpty { remove() } })) {
          if !field.text.isEmpty {
            Label(folderName, systemImage: "folder").tag(field.text)
          }
          Text("Ask every time").tag("")
        }
        .pickerStyle(.inline).labelsHidden()
        Divider()
        Button("Other…", action: chooseFolder)
      } label: {
        if field.text.isEmpty {
          Text("Ask every time")
        } else {
          Label(folderName, systemImage: "folder").lineLimit(1).truncationMode(.middle)
        }
      }
      // A long folder name truncates instead of pushing the pop-up onto its own line.
      .frame(maxWidth: 200, alignment: .trailing)
      .help(field.text)
      .accessibilityIdentifier(setting.rawValue)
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
    case .opacity:
      HStack {
        Slider(
          value: Binding(
            get: {
              Double(field.text) ?? configuration.current.config.appearance.backgroundOpacity
            },
            set: { value in
              beginEditing()
              field.text = String(value)
              field.removesOverride = false
              field.dirty = true
              configuration.previewOpacity(value)
            }), in: 0...1, step: 0.01,
          onEditingChanged: { editing in
            if editing { beginEditing() } else if field.dirty { commit() }
          }
        ).frame(minWidth: 100, idealWidth: 150, maxWidth: 180)
          .accessibilityLabel(setting.label)
          .accessibilityValue("\(Int((Double(field.text) ?? 0.5) * 100)) percent")
          .accessibilityIdentifier(setting.rawValue)
        Text("\(Int((Double(field.text) ?? 0.5) * 100))%")
          .monospacedDigit().frame(width: 45, alignment: .trailing)
      }.accessibilityElement(children: .contain)
    }
  }

  /// Like the folder pop-up: the unset default is the first item, and choosing saves at once.
  private var typographyMenu: some View {
    let items = typographyItems
    let selection = typographySelection
    return Menu {
      Picker(
        "",
        selection: Binding(
          get: { selection },
          set: { $0.isEmpty ? remove() : choose($0) })
      ) {
        Text(typographyDefaultLabel).tag("")
        if !selection.isEmpty && !items.contains(where: { $0.value == selection }) {
          Text(selection).tag(selection)
        }
        ForEach(items, id: \.value) { Text($0.label).tag($0.value) }
      }
      .pickerStyle(.inline).labelsHidden()
    } label: {
      Text(currentLabel(selection, items: items)).lineLimit(1).truncationMode(.tail)
    }
    .frame(maxWidth: 200, alignment: .trailing)
    .accessibilityLabel(setting.label)
    .accessibilityIdentifier(setting.rawValue)
  }

  private func currentLabel(_ selection: String, items: [(value: String, label: String)]) -> String {
    if selection.isEmpty { return typographyDefaultLabel }
    return items.first { $0.value == selection }?.label ?? selection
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
    default: "Default (\(FontMenu.weightName(defaults.monoWeight)))"
    }
  }

  private var typographyItems: [(value: String, label: String)] {
    switch setting {
    case .uiFont: Self.installedFamilies.map { ($0, $0) }
    case .monoFont: Self.fixedPitchFamilies.map { ($0, $0) }
    case .uiFontSize: FontMenu.uiSizes.map { (String($0), String($0)) }
    case .monoFontSize: FontMenu.monoSizes.map { (String($0), String($0)) }
    default: FontMenu.weights.map { (String($0.value), $0.name) }
    }
  }

  private static let installedFamilies = NSFontManager.shared.availableFontFamilies.sorted {
    $0.localizedCaseInsensitiveCompare($1) == .orderedAscending
  }

  private static let fixedPitchFamilies: [String] = {
    let names = NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask) ?? []
    return Set(names.compactMap { NSFont(name: $0, size: 12)?.familyName })
      .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
  }()

  private func choose(_ value: String) {
    beginEditing()
    field.text = value
    field.removesOverride = false
    field.dirty = true
    commit()
  }

  private func beginEditing() {
    guard field.expected == nil else { return }
    do { field.expected = try configuration.source() } catch {
      field.error = error.localizedDescription
    }
  }

  private func commit() {
    guard field.dirty else { return }
    guard field.expected != nil else {
      configuration.cancelPreview()
      return
    }
    if field.commit(setting, configuration: configuration) {
      reset()
    } else {
      field.error =
        configuration.operationError ?? "Saved, not applied. Review Files & Diagnostics."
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
    field.text = setting.value(in: configuration.current.config)
    field.expected = nil
    field.error = nil
    field.dirty = false
    field.removesOverride = false
  }
}
