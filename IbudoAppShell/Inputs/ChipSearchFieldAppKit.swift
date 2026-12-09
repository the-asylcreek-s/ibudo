import AppKit
import SwiftUI

@MainActor
struct ChipSearchNativeField: NSViewRepresentable {
  @Binding var query: String
  @Binding var isFocused: Bool

  let prompt: String
  let accessibilityLabel: String
  let onSubmit: @MainActor () -> Void
  let onEditingChange: @MainActor (Bool) -> Void
  let onMoveFocus: @MainActor (Bool) -> Void
  var accessibilityIdentifier: String? = nil
  var onMoveSuggestion: @MainActor (Bool) -> Void = { _ in }

  func makeCoordinator() -> Coordinator {
    Coordinator(parent: self)
  }

  func makeNSView(context: Context) -> ChipSearchTextField {
    let field = ChipSearchTextField()
    field.refreshTheme()
    field.delegate = context.coordinator
    field.onFocus = context.coordinator.focusBegan
    field.placeholderString = prompt
    field.setAccessibilityLabel(accessibilityLabel)
    field.identifier = accessibilityIdentifier.map { NSUserInterfaceItemIdentifier($0) }
    field.bezelStyle = .roundedBezel
    return field
  }

  func sizeThatFits(
    _ proposal: ProposedViewSize,
    nsView: ChipSearchTextField,
    context: Context
  ) -> CGSize? {
    guard let width = proposal.width, width.isFinite else { return nil }
    // Rounded-bezel height follows the font, so it matches SwiftUI's rounded text fields.
    let height = nsView.intrinsicContentSize.height
    return CGSize(width: width, height: height > 0 ? height : AppChromeStyle.controlHeight)
  }

  func updateNSView(_ field: ChipSearchTextField, context: Context) {
    context.coordinator.parent = self
    context.coordinator.synchronize(field)
    context.coordinator.synchronizeFocus(of: field)
  }

  static func dismantleNSView(_ field: ChipSearchTextField, coordinator: Coordinator) {
    field.delegate = nil
    field.onFocus = nil
  }

  @MainActor
  final class Coordinator: NSObject, NSSearchFieldDelegate {
    var parent: ChipSearchNativeField

    init(parent: ChipSearchNativeField) {
      self.parent = parent
    }

    func synchronize(_ field: NSTextField) {
      guard field.stringValue != parent.query else { return }
      field.stringValue = parent.query
      (field.currentEditor() as? NSTextView)?.string = parent.query
    }

    func synchronizeFocus(of field: NSTextField) {
      guard parent.isFocused, field.currentEditor() == nil else { return }
      DispatchQueue.main.async { [weak self, weak field] in
        guard let self, let field, self.parent.isFocused else { return }
        field.window?.makeFirstResponder(field)
      }
    }

    func controlTextDidBeginEditing(_ notification: Notification) {
      focusBegan()
    }

    func controlTextDidEndEditing(_ notification: Notification) {
      parent.onEditingChange(false)
      parent.isFocused = false
    }

    func focusBegan() {
      parent.onEditingChange(true)
      parent.isFocused = true
    }

    func controlTextDidChange(_ notification: Notification) {
      guard let field = notification.object as? NSTextField else { return }
      parent.query = field.stringValue
    }

    func control(
      _ control: NSControl,
      textView: NSTextView,
      doCommandBy commandSelector: Selector
    ) -> Bool {
      guard !textView.hasMarkedText() else { return false }
      switch commandSelector {
      case #selector(NSResponder.moveUp(_:)):
        parent.onMoveSuggestion(true)
        return true
      case #selector(NSResponder.moveDown(_:)):
        parent.onMoveSuggestion(false)
        return true
      case #selector(NSResponder.insertTab(_:)):
        parent.onMoveFocus(false)
        return true
      case #selector(NSResponder.insertBacktab(_:)):
        parent.onMoveFocus(true)
        return true
      case #selector(NSResponder.insertNewline(_:)):
        parent.onSubmit()
        if parent.query.isEmpty, let field = control as? NSTextField {
          field.stringValue = ""
          textView.string = ""
        }
        return true
      case #selector(NSResponder.cancelOperation(_:)):
        guard !parent.query.isEmpty, let field = control as? NSTextField else {
          return false
        }
        parent.query = ""
        field.stringValue = ""
        textView.string = ""
        return true
      default:
        return false
      }
    }
  }
}

@MainActor
final class ChipSearchTextField: NSTextField, ThemeRefreshing {
  var onFocus: (() -> Void)?

  func refreshTheme() { font = IbudoTheme.uiFont(size: 12) }

  override func becomeFirstResponder() -> Bool {
    let becameFirstResponder = super.becomeFirstResponder()
    if becameFirstResponder {
      onFocus?()
    }
    return becameFirstResponder
  }
}
