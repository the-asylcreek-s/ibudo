import AppKit
import SwiftUI

struct GitPanelRemoteSyncButton: NSViewRepresentable {
  let title: String
  let help: String
  let accessibilityIdentifier: String
  let accessibilityLabel: String
  let isEnabled: Bool
  var isCancelAction = false
  let action: () -> Void

  func makeCoordinator() -> Coordinator {
    Coordinator(action: action)
  }

  func makeNSView(context: Context) -> GitPanelRemoteSyncButtonView {
    let button = GitPanelRemoteSyncButtonView()
    button.target = context.coordinator
    button.action = #selector(Coordinator.activate)
    update(button, coordinator: context.coordinator)
    return button
  }

  func updateNSView(_ button: GitPanelRemoteSyncButtonView, context: Context) {
    update(button, coordinator: context.coordinator)
  }

  private func update(
    _ button: GitPanelRemoteSyncButtonView,
    coordinator: Coordinator
  ) {
    coordinator.action = action
    button.title = title
    button.toolTip = help
    button.isEnabled = isEnabled
    button.contentTintColor = IbudoTheme.nsForeground.withAlphaComponent(
      isEnabled ? 0.90 : 0.40)
    button.setAccessibilityLabel(accessibilityLabel)
    button.setAccessibilityHelp(help)
    button.setAccessibilityIdentifier(accessibilityIdentifier)
    button.keyEquivalent = isCancelAction ? "\u{1b}" : ""
    button.keyEquivalentModifierMask = []
  }

  final class Coordinator: NSObject {
    var action: () -> Void

    init(action: @escaping () -> Void) {
      self.action = action
    }

    @objc func activate() {
      action()
    }
  }
}

final class GitPanelRemoteSyncButtonView: NSButton {
  override var acceptsFirstResponder: Bool { isEnabled }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    setButtonType(.momentaryPushIn)
    isBordered = false
    imagePosition = .noImage
    alignment = .center
    font = IbudoTheme.uiFont(size: 10, weight: .semibold)
    contentTintColor = IbudoTheme.nsForeground.withAlphaComponent(0.90)
    focusRingType = .exterior
  }

  required init?(coder: NSCoder) {
    nil
  }

  override func keyDown(with event: NSEvent) {
    if event.charactersIgnoringModifiers == " "
      || event.charactersIgnoringModifiers == "\r"
    {
      performClick(nil)
      return
    }
    super.keyDown(with: event)
  }

  override func resetCursorRects() {
    addCursorRect(bounds, cursor: .pointingHand)
  }
}
