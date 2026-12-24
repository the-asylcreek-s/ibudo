import AppKit
@testable import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import XCTest

@MainActor
final class CommandPaletteControllerTests: XCTestCase {
  func testPreflightErrorCancelsPreservedFocusClaimWithoutRestoring() async {
    var restoredContexts: [ActionContextSnapshot] = []
    let coordinator = FocusTransitionCoordinator()
    let row = Self.row(actionID: "ssh.connect_profile")
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [row])] },
      dispatch: { _, _ in
        XCTFail("A throwing async dispatch must not fall through to synchronous dispatch.")
        return .succeeded(ActionDispatchReceipt(actionID: "ssh.connect_profile"))
      },
      needsDispatchContextPreflight: { _, _ in true },
      dispatchAfterPreflight: { _, _ in throw CommandPalettePreflightTestError.failed },
      restoreFocus: { restoredContexts.append($0) },
      focusCoordinator: coordinator,
      recordUsage: { _ in XCTFail("A throwing async dispatch must not record usage.") }
    )

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    XCTAssertEqual(coordinator.activeRestorationCountForTesting, 1)

    controller.runSelected()
    await controller.waitForPendingDispatchForTesting()

    XCTAssertEqual(coordinator.activeRestorationCountForTesting, 0)
    XCTAssertTrue(restoredContexts.isEmpty)
    XCTAssertFalse(controller.isOpen)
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
    XCTAssertEqual(controller.feedback, "No actions for this item.")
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
    XCTAssertEqual(controller.feedback, "No actions for this item.")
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
    XCTAssertEqual(controller.feedback, "No actions for this item.")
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

  func testCloseKeepsRowsAndQueryOnScreenWhileThePaletteAnimatesOut() {
    let row = Self.snippetLikeRow()
    var dispatched: [ActionID] = []
    let controller = CommandPaletteController(
      searchRows: { query in
        [RootSearchSection(title: "Results", rows: query.rawValue == "snippet" ? [row] : [])]
      },
      dispatch: { request, _ in
        dispatched.append(request.id)
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      recordUsage: { _ in }
    )
    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.updateQuery("snippet")
    XCTAssertEqual(controller.renderModel.flatRows.map(\.id), [row.id])

    controller.close()

    XCTAssertFalse(controller.isOpen)
    XCTAssertNil(controller.openedContext)
    XCTAssertEqual(controller.query, "snippet")
    XCTAssertEqual(controller.renderModel.flatRows.map(\.id), [row.id])
    XCTAssertNil(controller.renderModel.emptyResultsMessage)
    controller.runSelected()
    XCTAssertEqual(dispatched, [], "the kept rows are for the fade only")

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    XCTAssertEqual(controller.query, "")
    XCTAssertTrue(controller.renderModel.flatRows.isEmpty)
  }

  func testSourceRefreshPreservesActionListForUnchangedSelectionAndContext() {
    let row = Self.snippetLikeRow()
    let context = ActionContextSnapshot(focusedWindowID: "window-1")
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Results", rows: [row])] },
      dispatch: { _, _ in .succeeded(ActionDispatchReceipt(actionID: "snippet.copy")) },
      recordUsage: { _ in }
    )
    controller.open(context: context)
    controller.openActionList()
    controller.updateActionListQuery("p")
    controller.selectActionListRow(1)

    controller.refreshResultsIfOpen()
    XCTAssertTrue(controller.isActionListOpen)
    XCTAssertEqual(controller.actionListQuery, "p")
    XCTAssertEqual(controller.actionListSelectedIndex, 1)
    controller.refreshResultsIfOpen(replacingContext: context)
    XCTAssertTrue(controller.isActionListOpen)
    XCTAssertEqual(controller.actionListQuery, "p")
    XCTAssertEqual(controller.actionListSelectedIndex, 1)

    controller.refreshResultsIfOpen(
      replacingContext: ActionContextSnapshot(focusedWindowID: "window-2"))
    XCTAssertFalse(controller.isActionListOpen)
    controller.openActionList()
    controller.updateQuery("changed")
    XCTAssertFalse(controller.isActionListOpen)
    controller.openActionList()
    controller.query = "another query"
    XCTAssertFalse(controller.isActionListOpen)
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

  func testBranchModalSecondaryActionDismissesBeforeDispatchWithCapturedContext() {
    let capturedContext = ActionContextSnapshot(
      focusedWindowID: "window-branch",
      repo: RepoActionContext(root: "/repo", branch: "main", contextGeneration: 7)
    )
    let row = RootSearchRow(
      id: "git-branch:refs/heads/main",
      kind: .gitBranch,
      title: "main",
      subtitle: "origin/main",
      category: "Git",
      typeLabel: "Branch",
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
          payload: [
            "repository_id": .string("/repo"),
            "current_full_ref_name": .string("refs/heads/main"),
          ],
          enabled: true
        )
      ]
    )
    var controller: CommandPaletteController!
    var dispatchedContext: ActionContextSnapshot?
    controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Git", rows: [row])] },
      dispatch: { request, context in
        XCTAssertFalse(controller.isOpen)
        XCTAssertFalse(controller.isActionListOpen)
        XCTAssertEqual(
          request.payload["current_full_ref_name"],
          .string("refs/heads/main")
        )
        dispatchedContext = context
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      recordUsage: { _ in }
    )

    controller.open(context: capturedContext)
    controller.openActionList()
    controller.runActionListSelected()

    XCTAssertEqual(dispatchedContext, capturedContext)
  }

  func testAvailableBranchPrimaryDispatchesExactPayloadWithCapturedContext() {
    let capturedContext = ActionContextSnapshot(
      focusedWindowID: "window-branch",
      repo: RepoActionContext(root: "/repo", branch: "main", contextGeneration: 7)
    )
    let row = RootSearchRow(
      id: "git-branch:refs/heads/topic",
      kind: .gitBranch,
      title: "topic",
      subtitle: "Local branch",
      category: "Git",
      typeLabel: "Branch",
      actionID: nil,
      context: .gitPanel,
      primaryAction: RootSearchAction(
        title: "Switch Branch",
        actionID: "git.switch_branch",
        payload: [
          "repository_id": .string("/repo"),
          "full_ref_name": .string("refs/heads/topic"),
        ],
        enabled: true
      ),
      secondaryActions: []
    )
    var dispatchedRequest: ActionRequest?
    var dispatchedContext: ActionContextSnapshot?
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Git", rows: [row])] },
      dispatch: { request, context in
        dispatchedRequest = request
        dispatchedContext = context
        return .succeeded(ActionDispatchReceipt(actionID: request.id))
      },
      recordUsage: { _ in }
    )

    controller.open(context: capturedContext)
    controller.runSelected()

    XCTAssertEqual(dispatchedRequest?.id, "git.switch_branch")
    XCTAssertEqual(dispatchedRequest?.payload, row.primaryAction.payload)
    XCTAssertEqual(dispatchedContext, capturedContext)
  }

  func testUnavailableBranchPrimaryDoesNotDispatch() {
    let row = RootSearchRow(
      id: "git-branch:refs/heads/main",
      kind: .gitBranch,
      title: "main",
      subtitle: "Local branch",
      category: "Git",
      typeLabel: "Branch",
      actionID: nil,
      context: .gitPanel,
      primaryAction: RootSearchAction(
        title: "Unavailable",
        actionID: nil,
        enabled: false
      ),
      secondaryActions: []
    )
    let controller = CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "Git", rows: [row])] },
      dispatch: { _, _ in
        XCTFail("Unavailable branch rows must not dispatch.")
        return .unavailable(
          ActionUnavailable(
            reason: "Unexpected dispatch.",
            diagnosticCode: "unexpected_dispatch"
          ))
      },
      recordUsage: { _ in }
    )

    controller.open(context: ActionContextSnapshot())
    controller.runSelected()

    XCTAssertTrue(controller.isOpen)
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

  func testRunActionListSelectedRecordsItemUsageAndRestoresFocusOnSuccess() {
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
    XCTAssertEqual(recorded, [row.usageID])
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

    let refusals = PaletteRefusals(controller)
    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.openActionList()
    controller.runActionListSelected()

    XCTAssertTrue(controller.isOpen)
    XCTAssertFalse(controller.isActionListOpen)
    XCTAssertEqual(refusals.last, "Snippet copy is unavailable.")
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

    let refusals = PaletteRefusals(controller)
    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.openActionList()
    controller.runActionListSelected()

    XCTAssertTrue(controller.isOpen)
    XCTAssertFalse(controller.isActionListOpen)
    XCTAssertEqual(refusals.last, "Edit failed.")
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
    XCTAssertEqual(recorded, [row.usageID])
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
      primaryAction: RootSearchAction(title: "Run", actionID: nil, enabled: false),
      secondaryActions: [
        RootSearchAction(title: "Actions", actionID: nil, enabled: false)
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

private enum CommandPalettePreflightTestError: Error {
  case failed
}
