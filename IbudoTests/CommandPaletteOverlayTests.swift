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

  func testUnavailableBranchRowStillExposesTypedSecondaryActionAffordance() {
    let row = RootSearchRow(
      id: "git-branch:refs/heads/main",
      kind: .gitBranch,
      title: "main",
      subtitle: "origin/main",
      category: "Git",
      typeLabel: RootSearchResultKind.gitBranch.typeLabel,
      actionID: nil,
      context: .gitPanel,
      shortcutLabel: nil,
      primaryAction: RootSearchAction(
        title: "Unavailable",
        actionID: nil,
        enabled: false
      ),
      secondaryActions: [
        RootSearchAction(
          title: "Open Rename Current Branch Modal",
          actionID: "git.open_rename_current_branch_modal",
          enabled: true
        )
      ]
    )

    let model = CommandPaletteRenderModel(
      sections: [RootSearchSection(title: "Git", rows: [row])],
      selectedIndex: 0,
      feedback: nil
    )

    XCTAssertEqual(model.flatRows.first?.kind, .gitBranch)
    XCTAssertEqual(model.flatRows.first?.typeLabel, "Branch")
    XCTAssertEqual(model.bottomPrimaryActionTitle, "Unavailable")
    XCTAssertTrue(model.showsActionsAffordance)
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

  func testLayoutDerivesMainAndChildPageStepsFromVisibleRows() {
    XCTAssertEqual(CommandPaletteListLayout.mainPageStep, 9)
    XCTAssertEqual(CommandPaletteActionListLayout.pageStep, 2)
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
    XCTAssertEqual(model.selectedRowID, "snippet:deploy-notes/action/1/snippet.copy")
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
    XCTAssertTrue(waitUntil { window.firstResponderRequests == 1 })
    _ = window.makeFirstResponder(nil)
    field.requestFocus()
    XCTAssertTrue(waitUntil { window.firstResponderRequests == 2 })
    _ = window.makeFirstResponder(nil)
    field.requestFocus()
    XCTAssertTrue(waitUntil { window.firstResponderRequests == 3 })

    XCTAssertEqual(window.firstResponderRequests, 3)
  }

  func testSearchFieldDoesNotReclaimAcceptedFocusAfterAnotherResponderTakesOver() {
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

    XCTAssertEqual(window.firstResponderRequests, 1)
  }

  func testInactivePresentationCancelsQueuedFocus() {
    let window = TrackingWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 44),
      styleMask: [], backing: .buffered, defer: false)
    let field = CommandPaletteNSTextField()
    window.contentView = NSView(frame: window.frame)
    window.contentView?.addSubview(field)
    field.requestInitialFocus()
    field.isFocusActive = false
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    XCTAssertEqual(window.firstResponderRequests, 0)
  }

  func testNewerFocusRequestSupersedesQueuedRequest() {
    let window = TrackingWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 44),
      styleMask: [], backing: .buffered, defer: false)
    let field = CommandPaletteNSTextField()
    window.contentView = NSView(frame: window.frame)
    window.contentView?.addSubview(field)
    field.requestInitialFocus()
    field.requestFocus()
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    XCTAssertEqual(window.firstResponderRequests, 1)
  }

  func testQueuedFocusDoesNotReplaceNewerResponder() {
    let window = TrackingWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 44),
      styleMask: [], backing: .buffered, defer: false)
    let field = CommandPaletteNSTextField()
    window.contentView = NSView(frame: window.frame)
    window.contentView?.addSubview(field)
    field.requestFocus()
    _ = window.makeFirstResponder(NSTextField())
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    XCTAssertEqual(window.firstResponderRequests, 1)
  }

  func testDetachedRequestDoesNotReplaceResponderChosenAfterAttachment() {
    let window = TrackingWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 44),
      styleMask: [], backing: .buffered, defer: false)
    let field = CommandPaletteNSTextField()
    field.requestInitialFocus()
    window.contentView = NSView(frame: window.frame)
    window.contentView?.addSubview(field)
    _ = window.makeFirstResponder(NSTextField())
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    XCTAssertEqual(window.firstResponderRequests, 1)
  }

  func testDetachedRequestAcquiresFocusAfterAttachment() {
    let window = TrackingWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 44),
      styleMask: [], backing: .buffered, defer: false)
    let field = CommandPaletteNSTextField()
    field.requestInitialFocus()
    window.contentView = NSView(frame: window.frame)
    window.contentView?.addSubview(field)
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    XCTAssertEqual(window.firstResponderRequests, 1)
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

  private func waitUntil(
    timeout: TimeInterval = 1,
    condition: () -> Bool
  ) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if condition() {
        return true
      }
      RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    }
    return condition()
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

}
