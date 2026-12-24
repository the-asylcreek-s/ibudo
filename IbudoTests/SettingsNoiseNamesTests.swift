import AppKit
import IbudoCommands
import IbudoCore
import IbudoStorage
import XCTest

@MainActor
final class SettingsNoiseNamesTests: SettingsViewTestCase {
  func testNoiseNamesRowGrowsAsChipsWrapWithoutCoveringWhatFollows() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    try await assertAsync(
      true, await owner.save(.noise, value: #"["a"]"#, expected: try owner.source()))
    let page = try await settingsPage(.filesAndGit)
    defer { page.window.close() }
    /// Screen coordinates, so a lower frame has a smaller `y`.
    func frame(_ name: String) throws -> NSRect {
      try XCTUnwrap(accessibilityFrame(named: name, in: page.window), name)
    }
    let field = ConfigurationSetting.noise.rawValue
    let footer = "Show dotfiles and Show noise apply"
    let oneLineGap = try frame("Remove a").minY - frame(footer).maxY

    let names = (0..<29).map { "generated-folder-\($0)" } + [String(repeating: "long", count: 60)]
    let text = ConfigurationSetting.namesText(names)
    try await assertAsync(true, await owner.save(.noise, value: text, expected: try owner.source()))
    try await waitUntil {
      self.accessibilityElement(named: "Remove \(names[29])", in: page.window) != nil
    }

    let chips = try names.map { try frame("Remove \($0)") }
    XCTAssertGreaterThan(Set(chips.map { $0.midY.rounded() }).count, 2, "The chips should wrap.")
    let lowest = try min(chips.map(\.minY).min() ?? 0, frame(field).minY)
    XCTAssertEqual(try lowest - frame(footer).maxY, oneLineGap, accuracy: 8)
    XCTAssertLessThan(try frame(footer).maxY, lowest)
    XCTAssertLessThan(
      try frame(ConfigurationSetting.previewWrapLines.rawValue).maxY, try frame(footer).minY)
    let window = page.window.frame
    XCTAssertTrue(chips.allSatisfy { $0.minX >= window.minX && $0.maxX <= window.maxX })
  }

  func testReturnAddsANoiseNameAndKeepsTheFieldReadyForTheNext() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    try await assertAsync(true, await owner.save(.noise, value: "[]", expected: try owner.source()))
    let page = try await settingsPage(.filesAndGit)
    defer { page.window.close() }
    page.window.makeKeyAndOrderFront(nil)
    let field = try XCTUnwrap(
      subviews(of: NSTextField.self, in: try XCTUnwrap(page.window.contentView))
        .first { $0.placeholderString == "Add name" })
    XCTAssertTrue(page.window.makeFirstResponder(field))
    func type(_ text: String, then key: (characters: String, code: UInt16)) throws {
      let editor = try XCTUnwrap(field.currentEditor() as? NSTextView, "The field lost focus.")
      editor.insertText(text, replacementRange: editor.selectedRange())
      let event = try XCTUnwrap(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
          windowNumber: page.window.windowNumber, context: nil, characters: key.characters,
          charactersIgnoringModifiers: key.characters, isARepeat: false, keyCode: key.code))
      page.window.sendEvent(event)
    }
    let returnKey = (characters: "\r", code: UInt16(36))

    try type("  first ", then: returnKey)
    try await waitUntil { self.owner.current.config.files.noise == ["first"] }
    XCTAssertTrue(field.currentEditor() === page.window.firstResponder)
    XCTAssertEqual(field.stringValue, "")

    try type("second", then: returnKey)
    try await waitUntil { self.owner.current.config.files.noise == ["first", "second"] }
    try type("first", then: returnKey)
    try await waitUntil { field.stringValue.isEmpty }
    for (name, message) in [
      ("*.log", "Names match exactly."), ("\u{301}x", "This name can't be saved."),
      ("a/b", "Use a name, not a path."),
    ] {
      func showsMessage() -> Bool { accessibilityElement(named: message, in: page.window) != nil }
      try type(name, then: returnKey)
      try await waitUntil { showsMessage() }
      XCTAssertEqual(field.stringValue, name)
      XCTAssertEqual(owner.current.config.files.noise, ["first", "second"])
      try type("", then: (characters: "\u{1b}", code: 53))
      try await waitUntil { field.stringValue.isEmpty && !showsMessage() }
    }
    XCTAssertTrue(page.window.isVisible)
    try type("typed", then: (characters: "\t", code: 48))
    try await Task.sleep(for: .milliseconds(20))
    XCTAssertEqual(owner.current.config.files.noise, ["first", "second"])
  }

  func testDiscardBringsBackTheSavedNamesAfterAFailedRemoval() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    let source = "[files]\nnoise = [\n  \"a\",  # kept for a reason\n  \"b\",\n]\n"
    let file = root.appendingPathComponent("config.toml")
    try source.write(to: file, atomically: true, encoding: .utf8)
    await owner.reloadFiles()
    XCTAssertEqual(owner.current.config.files.noise, ["a", "b"])
    let page = try await settingsPage(.filesAndGit)
    defer { page.window.close() }
    func showsChip() -> Bool { accessibilityElement(named: "Remove a", in: page.window) != nil }
    func showsDiscard() -> Bool { accessibilityElement(named: "Discard", in: page.window) != nil }
    func press(_ name: String) throws {
      let element = try XCTUnwrap(accessibilityElement(named: name, in: page.window))
      XCTAssertEqual(element.accessibilityPerformPress?(), true)
    }

    try press("Remove a")
    try await waitUntil { showsDiscard() && !showsChip() }
    try press("Discard")
    try await waitUntil { showsChip() && !showsDiscard() }
    XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), source)
  }

  func testQuickNoiseNameChangesAllSaveAndResetRemovesTheKey() async throws {
    let restore = enableAccessibility()
    defer { restore() }
    let page = try await settingsPage(.filesAndGit)
    defer { page.window.close() }
    let defaults = IbudoConfig.defaults.files.noise
    func press(_ names: String...) async throws {
      for name in names {
        try await waitUntil { self.accessibilityElement(named: name, in: page.window) != nil }
      }
      let elements = try names.map {
        try XCTUnwrap(accessibilityElement(named: $0, in: page.window))
      }
      for element in elements { XCTAssertEqual(element.accessibilityPerformPress?(), true) }
    }
    XCTAssertNil(accessibilityElement(named: "Reset to Default", in: page.window))
    let get = ActionRequest(
      id: "settings.get", payload: ["setting": .string(ConfigurationSetting.noise.rawValue)])
    guard
      case .succeeded(let receipt) = try await owner.settingsAction(
        get, ActionContextSnapshot(), .none, { $0() })
    else { return XCTFail("Expected the noise names.") }
    XCTAssertEqual(receipt.details["value"], .array(defaults.map { .string($0) }))

    try await press("Remove build", "Remove dist")
    try await waitUntil {
      self.owner.current.config.files.noise == defaults.filter { !["build", "dist"].contains($0) }
    }

    try await press("Reset to Default")
    try await waitUntil {
      !self.owner.current.configSourcePresence.contains(ConfigurationSetting.noise.rawValue)
    }
    XCTAssertEqual(owner.current.config.files.noise, defaults)
  }

  /// Matches an identifier, a label, or the start of a static text.
  private func accessibilityElement(named name: String, in window: NSWindow) -> AnyObject? {
    accessibilityTree(window.contentView as Any).first { element in
      element.accessibilityIdentifier?() == name || element.accessibilityLabel?() == name
        || (element as? NSObject).flatMap(accessibilityText)?.hasPrefix(name) == true
    }
  }

  /// A static text's string. `accessibilityValue()` is ambiguous on `AnyObject`.
  private func accessibilityText(_ element: NSObject) -> String? {
    let selector = NSSelectorFromString("accessibilityValue")
    guard element.responds(to: selector) else { return nil }
    return element.perform(selector)?.takeUnretainedValue() as? String
  }

  private func accessibilityFrame(named name: String, in window: NSWindow) -> NSRect? {
    guard let element = accessibilityElement(named: name, in: window) else { return nil }
    window.layoutIfNeeded()
    return (element as? NSAccessibilityElementProtocol)?.accessibilityFrame()
  }

  private func subviews<T: NSView>(of type: T.Type, in view: NSView) -> [T] {
    (view as? T).map { [$0] } ?? view.subviews.flatMap { subviews(of: type, in: $0) }
  }

  private func waitUntil(
    file: StaticString = #filePath, line: UInt = #line, _ condition: () -> Bool
  ) async throws {
    let deadline = ContinuousClock.now + .seconds(2)
    while !condition() {
      guard ContinuousClock.now < deadline else {
        return XCTFail("Timed out.", file: file, line: line)
      }
      try await Task.sleep(for: .milliseconds(5))
    }
  }
}
