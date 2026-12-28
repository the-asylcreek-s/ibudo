import IbudoCommands
import IbudoCore
import XCTest

@testable import IbudoAppShell

@MainActor
final class SSHSecretInsertionCommandPaletteTests: XCTestCase {
  func testRestoresCapturedFocusBeforeAsyncDispatch() async {
    var events: [String] = []
    let controller = makeController(
      restore: { _, _, _ in
        events.append("focus")
        return .restored
      },
      dispatch: { _, _ in
        events.append("dispatch")
        return .succeeded(
          ActionDispatchReceipt(actionID: SSHSecretInsertionActionID.loginPassword))
      })

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.runSelected()
    await controller.waitForPendingDispatchForTesting()

    XCTAssertEqual(events, ["focus", "dispatch"])
    XCTAssertFalse(controller.isOpen)
  }

  func testSuccessfulInsertionAnnouncesBoundedNoEnterGuidance() async {
    var messages: [String] = []
    let controller = makeController(
      restore: { _, _, _ in .restored },
      dispatch: { _, _ in
        .succeeded(ActionDispatchReceipt(actionID: SSHSecretInsertionActionID.loginPassword))
      },
      presentSuccessfulResult: { result in
        if case .succeeded = result {
          messages.append("SSH secret inserted without submitting it. Press Enter when ready.")
        }
      })

    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.runSelected()
    await controller.waitForPendingDispatchForTesting()

    XCTAssertFalse(controller.isOpen)
    XCTAssertEqual(messages, ["SSH secret inserted without submitting it. Press Enter when ready."])
  }

  func testSuccessfulInsertionDoesNotRecordUsageButOrdinaryActionDoes() async {
    var recorded: [ActionID] = []
    for actionID in [
      SSHSecretInsertionActionID.loginPassword,
      SSHSecretInsertionActionID.privateKeyPassphrase,
      ActionID("workspace.new"),
    ] {
      let row = RootSearchRow(
        id: "action:\(actionID.rawValue)",
        kind: .action,
        title: "Action",
        subtitle: nil,
        category: "Test",
        typeLabel: RootSearchResultKind.action.typeLabel,
        actionID: actionID,
        context: .workspace,
        primaryAction: RootSearchAction(title: "Action", actionID: actionID, enabled: true),
        secondaryActions: [])
      let controller = CommandPaletteController(
        searchRows: { _ in [RootSearchSection(title: "Test", rows: [row])] },
        dispatch: { _, _ in .succeeded(ActionDispatchReceipt(actionID: actionID)) },
        recordUsage: { recorded.append($0) })
      controller.open(context: ActionContextSnapshot())
      controller.runSelected()
    }

    XCTAssertEqual(recorded, [ActionID("workspace.new")])
  }

  func testFailedFocusRestoreSkipsDispatchAndRestoresPaletteState() async {
    let controller = makeController(
      restore: { _, _, _ in
        .failed(
          .unavailable(
            ActionUnavailable(
              reason:
                "SSH secret insertion is unavailable in the current context. Nothing was delivered.",
              diagnosticCode: "ssh_secret_insertion_unavailable")))
      },
      dispatch: { _, _ in
        XCTFail("Failed focus restoration must not dispatch.")
        return .succeeded(
          ActionDispatchReceipt(actionID: SSHSecretInsertionActionID.loginPassword))
      })

    let refusals = PaletteRefusals(controller)
    controller.open(context: ActionContextSnapshot(focusedWindowID: "window-1"))
    controller.updateQuery("password")
    controller.runSelected()
    await controller.waitForPendingDispatchForTesting()

    XCTAssertTrue(controller.isOpen)
    XCTAssertEqual(controller.query, "password")
    XCTAssertEqual(
      refusals.last,
      "SSH secret insertion is unavailable in the current context. Nothing was delivered.")
    XCTAssertEqual(controller.flatRows.map(\.actionID), [SSHSecretInsertionActionID.loginPassword])
  }

  func testUnrealizedCoordinatorRestoreReturnsUnavailableWithoutRetrieval() async {
    var retrievalCount = 0
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { _, _ in
        .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      },
      isPaneFocusRealized: { _, _ in false })
    let controller = makeController(
      restore: { _, _, handle in
        guard let handle,
          coordinator.finishRestorableFocusClaimRequiringSuccessfulRestore(
            handle,
            reason: .commandPaletteActionCompleted)
        else {
          return .failed(
            .unavailable(
              ActionUnavailable(
                reason:
                  "SSH secret insertion is unavailable in the current context. Nothing was delivered.",
                diagnosticCode: "ssh_secret_insertion_unavailable")))
        }
        return .restored
      },
      dispatch: { _, _ in
        retrievalCount += 1
        return .succeeded(
          ActionDispatchReceipt(actionID: SSHSecretInsertionActionID.loginPassword))
      },
      focusCoordinator: coordinator)
    let pane = PaneActionContext(
      id: "ssh-pane",
      index: 0,
      kind: .sshTerminal,
      title: "SSH")

    let refusals = PaletteRefusals(controller)
    controller.open(
      context: ActionContextSnapshot(
        focusedWindowID: "window-1",
        keyboardOwnerPane: pane,
        selectedPane: pane,
        deliveryTargetPane: pane,
        lastTerminalLikePane: TerminalLikeActionContext(id: pane.id)))
    controller.runSelected()
    await controller.waitForPendingDispatchForTesting()

    XCTAssertEqual(retrievalCount, 0)
    XCTAssertTrue(controller.isOpen)
    XCTAssertEqual(
      refusals.last,
      "SSH secret insertion is unavailable in the current context. Nothing was delivered.")
  }

  func testReopenDuringPendingDispatchDoesNotReplaceNewPaletteStateOrLeakFocusClaim() async {
    let gate = SSHSecretInsertionCommandPaletteGate()
    let coordinator = FocusTransitionCoordinator(
      dispatchPaneFocus: { _, _ in
        .succeeded(ActionDispatchReceipt(actionID: "pane.focus"))
      })
    let controller = makeController(
      restore: { _, _, handle in
        guard let handle,
          coordinator.finishRestorableFocusClaimRequiringSuccessfulRestore(
            handle,
            reason: .commandPaletteActionCompleted)
        else {
          return .failed(
            .unavailable(
              ActionUnavailable(
                reason:
                  "SSH secret insertion is unavailable in the current context. Nothing was delivered.",
                diagnosticCode: "ssh_secret_insertion_unavailable")))
        }
        return .restored
      },
      dispatch: { _, _ in
        await gate.wait()
        return .unavailable(
          ActionUnavailable(
            reason:
              "SSH secret insertion is unavailable in the current context. Nothing was delivered.",
            diagnosticCode: "ssh_secret_insertion_unavailable"))
      },
      focusCoordinator: coordinator)
    let pane = PaneActionContext(
      id: "ssh-pane",
      index: 0,
      kind: .sshTerminal,
      title: "SSH")
    let context = ActionContextSnapshot(
      focusedWindowID: "window-1",
      keyboardOwnerPane: pane,
      selectedPane: pane,
      deliveryTargetPane: pane,
      lastTerminalLikePane: TerminalLikeActionContext(id: pane.id))

    let refusals = PaletteRefusals(controller)
    controller.open(context: context)
    controller.runSelected()
    await gate.waitUntilEntered()
    controller.open(context: context)
    controller.updateQuery("new session")

    await gate.open()
    await controller.waitForPendingDispatchForTesting()

    XCTAssertTrue(controller.isOpen)
    XCTAssertEqual(controller.query, "new session")
    XCTAssertEqual(
      refusals.messages,
      ["SSH secret insertion is unavailable in the current context. Nothing was delivered."])
    XCTAssertEqual(coordinator.activeRestorationCountForTesting, 1)

    controller.close()
    XCTAssertEqual(coordinator.activeRestorationCountForTesting, 0)
  }

  private func makeController(
    restore:
      @escaping @MainActor (
        ActionRequest, ActionContextSnapshot, FocusRestorationHandle?
      ) -> CommandPalettePreDispatchFocusResult,
    dispatch:
      @escaping @MainActor (
        ActionRequest, ActionContextSnapshot
      ) async throws -> ActionDispatchResult?,
    focusCoordinator: FocusTransitionCoordinator? = nil,
    presentSuccessfulResult:
      @escaping @MainActor (ActionDispatchResult) -> Void = { _ in }
  ) -> CommandPaletteController {
    let row = RootSearchRow(
      id: "action:ssh-secret",
      kind: .action,
      title: "Insert SSH Login Password",
      subtitle: nil,
      category: "SSH",
      typeLabel: RootSearchResultKind.action.typeLabel,
      actionID: SSHSecretInsertionActionID.loginPassword,
      context: .sshPane,
      primaryAction: RootSearchAction(
        title: "Insert SSH Login Password",
        actionID: SSHSecretInsertionActionID.loginPassword,
        enabled: true),
      secondaryActions: [])
    return CommandPaletteController(
      searchRows: { _ in [RootSearchSection(title: "SSH", rows: [row])] },
      dispatch: { _, _ in
        XCTFail("SSH insertion must use async dispatch.")
        return .unavailable(
          ActionUnavailable(reason: "Wrong path.", diagnosticCode: "wrong_path"))
      },
      needsDispatchContextPreflight: { _, _ in true },
      dispatchAfterPreflight: dispatch,
      restoreFocusBeforeAsyncDispatch: restore,
      focusCoordinator: focusCoordinator,
      presentSuccessfulResult: presentSuccessfulResult,
      recordUsage: { _ in })
  }
}

private actor SSHSecretInsertionCommandPaletteGate {
  private var entered = false
  private var entryWaiters: [CheckedContinuation<Void, Never>] = []
  private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

  func wait() async {
    entered = true
    entryWaiters.forEach { $0.resume() }
    entryWaiters.removeAll()
    await withCheckedContinuation { releaseWaiters.append($0) }
  }

  func waitUntilEntered() async {
    guard !entered else { return }
    await withCheckedContinuation { entryWaiters.append($0) }
  }

  func open() {
    releaseWaiters.forEach { $0.resume() }
    releaseWaiters.removeAll()
  }
}
