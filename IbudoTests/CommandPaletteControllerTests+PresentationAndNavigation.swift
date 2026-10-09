import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import XCTest

@testable import IbudoAppShell

extension CommandPaletteControllerTests {
  func testAsyncConfirmationRetryDoesNotFallBackToSynchronousDispatch() async {
    var asyncDispatchCount = 0
    var synchronousConfirmations: [ActionDispatchConfirmation] = []
    let controller = CommandPaletteController(
      searchRows: { _ in
        [RootSearchSection(title: "Branches", rows: [Self.row(actionID: "git.delete_branch")])]
      },
      dispatchWithConfirmation: { _, _, confirmation in
        synchronousConfirmations.append(confirmation)
        return .unavailable(
          ActionUnavailable(
            reason: "The action has no synchronous handler.",
            diagnosticCode: "missing_handler"
          ))
      },
      needsDispatchContextPreflight: { _, _ in true },
      dispatchAfterPreflightWithConfirmation: { _, _, confirmation in
        asyncDispatchCount += 1
        if case .confirmed("delete-branch-1") = confirmation {
          return .succeeded(ActionDispatchReceipt(actionID: "git.delete_branch"))
        }
        return .requiresConfirmation(
          ActionConfirmationPrompt(
            id: "delete-branch-1",
            title: "Delete topic?",
            message: "Delete branch topic?",
            destructive: true
          ))
      },
      confirmAction: { _, _, _ in true },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.runSelected()
    await controller.waitForPendingDispatchForTesting()

    XCTAssertEqual(asyncDispatchCount, 2)
    XCTAssertTrue(synchronousConfirmations.isEmpty)
  }

  func testDismissedAsyncConfirmationRevokesDynamicAuthority() async {
    var cancelledPromptIDs: [ActionConfirmationID] = []
    var asyncConfirmations: [ActionDispatchConfirmation] = []
    let controller = CommandPaletteController(
      searchRows: { _ in
        [RootSearchSection(title: "Branches", rows: [Self.row(actionID: "git.delete_branch")])]
      },
      dispatchWithConfirmation: { _, _, _ in
        XCTFail("Async action must not fall back to synchronous dispatch.")
        return .unavailable(ActionUnavailable(reason: "Unexpected.", diagnosticCode: "unexpected"))
      },
      needsDispatchContextPreflight: { _, _ in true },
      dispatchAfterPreflightWithConfirmation: { _, _, confirmation in
        asyncConfirmations.append(confirmation)
        return .requiresConfirmation(
          ActionConfirmationPrompt(
            id: "delete-branch-1",
            title: "Delete topic?",
            message: "Delete branch topic?",
            destructive: true
          ))
      },
      confirmAction: { _, _, _ in false },
      cancelDynamicConfirmation: { prompt, request, context in
        XCTAssertEqual(request.id, "git.delete_branch")
        XCTAssertEqual(context.focusedWindowID, "window-1")
        cancelledPromptIDs.append(prompt.id)
      },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.runSelected()
    await controller.waitForPendingDispatchForTesting()

    XCTAssertEqual(asyncConfirmations, [.none])
    XCTAssertEqual(cancelledPromptIDs, ["delete-branch-1"])
  }

  func testSupersededQueuedAsyncConfirmationRevokesDynamicAuthorityOnce() async {
    var controller: CommandPaletteController!
    var authorityIsActive = false
    var cancellationCount = 0
    var confirmedDispatchCount = 0
    controller = CommandPaletteController(
      searchRows: { _ in
        [RootSearchSection(title: "Branches", rows: [Self.row(actionID: "git.delete_branch")])]
      },
      dispatchWithConfirmation: { _, _, _ in
        XCTFail("Async action must not fall back to synchronous dispatch.")
        return .unavailable(ActionUnavailable(reason: "Unexpected.", diagnosticCode: "unexpected"))
      },
      needsDispatchContextPreflight: { _, _ in true },
      dispatchAfterPreflightWithConfirmation: { _, _, confirmation in
        switch confirmation {
        case .none:
          authorityIsActive = true
          return .requiresConfirmation(Self.deleteConfirmationPrompt)
        case .confirmed:
          confirmedDispatchCount += 1
          guard authorityIsActive else {
            return .unavailable(
              ActionUnavailable(
                reason: "Confirmation expired.",
                diagnosticCode: "confirmation_expired"
              ))
          }
          authorityIsActive = false
          return .succeeded(ActionDispatchReceipt(actionID: "git.delete_branch"))
        }
      },
      confirmAction: { _, _, _ in
        Task { @MainActor in
          controller.open(context: ActionContextSnapshot(focusedWindowID: "window-2"))
        }
        return true
      },
      cancelDynamicConfirmation: { _, _, _ in
        cancellationCount += 1
        authorityIsActive = false
      },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.runSelected()
    await controller.waitForPendingDispatchForTesting()

    XCTAssertEqual(controller.openedContext?.focusedWindowID, "window-2")
    XCTAssertEqual(confirmedDispatchCount, 0)
    XCTAssertEqual(cancellationCount, 1)
    XCTAssertFalse(authorityIsActive)
  }

  func testConfirmedAsyncDeleteFailureReopensPaletteWithFeedback() async {
    var confirmations: [ActionDispatchConfirmation] = []
    let controller = CommandPaletteController(
      searchRows: { _ in
        [RootSearchSection(title: "Branches", rows: [Self.row(actionID: "git.delete_branch")])]
      },
      dispatchWithConfirmation: { _, _, _ in
        XCTFail("Async action must not fall back to synchronous dispatch.")
        return .unavailable(ActionUnavailable(reason: "Unexpected.", diagnosticCode: "unexpected"))
      },
      needsDispatchContextPreflight: { _, _ in true },
      dispatchAfterPreflightWithConfirmation: { _, _, confirmation in
        confirmations.append(confirmation)
        if case .confirmed = confirmation {
          return .failed(
            ActionDispatchFailure(
              message: "Delete failed.",
              diagnostic: ActionDispatchDiagnostic(
                actionID: "git.delete_branch",
                domain: .git,
                severity: .error,
                recovery: .retryable,
                message: "Delete failed.",
                diagnosticCode: "git_branch_delete_failed"
              )
            ))
        }
        return .requiresConfirmation(
          ActionConfirmationPrompt(
            id: "delete-branch-1",
            title: "Delete topic?",
            message: "Delete branch topic?",
            destructive: true
          ))
      },
      confirmAction: { _, _, _ in true },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.query = "topic"
    controller.runSelected()
    await controller.waitForPendingDispatchForTesting()

    XCTAssertEqual(confirmations, [.none, .confirmed("delete-branch-1")])
    XCTAssertTrue(controller.isOpen)
    XCTAssertEqual(controller.query, "topic")
    XCTAssertEqual(controller.feedback, "Delete failed.")
  }

  func testSuspendedAsyncConfirmationCannotMutateNewPaletteSession() async {
    let suspendedConfirmation = SuspendedPaletteConfirmation()
    let controller = CommandPaletteController(
      searchRows: { _ in
        [RootSearchSection(title: "Branches", rows: [Self.row(actionID: "git.delete_branch")])]
      },
      dispatchWithConfirmation: { _, _, _ in
        XCTFail("Async action must not fall back to synchronous dispatch.")
        return .unavailable(ActionUnavailable(reason: "Unexpected.", diagnosticCode: "unexpected"))
      },
      needsDispatchContextPreflight: { _, _ in true },
      dispatchAfterPreflightWithConfirmation: { _, _, confirmation in
        if case .confirmed = confirmation {
          return await suspendedConfirmation.suspend()
        }
        return .requiresConfirmation(Self.deleteConfirmationPrompt)
      },
      confirmAction: { _, _, _ in true },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.query = "old"
    controller.runSelected()
    await suspendedConfirmation.waitUntilSuspended()

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-2"))
    controller.query = "new"
    suspendedConfirmation.resume(Self.deleteFailure)
    await controller.waitForPendingDispatchForTesting()

    XCTAssertTrue(controller.isOpen)
    XCTAssertEqual(controller.openedContext?.focusedWindowID, "window-2")
    XCTAssertEqual(controller.query, "new")
    XCTAssertNil(controller.feedback)
  }

  func testSuspendedAsyncConfirmationCannotOverwriteLaterDispatch() async {
    let suspendedConfirmation = SuspendedPaletteConfirmation()
    var unconfirmedDispatchCount = 0
    var recordedActionIDs: [ActionID] = []
    let controller = CommandPaletteController(
      searchRows: { _ in
        [RootSearchSection(title: "Branches", rows: [Self.row(actionID: "git.delete_branch")])]
      },
      dispatchWithConfirmation: { _, _, _ in
        XCTFail("Async action must not fall back to synchronous dispatch.")
        return .unavailable(ActionUnavailable(reason: "Unexpected.", diagnosticCode: "unexpected"))
      },
      needsDispatchContextPreflight: { _, _ in true },
      dispatchAfterPreflightWithConfirmation: { _, _, confirmation in
        if case .confirmed = confirmation {
          return await suspendedConfirmation.suspend()
        }
        unconfirmedDispatchCount += 1
        if unconfirmedDispatchCount == 1 {
          return .requiresConfirmation(Self.deleteConfirmationPrompt)
        }
        return .succeeded(ActionDispatchReceipt(actionID: "git.delete_branch"))
      },
      confirmAction: { _, _, _ in true },
      recordUsage: { recordedActionIDs.append($0) }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.query = "old"
    controller.runSelected()
    await suspendedConfirmation.waitUntilSuspended()

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-2"))
    controller.query = "new"
    controller.runSelected()
    suspendedConfirmation.resume(Self.deleteFailure)
    await controller.waitForPendingDispatchForTesting()

    XCTAssertFalse(controller.isOpen)
    XCTAssertEqual(recordedActionIDs, ["git.delete_branch"])
    XCTAssertNil(controller.feedback)
  }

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
      terminalRuntimeFocusedPaneID: { "pane-1" },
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

  private static func controller(rows: [RootSearchRow]) -> CommandPaletteController {
    CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: rows)] },
      dispatch: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "test.run")) },
      recordUsage: { _ in }
    )
  }

  private static let deleteConfirmationPrompt = ActionConfirmationPrompt(
    id: "delete-branch-1",
    title: "Delete topic?",
    message: "Delete branch topic?",
    destructive: true
  )

  private static let deleteFailure = ActionDispatchResult.failed(
    ActionDispatchFailure(
      message: "Old delete failed.",
      diagnostic: ActionDispatchDiagnostic(
        actionID: "git.delete_branch",
        domain: .git,
        severity: .error,
        recovery: .retryable,
        message: "Old delete failed.",
        diagnosticCode: "old_delete_failed"
      )
    ))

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

}

@MainActor
private final class SuspendedPaletteConfirmation {
  private var continuation: CheckedContinuation<ActionDispatchResult, Never>?

  func suspend() async -> ActionDispatchResult {
    await withCheckedContinuation { continuation = $0 }
  }

  func waitUntilSuspended() async {
    while continuation == nil {
      await Task.yield()
    }
  }

  func resume(_ result: ActionDispatchResult) {
    continuation?.resume(returning: result)
    continuation = nil
  }
}
