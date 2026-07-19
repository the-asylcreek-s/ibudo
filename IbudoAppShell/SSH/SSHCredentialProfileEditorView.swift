import IbudoCore
import SwiftUI

public struct SSHCredentialProfileEditorView: View {
  static let sectionHeading = "Credentials"

  @Bindable private var state: SSHCredentialProfileEditorState

  public init(state: SSHCredentialProfileEditorState) {
    self.state = state
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(Self.sectionHeading)
        .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
      credentialField(.loginPassword, text: $state.loginPassword)
      credentialField(.privateKeyPassphrase, text: $state.privateKeyPassphrase)
      Toggle("Use login password", isOn: $state.administratorUsesLogin)
        .disabled(!state.canUseLoginForAdministrator && !state.administratorUsesLogin)
      credentialField(.administratorPassword, text: $state.administratorPassword)
        .disabled(state.isAdministratorInputDisabled)
    }
  }

  private func credentialField(
    _ purpose: SSHCredentialPurpose,
    text: Binding<String>
  ) -> some View {
    let presentation = state.presentation(for: purpose)
    return VStack(alignment: .leading, spacing: 4) {
      HStack(spacing: 6) {
        Text(purpose.fieldLabel)
          .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
        if let status = presentation.status {
          Text(status)
            .font(AppChromeStyle.bodyFont(size: 10))
            .foregroundStyle(AppChromeStyle.secondaryText)
        }
      }
      SecureField(purpose.fieldLabel, text: text)
        .textFieldStyle(.roundedBorder)
        .privacySensitive()
        .accessibilityLabel(purpose.fieldLabel)
        .accessibilityValue(text.wrappedValue.isEmpty ? "Empty" : "Entered")
      Text(SSHCredentialProfileEditorState.fixedProtectionExplanation)
        .font(AppChromeStyle.bodyFont(size: 10))
        .foregroundStyle(AppChromeStyle.tertiaryText)
      if let validationMessage = presentation.validationMessage {
        Text(validationMessage)
          .font(AppChromeStyle.bodyFont(size: 10))
          .foregroundStyle(IbudoTheme.accent)
      }
      if let resultMessage = presentation.resultMessage {
        Text(resultMessage)
          .font(AppChromeStyle.bodyFont(size: 10))
          .foregroundStyle(AppChromeStyle.secondaryText)
      }
    }
  }
}
