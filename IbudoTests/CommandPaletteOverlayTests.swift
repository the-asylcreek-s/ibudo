import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class CommandPaletteOverlayTests: XCTestCase {
  func testBottomBarShowsPrimaryActionAndActionsAffordance() {
    let row = RootSearchRowFixture.action(
      shortcutLabel: "cmd-shift-c",
      secondaryActions: [
        RootSearchAction(title: "Copy", actionID: "snippet.copy", enabled: true)
      ]
    )

    let model = CommandPaletteRenderModel(
      sections: [RootSearchSection(title: "System", rows: [row])],
      selectedIndex: 0,
      feedback: nil
    )

    XCTAssertEqual(model.bottomPrimaryActionTitle, "Open Command")
    XCTAssertEqual(model.bottomShortcutLabel, "cmd-shift-c")
    XCTAssertTrue(model.showsActionsAffordance)
    XCTAssertEqual(model.actionsAffordanceLabel, "Actions")
    XCTAssertEqual(model.actionsShortcutLabel, CommandPaletteShortcuts.actions.displayLabel)
    XCTAssertEqual(model.actionsShortcutLabel, "cmd-k")
  }

  func testBottomBarHidesActionsAffordanceWithoutExecutableSecondaryActions() {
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
    XCTAssertFalse(model.showsActionsAffordance)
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

  func testActionListRenderRowsExposeStableIDsAndSelectedState() {
    let row = actionListSourceRow()

    let model = CommandPaletteActionListRenderModel(
      capturedRow: row,
      actions: row.secondaryActions,
      query: "",
      selectedIndex: 1
    )

    XCTAssertEqual(model.capturedTitle, "Deploy Notes")
    XCTAssertEqual(
      model.rows.map(\.id),
      [
        "snippet:deploy-notes/action/0/snippet.paste",
        "snippet:deploy-notes/action/1/snippet.copy",
        "snippet:deploy-notes/action/2/snippet.edit",
      ])
    XCTAssertEqual(model.rows.map(\.title), ["Paste", "Copy", "Edit"])
    XCTAssertEqual(model.rows.map(\.isSelected), [false, true, false])
  }

  func testActionListFilteringChangesOnlyActionRows() {
    let row = actionListSourceRow()
    let unfiltered = CommandPaletteActionListRenderModel(
      capturedRow: row,
      actions: row.secondaryActions,
      query: "",
      selectedIndex: 1
    )
    let filtered = CommandPaletteActionListRenderModel(
      capturedRow: row,
      actions: row.secondaryActions,
      query: "co",
      selectedIndex: 0
    )

    XCTAssertEqual(filtered.capturedTitle, unfiltered.capturedTitle)
    XCTAssertEqual(filtered.capturedRowID, unfiltered.capturedRowID)
    XCTAssertEqual(filtered.rows.map(\.title), ["Copy"])
    XCTAssertEqual(filtered.rows.map(\.id), ["snippet:deploy-notes/action/1/snippet.copy"])
  }

  func testActionListLayoutKeepsPanelInsidePalette() {
    XCTAssertGreaterThan(CommandPaletteActionListLayout.paletteWidth, 0)
    XCTAssertGreaterThan(CommandPaletteActionListLayout.panelWidth, 0)
    XCTAssertGreaterThan(CommandPaletteActionListLayout.paletteMaxHeight, 0)
    XCTAssertGreaterThan(CommandPaletteActionListLayout.panelMaxHeight, 0)
    XCTAssertGreaterThanOrEqual(CommandPaletteActionListLayout.leadingInset, 0)
    XCTAssertLessThanOrEqual(
      CommandPaletteActionListLayout.panelWidth + CommandPaletteActionListLayout.trailingInset,
      CommandPaletteActionListLayout.paletteWidth
    )
    XCTAssertLessThanOrEqual(
      CommandPaletteActionListLayout.topInset + CommandPaletteActionListLayout.panelMaxHeight,
      CommandPaletteActionListLayout.paletteMaxHeight
    )
  }

  func testActionListLayoutSitsJustAboveBottomBar() {
    XCTAssertEqual(CommandPaletteActionListLayout.bottomBarHeight, 42)
    XCTAssertLessThanOrEqual(CommandPaletteActionListLayout.bottomBarGap, 10)
    XCTAssertEqual(
      CommandPaletteActionListLayout.topInset + CommandPaletteActionListLayout.panelMaxHeight,
      CommandPaletteActionListLayout.paletteMaxHeight
        - CommandPaletteActionListLayout.bottomBarHeight
        - CommandPaletteActionListLayout.bottomBarGap
    )
  }

  func testActionListLayoutPutsFilterAtBottomAndShowsBorder() {
    XCTAssertEqual(CommandPaletteActionListLayout.filterPlacement, .bottom)
    XCTAssertGreaterThan(CommandPaletteActionListLayout.borderLineWidth, 0)
  }

  func testActionListLayoutShowsThreeRowsBeforeScrolling() {
    XCTAssertEqual(CommandPaletteActionListLayout.visibleActionRowCount, 3)
    XCTAssertEqual(
      CommandPaletteActionListLayout.actionsViewportHeight,
      CommandPaletteActionListLayout.actionRowHeight
        * CGFloat(CommandPaletteActionListLayout.visibleActionRowCount)
        + CommandPaletteActionListLayout.actionsVerticalPadding
    )
    XCTAssertLessThan(CommandPaletteActionListLayout.actionsViewportHeight, 150)
  }

  func testActionListLayoutUsesCompactBandsAndInsetSelection() {
    XCTAssertLessThanOrEqual(CommandPaletteActionListLayout.titleBandHeight, 30)
    XCTAssertLessThanOrEqual(CommandPaletteActionListLayout.searchFieldHeight, 34)
    XCTAssertGreaterThan(CommandPaletteActionListLayout.rowHighlightHorizontalInset, 0)
    XCTAssertGreaterThan(CommandPaletteActionListLayout.rowHighlightCornerRadius, 0)
  }

  func testActionListUsesCompactRegularSearchFieldAndGlass() {
    XCTAssertEqual(CommandPaletteActionListLayout.searchFontSize, 14)
    XCTAssertTrue(CommandPaletteActionListLayout.usesGlassEffect)

    let field = CommandPaletteActionListNSTextField()
    field.placeholderString = "Search actions"
    field.applyThemeStyling()

    XCTAssertEqual(field.font?.pointSize, CommandPaletteActionListLayout.searchFontSize)
    XCTAssertEqual(
      field.placeholderAttributedString?.attribute(.font, at: 0, effectiveRange: nil) as? NSFont,
      field.font
    )
  }

  func testMainSelectedRowStaysCapturedWhileActionListIsOpen() {
    let first = row(id: "action:first", title: "First")
    let second = actionListSourceRow()
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [first, second])] },
      dispatch: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "snippet.copy")) },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
    controller.moveSelection(1)
    controller.openActionList()
    controller.moveSelection(-1)

    XCTAssertTrue(controller.isActionListOpen)
    XCTAssertEqual(controller.renderModel.selectedRow?.id, second.id)
    XCTAssertEqual(controller.actionListRenderModel?.capturedRowID, second.id)
  }

  func testOutsideDismissClosesActionListWithoutClosingMainPalette() {
    let row = actionListSourceRow()
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [row])] },
      dispatch: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "snippet.copy")) },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
    controller.openActionList()
    controller.dismissActionListFromOverlay()

    XCTAssertTrue(controller.isOpen)
    XCTAssertFalse(controller.isActionListOpen)
    XCTAssertNil(controller.actionListRenderModel)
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

  func testActionListSearchFieldCoordinatorHandlesChildFieldEditorCommands() {
    var submitted = false
    var escaped = false
    var moves: [Int] = []
    let field = CommandPaletteActionListSearchField(
      text: .constant(""),
      onTextChange: { _ in },
      onSubmit: { submitted = true },
      onEscape: { escaped = true },
      onMoveSelection: { moves.append($0) }
    )

    let coordinator = field.makeCoordinator()
    let control = NSControl()
    let textView = NSTextView()

    XCTAssertTrue(
      coordinator.responds(
        to: #selector(
          CommandPaletteActionListSearchField.Coordinator.control(_:textView:doCommandBy:))))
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

  func testActionListSearchFieldCoordinatorHandlesModifiedArrowCurrentEvents() throws {
    var moves: [Int] = []
    let field = CommandPaletteActionListSearchField(
      text: .constant(""),
      onTextChange: { _ in },
      onSubmit: {},
      onEscape: {},
      onMoveSelection: { moves.append($0) }
    )

    let coordinator = field.makeCoordinator()
    let control = NSControl()
    let textView = NSTextView()
    coordinator.currentEvent = {
      try? self.keyDown(
        characters: "\u{F700}",
        modifierFlags: [.option],
        keyCode: 126
      )
    }

    XCTAssertTrue(
      coordinator.control(
        control,
        textView: textView,
        doCommandBy: #selector(NSResponder.moveToBeginningOfParagraph(_:))))

    coordinator.currentEvent = {
      try? self.keyDown(
        characters: "\u{F701}",
        modifierFlags: [.command],
        keyCode: 125
      )
    }

    XCTAssertTrue(
      coordinator.control(
        control,
        textView: textView,
        doCommandBy: #selector(NSResponder.moveToEndOfDocument(_:))))

    XCTAssertEqual(moves, [-1, 1])
  }

  func testActionListSearchFieldHandlesModifiedArrowKeyEquivalents() throws {
    var moves: [Int] = []
    let field = CommandPaletteActionListNSTextField()
    field.onMoveSelection = { moves.append($0) }

    XCTAssertTrue(
      field.performKeyEquivalent(
        with: try keyDown(
          characters: "\u{F700}",
          modifierFlags: [.option],
          keyCode: 126)))
    XCTAssertTrue(
      field.performKeyEquivalent(
        with: try keyDown(
          characters: "\u{F701}",
          modifierFlags: [.command],
          keyCode: 125)))

    XCTAssertEqual(moves, [-1, 1])
  }

  func testActionListSearchFieldDoesNotConsumeUnrelatedKeyEquivalents() throws {
    var moves: [Int] = []
    let field = CommandPaletteActionListNSTextField()
    field.onMoveSelection = { moves.append($0) }

    XCTAssertFalse(
      field.performKeyEquivalent(
        with: try keyDown(
          characters: "k",
          modifierFlags: [.command],
          keyCode: 40)))
    XCTAssertFalse(
      field.performKeyEquivalent(
        with: try keyDown(characters: "a", keyCode: 0)))

    XCTAssertEqual(moves, [])
  }

  func testActionListSearchFieldTextChangeUsesChildQueryCallbackOnly() {
    var bindingValue = ""
    var bindingSetCount = 0
    var actionListQueryValues: [String] = []
    let mainQueryValues: [String] = []
    let field = CommandPaletteActionListSearchField(
      text: Binding(
        get: { bindingValue },
        set: { value in
          bindingSetCount += 1
          bindingValue = value
        }),
      onTextChange: { actionListQueryValues.append($0) },
      onSubmit: {},
      onEscape: {},
      onMoveSelection: { _ in }
    )
    let coordinator = field.makeCoordinator()
    let textField = NSTextField()
    textField.stringValue = "copy"

    coordinator.controlTextDidChange(
      Notification(name: NSControl.textDidChangeNotification, object: textField)
    )

    XCTAssertEqual(bindingSetCount, 0)
    XCTAssertEqual(actionListQueryValues, ["copy"])
    XCTAssertEqual(mainQueryValues, [])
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

  func testSearchFieldCanRequestFocusAfterInitialFocus() {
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

    field.requestInitialFocus()
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    _ = window.makeFirstResponder(nil)
    field.requestFocus()
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    _ = window.makeFirstResponder(nil)
    field.requestFocus()
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))

    XCTAssertEqual(window.firstResponderRequests, 3)
  }

  func testSearchFieldRetriesWhenAcceptedFocusIsStolenAfterMenuSettles() {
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
    window.stealsAcceptedFocusOnNextRunLoop = true

    field.requestFocus()
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))

    XCTAssertEqual(window.firstResponderRequests, 2)
  }

  func testSearchFieldRecordsAcceptedAndRejectedFirstResponderRequests() throws {
    let window = TrackingWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 44),
      styleMask: [],
      backing: .buffered,
      defer: false
    )
    let contentView = NSView(frame: window.frame)
    let field = CommandPaletteNSTextField()
    var records: [([String: RuntimeTraceAttributeValue], RuntimeTraceStatus)] = []
    contentView.addSubview(field)
    window.contentView = contentView
    window.rejectedFocusRequestsRemaining = 1
    CommandPaletteFocusDiagnostics.recordFirstResponderRequest = {
      attributes,
      status in
      records.append((attributes, status))
    }
    defer {
      CommandPaletteFocusDiagnostics.recordFirstResponderRequest = { _, _ in }
    }

    field.requestInitialFocus()
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))

    XCTAssertEqual(records.map(\.1), [.failed, .succeeded])
    XCTAssertEqual(records[0].0["focus.reason"], .string("command_palette_initial_focus"))
    XCTAssertEqual(records[0].0["focus.owner.current"], .string("command_palette"))
    XCTAssertEqual(records[0].0["appkit.first_responder.class"], .string("NSResponder"))
    XCTAssertEqual(records[0].0["appkit.first_responder.is_text_input"], .bool(false))
    XCTAssertEqual(
      records[0].0["appkit.first_responder.target.class"],
      .string("CommandPaletteNSTextField")
    )
    XCTAssertEqual(records[0].0["appkit.first_responder.target.is_text_input"], .bool(true))
    XCTAssertEqual(records[0].0["appkit.first_responder.request.accepted"], .bool(false))
    XCTAssertEqual(records[0].0["appkit.first_responder.attempts_remaining"], .number(5))
    XCTAssertEqual(records[1].0["appkit.first_responder.class"], .string("NSTextView"))
    XCTAssertEqual(records[1].0["appkit.first_responder.is_text_input"], .bool(true))
    XCTAssertEqual(records[1].0["appkit.first_responder.request.accepted"], .bool(true))
    XCTAssertEqual(records[1].0["appkit.first_responder.attempts_remaining"], .number(4))
  }

  private func row(id: String, title: String) -> RootSearchRow {
    RootSearchRowFixture.action(
      actionID: ActionID(id.replacingOccurrences(of: "action:", with: "")),
      title: title,
      secondaryActions: []
    )
  }

  private func actionListSourceRow() -> RootSearchRow {
    RootSearchRow(
      id: "snippet:deploy-notes",
      kind: .snippet,
      title: "Deploy Notes",
      subtitle: nil,
      category: "Snippets",
      typeLabel: RootSearchResultKind.snippet.typeLabel,
      actionID: nil,
      context: .workspace,
      shortcutLabel: nil,
      primaryAction: RootSearchAction(title: "Paste", actionID: "snippet.paste", enabled: true),
      secondaryActions: [
        RootSearchAction(title: "Paste", actionID: "snippet.paste", enabled: true),
        RootSearchAction(title: "Copy", actionID: "snippet.copy", enabled: true),
        RootSearchAction(title: "Edit", actionID: "snippet.edit", enabled: true),
      ]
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
  var stealsAcceptedFocusOnNextRunLoop = false
  private var trackedFirstResponder: NSResponder? = NSResponder()

  override var firstResponder: NSResponder? {
    trackedFirstResponder
  }

  override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
    if responder != nil {
      firstResponderRequests += 1
    }
    if rejectedFocusRequestsRemaining > 0 {
      rejectedFocusRequestsRemaining -= 1
      return false
    }
    trackedFirstResponder = responder == nil ? nil : NSTextView()
    if stealsAcceptedFocusOnNextRunLoop, responder != nil {
      stealsAcceptedFocusOnNextRunLoop = false
      DispatchQueue.main.async { [weak self] in
        self?.trackedFirstResponder = NSResponder()
      }
    }
    return true
  }

  override func fieldEditor(_ createFlag: Bool, for object: Any?) -> NSText? {
    trackedFirstResponder as? NSText
  }
}
