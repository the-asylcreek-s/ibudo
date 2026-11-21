import Foundation
import IbudoCommands
import Testing

@testable import IbudoCore

struct ComposerActionSwiftPMTests {
  @Test
  func setDraftPassesEmptyTextToTheTargetAndRejectsMismatchedTabs() throws {
    let recorder = Recorder()
    recorder.state = Self.state(draft: ComposerDraft(bodyText: "old"))
    let handlers = ComposerActionHandlers(
      selectedStateForContext: { _ in recorder.selectedState() },
      updatePresentation: recorder.updatePresentation,
      updateDraft: { tabID, text in
        #expect(tabID == "tab-1")
        recorder.state = Self.state(draft: ComposerDraft(bodyText: text))
        return .updated
      },
      clearDraft: recorder.clearDraft,
      clearSubmittedDraft: recorder.clearSubmittedDraft,
      deliver: recorder.deliver
    )
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(composerActions: handlers))
    let wrongTab = ActionRequest(
      id: "composer.set_draft",
      payload: ["workspace_tab_id": .string("other"), "text": .string("wrong")])
    Self.expectUnavailable(dispatcher.dispatch(wrongTab, context: Self.context), "no_workspace_tab")
    #expect(recorder.state?.draft.bodyText == "old")

    let clear = ActionRequest(id: "composer.set_draft", payload: ["text": .string("")])
    #expect(dispatcher.dispatch(clear, context: Self.context) == Self.success("composer.set_draft"))
    #expect(recorder.state?.draft.bodyText == "")
  }

  @Test
  func paletteDraftCommandsWorkOutsideComposerAndHideEmptyDrafts() throws {
    let recorder = Recorder()
    let registry = try ActionRegistry.builtIns(composerActions: Self.handlers(recorder))
    let source = ActionRootSearchSource(registry: registry, shortcutLabels: [:])
    let context = RootSearchContext(
      capturedActionContext: Self.context, activeContexts: [.workspaceTab], paletteOpen: true)
    for draft in [ComposerDraft(), ComposerDraft(bodyText: " \n\t"),
                  ComposerDraft(bodyText: "body"), ComposerDraft(sourceComments: [Self.comment()])] {
      recorder.state = Self.state(draft: draft)
      let ids = Set(source.rows(context: context).compactMap(\.actionID))
      #expect(ids.contains("composer.send") == draft.hasAuthorContent)
      #expect(ids.contains("composer.copy") == draft.hasAuthorContent)
      #expect(ids.contains("composer.clear") == draft.hasAuthorContent)
      #expect((Self.handlers(recorder).clearAvailability(
        ActionRequest(id: "composer.clear"), Self.context) == .available) == draft.hasAuthorContent)
    }
  }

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
    expectTrue(recorder.clearedDrafts.isEmpty)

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
    expectEqual(recorder.clearedDrafts, ["tab-1"])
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

    recorder.state = Self.state(draft: ComposerDraft(sourceComments: [Self.comment()]))
    expectEqual(
      handlers.sendAvailability(ActionRequest(id: "composer.send"), Self.context),
      .available
    )

    recorder.state = Self.state(
      draft: ComposerDraft(bodyText: "explain", sourceComments: [Self.comment()])
    )
    expectEqual(
      handlers.sendAvailability(ActionRequest(id: "composer.send"), Self.context),
      .available
    )
  }

  @Test(arguments: [false, true])
  func sendSnapshotsExactDraftRenderedTextAndTargetThenClearsSubmittedDraftAndError(isVisible: Bool) {
    let recorder = Recorder()
    let draft = ComposerDraft(bodyText: "  make test\n", sourceComments: [Self.comment()])
    recorder.state = Self.state(
      draft: draft,
      presentation: ComposerPresentationState(
        isVisible: isVisible,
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
          submittedDraft: draft,
          renderedText:
            "  make test\n\n\nComments:\n- /repo/Sources/App.swift:L7-L9\n  explain this",
          target: Self.target
        )
      ]
    )
    expectEqual(
      recorder.clearedSubmissions,
      [DraftUpdate(tabID: "tab-1", draft: draft)]
    )
    expectEqual(
      recorder.presentations.last?.presentation,
      ComposerPresentationState(isVisible: isVisible, drawerState: .expanded, sendError: nil)
    )
    expectEqual(recorder.state?.draft, ComposerDraft())
    expectTrue(recorder.clearedDrafts.isEmpty)
  }

  @Test
  func commentsOnlySendUsesExactRenderedText() {
    let recorder = Recorder()
    let draft = ComposerDraft(sourceComments: [Self.comment()])
    recorder.state = Self.state(draft: draft)
    let handlers = Self.handlers(recorder)

    expectEqual(
      handlers.send(ActionRequest(id: "composer.send"), Self.context, .none),
      Self.success("composer.send")
    )
    expectEqual(
      recorder.submissions.first?.renderedText,
      "Comments:\n- /repo/Sources/App.swift:L7-L9\n  explain this"
    )
    expectEqual(recorder.submissions.first?.submittedDraft, draft)
  }

  @Test
  func mixedRemoteSendUsesSnapshotAndRetainsItWhenDeliveryFails() throws {
    let launch = try SSHPaneLaunchIdentity(profile: SSHProfile(displayName: "Remote", address: "remote.test", createdAt: .distantPast, updatedAt: .distantPast))
    let location = try RemoteFileLocation(sourcePaneContentID: "ssh", launchIdentity: launch,
      rootPath: "/repo", path: "/repo/Remote.swift")
    let target = TerminalContextTarget(locality: .remote, paneContentID: "ssh", cwdSource: .sshRemote,
      path: "/repo", remoteConnectionGeneration: .init(), remoteCapabilitySessionID: "private-session",
      remoteSession: nil, remoteTool: nil, registrationGeneration: nil, localToolInstanceID: nil)
    let remote = try ComposerSourceComment(id: .init("remote"), location: .remote(location),
      lineRange: .init(startLine: 1, endLine: 1), selectedText: "private source", commentText: "Remote note",
      remoteTarget: target)
    for comments in [[remote], [Self.comment(), remote]] {
      let recorder = Recorder()
      let draft = ComposerDraft(bodyText: "Review", sourceComments: comments)
      recorder.state = Self.state(draft: draft)
      recorder.deliveryResult = .unavailable(.terminalPasteNotRunning)
      let handlers = Self.handlers(recorder)
      _ = handlers.send(ActionRequest(id: "composer.send"), Self.context, .none)
      expectEqual(recorder.state?.draft, draft)
      expectTrue(recorder.clearedSubmissions.isEmpty)
      expectEqual(recorder.submissions.last?.renderedText, draft.renderableText)
      recorder.deliveryResult = .delivered
      _ = handlers.send(ActionRequest(id: "composer.send"), Self.context, .none)
      expectEqual(recorder.submissions.last?.submittedDraft, draft)
      expectEqual(recorder.state?.draft, ComposerDraft())
      expectTrue(!draft.renderableText.contains("private-session"))
    }
  }

  @Test
  func successfulSendPreservesDraftChangedDuringDelivery() throws {
    for mutation in DraftMutation.allCases {
      let recorder = Recorder()
      let originalComment = Self.comment(id: ComposerSourceCommentID("comment-1"), text: "original")
      let originalDraft = ComposerDraft(bodyText: "deploy", sourceComments: [originalComment])
      recorder.state = Self.state(draft: originalDraft)
      recorder.onDeliver = { recorder.state?.draft = try mutation.applying(to: originalDraft) }
      let handlers = Self.handlers(recorder)

      expectEqual(
        handlers.send(ActionRequest(id: "composer.send"), Self.context, .none),
        Self.success("composer.send"),
        mutation.rawValue
      )
      expectEqual(
        recorder.state?.draft, try mutation.applying(to: originalDraft), mutation.rawValue)
      expectEqual(
        recorder.clearedSubmissions,
        [DraftUpdate(tabID: "tab-1", draft: originalDraft)],
        mutation.rawValue
      )
    }
  }

  @Test
  func successfulSendPreservesNewerPresentationFields() {
    let recorder = Recorder()
    recorder.state = Self.state(
      draft: ComposerDraft(bodyText: "deploy"),
      presentation: ComposerPresentationState(
        isVisible: false,
        drawerState: .compact,
        sendError: .deliveryUnavailable(diagnosticCode: .terminalPasteNotRunning),
        focusRequestNonce: 1
      )
    )
    recorder.onDeliver = {
      recorder.state?.presentation = ComposerPresentationState(
        isVisible: false,
        drawerState: .expanded,
        sendError: .deliveryFailed(diagnosticCode: .terminalPasteBindingFailed),
        focusRequestNonce: 9
      )
    }
    let handlers = Self.handlers(recorder)

    expectEqual(
      handlers.send(ActionRequest(id: "composer.send"), Self.context, .none),
      Self.success("composer.send")
    )
    expectEqual(
      recorder.presentations.last?.presentation,
      ComposerPresentationState(
        isVisible: false,
        drawerState: .expanded,
        sendError: nil,
        focusRequestNonce: 9
      )
    )
  }

  @Test
  func unavailableDeliveryPreservesNewerPresentationFields() {
    let recorder = Recorder()
    recorder.state = Self.state(draft: ComposerDraft(bodyText: "deploy"))
    recorder.deliveryResult = .unavailable(.terminalPasteNotRunning)
    recorder.onDeliver = {
      recorder.state?.presentation = ComposerPresentationState(
        isVisible: false,
        drawerState: .expanded,
        sendError: nil,
        focusRequestNonce: 9
      )
    }
    let handlers = Self.handlers(recorder)

    Self.expectUnavailable(
      handlers.send(ActionRequest(id: "composer.send"), Self.context, .none),
      "terminal_paste_not_running"
    )
    expectEqual(
      recorder.presentations.last?.presentation,
      ComposerPresentationState(
        isVisible: false,
        drawerState: .expanded,
        sendError: .deliveryUnavailable(diagnosticCode: .terminalPasteNotRunning),
        focusRequestNonce: 9
      )
    )
  }

  @Test
  func failedDeliveryPreservesNewerPresentationFields() {
    let recorder = Recorder()
    recorder.state = Self.state(draft: ComposerDraft(bodyText: "deploy"))
    recorder.deliveryResult = .failed(.terminalPasteboardWriteFailed)
    recorder.onDeliver = {
      recorder.state?.presentation = ComposerPresentationState(
        isVisible: false,
        drawerState: .expanded,
        sendError: nil,
        focusRequestNonce: 11
      )
    }
    let handlers = Self.handlers(recorder)

    Self.expectFailed(
      handlers.send(ActionRequest(id: "composer.send"), Self.context, .none),
      "terminal_pasteboard_write_failed"
    )
    expectEqual(
      recorder.presentations.last?.presentation,
      ComposerPresentationState(
        isVisible: false,
        drawerState: .expanded,
        sendError: .deliveryFailed(diagnosticCode: .terminalPasteboardWriteFailed),
        focusRequestNonce: 11
      )
    )
  }

  @Test
  func sendErrorsPreserveDraftSizeAndVisibilityWithBoundedInlineError() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder)
    let draft = ComposerDraft(bodyText: "deploy", sourceComments: [Self.comment()])

    recorder.state = Self.state(
      draft: draft,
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
    expectTrue(recorder.clearedDrafts.isEmpty)
    expectTrue(recorder.clearedSubmissions.isEmpty)
    expectEqual(recorder.state?.draft, draft)
    expectEqual(recorder.state?.draft.sourceComments.map(\.id), draft.sourceComments.map(\.id))

    recorder.state = Self.state(
      draft: draft,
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
    expectTrue(recorder.clearedDrafts.isEmpty)
    expectTrue(recorder.clearedSubmissions.isEmpty)
    expectEqual(recorder.state?.draft, draft)

    recorder.state = Self.state(
      draft: draft,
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
    expectTrue(recorder.clearedDrafts.isEmpty)
    expectTrue(recorder.clearedSubmissions.isEmpty)
    expectEqual(recorder.state?.draft, draft)
  }

  @Test
  func copyIncludesFormattedCommentsWithoutTargetOrDraftMutation() {
    let recorder = Recorder()
    let draft = ComposerDraft(
      bodyText: "Review this", sourceComments: [Self.comment(text: "first\nsecond")])
    recorder.state = Self.state(
      draft: draft, targetAvailability: .unavailable(.noTerminalLikeTarget))
    let originalState = recorder.state
    let handlers = Self.handlers(recorder)
    let request = ActionRequest(id: "composer.copy")

    expectEqual(handlers.copyAvailability(request, Self.context), .available)
    expectEqual(handlers.copy(request, Self.context, .none), Self.success("composer.copy"))
    expectEqual(
      recorder.copiedTexts,
      ["Review this\n\nComments:\n- /repo/Sources/App.swift:L7-L9\n  first\n  second"])
    expectEqual(recorder.state, originalState)
    expectTrue(recorder.presentations.isEmpty)
    expectTrue(recorder.submissions.isEmpty)
    expectTrue(recorder.clearedDrafts.isEmpty)
    expectTrue(recorder.clearedSubmissions.isEmpty)
  }

  @Test
  func copySupportsCommentOnlyDraftAndReportsWriteFailure() {
    let recorder = Recorder()
    let draft = ComposerDraft(sourceComments: [Self.comment()])
    recorder.state = Self.state(draft: draft)
    recorder.copySucceeds = false
    let handlers = Self.handlers(recorder)
    let request = ActionRequest(id: "composer.copy")

    expectEqual(handlers.copyAvailability(request, Self.context), .available)
    Self.expectFailed(handlers.copy(request, Self.context, .none), "composer_copy_failed")
    expectEqual(recorder.copiedTexts, [draft.renderableText])
    expectEqual(recorder.state?.draft, draft)
  }

  @Test
  func copyRejectsMissingAndEmptyDraftsWithoutWritingClipboard() {
    let recorder = Recorder()
    let handlers = Self.handlers(recorder)
    let request = ActionRequest(id: "composer.copy")
    Self.expectUnavailable(handlers.copyAvailability(request, Self.context), "no_workspace_tab")
    Self.expectUnavailable(handlers.copy(request, Self.context, .none), "no_workspace_tab")
    recorder.state = Self.state(draft: ComposerDraft(bodyText: " \n\t"))
    Self.expectUnavailable(handlers.copyAvailability(request, Self.context), "composer_empty_draft")
    Self.expectUnavailable(handlers.copy(request, Self.context, .none), "composer_empty_draft")
    expectTrue(recorder.copiedTexts.isEmpty)
  }

  private static let actionIDs: [ActionID] = [
    "composer.toggle",
    "composer.expand",
    "composer.compact",
    "composer.send",
    "composer.clear",
    "composer.copy",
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

  private static func comment(
    id: ComposerSourceCommentID = ComposerSourceCommentID("comment-1"),
    text: String = "explain this"
  ) -> ComposerSourceComment {
    try! ComposerSourceComment(
      id: id,
      location: LocalFileLocation(path: "/repo/Sources/App.swift", rootPath: "/repo"),
      lineRange: ComposerSourceLineRange(startLine: 7, endLine: 9),
      selectedText: "private sentinel",
      commentText: text
    )
  }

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
      clearDraft: recorder.clearDraft,
      clearSubmittedDraft: recorder.clearSubmittedDraft,
      deliver: recorder.deliver,
      copyToPasteboard: recorder.copyToPasteboard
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

  private static func expectUnavailable(_ result: ActionDispatchResult, _ code: String) {
    guard case .unavailable(let unavailable) = result else {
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
    var copiedTexts: [String] = []
    var copySucceeds = true
    var deliveryResult = ComposerSendDeliveryResult.delivered
    var presentations: [PresentationUpdate] = []
    var clearedDrafts: [WorkspaceTabID] = []
    var clearedSubmissions: [DraftUpdate] = []
    var submissions: [ComposerSendSubmission] = []
    var onDeliver: (() throws -> Void)?

    func copyToPasteboard(_ text: String) -> Bool {
      copiedTexts.append(text)
      return copySucceeds
    }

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

    func clearDraft(_ workspaceTabID: WorkspaceTabID) -> ComposerActionUpdateResult {
      clearedDrafts.append(workspaceTabID)
      state?.draft = ComposerDraft()
      return .updated
    }

    func clearSubmittedDraft(
      _ workspaceTabID: WorkspaceTabID,
      _ submittedDraft: ComposerDraft
    ) -> ComposerActionUpdateResult {
      clearedSubmissions.append(DraftUpdate(tabID: workspaceTabID, draft: submittedDraft))
      if state?.draft == submittedDraft {
        state?.draft = ComposerDraft()
      }
      return .updated
    }

    func deliver(_ submission: ComposerSendSubmission) -> ComposerSendDeliveryResult {
      submissions.append(submission)
      try! onDeliver?()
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
  var draft: ComposerDraft
}

private enum DraftMutation: String, CaseIterable {
  case body
  case addComment
  case updateComment
  case deleteComment
  case removeAllComments

  func applying(to draft: ComposerDraft) throws -> ComposerDraft {
    var changed = draft
    switch self {
    case .body:
      changed.bodyText = "new body"
    case .addComment:
      changed.sourceComments.append(
        try ComposerSourceComment(
          id: ComposerSourceCommentID("comment-2"),
          location: LocalFileLocation(path: "/repo/Other.swift", rootPath: "/repo"),
          lineRange: ComposerSourceLineRange(startLine: 2, endLine: 2),
          selectedText: "new selection",
          commentText: "new comment"
        ))
    case .updateComment:
      changed.sourceComments[0] = try changed.sourceComments[0].updatingCommentText("updated")
    case .deleteComment, .removeAllComments:
      changed.sourceComments.removeAll()
    }
    return changed
  }
}
