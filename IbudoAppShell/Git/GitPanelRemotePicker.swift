import IbudoCore
import SwiftUI

struct GitPanelRemotePicker: View {
  let action: GitRemoteSyncPickerAction
  let options: [GitPanelRemoteOption]
  let select: (GitRemoteName) -> Void
  let cancel: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title)
        .font(AppChromeStyle.labelFont(size: 11, weight: .semibold))

      ForEach(options) { option in
        GitPanelRemoteSyncButton(
          title: option.title,
          help: "Use exact remote \(option.title) for \(actionTitle).",
          accessibilityIdentifier: "git.remote.picker.\(action.rawValue).\(option.index)",
          accessibilityLabel: "\(actionTitle) using remote \(option.title)",
          isEnabled: true,
          action: { select(option.name) }
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .frame(height: AppChromeStyle.controlHeight)
        .contentShape(Rectangle())
      }

      GitPanelRemoteSyncButton(
        title: "Cancel",
        help: "Close without starting a network action.",
        accessibilityIdentifier: "git.remote.picker.cancel",
        accessibilityLabel: "Cancel remote selection",
        isEnabled: true,
        isCancelAction: true,
        action: cancel)
    }
    .padding(AppChromeStyle.innerPadding)
    .frame(minWidth: 190)
  }

  private var actionTitle: String {
    action == .fetch ? "Fetch" : "Publish"
  }

  private var title: String {
    "Choose remote to \(actionTitle.lowercased())"
  }
}
