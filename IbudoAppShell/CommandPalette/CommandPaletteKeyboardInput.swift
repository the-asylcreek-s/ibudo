import AppKit
import IbudoCommands
import SwiftUI

/// Keyboard ownership follows the presenting view, not the window captured for restoration.
@MainActor
public enum CommandPaletteKeyboardInput {
  private struct Delivery: Equatable {
    let windowNumber: Int
    let timestamp: TimeInterval
    let keyCode: UInt16
    let modifiers: NSEvent.ModifierFlags
    let characters: String?
  }
  private static var deliveries: [Delivery] = []
  private static let hosts = NSHashTable<CommandPaletteKeyboardHostView>.weakObjects()

  static func register(_ host: CommandPaletteKeyboardHostView) {
    hosts.add(host)
  }

  public static func owns(_ window: NSWindow?) -> Bool {
    guard let window else { return false }
    return hosts.allObjects.contains { $0.window === window && $0.isOpen() }
  }

  public static func hasActiveEditor(in window: NSWindow?) -> Bool {
    owns(window) && FocusResponderAdapter.paletteEditor(in: window) != nil
  }

  /// Deliver directly to the palette editor so a native menu cannot claim an editing key.
  public static func deliver(_ event: NSEvent) {
    guard owns(event.window), let editor = FocusResponderAdapter.paletteEditor(in: event.window)
    else { return }
    let delivery = Delivery(windowNumber: event.windowNumber, timestamp: event.timestamp,
      keyCode: event.keyCode, modifiers: event.modifierFlags, characters: event.characters)
    guard !deliveries.contains(delivery) else { return }
    deliveries.append(delivery)
    if deliveries.count > 32 { deliveries.removeFirst() }
    let field = editor.delegate as? CommandPaletteFocusableNSTextField
    if editor.hasMarkedText() {
      editor.keyDown(with: event)
      return
    }
    if let intent = commandPaletteNavigationIntent(for: event) {
      field?.onNavigation(intent)
      return
    }
    if field?.performKeyEquivalent(with: event) == true { return }
    switch ShortcutEventAdapter.keyEvent(from: event)?.shortcut.normalized {
    case "cmd-k": break // The nested action list already owns input.
    case "cmd-a": editor.selectAll(nil)
    case "cmd-c": editor.copy(nil)
    case "cmd-x": editor.cut(nil)
    case "cmd-v": editor.paste(nil)
    case "cmd-z": editor.undoManager?.undo()
    case "cmd-shift-z": editor.undoManager?.redo()
    default: editor.keyDown(with: event)
    }
  }

  public static func handleUnadapted(_ event: NSEvent) -> Bool {
    guard event.type == .keyDown, owns(event.window) else { return false }
    // Input methods can produce key events with no single shortcut name.
    if FocusResponderAdapter.paletteEditor(in: event.window)?.hasMarkedText() == true
      || !event.modifierFlags.contains(.command)
    { deliver(event) }
    return true
  }
}

struct CommandPaletteKeyboardHost: NSViewRepresentable {
  let controller: CommandPaletteController
  let hints: CommandPaletteNumberHints

  func makeNSView(context: Context) -> CommandPaletteKeyboardHostView {
    let view = CommandPaletteKeyboardHostView()
    updateNSView(view, context: context)
    return view
  }

  func updateNSView(_ view: CommandPaletteKeyboardHostView, context: Context) {
    view.isOpen = { [weak controller] in controller?.isOpen == true }
    view.dismissFromOutside = { [weak controller] in controller?.dismissFromOutsideClick() }
    view.close = { [weak controller] in controller?.close() }
    view.hints = hints
  }
}

final class CommandPaletteKeyboardHostView: NSView {
  var isOpen: () -> Bool = { false }
  var dismissFromOutside: () -> Void = {}
  var close: () -> Void = {}
  var hints: CommandPaletteNumberHints?
  private let outsideInteraction = CommandPaletteOutsideInteractionMonitor()
  private let modifierMonitor = CommandPaletteModifierMonitor()

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard let window else {
      outsideInteraction.remove()
      modifierMonitor.remove()
      hints?.reset()
      return
    }
    if let hints {
      modifierMonitor.install(window: window, hints: hints, isOpen: { [weak self] in self?.isOpen() == true })
    }
    CommandPaletteKeyboardInput.register(self)
    outsideInteraction.install(window: window, isOpen: { [weak self] in self?.isOpen() == true },
      dismiss: { [weak self] in self?.dismissFromOutside() }, close: { [weak self] in self?.close() })
  }
}
