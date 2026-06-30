import SwiftUI

public struct SSHPickerView: View {
  @Binding private var state: SSHPickerState
  private let submit: () -> Void
  private let cancel: () -> Void

  public init(
    state: Binding<SSHPickerState>,
    submit: @escaping () -> Void,
    cancel: @escaping () -> Void
  ) {
    self._state = state
    self.submit = submit
    self.cancel = cancel
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("New SSH Pane")
        .font(.headline)

      Form {
        TextField("Host", text: $state.host)
        TextField("User", text: $state.user)
        TextField("Port", text: $state.port)
      }
      .formStyle(.grouped)

      if let failureMessage = state.failureMessage {
        Text(failureMessage)
          .foregroundStyle(.red)
      }

      HStack {
        Spacer()
        Button("Cancel", action: cancel)
        Button("Connect", action: submit)
          .keyboardShortcut(.defaultAction)
      }
    }
    .padding(20)
    .frame(width: 420)
  }
}
