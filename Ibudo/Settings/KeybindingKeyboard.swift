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

  // MARK: - Number keys

  /// What the keyboard in use reports for each of a 1–9 row's numbers with these modifiers.
  static func numberedKeys(for row: KeybindingRow, flags: NSEvent.ModifierFlags)
    -> (shortcuts: [Int: Shortcut], display: ShortcutDisplay)?
  {
    var numbers = row.entries.compactMap { entry -> Int? in
      guard case .number(let number) = entry.value.payload["index"] else { return nil }
      return Int(exactly: number)
    }
    if numbers.isEmpty { numbers = Array(1...9) }
    var shortcuts: [Int: Shortcut] = [:]
    for number in numbers {
      guard let typed = typedShortcut(number: number, flags: flags),
        let shortcut = try? RegularShortcutParser.parse(typed.normalized)
      else { return nil }
      shortcuts[number] = shortcut
    }
    let modifiers = ShortcutDisplayLabel.keys(
      for: shortcuts[numbers[0]] ?? Shortcut("")
    ).dropLast()
    let range = "\(numbers.min() ?? 1)–\(numbers.max() ?? 9)"
    return (shortcuts, ShortcutDisplay(strokes: [modifiers + [range]]))
  }

  static func typedShiftedDigits() -> [String] {
    (1...9).map { number in
      typedShortcut(number: number, flags: .shift)
        .flatMap { Shortcut.components(from: $0.normalized)?.key }
        ?? KeybindingList.usShiftedDigits[number - 1]
    }
  }

  private static func typedShortcut(number: Int, flags: NSEvent.ModifierFlags) -> Shortcut? {
    let keyCodes: [CGKeyCode] = [18, 19, 20, 21, 23, 22, 26, 28, 25]
    guard
      let event = CGEvent(
        keyboardEventSource: nil, virtualKey: keyCodes[number - 1], keyDown: true)
    else { return nil }
    // AppKit and Core Graphics give these four modifiers the same bits.
    event.flags = CGEventFlags(
      rawValue: UInt64(flags.intersection([.command, .control, .option, .shift]).rawValue))
    return NSEvent(cgEvent: event).flatMap(ShortcutEventAdapter.keyEvent(from:))?.shortcut
  }
}
