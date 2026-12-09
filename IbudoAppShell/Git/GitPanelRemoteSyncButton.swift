import AppKit
import SwiftUI

struct GitPanelRemoteSyncButton: NSViewRepresentable {
  @Environment(\.isEnabled) private var environmentIsEnabled
  let title: String
  var systemImageName: String? = nil
  let help: String
  let accessibilityIdentifier: String
  let accessibilityLabel: String
  let isEnabled: Bool
  var isCancelAction = false
  var focusesOnPresentation = false
  var pickerKeyboard: GitPanelRemotePickerKeyboard?
  var pickerIndex = 0
  var cancelPicker: (() -> Void)?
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
    button.configureContent(
      title: title, systemImageName: systemImageName)
    button.toolTip = help
    button.isEnabled = isEnabled && environmentIsEnabled
    button.focusesOnPresentation = focusesOnPresentation
    button.pickerKeyboard = pickerKeyboard
    button.cancelPicker = cancelPicker
    pickerKeyboard?.register(button, at: pickerIndex)
    button.contentTintColor = IbudoTheme.nsForeground.withAlphaComponent(
      button.isEnabled ? 0.90 : 0.40)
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

final class GitPanelRemoteSyncButtonView: GitPanelActionButton, ThemeRefreshing {
  func refreshTheme() {
    contentTintColor = IbudoTheme.nsForeground.withAlphaComponent(isEnabled ? 0.90 : 0.40)
  }

  private let iconView = NSImageView()
  private let titleField = NSTextField(labelWithString: "")
  private let contentStack = NSStackView()
  var focusesOnPresentation = false
  var pickerKeyboard: GitPanelRemotePickerKeyboard?
  var cancelPicker: (() -> Void)?

  override var acceptsFirstResponder: Bool { isEnabled }
  override var canBecomeKeyView: Bool { isEnabled }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard focusesOnPresentation, let window else { return }
    DispatchQueue.main.async { [weak self, weak window] in
      guard let self, let window, self.window === window else { return }
      window.makeFirstResponder(self)
      window.makeKey()
    }
  }

  override var intrinsicContentSize: NSSize {
    let contentSize = contentStack.fittingSize
    return NSSize(
      width: contentSize.width + 8,
      height: max(contentSize.height, AppChromeStyle.controlHeight))
  }

  override var contentTintColor: NSColor? {
    didSet {
      iconView.contentTintColor = contentTintColor
      titleField.textColor = contentTintColor
    }
  }

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    setButtonType(.momentaryPushIn)
    isBordered = false
    title = ""
    alternateTitle = ""
    image = nil
    alternateImage = nil
    imagePosition = .noImage
    alignment = .center
    font = IbudoTheme.uiFont(size: 10, weight: .semibold)
    contentTintColor = IbudoTheme.nsForeground.withAlphaComponent(0.90)
    focusRingType = .exterior

    iconView.imageScaling = .scaleProportionallyDown
    iconView.wantsLayer = true
    iconView.translatesAutoresizingMaskIntoConstraints = false
    titleField.font = font
    titleField.lineBreakMode = .byTruncatingTail
    titleField.translatesAutoresizingMaskIntoConstraints = false
    contentStack.orientation = .horizontal
    contentStack.alignment = .centerY
    contentStack.spacing = 4
    contentStack.translatesAutoresizingMaskIntoConstraints = false
    contentStack.addArrangedSubview(iconView)
    contentStack.addArrangedSubview(titleField)
    addSubview(contentStack)
    NSLayoutConstraint.activate([
      iconView.widthAnchor.constraint(equalToConstant: 13),
      iconView.heightAnchor.constraint(equalToConstant: 13),
      contentStack.centerXAnchor.constraint(equalTo: centerXAnchor),
      contentStack.centerYAnchor.constraint(equalTo: centerYAnchor),
      contentStack.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 4),
      contentStack.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -4),
    ])
  }

  required init?(coder: NSCoder) {
    nil
  }

  func configureContent(
    title: String,
    systemImageName: String?
  ) {
    titleField.stringValue = title
    iconView.image = systemImageName.flatMap {
      NSImage(systemSymbolName: $0, accessibilityDescription: nil)
    }
    iconView.isHidden = systemImageName == nil
    invalidateIntrinsicContentSize()
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    bounds.contains(point) ? self : nil
  }

  override func keyDown(with event: NSEvent) {
    if [48, 125, 126].contains(event.keyCode), let pickerKeyboard {
      pickerKeyboard.move(
        from: self,
        backwards: event.keyCode == 126 || (event.keyCode == 48 && event.modifierFlags.contains(.shift)))
      return
    }
    if event.keyCode == 53, let cancelPicker {
      cancelPicker()
      return
    }
    if event.charactersIgnoringModifiers == " "
      || event.charactersIgnoringModifiers == "\r"
    {
      performClick(nil)
      return
    }
    super.keyDown(with: event)
  }
}
