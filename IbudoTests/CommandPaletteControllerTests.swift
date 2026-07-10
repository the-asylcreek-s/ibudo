import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import XCTest

@testable import IbudoAppShell

@MainActor
final class CommandPaletteControllerTests: XCTestCase {
  func testOpenCapturesContextAndResetsQuery() {
    let controller = CommandPaletteController(
      searchRows: { _ in [] },
      dispatch: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "test.run")) },
      recordUsage: { _ in }
    )

    controller.query = "old"
    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))

    XCTAssertTrue(controller.isOpen)
    XCTAssertEqual(controller.query, "")
    XCTAssertEqual(controller.openedContext?.focusedWindowID, "window-1")
  }

  func testOpenClearsPaneFocusPresentationAfterCapturingPaneOwner() {
    var presentedPaneIDs: [String?] = []
    var controller: CommandPaletteController!
    let focusCoordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "pane.focus")) },
      isCommandPaletteOpen: { controller?.isOpen == true },
      focusPresentationUpdater: { paneID, _ in
        presentedPaneIDs.append(paneID?.rawValue)
      }
    )
    controller = CommandPaletteController(
      searchRows: { _ in [] },
      dispatch: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "test.run")) },
      focusCoordinator: focusCoordinator,
      recordUsage: { _ in }
    )
    let pane = PaneActionContext(
      id: "pane-1",
      index: 0,
      kind: .terminal,
      title: "Terminal"
    )
    let context = ActionContextSnapshot(
      focusedWindowID: "window-1",
      keyboardOwnerPane: pane,
      selectedPane: pane,
      deliveryTargetPane: pane,
      lastTerminalLikePane: TerminalLikeActionContext(id: "pane-1")
    )

    controller.open(context: context)

    XCTAssertEqual(presentedPaneIDs, ["pane-1", nil])
  }

  func testOpenAndCloseRecordFocusCaptureAndRestoreSpans() throws {
    let sink = CommandPaletteTraceLineSink()
    let recorder = FocusTransitionTraceRecorder(
      traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue)
    )
    let focusCoordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { _, _ in
        .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      },
      traceRecorder: recorder
    )
    let controller = CommandPaletteController(
      searchRows: { _ in [] },
      dispatch: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "test.run")) },
      focusCoordinator: focusCoordinator,
      recordUsage: { _ in }
    )
    let pane = PaneActionContext(
      id: "pane-1",
      index: 0,
      kind: .terminal,
      title: "Terminal"
    )
    let context = ActionContextSnapshot(
      focusedWindowID: "window-1",
      keyboardOwnerPane: pane,
      selectedPane: pane,
      deliveryTargetPane: pane,
      lastTerminalLikePane: TerminalLikeActionContext(id: "pane-1")
    )

    controller.open(context: context)
    controller.close()

    let entries = try sink.lines.map { line in
      try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    }
    XCTAssertEqual(
      entries.map { $0["name"] as? String },
      [
        "focus.transition.capture",
        "focus.transition.restore_claim_began",
        "focus.transition.restore_claim_finished",
        "focus.transition.restore_requested",
        "focus.transition.restore_applied",
      ])

    let captureAttributes = try XCTUnwrap(entries[0]["attributes"] as? [String: Any])
    XCTAssertEqual(captureAttributes["focus.reason"] as? String, "command_palette_opened")
    XCTAssertEqual(captureAttributes["focus.owner.captured"] as? String, "terminal")
    XCTAssertEqual(captureAttributes["window.id"] as? String, "window-1")
    XCTAssertEqual(captureAttributes["pane.focused.id"] as? String, "pane-1")

    let claimBeganAttributes = try XCTUnwrap(entries[1]["attributes"] as? [String: Any])
    XCTAssertEqual(claimBeganAttributes["focus.owner.claiming"] as? String, "command_palette")
    XCTAssertEqual(claimBeganAttributes["focus.owner.captured"] as? String, "terminal")

    let claimFinishedAttributes = try XCTUnwrap(entries[2]["attributes"] as? [String: Any])
    XCTAssertEqual(claimFinishedAttributes["focus.owner.claiming"] as? String, "command_palette")
    XCTAssertEqual(claimFinishedAttributes["focus.owner.captured"] as? String, "terminal")

    let restoreAttributes = try XCTUnwrap(entries[3]["attributes"] as? [String: Any])
    XCTAssertEqual(restoreAttributes["focus.reason"] as? String, "command_palette_closed")
    XCTAssertEqual(restoreAttributes["focus.owner.current"] as? String, "command_palette")
    XCTAssertEqual(restoreAttributes["focus.owner.restored"] as? String, "terminal")

    let appliedAttributes = try XCTUnwrap(entries[4]["attributes"] as? [String: Any])
    XCTAssertEqual(appliedAttributes["focus.reason"] as? String, "command_palette_closed")
    XCTAssertEqual(appliedAttributes["focus.owner.restored"] as? String, "terminal")
  }

  func testCloseWithCapturedSnapshotDelegatesRestoreOnceAndSkipsLegacyRestore() {
    var restoreReasons: [FocusTransitionReason] = []
    var legacyRestoreCount = 0
    let focusCoordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { _, _ in
        .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      },
      restoreStarted: { _, reason in
        restoreReasons.append(reason)
      }
    )
    let controller = CommandPaletteController(
      searchRows: { _ in [] },
      dispatch: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "test.run")) },
      restoreFocus: { _ in legacyRestoreCount += 1 },
      focusCoordinator: focusCoordinator,
      recordUsage: { _ in }
    )
    let context = ActionContextSnapshot(
      focusedWindowID: "window-1",
      keyboardOwnerPane: PaneActionContext(
        id: "pane-1",
        index: 0,
        kind: .filePreview,
        title: "Preview"
      )
    )

    controller.open(context: context)
    controller.close()

    XCTAssertEqual(restoreReasons, [.commandPaletteClosed])
    XCTAssertEqual(legacyRestoreCount, 0)
  }

  func testLegacyRestoreDiagnosticsDoNotReportPaneFocusedWhilePaletteOwnsFocus() throws {
    let sink = CommandPaletteTraceLineSink()
    let recorder = FocusTransitionTraceRecorder(
      traceRecorder: RuntimeTraceRecorder(lineSink: sink.enqueue)
    )
    let controller = CommandPaletteController(
      searchRows: { _ in [] },
      dispatch: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "test.run")) },
      focusTraceRecorder: recorder,
      recordUsage: { _ in }
    )
    let pane = PaneActionContext(
      id: "pane-1",
      index: 0,
      kind: .terminal,
      title: "Terminal"
    )
    let context = ActionContextSnapshot(
      focusedWindowID: "window-1",
      keyboardOwnerPane: pane,
      selectedPane: pane,
      deliveryTargetPane: pane,
      lastTerminalLikePane: TerminalLikeActionContext(id: "pane-1")
    )

    controller.open(context: context)
    controller.close()

    let entries = try sink.lines.map { line in
      try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    }
    let restoreAttributes = try XCTUnwrap(entries[1]["attributes"] as? [String: Any])

    XCTAssertEqual(restoreAttributes["focus.owner.current"] as? String, "command_palette")
    XCTAssertNil(restoreAttributes["pane.focused.id"] as? String)
    XCTAssertNil(restoreAttributes["pane.focused.kind"] as? String)
    XCTAssertEqual(restoreAttributes["pane.selected.id"] as? String, "pane-1")
    XCTAssertEqual(restoreAttributes["pane.delivery_target.id"] as? String, "pane-1")
  }

  func testSearchUpdatesResultsAndSelection() {
    let row = Self.row()
    let controller = CommandPaletteController(
      searchRows: { query in
        query.rawValue == "copy" ? [RootSearchSection(title: "Results", rows: [row])] : []
      },
      dispatch: { _, _ in
        .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
      },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
    controller.updateQuery("copy")

    XCTAssertEqual(controller.results.sections.first?.rows.first?.id, row.id)
    XCTAssertEqual(controller.selectedIndex, 0)
  }

  func testMainSelectionNavigationWrapsPagesAndSelectsBoundaries() {
    let rows = (0..<5).map { Self.row(actionID: ActionID("test.action.\($0)")) }
    let controller = Self.controller(rows: rows)

    controller.open(context: ActionContextSnapshot())
    controller.moveSelection(.previous, pageStep: 3)
    XCTAssertEqual(controller.selectedIndex, 4)

    controller.moveSelection(.next, pageStep: 3)
    XCTAssertEqual(controller.selectedIndex, 0)

    controller.moveSelection(.pageDown, pageStep: 3)
    XCTAssertEqual(controller.selectedIndex, 3)
    controller.moveSelection(.pageDown, pageStep: 3)
    XCTAssertEqual(controller.selectedIndex, 4)

    controller.moveSelection(.pageUp, pageStep: 3)
    XCTAssertEqual(controller.selectedIndex, 1)
    controller.moveSelection(.pageUp, pageStep: 3)
    XCTAssertEqual(controller.selectedIndex, 0)

    controller.moveSelection(.last, pageStep: 3)
    XCTAssertEqual(controller.selectedIndex, 4)
    controller.moveSelection(.first, pageStep: 3)
    XCTAssertEqual(controller.selectedIndex, 0)
  }

  func testMainSelectionNavigationKeepsEmptyAndSingleRowListsAtZero() {
    let emptyController = Self.controller(rows: [])
    emptyController.open(context: ActionContextSnapshot())
    emptyController.moveSelection(.previous, pageStep: 3)
    emptyController.moveSelection(.last, pageStep: 3)
    XCTAssertEqual(emptyController.selectedIndex, 0)

    let singleRowController = Self.controller(rows: [Self.row()])
    singleRowController.open(context: ActionContextSnapshot())
    singleRowController.moveSelection(.previous, pageStep: 3)
    singleRowController.moveSelection(.next, pageStep: 3)
    singleRowController.moveSelection(.pageDown, pageStep: 3)
    singleRowController.moveSelection(.last, pageStep: 3)
    XCTAssertEqual(singleRowController.selectedIndex, 0)
  }

  func testActionListSelectionNavigationWrapsPagesAndSelectsBoundaries() {
    let controller = Self.controller(rows: [Self.snippetLikeRow()])
    controller.open(context: ActionContextSnapshot())
    controller.openActionList()

    controller.moveActionListSelection(.previous, pageStep: 2)
    XCTAssertEqual(controller.actionListSelectedIndex, 2)

    controller.moveActionListSelection(.next, pageStep: 2)
    XCTAssertEqual(controller.actionListSelectedIndex, 0)

    controller.moveActionListSelection(.pageDown, pageStep: 1)
    XCTAssertEqual(controller.actionListSelectedIndex, 1)
    controller.moveActionListSelection(.pageDown, pageStep: 1)
    XCTAssertEqual(controller.actionListSelectedIndex, 2)

    controller.moveActionListSelection(.pageUp, pageStep: 1)
    XCTAssertEqual(controller.actionListSelectedIndex, 1)
    controller.moveActionListSelection(.pageUp, pageStep: 1)
    XCTAssertEqual(controller.actionListSelectedIndex, 0)

    controller.moveActionListSelection(.last, pageStep: 2)
    XCTAssertEqual(controller.actionListSelectedIndex, 2)
    controller.moveActionListSelection(.first, pageStep: 2)
    XCTAssertEqual(controller.actionListSelectedIndex, 0)
  }

  func testActionListSelectionNavigationKeepsEmptyAndSingleRowListsAtZero() {
    let emptyController = Self.controller(rows: [Self.snippetLikeRow()])
    emptyController.open(context: ActionContextSnapshot())
    emptyController.openActionList()
    emptyController.updateActionListQuery("missing")
    emptyController.moveActionListSelection(.previous, pageStep: 2)
    emptyController.moveActionListSelection(.last, pageStep: 2)
    XCTAssertEqual(emptyController.actionListSelectedIndex, 0)

    let singleRowController = Self.controller(rows: [Self.snippetLikeRow()])
    singleRowController.open(context: ActionContextSnapshot())
    singleRowController.openActionList()
    singleRowController.updateActionListQuery("edit")
    singleRowController.moveActionListSelection(.previous, pageStep: 2)
    singleRowController.moveActionListSelection(.next, pageStep: 2)
    singleRowController.moveActionListSelection(.pageDown, pageStep: 2)
    singleRowController.moveActionListSelection(.last, pageStep: 2)
    XCTAssertEqual(singleRowController.actionListSelectedIndex, 0)
  }

  func testMainIntentNavigationIsFrozenWhileActionListIsOpen() {
    let controller = Self.controller(rows: [Self.snippetLikeRow(), Self.row()])
    controller.open(context: ActionContextSnapshot())
    controller.openActionList()

    controller.moveSelection(.last, pageStep: 2)

    XCTAssertEqual(controller.selectedIndex, 0)
    XCTAssertTrue(controller.isActionListOpen)
  }

  func testMainSelectionMotionAnimatesOnlyAdjacentNonWrappingMovement() {
    let controller = Self.controller(
      rows: (0..<12).map {
        Self.row(actionID: ActionID("test.action.\($0)"))
      })
    controller.open(context: ActionContextSnapshot())

    controller.moveSelection(.next, pageStep: 9)
    let adjacent = controller.renderModel.selectionScrollMotion
    XCTAssertTrue(adjacent.isAnimated)

    controller.moveSelection(.last, pageStep: 9)
    let last = controller.renderModel.selectionScrollMotion
    XCTAssertFalse(last.isAnimated)
    XCTAssertGreaterThan(last.sequence, adjacent.sequence)

    controller.moveSelection(.next, pageStep: 9)
    let wrapped = controller.renderModel.selectionScrollMotion
    XCTAssertFalse(wrapped.isAnimated)
    XCTAssertGreaterThan(wrapped.sequence, last.sequence)
  }

  func testActionListSelectionMotionAnimatesOnlyAdjacentNonWrappingMovement() throws {
    let controller = Self.controller(rows: [Self.snippetLikeRow()])
    controller.open(context: ActionContextSnapshot())
    controller.openActionList()

    controller.moveActionListSelection(.next, pageStep: 2)
    let adjacent = try XCTUnwrap(controller.actionListRenderModel?.selectionScrollMotion)
    XCTAssertTrue(adjacent.isAnimated)

    controller.moveActionListSelection(.last, pageStep: 2)
    let last = try XCTUnwrap(controller.actionListRenderModel?.selectionScrollMotion)
    XCTAssertFalse(last.isAnimated)
    XCTAssertGreaterThan(last.sequence, adjacent.sequence)

    controller.moveActionListSelection(.next, pageStep: 2)
    let wrapped = try XCTUnwrap(controller.actionListRenderModel?.selectionScrollMotion)
    XCTAssertFalse(wrapped.isAnimated)
    XCTAssertGreaterThan(wrapped.sequence, last.sequence)
  }

  func testRunSelectedDispatchesWithCapturedContextAndRecordsSuccess() {
    var dispatchedContext: ActionContextSnapshot?
    var restoredContexts: [ActionContextSnapshot] = []
    var recorded: [ActionID] = []
    let row = Self.row()
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [row])] },
      dispatch: { _, context in
        dispatchedContext = context
        return .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
      },
      restoreFocus: { restoredContexts.append($0) },
      recordUsage: { recorded.append($0) }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.runSelected()

    XCTAssertFalse(controller.isOpen)
    XCTAssertEqual(dispatchedContext?.focusedWindowID, "window-1")
    XCTAssertEqual(recorded, ["diagnostics.copy_action_context"])
    XCTAssertEqual(restoredContexts.map(\.focusedWindowID), ["window-1"])
  }

  func testRunSelectedClosesBeforeDispatchingSuccess() {
    var controller: CommandPaletteController!
    controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [Self.row()])] },
      dispatch: { _, _ in
        XCTAssertFalse(controller.isOpen)
        return .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
      },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
    controller.runSelected()

    XCTAssertFalse(controller.isOpen)
  }

  func testSuccessfulDispatchThatFocusesPaneDoesNotRestoreCapturedComposerFocus() {
    let window = TrackingCommandPaletteWindow()
    let contentView = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 120))
    let composer = CommandPaletteComposerOwnedTextView(
      frame: NSRect(x: 0, y: 0, width: 120, height: 40)
    )
    let targetResponder = CommandPaletteFocusableView(
      frame: NSRect(x: 140, y: 0, width: 120, height: 40)
    )
    contentView.addSubview(composer)
    contentView.addSubview(targetResponder)
    window.contentView = contentView
    XCTAssertTrue(window.makeFirstResponder(composer))
    let targetPane = PaneActionContext(
      id: "pane-2",
      index: 1,
      kind: .terminal,
      title: "Terminal 2"
    )
    let context = ActionContextSnapshot(
      focusedWindowID: "window-1",
      selectedPane: targetPane,
      deliveryTargetPane: targetPane,
      lastTerminalLikePane: TerminalLikeActionContext(id: targetPane.id)
    )
    var controller: CommandPaletteController!
    var coordinator: FocusTransitionCoordinator!
    coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { paneID, _ in
        guard paneID == targetPane.id else {
          XCTFail("Stale focus restore should not refocus the captured pane.")
          return .failed(
            ActionDispatchFailure(
              message: "Unexpected pane focus.",
              diagnostic: ActionDispatchDiagnostic(
                actionID: "pane.focus",
                domain: .system,
                severity: .error,
                recovery: .needsUserAction,
                message: "Unexpected pane focus.",
                diagnosticCode: "unexpected_pane_focus"
              )
            ))
        }
        XCTAssertTrue(window.makeFirstResponder(targetResponder))
        return .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      }
    )
    controller = CommandPaletteController(
      searchRows: { _ in
        [RootSearchSection(title: "Results", rows: [Self.row(actionID: "composer.send")])]
      },
      dispatch: { _, context in
        coordinator.focusPane(targetPane.id, context: context, reason: .paneFocusAction)
      },
      focusCoordinator: coordinator,
      currentFocusWindow: { window },
      recordUsage: { _ in }
    )

    controller.open(context: context)
    controller.runSelected()

    XCTAssertFalse(controller.isOpen)
    XCTAssertTrue(window.firstResponder === targetResponder)
  }

  func testUnavailableSelectedActionDoesNotRestoreFocusWhilePaletteReopens() {
    var restoredContexts: [ActionContextSnapshot] = []
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [Self.row()])] },
      dispatch: { _, _ in
        .unavailable(
          ActionUnavailable(
            reason: "Action context copying is not available yet.",
            diagnosticCode: "missing_action_context_copy"
          ))
      },
      restoreFocus: { restoredContexts.append($0) },
      recordUsage: { _ in XCTFail("Unavailable action should not record usage.") }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.runSelected()

    XCTAssertTrue(controller.isOpen)
    XCTAssertEqual(controller.feedback, "Action context copying is not available yet.")
    XCTAssertTrue(restoredContexts.isEmpty)
  }

  func testFailedSelectedActionDoesNotRestoreFocusWhilePaletteReopens() {
    var restoredContexts: [ActionContextSnapshot] = []
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [Self.row()])] },
      dispatch: { _, _ in
        .failed(
          ActionDispatchFailure(
            message: "Copy failed.",
            diagnostic: ActionDispatchDiagnostic(
              actionID: "diagnostics.copy_action_context",
              domain: .system,
              severity: .error,
              recovery: .retryable,
              message: "Copy failed.",
              diagnosticCode: "copy_failed"
            )
          ))
      },
      restoreFocus: { restoredContexts.append($0) },
      recordUsage: { _ in XCTFail("Failed action should not record usage.") }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.runSelected()

    XCTAssertTrue(controller.isOpen)
    XCTAssertEqual(controller.feedback, "Copy failed.")
    XCTAssertTrue(restoredContexts.isEmpty)
  }

  func testCommandKDoesNotDispatchSelectedRow() {
    var dispatchCount = 0
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [Self.snippetLikeRow()])] },
      dispatch: { _, _ in
        dispatchCount += 1
        return .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
      },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
    controller.openActionList()

    XCTAssertEqual(dispatchCount, 0)
    XCTAssertTrue(controller.isActionListOpen)
    XCTAssertEqual(controller.actionListActions.map(\.title), ["Paste", "Copy", "Edit"])
    XCTAssertNil(controller.feedback)
  }

  func testCommandKDoesNotOpenActionListWhenRowHasNoExecutableSecondaryActions() {
    var dispatchCount = 0
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [Self.row()])] },
      dispatch: { _, _ in
        dispatchCount += 1
        return .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
      },
      recordUsage: { _ in XCTFail("Opening an unavailable action list should not record usage.") }
    )

    controller.open(context: ActionContextSnapshot())
    controller.openActionList()

    XCTAssertEqual(dispatchCount, 0)
    XCTAssertFalse(controller.isActionListOpen)
    XCTAssertNil(controller.actionListRow)
    XCTAssertTrue(controller.actionListActions.isEmpty)
    XCTAssertEqual(controller.feedback, "Actions are not available yet.")
  }

  func testCommandKKeepsUnavailableFeedbackForRowWithOnlyDisabledPlaceholder() {
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [Self.placeholderOnlyRow()])] },
      dispatch: { _, _ in
        XCTFail("Opening the action list should not dispatch.")
        return .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
      },
      recordUsage: { _ in XCTFail("Opening the action list should not record usage.") }
    )

    controller.open(context: ActionContextSnapshot())
    controller.openActionList()

    XCTAssertFalse(controller.isActionListOpen)
    XCTAssertNil(controller.actionListRow)
    XCTAssertTrue(controller.actionListActions.isEmpty)
    XCTAssertEqual(controller.feedback, "Actions are not available yet.")
  }

  func testCommandKDerivesSnippetActionsInExecutableOrder() {
    let row = Self.snippetLikeRow()
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [row])] },
      dispatch: { _, _ in
        XCTFail("Opening the action list should not dispatch.")
        return .succeeded(ActionDispatchReceipt(actionID: "snippet.paste"))
      },
      recordUsage: { _ in XCTFail("Opening the action list should not record usage.") }
    )

    controller.open(context: ActionContextSnapshot())
    controller.openActionList()

    XCTAssertTrue(controller.isActionListOpen)
    XCTAssertEqual(controller.actionListActions.map(\.title), ["Paste", "Copy", "Edit"])
    XCTAssertEqual(
      controller.actionListActions.compactMap(\.actionID),
      ["snippet.paste", "snippet.copy", "snippet.edit"]
    )
    XCTAssertEqual(controller.actionListQuery, "")
    XCTAssertEqual(controller.actionListSelectedIndex, 0)
    XCTAssertNil(controller.feedback)
  }

  func testCommandKCapturesSelectedRowWithoutMutatingMainQueryOrResults() {
    let first = Self.row(actionID: "diagnostics.copy_action_context")
    let second = Self.snippetLikeRow()
    let controller = CommandPaletteController(
      searchRows: { query in
        [
          RootSearchSection(
            title: "Results",
            rows: query.rawValue == "snippet" ? [first, second] : []
          )
        ]
      },
      dispatch: { _, _ in
        XCTFail("Opening the action list should not dispatch.")
        return .succeeded(ActionDispatchReceipt(actionID: "snippet.paste"))
      },
      recordUsage: { _ in XCTFail("Opening the action list should not record usage.") }
    )

    controller.open(context: ActionContextSnapshot())
    controller.updateQuery("snippet")
    controller.moveSelection(1)

    controller.openActionList()

    XCTAssertTrue(controller.isActionListOpen)
    XCTAssertEqual(controller.actionListRow?.id, second.id)
    XCTAssertEqual(controller.query, "snippet")
    XCTAssertEqual(controller.selectedIndex, 1)
    XCTAssertEqual(controller.results.sections.first?.rows.map(\.id), [first.id, second.id])
  }

  func testCommandKAgainPreservesOpenActionListState() {
    let row = Self.snippetLikeRow()
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [row])] },
      dispatch: { _, _ in
        XCTFail("Opening the action list should not dispatch.")
        return .succeeded(ActionDispatchReceipt(actionID: "snippet.paste"))
      },
      recordUsage: { _ in XCTFail("Opening the action list should not record usage.") }
    )

    controller.open(context: ActionContextSnapshot())
    controller.openActionList()
    controller.updateActionListQuery("p")
    controller.selectActionListRow(1)

    controller.openActionList()

    XCTAssertTrue(controller.isActionListOpen)
    XCTAssertEqual(controller.actionListRow?.id, row.id)
    XCTAssertEqual(controller.actionListActions.map(\.title), ["Paste", "Copy", "Edit"])
    XCTAssertEqual(controller.actionListQuery, "p")
    XCTAssertEqual(controller.actionListSelectedIndex, 1)
    XCTAssertEqual(controller.actionListRenderModel?.capturedRowID, row.id)
    XCTAssertEqual(controller.actionListRenderModel?.rows.map(\.title), ["Paste", "Copy"])
    XCTAssertEqual(controller.actionListRenderModel?.rows.map(\.isSelected), [false, true])
  }

  func testOpenAgainPreservesOpenActionListState() {
    let row = Self.snippetLikeRow()
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [row])] },
      dispatch: { _, _ in
        XCTFail("Opening the action list should not dispatch.")
        return .succeeded(ActionDispatchReceipt(actionID: "snippet.paste"))
      },
      recordUsage: { _ in XCTFail("Opening the action list should not record usage.") }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.openActionList()
    controller.updateActionListQuery("p")
    controller.selectActionListRow(1)

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-2"))

    XCTAssertTrue(controller.isOpen)
    XCTAssertEqual(controller.openedContext?.focusedWindowID, "window-1")
    XCTAssertTrue(controller.isActionListOpen)
    XCTAssertEqual(controller.actionListRow?.id, row.id)
    XCTAssertEqual(controller.actionListActions.map(\.title), ["Paste", "Copy", "Edit"])
    XCTAssertEqual(controller.actionListQuery, "p")
    XCTAssertEqual(controller.actionListSelectedIndex, 1)
    XCTAssertEqual(controller.actionListRenderModel?.capturedRowID, row.id)
    XCTAssertEqual(controller.actionListRenderModel?.rows.map(\.title), ["Paste", "Copy"])
    XCTAssertEqual(controller.actionListRenderModel?.rows.map(\.isSelected), [false, true])
  }

  func testCommandKClearsStaleActionListStateWhenNoRowIsSelected() {
    let row = Self.snippetLikeRow()
    let controller = CommandPaletteController(
      searchRows: { query in
        [RootSearchSection(title: "Results", rows: query.rawValue == "snippet" ? [row] : [])]
      },
      dispatch: { _, _ in
        XCTFail("Opening the action list should not dispatch.")
        return .succeeded(ActionDispatchReceipt(actionID: "snippet.paste"))
      },
      recordUsage: { _ in XCTFail("Opening the action list should not record usage.") }
    )

    controller.open(context: ActionContextSnapshot())
    controller.updateQuery("snippet")
    controller.openActionList()
    controller.query = "missing"
    controller.refreshResultsIfOpen()

    controller.openActionList()

    XCTAssertFalse(controller.isActionListOpen)
    XCTAssertNil(controller.actionListRow)
    XCTAssertTrue(controller.actionListActions.isEmpty)
    XCTAssertTrue(controller.actionListQuery.isEmpty)
    XCTAssertEqual(controller.actionListSelectedIndex, 0)
    XCTAssertEqual(controller.feedback, "Actions are not available yet.")
  }

  func testOpenAgainResetsMainStateWhenActionListIsClosed() {
    let row = Self.snippetLikeRow()
    let controller = CommandPaletteController(
      searchRows: { query in
        [RootSearchSection(title: "Results", rows: query.rawValue == "snippet" ? [row] : [])]
      },
      dispatch: { _, _ in
        XCTFail("Opening the action list should not dispatch.")
        return .succeeded(ActionDispatchReceipt(actionID: "snippet.paste"))
      },
      recordUsage: { _ in XCTFail("Opening the action list should not record usage.") }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.updateQuery("snippet")

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-2"))

    XCTAssertTrue(controller.isOpen)
    XCTAssertEqual(controller.openedContext?.focusedWindowID, "window-2")
    XCTAssertEqual(controller.query, "")
    XCTAssertEqual(controller.selectedIndex, 0)
    XCTAssertTrue(controller.results.sections.first?.rows.isEmpty ?? true)
    XCTAssertFalse(controller.isActionListOpen)
    XCTAssertNil(controller.actionListRow)
    XCTAssertTrue(controller.actionListActions.isEmpty)
    XCTAssertTrue(controller.actionListQuery.isEmpty)
    XCTAssertEqual(controller.actionListSelectedIndex, 0)
    XCTAssertNil(controller.feedback)
  }

  func testRefreshResultsIfOpenClearsActionListStateAndRefreshesParentResults() {
    let first = Self.snippetLikeRow()
    let second = Self.row(actionID: "diagnostics.copy_action_context")
    let controller = CommandPaletteController(
      searchRows: { query in
        [
          RootSearchSection(
            title: "Results",
            rows: query.rawValue == "updated" ? [second] : [first]
          )
        ]
      },
      dispatch: { _, _ in
        XCTFail("Opening the action list should not dispatch.")
        return .succeeded(ActionDispatchReceipt(actionID: "snippet.paste"))
      },
      recordUsage: { _ in XCTFail("Opening the action list should not record usage.") }
    )

    controller.open(context: ActionContextSnapshot())
    controller.openActionList()
    controller.query = "updated"

    controller.refreshResultsIfOpen()

    XCTAssertFalse(controller.isActionListOpen)
    XCTAssertNil(controller.actionListRow)
    XCTAssertTrue(controller.actionListActions.isEmpty)
    XCTAssertTrue(controller.actionListQuery.isEmpty)
    XCTAssertEqual(controller.actionListSelectedIndex, 0)
    XCTAssertEqual(controller.results.sections.first?.rows.map(\.id), [second.id])
  }

  func testRefreshResultsIfOpenCanReplaceCapturedContextBeforeSearching() {
    var controller: CommandPaletteController!
    let controllerContext = ActionContextSnapshot(focusedWindowID: "window-2")
    let controllerRow = Self.row(actionID: "diagnostics.copy_action_context")
    controller = CommandPaletteController(
      searchRows: { _ in
        guard controller.openedContext?.focusedWindowID == controllerContext.focusedWindowID else {
          return []
        }
        return [RootSearchSection(title: "Results", rows: [controllerRow])]
      },
      dispatch: { _, _ in
        XCTFail("Refreshing results should not dispatch.")
        return .succeeded(ActionDispatchReceipt(actionID: "diagnostics.copy_action_context"))
      },
      recordUsage: { _ in XCTFail("Refreshing results should not record usage.") }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))

    controller.refreshResultsIfOpen(replacingContext: controllerContext)

    XCTAssertEqual(controller.openedContext?.focusedWindowID, "window-2")
    XCTAssertEqual(controller.results.sections.first?.rows.map(\.id), [controllerRow.id])
  }

  func testMoveSelectionDoesNotChangeMainSelectionWhileActionListIsOpen() {
    let first = Self.snippetLikeRow()
    let second = Self.row(actionID: "diagnostics.copy_action_context")
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [first, second])] },
      dispatch: { _, _ in
        XCTFail("Opening the action list should not dispatch.")
        return .succeeded(ActionDispatchReceipt(actionID: "snippet.paste"))
      },
      recordUsage: { _ in XCTFail("Opening the action list should not record usage.") }
    )

    controller.open(context: ActionContextSnapshot())
    controller.openActionList()

    controller.moveSelection(1)

    XCTAssertEqual(controller.selectedRow?.id, first.id)
    XCTAssertTrue(controller.isActionListOpen)
    XCTAssertEqual(controller.actionListRow?.id, first.id)
    XCTAssertEqual(controller.actionListActions.map(\.title), ["Paste", "Copy", "Edit"])
    XCTAssertTrue(controller.actionListQuery.isEmpty)
    XCTAssertEqual(controller.actionListSelectedIndex, 0)
  }

  func testRunSelectedDoesNotDispatchParentActionWhileActionListIsOpen() {
    var dispatchCount = 0
    let row = Self.snippetLikeRow()
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [row])] },
      dispatch: { _, _ in
        dispatchCount += 1
        return .succeeded(ActionDispatchReceipt(actionID: "snippet.paste"))
      },
      recordUsage: { _ in XCTFail("Parent submit should not record usage.") }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.openActionList()

    controller.runSelected()

    XCTAssertEqual(dispatchCount, 0)
    XCTAssertTrue(controller.isOpen)
    XCTAssertTrue(controller.isActionListOpen)
    XCTAssertEqual(controller.openedContext?.focusedWindowID, "window-1")
    XCTAssertEqual(controller.selectedRow?.id, row.id)
    XCTAssertEqual(controller.actionListRow?.id, row.id)
    XCTAssertEqual(controller.actionListActions.map(\.title), ["Paste", "Copy", "Edit"])
    XCTAssertEqual(controller.actionListSelectedIndex, 0)
  }

  func testDismissingActionListRequestsParentSearchRefocus() {
    let row = Self.snippetLikeRow()
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [row])] },
      dispatch: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "snippet.paste")) },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
    controller.openActionList()
    let initialToken = controller.parentSearchFocusRequestToken

    controller.dismissActionListFromOverlay()

    XCTAssertTrue(controller.isOpen)
    XCTAssertFalse(controller.isActionListOpen)
    XCTAssertEqual(controller.parentSearchFocusRequestToken, initialToken + 1)
  }

  func testOpeningPaletteRequestsParentSearchFocusEveryTime() {
    let controller = CommandPaletteController(
      searchRows: { _ in [] },
      dispatch: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "noop")) },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
    let firstOpenToken = controller.parentSearchFocusRequestToken
    controller.close()
    controller.open(context: ActionContextSnapshot())

    XCTAssertEqual(firstOpenToken, 1)
    XCTAssertEqual(controller.parentSearchFocusRequestToken, firstOpenToken + 1)
  }

  func testClosingWholePaletteDoesNotRequestParentSearchRefocus() {
    let row = Self.snippetLikeRow()
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [row])] },
      dispatch: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "snippet.paste")) },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
    controller.openActionList()
    let initialToken = controller.parentSearchFocusRequestToken

    controller.close()

    XCTAssertFalse(controller.isOpen)
    XCTAssertFalse(controller.isActionListOpen)
    XCTAssertEqual(controller.parentSearchFocusRequestToken, initialToken)
  }

  func testCloseActionListClearsOnlyChildState() {
    let row = Self.snippetLikeRow()
    let controller = CommandPaletteController(
      searchRows: { query in
        [RootSearchSection(title: "Results", rows: query.rawValue == "snip" ? [row] : [])]
      },
      dispatch: { _, _ in
        XCTFail("Opening the action list should not dispatch.")
        return .succeeded(ActionDispatchReceipt(actionID: "snippet.paste"))
      },
      recordUsage: { _ in XCTFail("Opening the action list should not record usage.") }
    )

    controller.open(context: ActionContextSnapshot())
    controller.updateQuery("snip")
    controller.openActionList()

    controller.closeActionList()

    XCTAssertFalse(controller.isActionListOpen)
    XCTAssertNil(controller.actionListRow)
    XCTAssertTrue(controller.actionListQuery.isEmpty)
    XCTAssertEqual(controller.actionListSelectedIndex, 0)
    XCTAssertTrue(controller.actionListActions.isEmpty)
    XCTAssertEqual(controller.query, "snip")
    XCTAssertEqual(controller.results.sections.first?.rows.map(\.id), [row.id])
    XCTAssertTrue(controller.isOpen)
  }

  func testRunActionListSelectedDispatchesChildActionPayloadAndOpenedContext() {
    var dispatchedRequest: ActionRequest?
    var dispatchedContext: ActionContextSnapshot?
    let row = Self.childActionOnlyRow(actionID: "snippet.copy", title: "Copy")
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [row])] },
      dispatch: { request, context in
        dispatchedRequest = request
        dispatchedContext = context
        return .succeeded(ActionDispatchReceipt(actionID: "snippet.copy"))
      },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.openActionList()
    controller.runActionListSelected()

    XCTAssertEqual(dispatchedRequest?.id, "snippet.copy")
    XCTAssertEqual(dispatchedRequest?.payload, ["snippet_id": .string("snippet-1")])
    XCTAssertEqual(dispatchedContext?.focusedWindowID, "window-1")
  }

  func testRunActionListSelectedRecordsReceiptActionIDAndRestoresFocusOnSuccess() {
    var recorded: [ActionID] = []
    var restoredContexts: [ActionContextSnapshot] = []
    let row = Self.childActionOnlyRow(actionID: "snippet.edit", title: "Edit")
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [row])] },
      dispatch: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "snippet.edit.canonical")) },
      restoreFocus: { restoredContexts.append($0) },
      recordUsage: { recorded.append($0) }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.openActionList()
    controller.runActionListSelected()

    XCTAssertFalse(controller.isOpen)
    XCTAssertFalse(controller.isActionListOpen)
    XCTAssertEqual(recorded, ["snippet.edit.canonical"])
    XCTAssertEqual(restoredContexts.map(\.focusedWindowID), ["window-1"])
  }

  func testUnavailableActionListSelectionReopensPaletteWithFeedback() {
    let row = Self.childActionOnlyRow(actionID: "snippet.copy", title: "Copy")
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [row])] },
      dispatch: { _, _ in
        .unavailable(
          ActionUnavailable(
            reason: "Snippet copy is unavailable.",
            diagnosticCode: "snippet_copy_unavailable"
          ))
      },
      recordUsage: { _ in XCTFail("Unavailable child action should not record usage.") }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.openActionList()
    controller.runActionListSelected()

    XCTAssertTrue(controller.isOpen)
    XCTAssertFalse(controller.isActionListOpen)
    XCTAssertEqual(controller.feedback, "Snippet copy is unavailable.")
    XCTAssertEqual(controller.openedContext?.focusedWindowID, "window-1")
  }

  func testFailedActionListSelectionReopensPaletteWithFeedback() {
    let row = Self.childActionOnlyRow(actionID: "snippet.edit", title: "Edit")
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [row])] },
      dispatch: { _, _ in
        .failed(
          ActionDispatchFailure(
            message: "Edit failed.",
            diagnostic: ActionDispatchDiagnostic(
              actionID: "snippet.edit",
              domain: .system,
              severity: .error,
              recovery: .retryable,
              message: "Edit failed.",
              diagnosticCode: "snippet_edit_failed"
            )
          ))
      },
      recordUsage: { _ in XCTFail("Failed child action should not record usage.") }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.openActionList()
    controller.runActionListSelected()

    XCTAssertTrue(controller.isOpen)
    XCTAssertFalse(controller.isActionListOpen)
    XCTAssertEqual(controller.feedback, "Edit failed.")
    XCTAssertEqual(controller.openedContext?.focusedWindowID, "window-1")
  }

  func testConfirmationRequiredCanRetryActionListSelection() {
    var confirmations: [ActionDispatchConfirmation] = []
    var recorded: [ActionID] = []
    let row = Self.childActionOnlyRow(actionID: "pane.close", title: "Close Pane")
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [row])] },
      dispatchWithConfirmation: { request, _, confirmation in
        XCTAssertEqual(request.id, "pane.close")
        confirmations.append(confirmation)
        switch confirmation {
        case .none:
          return .requiresConfirmation(
            ActionConfirmationPrompt(
              id: "close-pane-1",
              title: "Close Terminal?",
              message: "This terminal is still running.",
              destructive: true
            ))
        case .confirmed("close-pane-1"):
          return .succeeded(ActionDispatchReceipt(actionID: "pane.close"))
        case .confirmed:
          return .failed(
            ActionDispatchFailure(
              message: "Wrong confirmation.",
              diagnostic: ActionDispatchDiagnostic(
                actionID: "pane.close",
                domain: .system,
                severity: .error,
                recovery: .retryable,
                message: "Wrong confirmation.",
                diagnosticCode: "wrong_confirmation"
              )
            ))
        }
      },
      confirmAction: { prompt, request, context in
        XCTAssertEqual(prompt.id, "close-pane-1")
        XCTAssertEqual(request.payload, ["snippet_id": .string("snippet-1")])
        XCTAssertEqual(context.focusedWindowID, "window-1")
        return true
      },
      recordUsage: { recorded.append($0) }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.openActionList()
    controller.runActionListSelected()

    XCTAssertFalse(controller.isOpen)
    XCTAssertFalse(controller.isActionListOpen)
    XCTAssertEqual(confirmations, [.none, .confirmed("close-pane-1")])
    XCTAssertEqual(recorded, ["pane.close"])
  }

  func testDismissedClosePaneConfirmationLeavesPaletteClosed() {
    var confirmations: [ActionDispatchConfirmation] = []
    let controller = CommandPaletteController(
      searchRows: { _ in
        [RootSearchSection(title: "Results", rows: [Self.row(actionID: "pane.close")])]
      },
      dispatchWithConfirmation: { _, _, confirmation in
        confirmations.append(confirmation)
        return .requiresConfirmation(
          ActionConfirmationPrompt(
            id: "close-pane-1",
            title: "Close Terminal?",
            message: "This terminal is still running.",
            destructive: true
          ))
      },
      confirmAction: { prompt, _, _ in
        XCTAssertEqual(prompt.id, "close-pane-1")
        return false
      },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.updateQuery("close")
    controller.runSelected()

    XCTAssertFalse(controller.isOpen)
    XCTAssertNil(controller.feedback)
    XCTAssertEqual(confirmations, [.none])
  }

  func testConfirmationRequiredCanRetrySelectedAction() {
    var confirmations: [ActionDispatchConfirmation] = []
    var restoredContexts: [ActionContextSnapshot] = []
    var recorded: [ActionID] = []
    let row = Self.row(actionID: "pane.close")
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [row])] },
      dispatchWithConfirmation: { _, _, confirmation in
        confirmations.append(confirmation)
        switch confirmation {
        case .none:
          return .requiresConfirmation(
            ActionConfirmationPrompt(
              id: "close-pane-1",
              title: "Close Terminal?",
              message: "This terminal is still running.",
              destructive: true
            ))
        case .confirmed("close-pane-1"):
          return .succeeded(ActionDispatchReceipt(actionID: "pane.close"))
        case .confirmed:
          return .failed(
            ActionDispatchFailure(
              message: "Wrong confirmation.",
              diagnostic: ActionDispatchDiagnostic(
                actionID: "pane.close",
                domain: .system,
                severity: .error,
                recovery: .retryable,
                message: "Wrong confirmation.",
                diagnosticCode: "wrong_confirmation"
              )
            ))
        }
      },
      confirmAction: { prompt, _, _ in
        XCTAssertEqual(prompt.id, "close-pane-1")
        return true
      },
      restoreFocus: { restoredContexts.append($0) },
      recordUsage: { recorded.append($0) }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.runSelected()

    XCTAssertFalse(controller.isOpen)
    XCTAssertEqual(confirmations, [.none, .confirmed("close-pane-1")])
    XCTAssertEqual(recorded, ["pane.close"])
    XCTAssertEqual(restoredContexts.map(\.focusedWindowID), ["window-1"])
  }

  func testAcceptedClosePaneConfirmationLeavesPaletteClosedWhenRetryIsUnavailable() {
    var confirmations: [ActionDispatchConfirmation] = []
    let row = Self.row(actionID: "pane.close")
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [row])] },
      dispatchWithConfirmation: { _, _, confirmation in
        confirmations.append(confirmation)
        switch confirmation {
        case .none:
          return .requiresConfirmation(
            ActionConfirmationPrompt(
              id: "close-pane-1",
              title: "Close Terminal?",
              message: "This terminal is still running.",
              destructive: true
            ))
        case .confirmed:
          return .unavailable(
            ActionUnavailable(
              reason: "Cannot close the last pane.",
              diagnosticCode: "last_pane_rejected"
            ))
        }
      },
      confirmAction: { prompt, _, _ in
        XCTAssertEqual(prompt.id, "close-pane-1")
        return true
      },
      recordUsage: { _ in XCTFail("Unavailable retry should not record usage.") }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.runSelected()

    XCTAssertFalse(controller.isOpen)
    XCTAssertNil(controller.feedback)
    XCTAssertEqual(confirmations, [.none, .confirmed("close-pane-1")])
  }

  private static func row() -> RootSearchRow {
    RootSearchRowFixture.action()
  }

  private static func controller(rows: [RootSearchRow]) -> CommandPaletteController {
    CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: rows)] },
      dispatch: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "test.run")) },
      recordUsage: { _ in }
    )
  }

  private static func row(actionID: ActionID) -> RootSearchRow {
    RootSearchRowFixture.action(actionID: actionID)
  }

  private static func placeholderOnlyRow() -> RootSearchRow {
    RootSearchRow(
      id: "action:placeholder",
      kind: .action,
      title: "Placeholder",
      subtitle: nil,
      category: "System",
      typeLabel: RootSearchResultKind.action.typeLabel,
      actionID: nil,
      context: .workspace,
      shortcutLabel: nil,
      primaryAction: RootSearchAction(title: "Open Command", actionID: nil, enabled: false),
      secondaryActions: [
        RootSearchAction(title: "Actions", actionID: nil, enabled: false)
      ]
    )
  }

  private static func snippetLikeRow() -> RootSearchRow {
    let payload: [String: ActionPayload] = ["snippet_id": .string("snippet-1")]
    return RootSearchRow(
      id: "snippet:snippet-1",
      kind: .snippet,
      title: "Deploy Notes",
      subtitle: "pnpm deploy",
      category: "Snippets",
      typeLabel: RootSearchResultKind.snippet.typeLabel,
      actionID: nil,
      context: .workspace,
      shortcutLabel: nil,
      primaryAction: RootSearchAction(
        title: "Paste",
        actionID: "snippet.paste",
        payload: payload,
        enabled: true
      ),
      secondaryActions: [
        RootSearchAction(
          title: "Copy",
          actionID: "snippet.copy",
          payload: payload,
          enabled: true
        ),
        RootSearchAction(
          title: "Delete",
          actionID: "snippet.delete",
          payload: payload,
          enabled: false
        ),
        RootSearchAction(
          title: "Actions",
          actionID: nil,
          payload: payload,
          enabled: true
        ),
        RootSearchAction(
          title: "Edit",
          actionID: "snippet.edit",
          payload: payload,
          enabled: true
        ),
      ]
    )
  }

  private static func childActionOnlyRow(actionID: ActionID, title: String) -> RootSearchRow {
    let payload: [String: ActionPayload] = ["snippet_id": .string("snippet-1")]
    return RootSearchRow(
      id: "snippet:child-only-\(actionID.rawValue)",
      kind: .snippet,
      title: "Deploy Notes",
      subtitle: "pnpm deploy",
      category: "Snippets",
      typeLabel: RootSearchResultKind.snippet.typeLabel,
      actionID: nil,
      context: .workspace,
      shortcutLabel: nil,
      primaryAction: RootSearchAction(title: "Paste", actionID: nil, enabled: false),
      secondaryActions: [
        RootSearchAction(
          title: title,
          actionID: actionID,
          payload: payload,
          enabled: true
        )
      ]
    )
  }
}

private final class CommandPaletteTraceLineSink: @unchecked Sendable {
  private(set) var lines: [String] = []

  func enqueue(_ line: String) {
    lines.append(line)
  }
}

private final class TrackingCommandPaletteWindow: NSWindow {}

private final class CommandPaletteComposerOwnedTextView: NSTextView,
  ComposerOwnedTextInputResponder
{}

private final class CommandPaletteFocusableView: NSView {
  override var acceptsFirstResponder: Bool {
    true
  }
}
