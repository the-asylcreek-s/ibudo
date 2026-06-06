import AppKit
import IbudoCommands
import IbudoCore

public enum ShortcutEventAdapter {
  public static func keyEvent(from event: NSEvent) -> ShortcutKeyEvent? {
    guard event.type == .keyDown, let keyName = keyName(from: event) else {
      return nil
    }

    let shortcutParts = modifierNames(from: event) + [keyName]
    return ShortcutKeyEvent(
      shortcut: Shortcut(shortcutParts.joined(separator: "-")),
      isTextInput: isPlainTextInput(event)
    )
  }

  @MainActor
  public static func responderHasMarkedText(_ responder: NSResponder?) -> Bool {
    guard let responder else {
      return false
    }

    if let textInputClient = responder as? NSTextInputClient, textInputClient.hasMarkedText() {
      return true
    }

    if let textField = responder as? NSTextField,
      let editor = textField.currentEditor() as? NSTextInputClient
    {
      return editor.hasMarkedText()
    }

    return false
  }

  private static func keyName(from event: NSEvent) -> String? {
    if let specialKeyName = ShortcutKeyName.keyName(forKeyCode: event.keyCode) {
      return specialKeyName
    }

    let characters = event.charactersIgnoringModifiers ?? event.characters
    if let keyName = characters?.lowercased(), keyName.count == 1 {
      return keyName
    }

    return ShortcutKeyName.baseKeyName(forKeyCode: event.keyCode)
  }

  private static func modifierNames(from event: NSEvent) -> [String] {
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
    return ShortcutModifierName.orderedNames(
      command: flags.contains(.command),
      control: flags.contains(.control),
      option: flags.contains(.option),
      shift: flags.contains(.shift)
    )
  }

  private static func isPlainTextInput(_ event: NSEvent) -> Bool {
    let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
      .subtracting([.shift, .option])
    guard flags.isEmpty, let characters = event.characters, characters.unicodeScalars.count == 1
    else {
      return false
    }

    guard let scalar = characters.unicodeScalars.first else {
      return false
    }
    return scalar.value >= 32 && scalar.value != 127 && !(0xF700...0xF8FF).contains(scalar.value)
  }

}
