import IbudoCommands
import IbudoCore
import SwiftUI

struct GitPanelRemoteSyncRow: View {
  let model: GitPanelRemoteSyncModel
  let currentActionContext: () -> ActionContextSnapshot
  let dispatchCaptured: GitPanelRemoteSyncDispatch
  @State private var picker = GitPanelRemotePickerState()

  init(
    model: GitPanelRemoteSyncModel,
    currentActionContext: @escaping () -> ActionContextSnapshot = { ActionContextSnapshot() },
    dispatchCaptured: @escaping GitPanelRemoteSyncDispatch = { _, _, completion in
      completion(
        .unavailable(
          ActionUnavailable(
            reason: "Action dispatch unavailable",
            diagnosticCode: "dispatch_unavailable")))
    }
  ) {
    self.model = model
    self.currentActionContext = currentActionContext
    self.dispatchCaptured = dispatchCaptured
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 6) {
        Text("Sync")
          .font(AppChromeStyle.labelFont(size: 10, weight: .semibold))
          .foregroundStyle(AppChromeStyle.secondaryText)
          .accessibilityAddTraits(.isHeader)

        Spacer(minLength: 0)

        ForEach(model.controls, id: \.actionID) { control in
          controlButton(control)
        }
      }

      if let pending = model.pendingTitle {
        inlineText(pending, identifier: "git.remote.pending")
      }

      if let outcome = model.outcomeTitle {
        inlineText(outcome, identifier: "git.remote.outcome")
        if let detail = model.outcomeDetail {
          inlineText(detail, identifier: "git.remote.outcome.detail")
        }
      }
    }
    .onAppear { picker.rebind(to: model.pickerIdentity) }
    .onChange(of: model.pickerIdentity) { _, identity in
      picker.rebind(to: identity)
    }
    .onDisappear { picker.cancel() }
  }

  private func controlButton(_ control: GitPanelRemoteSyncControl) -> some View {
    GitPanelRemoteSyncButton(
      title: control.title,
      help: control.help,
      accessibilityIdentifier: control.accessibilityIdentifier,
      accessibilityLabel: control.title,
      isEnabled: control.isEnabled,
      action: { activate(control) }
    )
    .padding(.horizontal, 7)
    .frame(height: AppChromeStyle.controlHeight)
    .background(AppChromeStyle.selectedTabFill)
    .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius))
    .overlay {
      RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius)
        .stroke(AppChromeStyle.selectedTabStroke, lineWidth: 1)
    }
    .popover(
      isPresented: pickerBinding(for: control),
      arrowEdge: .bottom
    ) {
      if let action = control.pickerAction {
        GitPanelRemotePicker(
          action: action,
          options: control.pickerOptions,
          select: { remote in
            guard
              let session = picker.session(
                for: action, matching: model.pickerIdentity),
              let request = model.request(for: control, choosing: remote)
            else {
              picker.cancel()
              return
            }
            picker.cancel()
            dispatchCaptured(request, session.context) { _ in }
          },
          cancel: { picker.cancel() })
      }
    }
  }

  private func activate(_ control: GitPanelRemoteSyncControl) {
    switch model.activation(for: control) {
    case .dispatch(let request):
      let context = currentActionContext()
      guard model.pickerIdentity.matches(context) else { return }
      dispatchCaptured(request, context) { _ in }
    case .presentPicker(let action):
      picker.present(
        action, identity: model.pickerIdentity,
        context: currentActionContext())
    case .unavailable:
      break
    }
  }

  private func pickerBinding(for control: GitPanelRemoteSyncControl) -> Binding<Bool> {
    Binding(
      get: {
        guard let action = control.pickerAction else { return false }
        return picker.isPresented(action, matching: model.pickerIdentity)
      },
      set: { presented in
        if !presented { picker.cancel() }
      })
  }

  private func inlineText(_ text: String, identifier: String) -> some View {
    Text(text)
      .font(AppChromeStyle.bodyFont(size: 10))
      .foregroundStyle(AppChromeStyle.secondaryText)
      .fixedSize(horizontal: false, vertical: true)
      .help(text)
      .accessibilityLabel(text)
      .accessibilityIdentifier(identifier)
  }
}
