import IbudoCommands
import IbudoCore
import SwiftUI

public struct SSHProfileEditorView: View {
  @Bindable private var editor: SSHProfileEditorState
  @State private var isAdvancedOptionsExpanded = false
  private let save: (ActionRequest) -> Void
  private let cancel: () -> Void
  private let saveDisabled: Bool

  public init(
    editor: SSHProfileEditorState,
    save: @escaping (ActionRequest) -> Void,
    cancel: @escaping () -> Void,
    saveDisabled: Bool = false
  ) {
    self.editor = editor
    self.save = save
    self.cancel = cancel
    self.saveDisabled = saveDisabled
  }

  public var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text(title)
          .font(AppChromeStyle.titleFont(size: 14))
        Spacer(minLength: 0)
      }
      .padding(AppChromeStyle.innerPadding)
      .overlay(alignment: .bottom) { SeparatorLine(axis: .horizontal) }

      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          recoveryGuidance
          basicFields
          advancedOptionsButton
          if isAdvancedOptionsExpanded {
            advancedFields
              .padding(.top, 10)
          }
          provenance
          if let failureMessage = editor.failureMessage {
            Text(failureMessage)
              .foregroundStyle(IbudoTheme.accent)
              .font(AppChromeStyle.bodyFont(size: 11))
          }
        }
        .padding(AppChromeStyle.innerPadding)
      }
      .disabled(saveDisabled)

      HStack(spacing: 8) {
        Spacer(minLength: 0)
        Button("Cancel", action: cancel)
          .keyboardShortcut(.cancelAction)
          .disabled(saveDisabled)
        Button("Save") { submit() }
          .buttonStyle(.borderedProminent)
          .keyboardShortcut(.defaultAction)
          .disabled(!editor.isValid || saveDisabled)
      }
      .padding(AppChromeStyle.innerPadding)
      .overlay(alignment: .top) { SeparatorLine(axis: .horizontal) }
    }
    .font(AppChromeStyle.bodyFont(size: 12))
    .interactiveDismissDisabled(Self.interactiveDismissDisabled(saveDisabled: saveDisabled))
  }

  private var title: String {
    switch editor.operation {
    case .create: "Create SSH Profile"
    case .edit: "Edit SSH Profile"
    case .recovery: "Repair SSH Profile"
    }
  }

  static func interactiveDismissDisabled(saveDisabled: Bool) -> Bool {
    saveDisabled
  }

  private var basicFields: some View {
    VStack(alignment: .leading, spacing: 10) {
      editorField(
        "Display name",
        text: $editor.form.displayName,
        field: .displayName,
        required: true
      )
      editorField(
        "Address",
        text: $editor.form.address,
        field: .address,
        required: true)
      HStack(alignment: .top, spacing: 10) {
        editorField(
          "Username",
          text: $editor.form.username,
          field: .username)
        editorField(
          "Port", text: $editor.form.port, field: .port)
      }
      if let credentials = editor.credentials {
        SSHCredentialProfileEditorView(state: credentials)
      }
      Toggle("Favorite", isOn: $editor.form.isFavorite)
      orderedStrings(
        title: "Tags",
        values: $editor.form.tagRows,
        addLabel: "Add tag",
        field: .tags
      )
    }
  }

  private var advancedFields: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Authentication: \(authenticationLabel)")
        .font(AppChromeStyle.bodyFont(size: 11))
        .foregroundStyle(AppChromeStyle.secondaryText)
      orderedStrings(
        title: "Identity files",
        values: $editor.form.identityFileRows,
        addLabel: "Add identity file",
        field: .identityFilePaths
      )
      optionalYesNoPicker(
        "IdentitiesOnly", selection: $editor.form.identitiesOnly)
      optionalAddKeysToAgentPicker
      environmentFields
      optionalYesNoPicker(
        "PermitLocalCommand", selection: $editor.form.permitLocalCommand)
      editorField(
        "LocalCommand", text: $editor.form.localCommand, field: .localCommand)
      editorField("ProxyCommand", text: $editor.form.proxyCommand, field: .proxyCommand)
      editorField(
        "ConnectTimeout (seconds, 0-3600)",
        text: $editor.form.connectTimeout, field: .connectTimeout)
      optionalStrictHostKeyCheckingPicker
      editorField(
        "UserKnownHostsFile (one path)",
        text: $editor.form.userKnownHostsFile, field: .userKnownHostsFile)
      optionalLogLevelPicker
      if editor.form.permitLocalCommand == .yes && !editor.form.localCommand.isEmpty {
        Label(
          "OpenSSH can run this command locally after connection. Saving requires confirmation.",
          systemImage: "exclamationmark.triangle"
        )
        .font(AppChromeStyle.bodyFont(size: 11))
        .foregroundStyle(IbudoTheme.accent)
      }
      if !editor.form.proxyCommand.isEmpty {
        Label(
          "ProxyCommand runs locally before connection. Saving requires confirmation.",
          systemImage: "exclamationmark.triangle"
        )
        .font(AppChromeStyle.bodyFont(size: 11))
        .foregroundStyle(IbudoTheme.accent)
      }
    }
  }

  private var advancedOptionsButton: some View {
    HStack(spacing: 10) {
      if isAdvancedOptionsExpanded {
        SeparatorLine(axis: .horizontal)
          .frame(maxWidth: .infinity)
      } else {
        Spacer(minLength: 0)
      }
      Button {
        isAdvancedOptionsExpanded.toggle()
      } label: {
        HStack(spacing: 5) {
          Image(systemName: isAdvancedOptionsExpanded ? "chevron.up" : "chevron.down")
          Text("Advanced options")
        }
      }
      .buttonStyle(.plain)
      if isAdvancedOptionsExpanded {
        SeparatorLine(axis: .horizontal)
          .frame(maxWidth: .infinity)
      } else {
        Spacer(minLength: 0)
      }
    }
  }

  private var authenticationLabel: String {
    switch editor.form.identityFilePaths.count {
    case 0: "Agent or default"
    case 1: "Identity file"
    default: "Interactive"
    }
  }

  private var environmentFields: some View {
    VStack(alignment: .leading, spacing: 7) {
      Text("SetEnv")
        .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
      ForEach($editor.form.setEnv) { $environment in
        let environmentID = environment.id
        let index = editor.form.setEnv.firstIndex { $0.id == environmentID } ?? 0
        HStack(spacing: 7) {
          TextField("Name", text: $environment.name)
          TextField("Value", text: $environment.value)
          reorderButtons(
            index: index,
            count: editor.form.setEnv.count,
            label: "environment value",
            move: { direction in
              guard
                let currentIndex = editor.form.setEnv.firstIndex(where: {
                  $0.id == environmentID
                })
              else { return }
              editor.moveEnvironmentValue(at: currentIndex, direction: direction)
            }
          )
          Button {
            editor.form.setEnv.removeAll { $0.id == environmentID }
          } label: {
            Image(systemName: "minus.circle")
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Remove environment value")
        }
      }
      Button("Add environment value") {
        editor.form.setEnv.append(SSHProfileEnvironmentForm())
      }
      .buttonStyle(.borderless)
      fieldError(.setEnv)
    }
  }

  @ViewBuilder
  private var provenance: some View {
    if let provenance = editor.sourceProvenance {
      VStack(alignment: .leading, spacing: 5) {
        Text("Imported source")
          .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
        LabeledContent("Host selector", value: provenance.hostSelector)
        LabeledContent("Source", value: provenance.sourceID)
      }
      .font(AppChromeStyle.bodyFont(size: 11))
      .foregroundStyle(AppChromeStyle.secondaryText)
    }
  }

  @ViewBuilder
  private var recoveryGuidance: some View {
    if !editor.recoveryFieldMarkers.isEmpty {
      VStack(alignment: .leading, spacing: 5) {
        Label("Repair the highlighted stored fields before saving.", systemImage: "wrench")
        ForEach(editor.recoveryFieldMarkers, id: \.field) { marker in
          Text(
            "\(marker.field.rawValue): \(marker.reasonCodes.map(\.rawValue).joined(separator: ", "))"
          )
        }
      }
      .font(AppChromeStyle.bodyFont(size: 11))
      .foregroundStyle(AppChromeStyle.secondaryText)
    }
  }

  private func editorField(
    _ title: String,
    text: Binding<String>,
    field: SSHProfileEditableField,
    required: Bool = false
  ) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 2) {
        Text(title)
        if required {
          Text("*")
            .foregroundStyle(IbudoTheme.accent)
        }
      }
      .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
      TextField(title, text: text)
        .textFieldStyle(.roundedBorder)
      if !required || !text.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        fieldError(field)
      }
    }
  }

  private func orderedStrings(
    title: String,
    values: Binding<[SSHProfileStringForm]>,
    addLabel: String,
    field: SSHProfileEditableField
  ) -> some View {
    VStack(alignment: .leading, spacing: 7) {
      Text(title)
        .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
      ForEach(values) { $value in
        let valueID = value.id
        let index = values.wrappedValue.firstIndex { $0.id == valueID } ?? 0
        HStack(spacing: 7) {
          TextField(title, text: $value.value)
          reorderButtons(
            index: index,
            count: values.wrappedValue.count,
            label: title.lowercased(),
            move: { moveValue(values, id: valueID, direction: $0) }
          )
          Button {
            values.wrappedValue.removeAll { $0.id == valueID }
          } label: {
            Image(systemName: "minus.circle")
          }
          .buttonStyle(.plain)
          .accessibilityLabel("Remove \(title.lowercased()) value")
        }
      }
      Button(addLabel) { values.wrappedValue.append(SSHProfileStringForm()) }
        .buttonStyle(.borderless)
      fieldError(field)
    }
  }

  private func optionalYesNoPicker(
    _ title: String,
    selection: Binding<SSHYesNo?>
  ) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title)
        .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
      Picker("", selection: selection) {
        Text("Default").tag(SSHYesNo?.none)
        Text("Yes").tag(SSHYesNo?.some(.yes))
        Text("No").tag(SSHYesNo?.some(.no))
      }
      .labelsHidden()
    }
  }

  private var optionalAddKeysToAgentPicker: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("AddKeysToAgent")
        .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
      Picker("", selection: $editor.form.addKeysToAgent) {
        Text("Default").tag(SSHAddKeysToAgentValue?.none)
        Text("Yes").tag(SSHAddKeysToAgentValue?.some(.yes))
        Text("No").tag(SSHAddKeysToAgentValue?.some(.no))
        Text("Ask").tag(SSHAddKeysToAgentValue?.some(.ask))
        Text("Confirm").tag(SSHAddKeysToAgentValue?.some(.confirm))
      }
      .labelsHidden()
    }
  }

  private var optionalStrictHostKeyCheckingPicker: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("StrictHostKeyChecking")
        .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
      Picker("", selection: $editor.form.strictHostKeyChecking) {
        Text("Default").tag(SSHStrictHostKeyChecking?.none)
        Text("Yes").tag(SSHStrictHostKeyChecking?.some(.yes))
        Text("No").tag(SSHStrictHostKeyChecking?.some(.no))
        Text("Ask").tag(SSHStrictHostKeyChecking?.some(.ask))
        Text("Accept new").tag(SSHStrictHostKeyChecking?.some(.acceptNew))
        Text("Off").tag(SSHStrictHostKeyChecking?.some(.off))
      }
      .labelsHidden()
    }
  }

  private var optionalLogLevelPicker: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text("LogLevel")
        .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
      Picker("", selection: $editor.form.logLevel) {
        Text("Default").tag(SSHLogLevel?.none)
        ForEach(
          [SSHLogLevel.quiet, .fatal, .error, .info, .verbose, .debug, .debug1, .debug2, .debug3],
          id: \.rawValue
        ) { level in
          Text(level.rawValue.uppercased()).tag(SSHLogLevel?.some(level))
        }
      }
      .labelsHidden()
    }
  }

  private func reorderButtons(
    index: Int,
    count: Int,
    label: String,
    move: @escaping (SSHProfileEditorMoveDirection) -> Void
  ) -> some View {
    HStack(spacing: 3) {
      Button {
        move(.up)
      } label: {
        Image(systemName: "chevron.up")
      }
      .disabled(index == 0)
      .accessibilityLabel("Move \(label) up")

      Button {
        move(.down)
      } label: {
        Image(systemName: "chevron.down")
      }
      .disabled(index + 1 >= count)
      .accessibilityLabel("Move \(label) down")
    }
    .buttonStyle(.plain)
  }

  private func moveValue(
    _ values: Binding<[SSHProfileStringForm]>,
    id: UUID,
    direction: SSHProfileEditorMoveDirection
  ) {
    guard let index = values.wrappedValue.firstIndex(where: { $0.id == id }) else { return }
    let destination = direction == .up ? index - 1 : index + 1
    guard values.wrappedValue.indices.contains(index),
      values.wrappedValue.indices.contains(destination)
    else { return }
    values.wrappedValue.swapAt(index, destination)
  }

  @ViewBuilder
  private func fieldError(_ field: SSHProfileEditableField) -> some View {
    if let message = editor.fieldErrors[field] {
      Text(message)
        .font(AppChromeStyle.bodyFont(size: 10))
        .foregroundStyle(IbudoTheme.accent)
    }
  }

  private func submit() {
    do {
      save(try editor.actionRequest())
    } catch {
      editor.failureMessage = "Review the highlighted fields."
    }
  }

}
