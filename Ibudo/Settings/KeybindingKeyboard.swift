import AppKit
import IbudoAppShell
import IbudoCommands
import IbudoCore

/// What the Keybindings page reads from the keyboard and mouse.
@MainActor
enum KeybindingKeyboard {
  static func heldModifiers(_ flags: NSEvent.ModifierFlags) -> [String] {
    [(NSEvent.ModifierFlags.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")]
      .filter { flags.contains($0.0) }.map(\.1)
  }

  static func sentKey(_ event: NSEvent) -> InputKeyStroke? {
    let flags = event.modifierFlags
    return KeybindingRecorder.sentKey(
      keyCode: event.keyCode, typed: event.characters(byApplyingModifiers: []) ?? "",
      modifiers: ShortcutModifierName.orderedNames(
        command: flags.contains(.command), control: flags.contains(.control),
        option: flags.contains(.option), shift: flags.contains(.shift)))
  }

  static func isInTextField(_ event: NSEvent, of window: NSWindow) -> Bool {
    var view = window.contentView?.superview?.hitTest(event.locationInWindow)
    while let current = view {
      if current is NSText || (current as? NSTextField)?.isEditable == true { return true }
      view = current.superview
    }
    return false
  }
}
