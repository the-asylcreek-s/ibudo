import AppKit
import IbudoCommands
import IbudoCore
import SwiftUI
import XCTest

@testable import IbudoAppShell

/// The palette materializes only the rows near the viewport; these tests drive the real search field.
@MainActor
final class CommandPaletteRowWindowTests: XCTestCase {
  // SwiftUI builds its accessibility nodes only once something asks for enhanced UI.
  private static let enhancedUserInterface = NSAccessibility.Attribute(
    rawValue: "AXEnhancedUserInterface")
  private var previousEnhancedUserInterface: Any?

  override func setUp() async throws {
    previousEnhancedUserInterface = NSApplication.shared.accessibilityAttributeValue(
      Self.enhancedUserInterface)
    NSApp.accessibilitySetValue(true, forAttribute: Self.enhancedUserInterface)
  }

  override func tearDown() async throws {
    NSApp.accessibilitySetValue(
      previousEnhancedUserInterface ?? false, forAttribute: Self.enhancedUserInterface)
  }

  func testRenderedRowRangeCoversEveryViewportAtItsSnappedOffset() {
    let counts = [3, 50]
    let visible = CommandPaletteListLayout.resultsViewportHeight
    let step = CommandPaletteListLayout.windowStep
    let total = counts.reduce(0, +)
    var offset: CGFloat = 0
    let maxOffset = CommandPaletteListLayout.contentHeight(sectionRowCounts: counts) - visible
    while offset <= maxOffset {
      let snapped = (offset / step).rounded(.down) * step
      let range = CommandPaletteListLayout.renderedRowRange(
        offset: snapped, sectionRowCounts: counts)
      for index in 0..<total {
        let frame = CommandPaletteListLayout.rowFrame(index: index, sectionRowCounts: counts)!
        if frame.bottom > offset, frame.top < offset + visible {
          XCTAssertTrue(range.contains(index), "row \(index) missing at offset \(offset)")
        }
      }
      XCTAssertLessThan(range.count, 24, "window too wide at offset \(offset)")
      offset += 7
    }
  }

  func testRenderedRowRangeEdgeCases() {
    XCTAssertEqual(CommandPaletteListLayout.renderedRowRange(offset: 0, sectionRowCounts: []), 0..<0)
    XCTAssertEqual(CommandPaletteListLayout.renderedRowRange(offset: 0, sectionRowCounts: [2]), 0..<2)
    // A stale offset from a longer list clamps to the end of the new one.
    let range = CommandPaletteListLayout.renderedRowRange(offset: 10_000, sectionRowCounts: [30])
    XCTAssertEqual(range.upperBound, 30)
  }

  func testKeyboardNavigationPastTheWindowKeepsTheSelectedRowRenderedAndVisible() async throws {
    let h = try await Harness.make()
    defer { h.close() }
    h.enterFilesScopeFromList()
    h.type("a")
    try await h.waitUntil { h.renderedRows["Component0Controller.swift"] != nil }
    XCTAssertLessThan(h.renderedRows.count, 24, "only the window renders, not all 50 rows")
    let viewport = try XCTUnwrap(h.viewport())

    for _ in 0..<30 { h.press(#selector(NSResponder.moveDown(_:))) }
    XCTAssertEqual(h.controller.selectedIndex, 30)
    try await h.waitUntil { h.isVisible("Component30Controller.swift", in: viewport) }
    XCTAssertLessThan(h.renderedRows.count, 24)

    for _ in 0..<10 { h.press(#selector(NSResponder.pageDown(_:)), option: true) }
    XCTAssertEqual(h.controller.selectedIndex, 49)
    try await h.waitUntil { h.isVisible("Component49Controller.swift", in: viewport) }
    XCTAssertLessThan(h.renderedRows.count, 24)
    h.assertFieldHasFocus()

    h.press(#selector(NSResponder.pageUp(_:)), option: true)
    h.press(#selector(NSResponder.pageUp(_:)), option: true)
    let selected = h.controller.selectedIndex
    try await h.waitUntil { h.isVisible("Component\(selected)Controller.swift", in: viewport) }
  }

  func testEscapeBacksOutOfAScopeEnteredFromTheListThenCloses() async throws {
    let h = try await Harness.make()
    defer { h.close() }
    h.enterFilesScopeFromList()
    h.type("a")
    try await h.waitUntil { h.renderedRows["Component0Controller.swift"] != nil }
    h.clearField()
    h.assertFieldHasFocus()

    h.press(#selector(NSResponder.cancelOperation(_:)))
    XCTAssertNil(h.controller.activeScope)
    XCTAssertEqual(h.controller.query, "fil")
    XCTAssertNil(h.controller.renderModel.emptyResultsMessage)
    try await h.waitUntil { h.renderedRows["Root Command 0"] != nil }
    h.assertFieldHasFocus()

    h.press(#selector(NSResponder.cancelOperation(_:)))
    XCTAssertFalse(h.controller.isOpen)
  }

  func testBackspaceOnEmptyQueryLeavesABoundScopeAndEscapeThenCloses() async throws {
    let h = try await Harness.make(scope: PaletteScopes.scope(id: "files"))
    defer { h.close() }
    h.type("a")
    try await h.waitUntil { h.renderedRows["Component0Controller.swift"] != nil }
    h.clearField()
    h.press(#selector(NSResponder.deleteBackward(_:)))
    XCTAssertNil(h.controller.activeScope)
    XCTAssertNil(h.controller.renderModel.emptyResultsMessage)
    try await h.waitUntil { h.renderedRows["Root Command 0"] != nil }
    h.assertFieldHasFocus()

    h.press(#selector(NSResponder.cancelOperation(_:)))
    XCTAssertFalse(h.controller.isOpen)
  }

  /// IBD-840: a palette that faded out could stay on screen when the fade never ran. Most routes also
  /// change something the palette animates while it is open.
  func testClosingRemovesThePaletteWithoutWaitingForAnAnimation() async throws {
    try XCTSkipIf(ChromeMotion.reducesMotion, "Reduce Motion already turns these animations off")
    let routes: [(name: String, scopeID: String?, run: (Harness) async throws -> Void)] = [
      ("return", nil, { $0.press(#selector(NSResponder.insertNewline(_:))) }),
      ("return in a scope", "files", { $0.press(#selector(NSResponder.insertNewline(_:))) }),
      ("row without other actions", nil, { $0.controller.runRow(at: 1) }),
      ("command number", nil, { h in
        try await h.showNumberHints()
        // One key event hides the hints and runs the row.
        CommandPaletteNumberHints.shared.keyDown()
        h.controller.runRow(at: 1)
      }),
      ("command click in the actions list", nil, { h in
        try await h.waitUntil {
          h.controller.openActionList()
          return h.controller.isActionListOpen
        }
        try await h.showNumberHints()
        h.controller.runActionListSelected()
      }),
      ("actions list", nil, { h in
        try await h.waitUntil {
          h.controller.openActionList()
          return h.controller.isActionListOpen
        }
        h.host.layoutSubtreeIfNeeded()
        h.controller.runActionListSelected()
      }),
    ]
    for route in routes {
      let h = try await Harness.make(scope: route.scopeID.flatMap { PaletteScopes.scope(id: $0) })
      defer { h.close() }
      h.type("a")
      let firstRow = route.scopeID == nil ? "Root Command 0" : "Component0Controller.swift"
      try await h.waitUntil { h.renderedRows[firstRow] != nil }
      try await route.run(h)
      try await h.waitUntil { !h.controller.isOpen }
      h.host.layoutSubtreeIfNeeded()
      CommandPaletteNumberHints.shared.reset()
      XCTAssertNil(h.field.window, "still on screen after: \(route.name)")
    }
  }

  /// IBD-840: SwiftUI can redraw a view while `isOpen` is being set. That view reads the old value, so
  /// it has to hear about the change again or the palette stays closed, or on screen.
  func testAViewRedrawnWhileThePaletteOpensOrClosesHearsAboutItAgain() {
    let controller = CommandPaletteController(
      searchRows: { _ in [] },
      dispatch: { request, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) },
      recordUsage: { _ in })
    let view = RedrawnWhileSet(controller)
    view.draw()
    controller.open(context: ActionContextSnapshot())
    XCTAssertEqual(view.drawn, true)
    controller.close()
    XCTAssertEqual(view.drawn, false)
  }
}

/// Reads `isOpen` again as soon as it hears of a change, which is before the new value is stored.
@MainActor
private final class RedrawnWhileSet {
  private(set) var drawn: Bool?
  private let controller: CommandPaletteController

  init(_ controller: CommandPaletteController) { self.controller = controller }

  func draw() {
    withObservationTracking {
      drawn = controller.isOpen
    } onChange: { [weak self] in
      MainActor.assumeIsolated { self?.draw() }
    }
  }
}

@MainActor
private struct Harness {
  let controller: CommandPaletteController
  let window: NSWindow
  let host: NSHostingView<CommandPaletteOverlay>
  let field: CommandPaletteNSTextField

  static func fileRow(_ index: Int) -> RootSearchRow {
    RootSearchRow(
      id: "file:\(index)", kind: .file, title: "Component\(index)Controller.swift",
      subtitle: "Sources/Module", category: "Files", typeLabel: "File", actionID: nil,
      primaryAction: RootSearchAction(title: "Open", actionID: "file.open", enabled: true),
      secondaryActions: [])
  }

  static func make(scope: PaletteScope? = nil) async throws -> Harness {
    var controller: CommandPaletteController!
    controller = CommandPaletteController(
      searchRows: { query in
        let rows: [RootSearchRow]
        if controller.activeScope != nil {
          rows = query.normalized.isEmpty ? [] : (0..<50).map(fileRow)
        } else {
          rows = (0..<3).map {
            RootSearchRowFixture.action(
              actionID: ActionID(rawValue: "test.root\($0)"), title: "Root Command \($0)",
              secondaryActions: $0 == 0
                ? [RootSearchAction(title: "Other", actionID: "test.other", enabled: true)] : [])
          }
        }
        return [RootSearchSection(title: "Results", rows: rows)]
      },
      dispatch: { request, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) },
      recordUsage: { _ in })
    controller.scopeFacts = { PaletteScopeFacts(hasFileSource: true) }
    _ = NSApplication.shared
    let window = NSWindow(
      contentRect: NSRect(x: -10_000, y: -10_000, width: 900, height: 700),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: CommandPaletteOverlay(controller: controller))
    window.contentView = host
    window.orderFront(nil)
    controller.open(context: ActionContextSnapshot(), scope: scope)
    host.layoutSubtreeIfNeeded()
    var field: CommandPaletteNSTextField?
    for _ in 0..<500 where field == nil {
      field = firstSubview(of: CommandPaletteNSTextField.self, in: host)
      if field == nil { try await Task.sleep(for: .milliseconds(2)) }
    }
    let found = try XCTUnwrap(field)
    window.makeFirstResponder(found)
    return Harness(controller: controller, window: window, host: host, field: found)
  }

  func close() {
    controller.close()
    window.contentView = nil
    window.close()
  }

  private var editor: NSTextView { field.currentEditor() as! NSTextView }

  func assertFieldHasFocus(file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertNotNil(field.currentEditor(), "the search field lost focus", file: file, line: line)
    XCTAssertTrue(
      window.firstResponder === field.currentEditor(), "the search field lost focus", file: file,
      line: line)
  }

  /// Holds ⌘ until the row numbers show.
  func showNumberHints() async throws {
    let hints = CommandPaletteNumberHints.shared
    try await waitUntil {
      hints.modifiersChanged(commandOnly: true)
      return hints.isVisible
    }
    host.layoutSubtreeIfNeeded()
  }

  func type(_ text: String) { editor.insertText(text, replacementRange: editor.selectedRange()) }

  func enterFilesScopeFromList() {
    type("fil")
    press(#selector(NSResponder.insertTab(_:)))
  }

  /// ⌘A, then Backspace.
  func clearField() {
    editor.selectAll(nil)
    press(#selector(NSResponder.deleteBackward(_:)))
  }

  /// Delivers a command the way the field editor does: through the field's delegate.
  func press(_ selector: Selector, option: Bool = false) {
    let coordinator = field.delegate as! CommandPaletteSearchField.Coordinator
    let navigation = option ? Self.optionArrow(selector) : nil
    coordinator.currentEvent = { navigation }
    editor.doCommand(by: selector)
  }

  private static func optionArrow(_ selector: Selector) -> NSEvent? {
    let character = selector == #selector(NSResponder.pageUp(_:)) ? "\u{F700}" : "\u{F701}"
    return NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [.option], timestamp: 0, windowNumber: 0,
      context: nil, characters: character, charactersIgnoringModifiers: character,
      isARepeat: false, keyCode: 0)
  }

  /// Screen frames, by row title, of the rows currently materialized.
  var renderedRows: [String: NSRect] {
    var rows: [String: NSRect] = [:]
    for node in accessibilityNodes(in: host) {
      guard let title = node.label?.components(separatedBy: ", ").first,
        title.hasPrefix("Component") || title.hasPrefix("Root Command")
      else { continue }
      rows[title] = node.frame
    }
    return rows
  }

  /// The scrolled-to-top list area, derived from the first row's frame and the layout constants.
  func viewport() -> (top: CGFloat, bottom: CGFloat)? {
    guard let first = renderedRows["Component0Controller.swift"] else { return nil }
    let top = first.maxY + CommandPaletteListLayout.sectionHeaderHeight
      + CommandPaletteListLayout.listTopPadding
    return (top, top - (CommandPaletteListLayout.resultsViewportHeight - CommandPaletteListLayout.pillBand))
  }

  func isVisible(_ title: String, in viewport: (top: CGFloat, bottom: CGFloat)) -> Bool {
    guard let frame = renderedRows[title] else { return false }
    return frame.maxY <= viewport.top + 1 && frame.minY >= viewport.bottom - 1
  }

  func waitUntil(_ predicate: () -> Bool, file: StaticString = #filePath, line: UInt = #line)
    async throws
  {
    for _ in 0..<500 {
      if predicate() { return }
      await Task.yield()
      try await Task.sleep(for: .milliseconds(2))
    }
    XCTFail("Timed out waiting for the palette to render", file: file, line: line)
    throw CancellationError()
  }

  private static func firstSubview<T: NSView>(of type: T.Type, in view: NSView) -> T? {
    if let match = view as? T { return match }
    for subview in view.subviews {
      if let match = firstSubview(of: type, in: subview) { return match }
    }
    return nil
  }

  private struct AccessibilityNode {
    let label: String?
    let frame: NSRect
  }

  private func accessibilityNodes(in element: Any, depth: Int = 0) -> [AccessibilityNode] {
    guard depth < 25 else { return [] }
    let object = element as AnyObject
    let children = (object.accessibilityChildren?() ?? []) + ((element as? NSView)?.subviews ?? [])
    let node = AccessibilityNode(
      label: object.accessibilityLabel?(), frame: object.accessibilityFrame?() ?? .zero)
    return [node] + children.flatMap { accessibilityNodes(in: $0, depth: depth + 1) }
  }
}
