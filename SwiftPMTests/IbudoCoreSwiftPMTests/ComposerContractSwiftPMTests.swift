import IbudoCore
import Testing

@Suite("ComposerContractSwiftPMTests")
struct ComposerContractSwiftPMTests {
  @Test
  func draftPreservesRenderableBodyTextAndTrimsOnlyForAuthorContent() {
    let draft = ComposerDraft(bodyText: "  run tests\n")

    #expect(draft.renderableBodyText == "  run tests\n")
    #expect(draft.hasAuthorContent)
    #expect(!ComposerDraft(bodyText: " \n\t ").hasAuthorContent)
  }

  @Test
  func sourceCommentsCountAsAuthorContentWithoutChangingBodyText() throws {
    let comment = try ComposerSourceComment(
      id: ComposerSourceCommentID("comment-1"),
      location: LocalFileLocation(path: "/workspace/Sources/App.swift"),
      lineRange: ComposerSourceLineRange(startLine: 10, endLine: 10),
      selectedText: "let value = 1",
      commentText: "rename this value"
    )
    let draft = ComposerDraft(bodyText: " \n", sourceComments: [comment])

    #expect(draft.hasAuthorContent)
    #expect(draft.bodyText == " \n")
    #expect(draft.renderableBodyText == " \n")
    #expect(ComposerDraft().sourceComments == [])
  }

  @Test
  func presentationStateExposesExplicitDrawerStates() {
    #expect(ComposerPresentationState(drawerState: .compact).drawerState == .compact)
    #expect(ComposerPresentationState(drawerState: .expanded).drawerState == .expanded)
  }

  @Test
  func presentationStateDefaultsToHiddenWithNoSendErrorOrFocusRequest() {
    let presentation = ComposerPresentationState()

    #expect(presentation.isVisible == false)
    #expect(presentation.drawerState == .compact)
    #expect(presentation.sendError == nil)
    #expect(presentation.focusRequestNonce == 0)
  }

  @Test
  func sendErrorStatesExposeBoundedDiagnosticCodes() {
    #expect(
      ComposerSendErrorState.targetUnavailable(.noTerminalLikeTarget).diagnosticCode == nil
    )
    #expect(
      ComposerSendErrorState.deliveryUnavailable(
        diagnosticCode: .terminalPasteNotRunning
      ).diagnosticCode == "terminal_paste_not_running"
    )
    #expect(
      ComposerSendErrorState.deliveryFailed(
        diagnosticCode: .terminalPasteBindingFailed
      ).diagnosticCode == "terminal_paste_binding_failed"
    )
  }

  @Test
  func unavailableReasonsKeepStableRawValues() {
    #expect(ComposerTargetUnavailableReason.noWorkspaceTab.rawValue == "no_workspace_tab")
    #expect(
      ComposerTargetUnavailableReason.noTerminalLikeTarget.rawValue == "no_terminal_like_target"
    )
    #expect(
      ComposerTargetUnavailableReason.staleTerminalLikeTarget.rawValue
        == "stale_terminal_like_target"
    )
  }

  @Test
  func capabilityNamesKeepStableRawValues() {
    #expect(ComposerTargetCapability.acceptsText.rawValue == "acceptsText")
    #expect(ComposerTargetCapability.acceptsPaste.rawValue == "acceptsPaste")
    #expect(
      ComposerTargetCapability.needsTerminalPasteEncoding.rawValue
        == "needsTerminalPasteEncoding"
    )
    #expect(ComposerTargetCapability.canAppendReturn.rawValue == "canAppendReturn")
    #expect(ComposerTargetCapability.canClearPendingInput.rawValue == "canClearPendingInput")
  }

  @Test
  func terminalLikePaneKindsShareInitialCapabilityMatrix() {
    let expected = ComposerTargetCapabilities(
      acceptsText: true,
      acceptsPaste: true,
      needsTerminalPasteEncoding: true,
      canAppendReturn: true,
      canClearPendingInput: false
    )

    #expect(ComposerTargetCapabilities.forPaneKind(.terminal) == expected)
    #expect(ComposerTargetCapabilities.forPaneKind(.sshTerminal) == expected)
    #expect(ComposerTargetCapabilities.forPaneKind(.browser) == nil)
    #expect(ComposerTargetCapabilities.forPaneKind(.filePreview) == nil)
    #expect(ComposerTargetCapabilities.forPaneKind(.changes) == nil)
    #expect(ComposerTargetCapabilities.forPaneKind(.capturedPanel) == nil)
  }

  @Test
  func targetCarriesWorkspaceTabOwnedPaneMetadata() {
    let target = ComposerTarget(
      workspaceTabID: WorkspaceTabID("tab-1"),
      paneContentID: PaneContentID("pane-1"),
      paneIndex: 2,
      paneKind: .terminal,
      displayName: "Terminal",
      localCWD: "/Users/asyl/project",
      capabilities: .terminalLike
    )

    #expect(target.workspaceTabID == WorkspaceTabID("tab-1"))
    #expect(target.paneContentID == PaneContentID("pane-1"))
    #expect(target.paneIndex == 2)
    #expect(target.paneKind == .terminal)
    #expect(target.displayName == "Terminal")
    #expect(target.localCWD == "/Users/asyl/project")
    #expect(target.capabilities == .terminalLike)
  }

  @Test
  func targetAvailabilityDistinguishesAvailableFromUnavailableReasons() {
    let target = ComposerTarget(
      workspaceTabID: WorkspaceTabID("tab-1"),
      paneContentID: PaneContentID("pane-1"),
      paneIndex: 0,
      paneKind: .sshTerminal,
      displayName: "ssh prod",
      localCWD: nil,
      capabilities: .terminalLike
    )

    #expect(ComposerTargetAvailability.available(target).target == target)
    #expect(
      ComposerTargetAvailability.unavailable(.noWorkspaceTab).unavailableReason == .noWorkspaceTab
    )
    #expect(
      ComposerTargetAvailability.unavailable(.noTerminalLikeTarget).unavailableReason
        == .noTerminalLikeTarget
    )
    #expect(
      ComposerTargetAvailability.unavailable(.staleTerminalLikeTarget).unavailableReason
        == .staleTerminalLikeTarget
    )
  }
}
