import IbudoAppShell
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
        if setting.allowsRemoval {
          Button("Use Ghostty/default") { remove() }
            .font(IbudoTheme.swiftUIFont(size: 11))
        }
        if field.error != nil {
          Button("Reload and retry") {
            configuration.reloadFiles()
            do {
              field.expected = try configuration.source()
              commit()
            } catch { field.error = error.localizedDescription }
          }.font(IbudoTheme.swiftUIFont(size: 11))
        }
      }
    } label: {
      VStack(alignment: .leading, spacing: 3) {
        Text(setting.label)
        Text(rowHelp).font(IbudoTheme.swiftUIFont(size: 11)).foregroundStyle(.secondary)
        if setting.allowsRemoval {
          Text(
            configuration.current.configSourcePresence.contains(setting.rawValue)
              ? "Explicit override" : "Ghostty/default; shown value is the Ibudo fallback"
          )
          .font(IbudoTheme.swiftUIFont(size: 11)).foregroundStyle(.secondary)
        }
        if setting.applyTiming == .restart || setting.applyTiming == .nextLaunch {
          Text(
            configuration.isPendingRestart(setting)
              ? "Pending restart" : setting.applyTiming.rawValue
          )
          .font(IbudoTheme.swiftUIFont(size: 11))
          .foregroundStyle(configuration.isPendingRestart(setting) ? Color.orange : Color.secondary)
        }
        if let error = field.error {
          Text(error).font(IbudoTheme.swiftUIFont(size: 11)).foregroundStyle(.red).textSelection(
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

  private var rowHelp: String {
    switch setting {
    case .fontFamily: "Override the font supplied by Ghostty."
    case .fontSize: "Override the terminal font size in points."
    case .shellIntegration: "Existing shells keep their startup behavior."
    default: setting.help
    }
  }

  @ViewBuilder private var control: some View {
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
      Picker(
        setting.label,
        selection: Binding(
          get: { field.text },
          set: { value in
            beginEditing()
            field.text = value
            field.removesOverride = false
            field.dirty = true
            commit()
          })
      ) {
        ForEach(values, id: \.self) {
          Text($0.replacingOccurrences(of: "_", with: " ").capitalized).tag($0)
        }
      }.labelsHidden().accessibilityIdentifier(setting.rawValue)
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
