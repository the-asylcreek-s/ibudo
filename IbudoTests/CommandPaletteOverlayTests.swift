import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import SwiftUI
import XCTest

@testable import IbudoAppShell

@MainActor
final class CommandPaletteOverlayTests: XCTestCase {
  func testPillsShowPrimaryActionAndActionsAffordance() {
    let row = RootSearchRowFixture.action(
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
    XCTAssertTrue(model.showsActionsAffordance)
    XCTAssertEqual(model.actionsAffordanceLabel, "Actions")
    XCTAssertEqual(model.actionsShortcutKeys, ["⌘", "K"])
  }

  func testPillsHideActionsAffordanceWithoutExecutableSecondaryActions() {
    let row = RootSearchRowFixture.action(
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
    XCTAssertFalse(model.showsPrimaryAction)
    XCTAssertTrue(model.showsActionsAffordance)
    XCTAssertTrue(model.showsTrailingPill)
  }

  func testDisabledPrimaryWithoutSecondaryActionsHidesTrailingPill() {
    let row = RootSearchRow(
      id: "git-branch:refs/heads/occupied", kind: .gitBranch, title: "occupied",
      subtitle: "Checked out in occupied", category: "Git",
      typeLabel: RootSearchResultKind.gitBranch.typeLabel, actionID: nil, context: .gitPanel,
      primaryAction: RootSearchAction(title: "In Another Worktree", actionID: nil, enabled: false),
      secondaryActions: [])
    let model = CommandPaletteRenderModel(
      sections: [RootSearchSection(title: "Git", rows: [row])], selectedIndex: 0, feedback: nil)

    XCTAssertFalse(model.showsPrimaryAction)
    XCTAssertFalse(model.showsActionsAffordance)
    XCTAssertFalse(model.showsTrailingPill)
  }

  func testActionsAffordanceShowsWhenEverySecondaryActionIsDisabledWithAReason() {
    let row = RootSearchRowFixture.action(
      secondaryActions: [
        RootSearchAction(
          title: "Drop", actionID: "git.drop_stash", enabled: false, unavailableReason: "Pending."),
        RootSearchAction(title: "Hidden", actionID: "git.hidden", enabled: false),
      ])
    let model = CommandPaletteRenderModel(
      sections: [RootSearchSection(title: "Git", rows: [row])], selectedIndex: 0, feedback: nil)
    XCTAssertTrue(model.showsActionsAffordance)

    let hiddenOnly = RootSearchRowFixture.action(
      secondaryActions: [RootSearchAction(title: "Hidden", actionID: "git.hidden", enabled: false)])
    XCTAssertFalse(
      CommandPaletteRenderModel(
        sections: [RootSearchSection(title: "Git", rows: [hiddenOnly])], selectedIndex: 0,
        feedback: nil
      ).showsActionsAffordance)
  }

  func testEnabledPrimaryShowsTrailingPill() {
    let model = CommandPaletteRenderModel(
      sections: [RootSearchSection(title: "System", rows: [RootSearchRowFixture.action(secondaryActions: [])])],
      selectedIndex: 0, feedback: nil)

    XCTAssertTrue(model.showsPrimaryAction)
    XCTAssertTrue(model.showsTrailingPill)
    XCTAssertEqual(model.bottomPrimaryActionTitle, "Open Command")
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
    XCTAssertEqual(CommandPaletteListLayout.mainPageStep, 8)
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

  func testActionListLayoutSitsJustAbovePills() {
    XCTAssertEqual(CommandPaletteActionListLayout.pillsClearance, 40)
    XCTAssertEqual(
      CommandPaletteActionListLayout.topInset + CommandPaletteActionListLayout.panelMaxHeight,
      CommandPaletteActionListLayout.paletteMaxHeight
        - CommandPaletteActionListLayout.pillsClearance
        - CommandPaletteActionListLayout.pillsGap
    )
  }

  func testMainListFitsEightRowsAndTwoHeadersAbovePills() {
    XCTAssertEqual(CommandPaletteActionListLayout.paletteWidth, 700)
    XCTAssertEqual(
      CommandPaletteListLayout.contentAbovePills,
      CommandPaletteListLayout.listTopPadding
        + 2 * CommandPaletteListLayout.sectionHeaderHeight
        + 8 * CommandPaletteListLayout.rowHeight
    )
    XCTAssertEqual(
      CommandPaletteListLayout.resultsViewportHeight,
      CommandPaletteListLayout.contentAbovePills + CommandPaletteListLayout.pillBand
    )
    XCTAssertEqual(CommandPaletteActionListLayout.paletteMaxHeight, 421)
  }

  func testSelectionScrollKeepsRowsAbovePillsAndRevealsHeaders() {
    let counts = [5, 12]
    let visible = CommandPaletteListLayout.resultsViewportHeight - CommandPaletteListLayout.pillBand
    var offset: CGFloat = 0
    for index in 0..<17 {
      offset = CommandPaletteListLayout.scrollOffset(
        revealing: index, sectionRowCounts: counts, currentOffset: offset)
      let frame = CommandPaletteListLayout.rowFrame(index: index, sectionRowCounts: counts)!
      XCTAssertGreaterThanOrEqual(frame.top, offset, "row \(index) above the viewport")
      XCTAssertLessThanOrEqual(frame.bottom, offset + visible, "row \(index) under the pills")
    }
    // Last row: nothing past it, so the offset stops at the content end.
    XCTAssertEqual(
      offset,
      CommandPaletteListLayout.contentHeight(sectionRowCounts: counts)
        - CommandPaletteListLayout.resultsViewportHeight
    )
    // Going back to the first row of a section brings its header back too.
    let upToSecondSection = CommandPaletteListLayout.scrollOffset(
      revealing: 5, sectionRowCounts: counts, currentOffset: offset)
    XCTAssertEqual(
      upToSecondSection,
      CommandPaletteListLayout.rowFrame(index: 5, sectionRowCounts: counts)!.revealTop)
    XCTAssertEqual(
      CommandPaletteListLayout.scrollOffset(
        revealing: 0, sectionRowCounts: counts, currentOffset: offset), 0)
  }

  func testShortListNeverScrolls() {
    XCTAssertEqual(
      CommandPaletteListLayout.scrollOffset(
        revealing: 1, sectionRowCounts: [2], currentOffset: 0), 0)
  }

  func testRowIconsUseKindThenCommandCategory() {
    let command = RootSearchRowFixture.action(
      actionID: "git.create_branch", actionCategory: .git)
    XCTAssertEqual(CommandPaletteRowIcon.symbol(for: command), "arrow.triangle.branch")
    XCTAssertEqual(
      CommandPaletteRowIcon.symbol(
        for: RootSearchRowFixture.action(
          actionID: "command_palette.open", category: "Navigation", actionCategory: nil)),
      "command")
    // Non-command action rows (remote tools) fall back to the row's category.
    XCTAssertEqual(
      CommandPaletteRowIcon.symbol(
        for: RootSearchRowFixture.action(actionID: "tmux.attach", category: "Terminal")),
      "terminal")
    for category in ActionCategory.allCases {
      XCTAssertFalse(CommandPaletteRowIcon.categorySymbol(category).isEmpty)
    }
    XCTAssertNotNil(CommandPaletteRowIcon.tint(for: .ssh))
    XCTAssertNotNil(CommandPaletteRowIcon.tint(for: .comment))
    XCTAssertNil(CommandPaletteRowIcon.tint(for: .action))
  }

  func testActionIconOverridesWinOverCategory() throws {
    XCTAssertEqual(
      CommandPaletteRowIcon.symbol(
        for: RootSearchRowFixture.action(actionID: "ssh.upload_files", actionCategory: .ssh)),
      "arrow.up.doc")
    XCTAssertEqual(
      CommandPaletteRowIcon.symbol(
        for: RootSearchRowFixture.action(actionID: "git.diff_pane.refresh", actionCategory: .git)),
      "arrow.clockwise")
    XCTAssertEqual(
      CommandPaletteRowIcon.symbol(
        for: RootSearchRowFixture.action(actionID: "browser.back", actionCategory: .browser)),
      "chevron.backward")
  }

  func testSidebarToggleIconsMatchTheirSidebarModes() throws {
    let toggles: [ActionID: PanelModeID] = [
      "workspace_tab.toggle_files_sidebar": .files,
      "workspace_tab.toggle_git_sidebar": .git,
      "workspace_tab.toggle_snippets_sidebar": .snippets,
      "workspace_tab.toggle_ports_sidebar": .ports,
      "workspace_tab.toggle_activity_sidebar": .activity,
      "workspace_tab.show_activity_sidebar": .activity,
      "workspace_tab.toggle_ssh_sidebar": .ssh,
    ]
    for (actionID, mode) in toggles {
      let descriptor = try XCTUnwrap(
        RightSidebarModeDescriptor.defaultModes.first { $0.id == mode })
      XCTAssertEqual(
        CommandPaletteRowIcon.overrideSymbol(for: actionID), descriptor.symbolName,
        actionID.rawValue)
    }
  }

  func testEveryIconOverrideIsARegisteredBuiltInAction() throws {
    let registry = try ActionRegistry.builtIns()
    for actionID in CommandPaletteRowIcon.actionSymbols.keys {
      XCTAssertTrue(registry.contains(id: actionID), actionID.rawValue)
    }
  }

  func testPaneCommandRowsShareThePaneKindIcons() {
    XCTAssertEqual(
      CommandPaletteRowIcon.categorySymbol(.ssh), PaneKind.sshTerminal.symbolName)
    XCTAssertEqual(
      CommandPaletteRowIcon.symbol(
        for: RootSearchRowFixture.action(actionID: "git.diff_pane.next_file", actionCategory: .git)),
      PaneKind.diff.symbolName)
    XCTAssertEqual(
      CommandPaletteRowIcon.symbol(
        for: RootSearchRowFixture.action(actionID: "git.open_diff_pane", actionCategory: .git)),
      PaneKind.diff.symbolName)
  }

  func testActionListUsesCompactRegularSearchFieldAndGlass() {
    XCTAssertEqual(CommandPaletteActionListLayout.searchFontSize, 13)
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

  func testOutsideClickClosesActionListBeforeMainPalette() {
    let row = actionListSourceRow()
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [row])] },
      dispatch: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "snippet.copy")) },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
    controller.openActionList()
    controller.dismissFromOutsideClick()

    XCTAssertTrue(controller.isOpen)
    XCTAssertFalse(controller.isActionListOpen)
    XCTAssertNil(controller.actionListRenderModel)

    controller.dismissFromOutsideClick()
    XCTAssertFalse(controller.isOpen)
  }

  func testInitialFocusAcceptsContainingWindowAfterPreviousResponderResigns() {
    let (window, field) = makeRealFocusWindow()
    let previousResponder = NSTextView(frame: window.frame)
    window.contentView?.addSubview(previousResponder)
    XCTAssertTrue(window.makeFirstResponder(previousResponder))
    XCTAssertTrue(window.firstResponder === previousResponder)

    field.requestInitialFocus()
    XCTAssertTrue(window.makeFirstResponder(nil))
    XCTAssertTrue(window.firstResponder === window)
    drainQueuedFocus()

    XCTAssertNotNil(field.currentEditor())
    XCTAssertTrue(window.firstResponder === field.currentEditor())
  }

  func testExplicitParentFocusAcceptsWindowAfterChildEditorDetaches() {
    let (window, field) = makeRealFocusWindow()
    field.requestInitialFocus()
    drainQueuedFocus()
    XCTAssertNotNil(field.currentEditor())
    XCTAssertTrue(window.firstResponder === field.currentEditor())

    let child = CommandPaletteNSTextField(frame: field.frame)
    window.contentView?.addSubview(child)
    XCTAssertTrue(window.makeFirstResponder(child))
    XCTAssertNotNil(child.currentEditor())
    XCTAssertTrue(window.firstResponder === child.currentEditor())
    field.requestFocus()
    child.removeFromSuperview()
    XCTAssertTrue(window.firstResponder === window)
    drainQueuedFocus()

    XCTAssertNotNil(field.currentEditor())
    XCTAssertTrue(window.firstResponder === field.currentEditor())
  }

  func testQueuedFocusPreservesNewOwnerOfSharedFieldEditor() throws {
    let (window, field) = makeRealFocusWindow()
    let previousControl = NSTextField(frame: field.frame)
    let chosenControl = NSTextField(frame: field.frame)
    window.contentView?.addSubview(previousControl)
    window.contentView?.addSubview(chosenControl)
    XCTAssertTrue(window.makeFirstResponder(previousControl))
    let editor = try XCTUnwrap(previousControl.currentEditor() as? NSTextView)
    XCTAssertTrue(editor.delegate === previousControl)

    field.requestFocus()
    XCTAssertTrue(window.makeFirstResponder(chosenControl))
    XCTAssertTrue(window.firstResponder === editor)
    XCTAssertTrue(editor.delegate === chosenControl)
    drainQueuedFocus()

    XCTAssertTrue(window.firstResponder === editor)
    XCTAssertTrue(editor.delegate === chosenControl)
    XCTAssertNil(field.currentEditor())
  }

  func testQueuedFocusCannotFollowFieldToAnotherWindow() {
    let (window, field) = makeRealFocusWindow()
    let (otherWindow, _) = makeRealFocusWindow()
    field.requestFocus()
    field.removeFromSuperview()
    otherWindow.contentView?.addSubview(field)
    XCTAssertTrue(otherWindow.firstResponder === otherWindow)
    drainQueuedFocus()

    XCTAssertTrue(field.window === otherWindow)
    XCTAssertTrue(otherWindow.firstResponder === otherWindow)
    XCTAssertNil(field.currentEditor())
    withExtendedLifetime(window) {}
  }

  func testWindowHandoffDoesNotReviveInactiveRequest() {
    let (window, field) = makeRealFocusWindow()
    let previousResponder = NSTextView(frame: window.frame)
    window.contentView?.addSubview(previousResponder)
    XCTAssertTrue(window.makeFirstResponder(previousResponder))
    field.requestInitialFocus()
    XCTAssertTrue(window.makeFirstResponder(nil))
    field.isFocusActive = false
    field.isFocusActive = true
    drainQueuedFocus()

    XCTAssertTrue(window.firstResponder === window)
    XCTAssertNil(field.currentEditor())
  }

  private func makeRealFocusWindow() -> (NSWindow, CommandPaletteNSTextField) {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 200, height: 44),
      styleMask: [], backing: .buffered, defer: false)
    window.contentView = NSView(frame: window.frame)
    let field = CommandPaletteNSTextField(frame: window.frame)
    window.contentView?.addSubview(field)
    return (window, field)
  }

  private func drainQueuedFocus() {
    var drained = false
    DispatchQueue.main.async { drained = true }
    XCTAssertTrue(waitUntil { drained })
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
    var records: [(String, [String: RuntimeTraceAttributeValue])] = []
    let previousRecorder = CommandPaletteFocusDiagnostics.recordLifecycle
    CommandPaletteFocusDiagnostics.recordLifecycle = { records.append(($0, $1)) }
    defer { CommandPaletteFocusDiagnostics.recordLifecycle = previousRecorder }
    field.requestFocus()
    _ = window.makeFirstResponder(NSTextField())
    RunLoop.main.run(until: Date().addingTimeInterval(0.01))
    XCTAssertEqual(window.firstResponderRequests, 1)
    let scheduled = records.first { $0.0 == "scheduled" }?.1
    let rejected = records.first { $0.0 == "execution_rejected" }?.1
    XCTAssertNotNil(scheduled)
    XCTAssertEqual(rejected?["focus.rejection"], .string("responder_changed"))
    XCTAssertEqual(rejected?["focus.field.id"], scheduled?["focus.field.id"])
    XCTAssertEqual(rejected?["focus.expected.responder_identity"], scheduled?["focus.current.responder_identity"])
    XCTAssertNotEqual(rejected?["focus.current.responder_identity"], rejected?["focus.expected.responder_identity"])
    XCTAssertNotNil(rejected?["focus.queued_ms"])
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
