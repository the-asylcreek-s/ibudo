import AppKit
import IbudoCore
import SwiftUI

public struct SSHCredentialProfileEditorView: View {
  @Bindable private var state: SSHCredentialProfileEditorState

  public init(state: SSHCredentialProfileEditorState) {
    self.state = state
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .top, spacing: 10) {
        credentialField(.loginPassword, text: $state.loginPassword)
          .frame(maxWidth: .infinity)
        credentialField(.privateKeyPassphrase, text: $state.privateKeyPassphrase)
          .frame(maxWidth: .infinity)
      }
      HStack(alignment: .top, spacing: 10) {
        credentialField(
          .administratorPassword,
          text: $state.administratorPassword,
          disabledPointer: state.isAdministratorInputDisabled
        )
        .frame(maxWidth: .infinity)
        .disabled(state.isAdministratorInputDisabled)
        VStack(alignment: .leading, spacing: 4) {
          Text(SSHCredentialPurpose.administratorPassword.fieldLabel)
            .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
            .hidden()
            .accessibilityHidden(true)
          Toggle("Use login password", isOn: $state.administratorUsesLogin)
            .disabled(!state.canUseLoginForAdministrator && !state.administratorUsesLogin)
        }
      }
    }
    .font(AppChromeStyle.bodyFont(size: 12))
  }

  private func credentialField(
    _ purpose: SSHCredentialPurpose,
    text: Binding<String>,
    disabledPointer: Bool = false
  ) -> some View {
    let presentation = state.presentation(for: purpose)
    return VStack(alignment: .leading, spacing: 4) {
      Text(purpose.fieldLabel)
        .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))
      SecureField(purpose.fieldLabel, text: text)
        .textFieldStyle(.roundedBorder)
        .privacySensitive()
        .pointerStyle(disabledPointer ? .operationNotAllowed : nil)
        .accessibilityLabel(purpose.fieldLabel)
        .accessibilityValue(text.wrappedValue.isEmpty ? "Empty" : "Entered")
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

extension PointerStyle {
  /// AppKit's "not allowed" cursor, which SwiftUI has no built-in style for.
  static var operationNotAllowed: PointerStyle {
    let cursor = NSCursor.operationNotAllowed
    let imageSize = cursor.image.size
    let hotSpot = UnitPoint(
      x: cursor.hotSpot.x / max(imageSize.width, 1),
      y: cursor.hotSpot.y / max(imageSize.height, 1)
    )
    return .image(Image(nsImage: cursor.image), hotSpot: hotSpot)
  }
}
