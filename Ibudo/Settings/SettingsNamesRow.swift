import IbudoAppShell
import IbudoStorage
import SwiftUI

/// A full-width row that edits a list of names as chips, with the field that adds one in their flow.
struct SettingsNamesRow: View {
  let setting: ConfigurationSetting
  let names: [String]
  let error: String?
  let edit: (([String]) -> [String]) -> Void
  let resetToDefault: () -> Void
  let retry: () -> Void

  @State private var newName = ""
  @State private var message: String?
  @FocusState private var adding: Bool

  private var isDefault: Bool {
    Set(names) == Set(ConfigurationSetting.names(in: setting.value(in: .defaults)))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: IbudoTheme.scaled(8)) {
      HStack(alignment: .top, spacing: IbudoTheme.scaled(12)) {
        VStack(alignment: .leading, spacing: IbudoTheme.scaled(3)) {
          Text(setting.label)
          Text(setting.help).font(IbudoTheme.swiftUIFont(size: 11))
            .foregroundStyle(IbudoTheme.secondaryText)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if !isDefault {
          Button(action: resetToDefault) {
            Text("Reset to Default").font(IbudoTheme.swiftUIFont(size: 11))
          }
        }
      }
      ChipFlowLayout {
        ForEach(names, id: \.self) { name in
          RemovableChip(title: name) { edit { $0.filter { $0 != name } } }
            // The flow aligns tops; this centres a chip on the taller text field.
            .padding(.vertical, 2)
        }
        TextField(setting.label, text: typedName, prompt: Text("Add name"))
          .labelsHidden().textFieldStyle(.roundedBorder).multilineTextAlignment(.leading)
          .frame(width: IbudoTheme.scaled(140))
          .focused($adding)
          .onSubmit(add)
          .onExitCommand {
            newName = ""
            message = nil
          }
          .accessibilityIdentifier(setting.rawValue)
      }
      if let message { errorText(message) }
      if let error {
        errorText(error)
        Button(action: retry) {
          Text("Reload and retry").font(IbudoTheme.swiftUIFont(size: 11))
        }
      }
    }
  }

  /// Drops the message at the edit itself; `onChange` can run after a Return that follows at once.
  private var typedName: Binding<String> {
    Binding(
      get: { newName },
      set: { text in
        if text != newName { message = nil }
        newName = text
      })
  }

  private func errorText(_ text: String) -> some View {
    Text(text).font(IbudoTheme.swiftUIFont(size: 11)).foregroundStyle(IbudoTheme.error)
      .textSelection(.enabled)
  }

  private func add() {
    // A pasted line break would leave a list the one-line draft can't be read back from.
    let name = newName.components(separatedBy: .newlines).joined()
      .trimmingCharacters(in: .whitespaces)
    guard !name.isEmpty else { return }
    message = setting.validationMessage(ConfigurationSetting.namesText([name]))
    guard message == nil else { return }
    newName = ""
    if !names.contains(name) { edit { $0 + [name] } }
  }
}
