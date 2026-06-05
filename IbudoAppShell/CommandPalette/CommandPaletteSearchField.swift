import AppKit
import IbudoCore
import SwiftUI

public struct CommandPaletteShortcut: Equatable, Sendable {
  public let shortcut: Shortcut

  public init(_ rawValue: String) {
    shortcut = Shortcut(rawValue)
  }

  public var displayLabel: String {
    shortcut.normalized.replacingOccurrences(of: "-", with: " ")
  }

  public func matches(_ event: NSEvent) -> Bool {
    ShortcutEventAdapter.keyEvent(from: event)?.shortcut == shortcut
  }
}

public enum CommandPaletteShortcuts {
  public static let actions = CommandPaletteShortcut("cmd-k")
}

public struct CommandPaletteSearchField: NSViewRepresentable {
  @Binding var text: String
  let onTextChange: (String) -> Void
  let onSubmit: () -> Void
  let onEscape: () -> Void
  let onMoveSelection: (Int) -> Void
  let onActions: () -> Void

  public init(
    text: Binding<String>,
    onTextChange: @escaping (String) -> Void,
    onSubmit: @escaping () -> Void,
    onEscape: @escaping () -> Void,
    onMoveSelection: @escaping (Int) -> Void,
    onActions: @escaping () -> Void
  ) {
    _text = text
    self.onTextChange = onTextChange
    self.onSubmit = onSubmit
    self.onEscape = onEscape
    self.onMoveSelection = onMoveSelection
    self.onActions = onActions
  }

  public func makeNSView(context: Context) -> NSTextField {
    let field = CommandPaletteNSTextField()
    field.delegate = context.coordinator
    field.isBordered = false
    field.drawsBackground = false
    field.focusRingType = .none
    field.applyThemeStyling()
    field.placeholderString = "Search apps and commands"
    field.onSubmit = onSubmit
    field.onEscape = onEscape
    field.onMoveSelection = onMoveSelection
    field.onActions = onActions

    field.requestInitialFocus()

    return field
  }

  public func updateNSView(_ nsView: NSTextField, context: Context) {
    context.coordinator.parent = self
    if nsView.stringValue != text {
      nsView.stringValue = text
    }
    if let field = nsView as? CommandPaletteNSTextField {
      field.applyThemeStyling()
      field.onSubmit = onSubmit
      field.onEscape = onEscape
      field.onMoveSelection = onMoveSelection
      field.onActions = onActions
      field.requestInitialFocus()
    }
  }

  public func makeCoordinator() -> Coordinator {
    Coordinator(parent: self)
  }

  public final class Coordinator: NSObject, NSTextFieldDelegate {
    var parent: CommandPaletteSearchField

    init(parent: CommandPaletteSearchField) {
      self.parent = parent
    }

    public func controlTextDidChange(_ notification: Notification) {
      guard let field = notification.object as? NSTextField else {
        return
      }
      parent.onTextChange(field.stringValue)
    }

    public func control(
      _ control: NSControl,
      textView: NSTextView,
      doCommandBy commandSelector: Selector
    ) -> Bool {
      switch commandSelector {
      case #selector(NSResponder.cancelOperation(_:)):
        parent.onEscape()
        return true
      case #selector(NSResponder.insertNewline(_:)):
        parent.onSubmit()
        return true
      case #selector(NSResponder.moveUp(_:)):
        parent.onMoveSelection(-1)
        return true
      case #selector(NSResponder.moveDown(_:)):
        parent.onMoveSelection(1)
        return true
      default:
        return false
      }
    }
  }
}

final class CommandPaletteNSTextField: NSTextField {
  var onSubmit: () -> Void = {}
  var onEscape: () -> Void = {}
  var onMoveSelection: (Int) -> Void = { _ in }
  var onActions: () -> Void = {}
  private var requestedInitialFocus = false
  private var focusRequestPending = false

  func applyThemeStyling() {
    font = IbudoTheme.uiFont(size: 16, weight: .regular)
    textColor = IbudoTheme.nsForeground
  }

  func requestInitialFocus(attemptsRemaining: Int = 5) {
    guard !requestedInitialFocus, !focusRequestPending, attemptsRemaining > 0 else {
      return
    }
    focusRequestPending = true
    DispatchQueue.main.async { [weak self] in
      guard let self else {
        return
      }
      self.focusRequestPending = false
      guard !self.requestedInitialFocus else {
        return
      }
      guard let window = self.window else {
        self.requestInitialFocus(attemptsRemaining: attemptsRemaining - 1)
        return
      }
      if window.firstResponder === self.currentEditor() || window.makeFirstResponder(self) {
        self.requestedInitialFocus = true
      } else {
        self.requestInitialFocus(attemptsRemaining: attemptsRemaining - 1)
      }
    }
  }

  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if CommandPaletteShortcuts.actions.matches(event) {
      onActions()
      return true
    }
    return super.performKeyEquivalent(with: event)
  }

}
