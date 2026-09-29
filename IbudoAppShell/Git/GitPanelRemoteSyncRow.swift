import IbudoCommands
import IbudoCore
import SwiftUI

struct GitPanelRemoteSyncRow: View {
  let model: GitPanelRemoteSyncModel
  let currentActionContext: () -> ActionContextSnapshot
  let dispatchCaptured: GitPanelRemoteSyncDispatch
  @State private var picker = GitPanelRemotePickerState()
  @State private var menuContext: ActionContextSnapshot?
  @State private var keyboard = GitPanelRemotePickerKeyboard()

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

  private var primary: GitPanelRemoteSyncControl {
    model.controls.first(where: { $0.actionID == model.pendingActionID }) ?? model.fetch
  }

  var body: some View {
    HStack(spacing: 0) {
      controlButton(primary) { activate(primary, context: currentActionContext()) }
        .frame(maxWidth: .infinity)
      Rectangle()
        .fill(AppChromeStyle.selectedTabStroke)
        .frame(width: 1)
      GitPanelRemoteSyncButton(
        title: "", systemImageName: "chevron.down",
        help: "Git network actions", accessibilityIdentifier: "git.remote.menu",
        accessibilityLabel: "Git network actions", isEnabled: true
      ) {
        let context = currentActionContext()
        guard model.pickerIdentity.matches(context) else { return }
        picker.cancel()
        menuContext = context
      }
      .frame(width: 28)
    }
    .frame(height: AppChromeStyle.controlHeight)
    .background(AppChromeStyle.selectedTabFill)
    .clipShape(RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius))
    .overlay {
      RoundedRectangle(cornerRadius: AppChromeStyle.controlCornerRadius)
        .stroke(AppChromeStyle.selectedTabStroke, lineWidth: 1)
    }
    .popover(isPresented: Binding(
      get: { menuContext != nil || picker.session != nil },
      set: { if !$0 { close() } }
    ), arrowEdge: .bottom) {
      if let session = picker.session,
        let control = model.controls.first(where: { $0.pickerAction == session.action })
      {
        GitPanelRemotePicker(
          action: session.action,
          options: control.pickerOptions,
          select: { remote in
            guard let captured = picker.session(for: session.action, matching: model.pickerIdentity),
              let request = model.request(for: control, choosing: remote) else {
              close()
              return
            }
            close()
            dispatchCaptured(request, captured.context) { _ in }
          },
          cancel: close)
      } else if let menuContext {
        VStack(alignment: .leading, spacing: 4) {
          ForEach(Array(model.controls.enumerated()), id: \.element.actionID) { index, control in
            GitPanelRemoteSyncButton(
              title: control.title, systemImageName: systemImageName(for: control),
              help: control.help, accessibilityIdentifier: control.accessibilityIdentifier + ".menu",
              accessibilityLabel: control.title, isEnabled: control.isEnabled,
              focusesOnPresentation: control.actionID == model.controls.first(where: \.isEnabled)?.actionID,
              pickerKeyboard: keyboard, pickerIndex: index, cancelPicker: close
            ) {
              activate(control, context: menuContext)
            }
            .frame(maxWidth: .infinity)
            .frame(height: AppChromeStyle.controlHeight)
          }
        }
        .padding(6)
        .frame(width: 160)
        .onKeyPress(.escape) { close(); return .handled }
      }
    }
    .onAppear { picker.rebind(to: model.pickerIdentity) }
    .onChange(of: model.pickerIdentity) { _, identity in
      picker.rebind(to: identity)
      menuContext = nil
    }
    .onDisappear { close() }
  }

  private func controlButton(
    _ control: GitPanelRemoteSyncControl, action: @escaping () -> Void
  ) -> some View {
    GitPanelRemoteSyncButton(
      title: control.title,
      systemImageName: systemImageName(for: control),
      help: control.help,
      accessibilityIdentifier: control.accessibilityIdentifier,
      accessibilityLabel: control.title,
      isEnabled: control.isEnabled,
      isAnimatingIcon: model.pendingActionID == control.actionID,
      action: action)
  }

  private func systemImageName(for control: GitPanelRemoteSyncControl) -> String {
    switch control.actionID.rawValue {
    case "git.fetch": "arrow.triangle.2.circlepath"
    case "git.pull": "arrow.down"
    default: "arrow.up"
    }
  }

  private func activate(_ control: GitPanelRemoteSyncControl, context: ActionContextSnapshot) {
    guard model.pickerIdentity.matches(context) else { close(); return }
    menuContext = nil
    switch model.activation(for: control) {
    case .dispatch(let request):
      picker.cancel()
      dispatchCaptured(request, context) { _ in }
    case .presentPicker(let action):
      picker.present(action, identity: model.pickerIdentity, context: context)
    case .unavailable:
      break
    }
  }

  private func close() {
    menuContext = nil
    picker.cancel()
  }
}
