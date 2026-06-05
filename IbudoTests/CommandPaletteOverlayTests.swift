import AppKit
import IbudoCommands
import IbudoCore
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class CommandPaletteOverlayTests: XCTestCase {
  func testBottomBarShowsPrimaryActionAndActionsAffordance() {
    let row = RootSearchRowFixture.action(
      shortcutLabel: "cmd-shift-c",
      secondaryActions: [
        RootSearchAction(title: "Actions", actionID: nil, enabled: false)
      ]
    )

    let model = CommandPaletteRenderModel(
      sections: [RootSearchSection(title: "System", rows: [row])],
      selectedIndex: 0,
      feedback: nil
    )

    XCTAssertEqual(model.bottomPrimaryActionTitle, "Open Command")
    XCTAssertEqual(model.bottomShortcutLabel, "cmd-shift-c")
    XCTAssertEqual(model.actionsAffordanceLabel, "Actions")
    XCTAssertEqual(model.actionsShortcutLabel, CommandPaletteShortcuts.actions.displayLabel)
  }

  func testActionsShortcutMatchesNormalizedShortcutEvents() throws {
    let event = try keyDown(characters: "k", modifierFlags: [.command], keyCode: 40)

    XCTAssertTrue(CommandPaletteShortcuts.actions.matches(event))
  }

  func testSelectedRowTypeLabelIsAvailableForRendering() {
    let row = RootSearchRowFixture.action(secondaryActions: [])

    let model = CommandPaletteRenderModel(
      sections: [RootSearchSection(title: "System", rows: [row])],
      selectedIndex: 0,
      feedback: nil
    )

    XCTAssertEqual(model.flatRows.first?.typeLabel, "Command")
  }

  func testIndexedRowsExposeStableFlatIndexes() {
    let first = row(id: "action:first", title: "First")
    let second = row(id: "action:second", title: "Second")
    let model = CommandPaletteRenderModel(
      sections: [
        RootSearchSection(title: "System", rows: [first]),
        RootSearchSection(title: "Navigation", rows: [second]),
      ],
      selectedIndex: 1,
      feedback: nil
    )

    XCTAssertEqual(model.indexedRows.map(\.index), [0, 1])
    XCTAssertEqual(model.indexedRows.map(\.row.id), ["action:first", "action:second"])
    XCTAssertEqual(model.selectedRow?.id, "action:second")
  }

  func testRenderModelExposesSelectedRowIDForScrollTarget() {
    let first = row(id: "action:first", title: "First")
    let second = row(id: "action:second", title: "Second")
    let model = CommandPaletteRenderModel(
      sections: [RootSearchSection(title: "System", rows: [first, second])],
      selectedIndex: 1,
      feedback: nil
    )

    XCTAssertEqual(model.selectedRowID, "action:second")
  }

  func testSearchFieldCoordinatorHandlesFieldEditorCommands() {
    var submitted = false
    var escaped = false
    var moves: [Int] = []
    let field = CommandPaletteSearchField(
      text: .constant(""),
      onTextChange: { _ in },
      onSubmit: { submitted = true },
      onEscape: { escaped = true },
      onMoveSelection: { moves.append($0) },
      onActions: {}
    )

    let coordinator = field.makeCoordinator()
    let control = NSControl()
    let textView = NSTextView()

    XCTAssertTrue(
      coordinator.responds(
        to: #selector(CommandPaletteSearchField.Coordinator.control(_:textView:doCommandBy:))))
    XCTAssertTrue(
      coordinator.control(
        control,
        textView: textView,
        doCommandBy: #selector(NSResponder.cancelOperation(_:))))
    XCTAssertTrue(
      coordinator.control(
        control,
        textView: textView,
        doCommandBy: #selector(NSResponder.insertNewline(_:))))
    XCTAssertTrue(
      coordinator.control(
        control,
        textView: textView,
        doCommandBy: #selector(NSResponder.moveUp(_:))))
    XCTAssertTrue(
      coordinator.control(
        control,
        textView: textView,
        doCommandBy: #selector(NSResponder.moveDown(_:))))
    XCTAssertFalse(
      coordinator.control(
        control,
        textView: textView,
        doCommandBy: #selector(NSResponder.insertTab(_:))))

    XCTAssertTrue(escaped)
    XCTAssertTrue(submitted)
    XCTAssertEqual(moves, [-1, 1])
  }

  func testSearchFieldSubclassLeavesPaletteNavigationToFieldEditor() throws {
    var submitted = false
    var escaped = false
    var moves: [Int] = []
    let field = CommandPaletteNSTextField()
    field.onSubmit = { submitted = true }
    field.onEscape = { escaped = true }
    field.onMoveSelection = { moves.append($0) }

    field.keyDown(with: try keyDown(characters: "\u{F700}", keyCode: 126))
    field.keyDown(with: try keyDown(characters: "\r", keyCode: 36))
    field.keyDown(with: try keyDown(characters: "\u{1b}", keyCode: 53))

    XCTAssertFalse(submitted)
    XCTAssertFalse(escaped)
    XCTAssertEqual(moves, [])
  }

  func testSearchFieldTextChangeUsesCallbackAsSingleMutationPath() {
    var bindingValue = ""
    var bindingSetCount = 0
    var changedValues: [String] = []
    let field = CommandPaletteSearchField(
      text: Binding(
        get: { bindingValue },
        set: { value in
          bindingSetCount += 1
          bindingValue = value
        }),
      onTextChange: { changedValues.append($0) },
      onSubmit: {},
      onEscape: {},
      onMoveSelection: { _ in },
      onActions: {}
    )
    let coordinator = field.makeCoordinator()
    let textField = NSTextField()
    textField.stringValue = "copy"

    coordinator.controlTextDidChange(
      Notification(name: NSControl.textDidChangeNotification, object: textField)
    )

    XCTAssertEqual(bindingSetCount, 0)
    XCTAssertEqual(changedValues, ["copy"])
  }

  func testSearchFieldRetriesInitialFocusUntilAccepted() {
    let window = TrackingWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 44),
      styleMask: [],
      backing: .buffered,
      defer: false
    )
    let contentView = NSView(frame: window.frame)
    let field = CommandPaletteNSTextField()
    contentView.addSubview(field)
    window.contentView = contentView
    window.rejectedFocusRequestsRemaining = 1

    field.requestInitialFocus()
    field.requestInitialFocus()
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    field.requestInitialFocus()
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))

    XCTAssertEqual(window.firstResponderRequests, 2)
  }

  private func row(id: String, title: String) -> RootSearchRow {
    RootSearchRowFixture.action(
      actionID: ActionID(id.replacingOccurrences(of: "action:", with: "")),
      title: title,
      secondaryActions: []
    )
  }

  private func keyDown(
    characters: String,
    modifierFlags: NSEvent.ModifierFlags = [],
    keyCode: UInt16
  ) throws -> NSEvent {
    try XCTUnwrap(
      NSEvent.keyEvent(
        with: .keyDown,
        location: .zero,
        modifierFlags: modifierFlags,
        timestamp: 0,
        windowNumber: 0,
        context: nil,
        characters: characters,
        charactersIgnoringModifiers: characters,
        isARepeat: false,
        keyCode: keyCode
      ))
  }
}

private final class TrackingWindow: NSWindow {
  var firstResponderRequests = 0
  var rejectedFocusRequestsRemaining = 0

  override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
    firstResponderRequests += 1
    if rejectedFocusRequestsRemaining > 0 {
      rejectedFocusRequestsRemaining -= 1
      return false
    }
    return true
  }
}
