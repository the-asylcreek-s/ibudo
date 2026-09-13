import AppKit
import IbudoCore
import SwiftUI

struct GitPanelRemotePicker: View {
  let action: GitRemoteSyncPickerAction
  let options: [GitPanelRemoteOption]
  let select: (GitRemoteName) -> Void
  let cancel: () -> Void
  @State private var keyboard = GitPanelRemotePickerKeyboard()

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
          focusesOnPresentation: option.id == options.first?.id,
          pickerKeyboard: keyboard,
          pickerIndex: option.index,
          cancelPicker: cancel,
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
        pickerKeyboard: keyboard,
        pickerIndex: options.count,
        cancelPicker: cancel,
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

@MainActor
final class GitPanelRemotePickerKeyboard {
  private struct Entry {
    weak var button: GitPanelRemoteSyncButtonView?
  }

  private var entries: [Int: Entry] = [:]

  func register(_ button: GitPanelRemoteSyncButtonView, at index: Int) {
    entries[index] = Entry(button: button)
  }

  func move(from button: GitPanelRemoteSyncButtonView, backwards: Bool) {
    let buttons = entries.sorted { $0.key < $1.key }.compactMap { $0.value.button }
      .filter { $0.window === button.window && $0.isEnabled }
    guard let index = buttons.firstIndex(where: { $0 === button }), !buttons.isEmpty else {
      return
    }
    let next = (index + (backwards ? buttons.count - 1 : 1)) % buttons.count
    button.window?.makeFirstResponder(buttons[next])
  }
}
