import IbudoCommands
import IbudoCore
import Testing

struct ComposerActionSwiftPMTests {
  @Test
  func defaultRuntimeIsUnavailableForEveryComposerAction() throws {
    let registry = try ActionRegistry.builtIns(composerActions: .unavailable)
    let dispatcher = ActionDispatcher(registry: registry)
    let expected = ActionUnavailable(
      reason: "Composer runtime is not available.",
      diagnosticCode: "missing_composer_runtime"
    )

    for actionID in Self.actionIDs {
      expectEqual(
        dispatcher.availability(ActionRequest(id: actionID), context: Self.context),
        .unavailable(expected),
        actionID.rawValue
      )
      expectEqual(
        dispatcher.dispatch(ActionRequest(id: actionID), context: Self.context),
        .unavailable(expected),
        actionID.rawValue
      )
    }
  }

  @Test
  func toggleExpandCompactAndClearMutateOnlySelectedTabState() {
    let recorder = Recorder()
    recorder.state = Self.state(
      draft: ComposerDraft(bodyText: "keep me"),
      presentation: ComposerPresentationState(
        isVisible: false,
        drawerState: .compact,
        sendError: .deliveryFailed(diagnosticCode: .terminalPasteBindingFailed)
      )
    )
    let handlers = Self.handlers(recorder)

    expectEqual(
      handlers.toggle(ActionRequest(id: "composer.toggle"), Self.context, .none),
      Self.success("composer.toggle"))
    expectEqual(recorder.presentations.last?.tabID, "tab-1")
    expectEqual(
      recorder.presentations.last?.presentation,
      ComposerPresentationState(
        isVisible: true,
        drawerState: .compact,
        sendError: .deliveryFailed(diagnosticCode: .terminalPasteBindingFailed)
      )
    )
    expectTrue(recorder.draftUpdates.isEmpty)

    recorder.applyLastPresentation()
    expectEqual(
      handlers.expand(ActionRequest(id: "composer.expand"), Self.context, .none),
      Self.success("composer.expand"))
    expectEqual(
      recorder.presentations.last?.presentation,
      ComposerPresentationState(
        isVisible: true,
        drawerState: .expanded,
        sendError: .deliveryFailed(diagnosticCode: .terminalPasteBindingFailed)
      )
    )

    recorder.applyLastPresentation()
    expectEqual(
      handlers.compact(ActionRequest(id: "composer.compact"), Self.context, .none),
      Self.success("composer.compact"))
    expectEqual(
      recorder.presentations.last?.presentation,
      ComposerPresentationState(
        isVisible: true,
        drawerState: .compact,
        sendError: .deliveryFailed(diagnosticCode: .terminalPasteBindingFailed)
      )
    )

    expectEqual(
      handlers.clear(ActionRequest(id: "composer.clear"), Self.context, .none),
      Self.success("composer.clear"))
    expectEqual(recorder.draftUpdates, [DraftUpdate(tabID: "tab-1", bodyText: "")])
  }

  @Test
  func sendAvailabilityUsesOnlyDraftAndTargetState() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder)

    recorder.state = nil
    Self.expectUnavailable(
      handlers.sendAvailability(ActionRequest(id: "composer.send"), Self.context),
      "no_workspace_tab"
    )

    recorder.state = Self.state(draft: ComposerDraft(bodyText: " \n\t "))
    Self.expectUnavailable(
      handlers.sendAvailability(ActionRequest(id: "composer.send"), Self.context),
      ComposerSendDiagnosticCode.emptyDraft.rawValue
    )

    recorder.state = Self.state(
      draft: ComposerDraft(bodyText: "ls"),
      targetAvailability: .unavailable(.noTerminalLikeTarget)
    )
    Self.expectUnavailable(
      handlers.sendAvailability(ActionRequest(id: "composer.send"), Self.context),
      ComposerTargetUnavailableReason.noTerminalLikeTarget.rawValue
    )

    recorder.state = Self.state(draft: ComposerDraft(bodyText: "ls"))
    expectEqual(
      handlers.sendAvailability(ActionRequest(id: "composer.send"), Self.context),
      .available
    )
    expectTrue(recorder.submissions.isEmpty)
  }

  @Test
  func sendSnapshotsExactBodyAndTargetThenClearsSubmittedDraftAndError() {
    let recorder = Recorder()
    recorder.state = Self.state(
      draft: ComposerDraft(bodyText: "  make test\n"),
      presentation: ComposerPresentationState(
        isVisible: false,
        drawerState: .expanded,
        sendError: .deliveryUnavailable(diagnosticCode: .terminalPasteNotRunning)
      )
    )
    recorder.deliveryResult = .delivered
    let handlers = Self.handlers(recorder)

    let result = handlers.send(ActionRequest(id: "composer.send"), Self.context, .none)

    expectEqual(result, Self.success("composer.send"))
    expectEqual(
      recorder.submissions,
      [
        ComposerSendSubmission(
          workspaceTabID: "tab-1",
          bodyText: "  make test\n",
          target: Self.target
        )
      ]
    )
    expectEqual(
      recorder.clearedSubmissions,
      [DraftUpdate(tabID: "tab-1", bodyText: "  make test\n")]
    )
    expectEqual(
      recorder.presentations.last?.presentation,
      ComposerPresentationState(isVisible: true, drawerState: .expanded, sendError: nil)
    )
    expectTrue(recorder.draftUpdates.isEmpty)
  }

  @Test
  func sendErrorsPreserveDraftSizeAndVisibilityWithBoundedInlineError() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder)

    recorder.state = Self.state(
      draft: ComposerDraft(bodyText: "deploy"),
      presentation: ComposerPresentationState(isVisible: false, drawerState: .expanded),
      targetAvailability: .unavailable(.noTerminalLikeTarget)
    )
    expectEqual(
      handlers.send(ActionRequest(id: "composer.send"), Self.context, .none),
      .unavailable(
        ActionUnavailable(
          reason: "Composer target is unavailable.",
          diagnosticCode: "no_terminal_like_target"
        ))
    )
    expectEqual(
      recorder.presentations.last?.presentation,
      ComposerPresentationState(
        isVisible: false,
        drawerState: .expanded,
        sendError: .targetUnavailable(.noTerminalLikeTarget)
      )
    )
    expectTrue(recorder.draftUpdates.isEmpty)
    expectTrue(recorder.clearedSubmissions.isEmpty)

    recorder.state = Self.state(
      draft: ComposerDraft(bodyText: "deploy"),
      presentation: ComposerPresentationState(isVisible: false, drawerState: .compact)
    )
    recorder.deliveryResult = .unavailable(.terminalPasteNotRunning)
    expectEqual(
      handlers.send(ActionRequest(id: "composer.send"), Self.context, .none),
      .unavailable(
        ActionUnavailable(
          reason: "Composer delivery is unavailable.",
          diagnosticCode: "terminal_paste_not_running"
        ))
    )
    expectEqual(
      recorder.presentations.last?.presentation,
      ComposerPresentationState(
        isVisible: false,
        drawerState: .compact,
        sendError: .deliveryUnavailable(diagnosticCode: .terminalPasteNotRunning)
      )
    )
    expectTrue(recorder.draftUpdates.isEmpty)
    expectTrue(recorder.clearedSubmissions.isEmpty)

    recorder.state = Self.state(
      draft: ComposerDraft(bodyText: "deploy"),
      presentation: ComposerPresentationState(isVisible: true, drawerState: .compact)
    )
    recorder.deliveryResult = .failed(.terminalPasteboardWriteFailed)
    Self.expectFailed(
      handlers.send(ActionRequest(id: "composer.send"), Self.context, .none),
      "terminal_pasteboard_write_failed"
    )
    expectEqual(
      recorder.presentations.last?.presentation,
      ComposerPresentationState(
        isVisible: true,
        drawerState: .compact,
        sendError: .deliveryFailed(diagnosticCode: .terminalPasteboardWriteFailed)
      )
    )
    expectTrue(recorder.draftUpdates.isEmpty)
    expectTrue(recorder.clearedSubmissions.isEmpty)
  }

  private static let actionIDs: [ActionID] = [
    "composer.toggle",
    "composer.expand",
    "composer.compact",
    "composer.send",
    "composer.clear",
  ]

  private static let context = ActionContextSnapshot(
    workspaceTab: WorkspaceTabContext(id: "tab-1", index: 0, title: "Main")
  )

  private static let target = ComposerTarget(
    workspaceTabID: "tab-1",
    paneContentID: "pane-1",
    paneIndex: 0,
    paneKind: .terminal,
    displayName: "Terminal",
    localCWD: "/repo",
    capabilities: .terminalLike
  )

  private static func state(
    draft: ComposerDraft = ComposerDraft(bodyText: ""),
    presentation: ComposerPresentationState = ComposerPresentationState(),
    targetAvailability: ComposerTargetAvailability = .available(Self.target)
  ) -> ComposerActionState {
    ComposerActionState(
      workspaceTabID: "tab-1",
      draft: draft,
      presentation: presentation,
      targetAvailability: targetAvailability
    )
  }

  private static func handlers(_ recorder: Recorder) -> ComposerActionHandlers {
    ComposerActionHandlers(
      selectedState: recorder.selectedState,
      updatePresentation: recorder.updatePresentation,
      updateDraftBody: recorder.updateDraftBody,
      clearSubmittedDraftBody: recorder.clearSubmittedDraftBody,
      deliver: recorder.deliver
    )
  }

  private static func success(_ actionID: ActionID) -> ActionDispatchResult {
    .succeeded(ActionDispatchReceipt(actionID: actionID))
  }

  private static func expectUnavailable(_ availability: ActionAvailability, _ code: String) {
    guard case .unavailable(let unavailable) = availability else {
      Issue.record("Expected unavailable")
      return
    }
    expectEqual(unavailable.diagnosticCode, code)
  }

  private static func expectFailed(_ result: ActionDispatchResult, _ code: String) {
    guard case .failed(let failure) = result else {
      Issue.record("Expected failure")
      return
    }
    expectEqual(failure.diagnostic.diagnosticCode, code)
  }

  private final class Recorder: @unchecked Sendable {
    var state: ComposerActionState?
    var deliveryResult = ComposerSendDeliveryResult.delivered
    var presentations: [PresentationUpdate] = []
    var draftUpdates: [DraftUpdate] = []
    var clearedSubmissions: [DraftUpdate] = []
    var submissions: [ComposerSendSubmission] = []

    func selectedState() -> ComposerActionState? {
      state
    }

    func updatePresentation(
      _ workspaceTabID: WorkspaceTabID,
      _ presentation: ComposerPresentationState
    ) -> ComposerActionUpdateResult {
      presentations.append(PresentationUpdate(tabID: workspaceTabID, presentation: presentation))
      return .updated
    }

    func updateDraftBody(
      _ workspaceTabID: WorkspaceTabID,
      _ bodyText: String
    ) -> ComposerActionUpdateResult {
      draftUpdates.append(DraftUpdate(tabID: workspaceTabID, bodyText: bodyText))
      return .updated
    }

    func clearSubmittedDraftBody(
      _ workspaceTabID: WorkspaceTabID,
      _ submittedBodyText: String
    ) -> ComposerActionUpdateResult {
      clearedSubmissions.append(DraftUpdate(tabID: workspaceTabID, bodyText: submittedBodyText))
      return .updated
    }

    func deliver(_ submission: ComposerSendSubmission) -> ComposerSendDeliveryResult {
      submissions.append(submission)
      return deliveryResult
    }

    func applyLastPresentation() {
      guard let last = presentations.last, var state else {
        return
      }
      state.presentation = last.presentation
      self.state = state
    }
  }
}

private struct PresentationUpdate: Equatable {
  var tabID: WorkspaceTabID
  var presentation: ComposerPresentationState
}

private struct DraftUpdate: Equatable {
  var tabID: WorkspaceTabID
  var bodyText: String
}
