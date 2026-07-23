import IbudoCommands
import IbudoCore
import SwiftUI

struct SSHRemoteCWDStatusPresentation: Equatable {
  static let unavailableText = "Remote cwd unavailable"
  static let unavailableHelpText =
    "Configure Ibudo shell integration on the remote host to enable trusted cwd tracking."

  let text: String
  let helpText: String?

  var accessibilityLabel: String { text }
  var accessibilityHelp: String { helpText ?? "" }

  init?(context: ActionContextSnapshot) {
    guard let selectedPane = context.selectedPane, selectedPane.kind == .sshTerminal else {
      return nil
    }

    guard
      let resolved = selectedPane.resolvedTerminalContext,
      resolved.paneContentID == selectedPane.id,
      resolved.paneKind == .sshTerminal,
      resolved.ssh.status == .available,
      let remoteCWD = resolved.ssh.remoteCWD,
      remoteCWD.trust == .reported,
      let path = remoteCWD.path
    else {
      text = Self.unavailableText
      helpText = Self.unavailableHelpText
      return
    }

    text = path
    helpText = nil
  }
}

struct SSHRemoteCWDStatusSegment: View {
  let presentation: SSHRemoteCWDStatusPresentation

  var body: some View {
    HStack(spacing: 5) {
      Image(systemName: "network")
        .font(.system(size: 10, weight: .medium))
        .accessibilityHidden(true)

      Text(presentation.text)
        .lineLimit(1)
        .truncationMode(.middle)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(presentation.accessibilityLabel)
        .accessibilityHint(presentation.accessibilityHelp)
        .accessibilityIdentifier("ssh-remote-cwd-status")
        .help(presentation.helpText ?? presentation.text)
    }
    .foregroundStyle(AppChromeStyle.secondaryText)
  }
}
