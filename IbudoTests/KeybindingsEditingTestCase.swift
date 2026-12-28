import AppKit
import IbudoCommands
import IbudoCore
import IbudoStorage
import XCTest

/// The real Settings window on the Keybindings page, with keys sent to it.
@MainActor
class KeybindingsEditingTestCase: SettingsViewTestCase {
  private let recorder = ComposerRuntimeLifecycleRecorder()
  private(set) var routing: CommandRoutingRuntime!
  private(set) var controller: SettingsWindowController!

  var window: NSWindow { controller.window! }
  var model: SettingsNavigationModel { controller.model }
  var editor: KeybindingsEditor { model.keybindingsEditor! }

  func open(search: String, filter: KeybindingFilter = .all, keymap: String = "[]") async throws {
    let restoreAccessibility = enableAccessibility()
    addTeardownBlock { @MainActor [weak self] in
      self?.controller.window?.close()
      self?.controller = nil
      self?.routing = nil
      restoreAccessibility()
    }
    try writeKeymap(keymap)
    _ = await owner.reloadFiles()
    let routing = try CommandRoutingLaunchBootstrap.runtime(configuration: owner.current)
    owner.didReload = { [recorder] in
      CommandRoutingLaunchBootstrap.reloadKeymap(routing, configuration: $0, recorder: recorder)
    }
    self.routing = routing
    controller = SettingsWindowController(configuration: owner, routing: routing)
    model.select("Keybindings")
    window.makeKeyAndOrderFront(nil)
    window.layoutIfNeeded()
    try await waitUntil { self.model.keybindingsEditor != nil }
    // On an open page, these bring the list up.
    model.keybindingSearch = search
    model.keybindingFilter = filter
  }

  func send(
    _ characters: String, _ keyCode: UInt16, _ flags: NSEvent.ModifierFlags = [],
    isRepeat: Bool = false, type: NSEvent.EventType = .keyDown
  ) {
    let event = NSEvent.keyEvent(
      with: type, location: .zero, modifierFlags: flags,
      timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
      context: nil, characters: characters, charactersIgnoringModifiers: characters,
      isARepeat: isRepeat, keyCode: keyCode)!
    NSApp.sendEvent(event)
  }

  func element(_ identifier: String) -> AnyObject? {
    guard let content = window.contentView else { return nil }
    return accessibilityTree(content).first { $0.accessibilityIdentifier?() == identifier }
  }

  func press(_ identifier: String, line: UInt = #line) async throws {
    // The page ignores clicks until a save is done, a moment after its rows show the change.
    try await waitUntil(line: line) { !self.editor.isSaving && self.element(identifier) != nil }
    _ = element(identifier)?.accessibilityPerformPress?()
  }

  func frame(_ identifier: String) -> NSRect? {
    element(identifier)?.accessibilityFrame?()
  }

  func isEnabled(_ identifier: String) -> Bool? {
    element(identifier)?.isAccessibilityEnabled?()
  }

  /// The question or refusal an open row shows.
  var message: String? {
    if case .ask(let proposal, _) = editor.open?.step { return proposal.taken?.text }
    return editor.open?.message
  }

  /// What the changed row says.
  var note: String? {
    (element("keybinding.note") as? NSObject).flatMap(accessibilityText)
  }

  // MARK: - Keymap

  func action(_ keys: String, in context: KeymapContext) -> ActionID? {
    routing.shortcutMap.binding(for: Shortcut(keys), in: context)?.actionID
  }

  func keymapText() throws -> String {
    try String(contentsOf: owner.current.paths.keymapURL, encoding: .utf8)
  }

  func writeKeymap(_ text: String) throws {
    try Data(text.utf8).write(to: owner.current.paths.keymapURL)
  }

  @nonobjc
  func waitUntil(line: UInt = #line, _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(3)
    while !condition() && ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(3))
    }
    XCTAssertTrue(condition(), line: line)
  }
}
