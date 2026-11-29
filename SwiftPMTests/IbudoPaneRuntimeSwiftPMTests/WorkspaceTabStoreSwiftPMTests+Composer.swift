import Foundation
import IbudoCore
import IbudoPaneRuntime
import Testing

extension WorkspaceTabStoreSwiftPMTests {
  @Test func testComposerStateKeepsStringDraftCompatibilityAndExplicitDraftState() {
    var state = ComposerTabState(draft: "legacy draft", isExpanded: true)

    expectEqual(state.draft, "legacy draft")
    expectEqual(state.composerDraft, ComposerDraft(bodyText: "legacy draft"))
    expectEqual(
      state.presentation,
      ComposerPresentationState(isVisible: false, drawerState: .expanded)
    )
    expectEqual(state.isExpanded, true)

    state.draft = "updated legacy draft"
    state.isExpanded = false

    expectEqual(state.draft, "updated legacy draft")
    expectEqual(state.composerDraft, ComposerDraft(bodyText: "updated legacy draft"))
    expectEqual(
      state.presentation,
      ComposerPresentationState(isVisible: false, drawerState: .compact)
    )
  }

  @Test func testLegacyComposerStateUpdatePreservesSourceComments() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let comment = try sourceComment(id: "comment-1", startLine: 3, endLine: 3)
    expectEqual(store.addComposerSourceComment(comment, for: "tab-1"), .updated("tab-1"))

    store.updateComposerState(
      draft: "legacy body",
      isExpanded: true,
      for: "tab-1"
    )

    expectEqual(store.selectedTabComposerState?.composerDraft.bodyText, "legacy body")
    expectEqual(store.selectedTabComposerState?.composerDraft.sourceComments, [comment])
    expectEqual(store.selectedTabComposerProjection?.composerDraft.sourceComments, [comment])
  }

  @Test func testNewTabsStartWithEmptyHiddenCompactComposerState() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))

    expectEqual(store.selectedTabComposerState?.composerDraft, ComposerDraft())
    expectEqual(store.selectedTabComposerState?.presentation, ComposerPresentationState())
    expectEqual(store.selectedTabComposerState?.composerDraft.hasAuthorContent, false)

    expectEqual(store.createTab(), .created("tab-2"))

    expectEqual(store.selectedTabComposerState?.composerDraft, ComposerDraft())
    expectEqual(store.selectedTabComposerState?.presentation, ComposerPresentationState())
  }

  @Test func testDraftBodyPreservesWhitespaceAndAuthorContentIgnoresWhitespaceOnly() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))

    expectEqual(
      store.updateComposerDraftBody("  run tests\n", for: "tab-1"),
      .updated("tab-1")
    )
    expectEqual(store.selectedTabComposerState?.composerDraft.bodyText, "  run tests\n")
    expectEqual(store.selectedTabComposerState?.composerDraft.renderableBodyText, "  run tests\n")
    expectEqual(store.selectedTabComposerState?.composerDraft.hasAuthorContent, true)

    expectEqual(
      store.updateComposerDraftBody(" \n\t ", for: "tab-1"),
      .updated("tab-1")
    )
    expectEqual(store.selectedTabComposerState?.composerDraft.bodyText, " \n\t ")
    expectEqual(store.selectedTabComposerState?.composerDraft.hasAuthorContent, false)
  }

  @Test func testSelectedComposerProjectionReadsDraftPresentationAndTargetAvailability() throws {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane"),
      defaultTerminalCWD: "/workspace"
    )
    expectEqual(
      store.updateComposerDraftBody("session only", for: "tab-1"),
      .updated("tab-1")
    )
    expectEqual(
      store.updateComposerPresentation(
        ComposerPresentationState(drawerState: .expanded),
        for: "tab-1"
      ),
      .updated("tab-1")
    )

    let projection = try #require(store.selectedTabComposerProjection)
    let target = try #require(projection.targetAvailability.target)

    expectEqual(projection.workspaceTabID, "tab-1")
    expectEqual(projection.composerDraft, ComposerDraft(bodyText: "session only"))
    expectEqual(
      projection.presentation,
      ComposerPresentationState(drawerState: .expanded)
    )
    expectEqual(target.workspaceTabID, "tab-1")
    expectEqual(target.paneContentID, "pane-1")
    expectEqual(store.selectedTabComposerState?.composerDraft.bodyText, "session only")
    expectEqual(
      store.selectedTabComposerState?.presentation.drawerState,
      .expanded
    )
  }

  @Test func testComposerOnlyMutationsDoNotUpdatePersistedTabMetadata() {
    let createdAt = Date(timeIntervalSince1970: 10)
    let originalUpdatedAt = Date(timeIntervalSince1970: 20)
    let mutationTime = Date(timeIntervalSince1970: 30)
    let tab = WorkspaceTabRecord(
      id: "tab-1",
      displayIndex: 1,
      fallbackTitle: "Tab 1",
      layoutState: .initial(
        slotID: "slot-1",
        paneContentID: "pane-1",
        now: createdAt
      ),
      paneContents: [
        PaneContentRecord(
          id: "pane-1",
          displayIndex: 1,
          kind: .terminal,
          terminalContext: TerminalPaneContext(requestedCWD: "/workspace"),
          fallbackTitle: "Terminal"
        )
      ],
      focusState: WorkspaceTabFocusState(
        selectedPaneContentID: "pane-1",
        lastFocusedTerminalLikePaneContentID: "pane-1",
        focusHistory: ["pane-1"]
      ),
      createdAt: createdAt,
      updatedAt: originalUpdatedAt
    )
    let store = WorkspaceTabStore(restoredTabs: [tab], selectedTabID: "tab-1")

    expectEqual(
      store.updateComposerDraftBody("session only", for: "tab-1", now: mutationTime),
      .updated("tab-1")
    )
    expectEqual(
      store.updateComposerPresentation(
        ComposerPresentationState(drawerState: .expanded),
        for: "tab-1",
        now: mutationTime
      ),
      .updated("tab-1")
    )
    store.updateComposerState(
      draft: "legacy session only",
      isExpanded: false,
      for: "tab-1",
      now: mutationTime
    )

    expectEqual(store.selectedTab?.updatedAt, originalUpdatedAt)
    expectEqual(store.selectedTabComposerState?.composerDraft.bodyText, "legacy session only")
    expectEqual(
      store.selectedTabComposerState?.presentation,
      ComposerPresentationState(drawerState: .compact)
    )
  }

  @Test func testComposerPresentationStoresVisibilitySendErrorAndFocusNoncePerTab() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    expectEqual(store.createTab(), .created("tab-2"))

    expectEqual(
      store.updateComposerPresentation(
        ComposerPresentationState(
          isVisible: true,
          drawerState: .expanded,
          sendError: .deliveryUnavailable(diagnosticCode: .terminalPasteNotRunning),
          focusRequestNonce: 2
        ),
        for: "tab-1"
      ),
      .updated("tab-1")
    )

    expectEqual(
      store.tabs.first { $0.id == "tab-1" }?.composerState.presentation,
      ComposerPresentationState(
        isVisible: true,
        drawerState: .expanded,
        sendError: .deliveryUnavailable(diagnosticCode: .terminalPasteNotRunning),
        focusRequestNonce: 2
      )
    )
    expectEqual(
      store.tabs.first { $0.id == "tab-2" }?.composerState.presentation,
      ComposerPresentationState()
    )
  }

  @Test func testUpdatingDraftClearsInlineSendError() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    expectEqual(
      store.updateComposerPresentation(
        ComposerPresentationState(
          sendError: .deliveryFailed(diagnosticCode: .terminalPasteBindingFailed)
        ),
        for: "tab-1"
      ),
      .updated("tab-1")
    )

    expectEqual(
      store.updateComposerDraftBody("new text", for: "tab-1"),
      .updated("tab-1")
    )

    expectEqual(store.selectedTabComposerState?.composerDraft.bodyText, "new text")
    expectEqual(store.selectedTabComposerState?.presentation.sendError, nil)
  }

  @Test func testConditionalSubmittedDraftClearOnlyClearsMatchingBodyInSubmittedTab() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    expectEqual(store.createTab(), .created("tab-2"))
    expectEqual(store.updateComposerDraftBody("first", for: "tab-1"), .updated("tab-1"))
    expectEqual(store.updateComposerDraftBody("second", for: "tab-2"), .updated("tab-2"))

    expectEqual(
      store.clearComposerDraftBody(
        matchingSubmittedBody: "stale",
        forSubmittedTabID: "tab-1"
      ),
      .updated("tab-1")
    )
    expectEqual(
      store.tabs.first { $0.id == "tab-1" }?.composerState.composerDraft.bodyText,
      "first"
    )

    expectEqual(
      store.clearComposerDraftBody(
        matchingSubmittedBody: "first",
        forSubmittedTabID: "tab-1"
      ),
      .updated("tab-1")
    )
    expectEqual(
      store.tabs.first { $0.id == "tab-1" }?.composerState.composerDraft.bodyText,
      ""
    )
    expectEqual(
      store.tabs.first { $0.id == "tab-2" }?.composerState.composerDraft.bodyText,
      "second"
    )
  }

  @Test func testServerProjectionAndSubmittedBodyClearPreserveConcurrentChanges() throws {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let submitted = try sourceComment(id: "submitted", startLine: 1, endLine: 1)
    let concurrent = try sourceComment(id: "concurrent", startLine: 1, endLine: 1)
    let tabID = store.selectedTabID
    let presentation = ComposerPresentationState(isVisible: true, drawerState: .expanded, focusRequestNonce: 7)
    store.updateComposerPresentation(presentation, for: tabID)
    store.updateComposerDraftBody("submitted body", for: tabID)
    #expect(store.projectComposerSourceComments([submitted], for: tabID))
    let sent = try #require(store.selectedTabComposerState?.composerDraft)
    store.updateComposerDraftBody("new body", for: tabID)
    #expect(store.projectComposerSourceComments([submitted, concurrent], for: tabID))

    store.clearComposerDraftBody(matchingSubmittedBody: sent.bodyText, forSubmittedTabID: tabID)
    let sentIDs = sent.sourceComments.map(\.id)
    #expect(sentIDs == [submitted.id])
    #expect(store.projectComposerSourceComments([concurrent], for: tabID))
    #expect(store.selectedTabComposerState?.composerDraft == ComposerDraft(
      bodyText: "new body", sourceComments: [concurrent]))
    #expect(store.selectedTabComposerState?.presentation == presentation)
    #expect(!store.projectComposerSourceComments([concurrent], for: tabID))
  }

  @Test func testUpdatingOneTabDraftDoesNotMutateAnotherTabDraft() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    expectEqual(store.createTab(), .created("tab-2"))

    expectEqual(
      store.updateComposerDraftBody("second draft", for: "tab-2"),
      .updated("tab-2")
    )
    expectEqual(
      store.updateComposerDraftBody("first draft", for: "tab-1"),
      .updated("tab-1")
    )

    expectEqual(
      store.tabs.first { $0.id == "tab-1" }?.composerState.composerDraft.bodyText,
      "first draft"
    )
    expectEqual(
      store.tabs.first { $0.id == "tab-2" }?.composerState.composerDraft.bodyText,
      "second draft"
    )
  }

  @Test func testDrawerPresentationChangesPreserveDraftBodyTextAndStayTabScoped() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    expectEqual(store.createTab(), .created("tab-2"))
    expectEqual(
      store.updateComposerDraftBody("first draft", for: "tab-1"),
      .updated("tab-1")
    )
    expectEqual(
      store.updateComposerDraftBody("second draft", for: "tab-2"),
      .updated("tab-2")
    )

    expectEqual(
      store.updateComposerPresentation(
        ComposerPresentationState(drawerState: .expanded),
        for: "tab-1"
      ),
      .updated("tab-1")
    )
    expectEqual(
      store.updateComposerPresentation(
        ComposerPresentationState(drawerState: .compact),
        for: "tab-1"
      ),
      .updated("tab-1")
    )

    expectEqual(
      store.tabs.first { $0.id == "tab-1" }?.composerState.composerDraft.bodyText,
      "first draft"
    )
    expectEqual(
      store.tabs.first { $0.id == "tab-1" }?.composerState.presentation.drawerState,
      .compact
    )
    expectEqual(
      store.tabs.first { $0.id == "tab-2" }?.composerState.composerDraft.bodyText,
      "second draft"
    )
    expectEqual(
      store.tabs.first { $0.id == "tab-2" }?.composerState.presentation.drawerState,
      .compact
    )
  }

  @Test func testClearingDraftBodyPreservesFocusAndPresentation() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let focusBefore = store.selectedTab?.focusState
    expectEqual(
      store.updateComposerDraftBody("keep focus", for: "tab-1"),
      .updated("tab-1")
    )
    expectEqual(
      store.updateComposerPresentation(
        ComposerPresentationState(drawerState: .expanded),
        for: "tab-1"
      ),
      .updated("tab-1")
    )

    expectEqual(store.clearComposerDraftBody(for: "tab-1"), .updated("tab-1"))

    expectEqual(store.selectedTab?.composerState.composerDraft, ComposerDraft())
    expectEqual(
      store.selectedTab?.composerState.presentation,
      ComposerPresentationState(drawerState: .expanded)
    )
    expectEqual(store.selectedTab?.focusState, focusBefore)
  }

  @Test func testMissingComposerMutationsDoNotChangeTabs() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let beforeTabs = store.tabs

    expectEqual(
      store.updateComposerDraftBody("missing", for: "missing-tab"),
      .tabNotFound("missing-tab")
    )
    expectEqual(
      store.updateComposerPresentation(
        ComposerPresentationState(drawerState: .expanded),
        for: "missing-tab"
      ),
      .tabNotFound("missing-tab")
    )
    expectEqual(
      store.clearComposerDraftBody(for: "missing-tab"),
      .tabNotFound("missing-tab")
    )

    expectEqual(store.tabs, beforeTabs)
  }

  @Test func testSelectedComposerTargetResolvesFocusedLocalTerminal() throws {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane"),
      defaultTerminalCWD: "/requested"
    )
    #expect(store.recordTerminalReportedCWD("/reported", for: "pane-1"))
    #expect(store.recordTerminalProgramTitle("vim", for: "pane-1"))

    let target = try #require(store.selectedTabComposerTargetAvailability.target)

    expectEqual(target.workspaceTabID, "tab-1")
    expectEqual(target.paneContentID, "pane-1")
    expectEqual(target.paneIndex, 1)
    expectEqual(target.paneKind, .terminal)
    expectEqual(target.displayName, "Terminal 1 - vim")
    expectEqual(target.localCWD, "/reported")
    expectEqual(target.capabilities, .terminalLike)
  }

  @Test func testSelectedComposerTargetResolvesFocusedSSHTerminalWithoutRemoteCWD() throws {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane"),
      defaultTerminalCWD: "/local"
    )
    let result = store.createSSHTerminalPane(
      launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "build-box", username: "deploy")
    )
    guard case .created(let paneID) = result else {
      Issue.record("Expected SSH pane creation, got \(result)")
      return
    }
    #expect(store.recordSSHTerminalProgramTitle("top", for: paneID))

    let target = try #require(store.selectedTabComposerTargetAvailability.target)

    expectEqual(target.workspaceTabID, "tab-1")
    expectEqual(target.paneContentID, paneID)
    expectEqual(target.paneIndex, 2)
    expectEqual(target.paneKind, .sshTerminal)
    expectEqual(target.displayName, "SSH 2 - top")
    expectEqual(target.localCWD, nil)
    expectEqual(target.capabilities, .terminalLike)
  }

  @Test func testComposerTargetKeepsLastTerminalLikeWhenNonTerminalPaneIsFocused() throws {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane"),
      defaultTerminalCWD: "/workspace"
    )
    let result = store.createOrFocusLocalFilePreviewPane(
      location: try LocalFileLocation(path: "/workspace/README.md")
    )
    guard case .created = result else {
      Issue.record("Expected preview pane creation, got \(result)")
      return
    }

    let target = try #require(store.selectedTabComposerTargetAvailability.target)

    expectEqual(store.selectedTab?.focusState.selectedPaneContentID, "pane-2")
    expectEqual(target.paneContentID, "pane-1")
    expectEqual(target.paneKind, .terminal)
    expectEqual(target.localCWD, "/workspace")
  }

  @Test func testComposerTargetIsUnavailableForNonTerminalOnlyTab() {
    let tab = WorkspaceTabRecord(
      id: "tab-1",
      displayIndex: 1,
      fallbackTitle: "Tab 1",
      layoutState: .initial(
        slotID: "slot-1",
        paneContentID: "browser-pane",
        now: Date(timeIntervalSince1970: 1)
      ),
      paneContents: [
        PaneContentRecord(
          id: "browser-pane",
          displayIndex: 1,
          kind: .browser,
          fallbackTitle: "Web Pane"
        )
      ],
      focusState: WorkspaceTabFocusState(
        selectedPaneContentID: "browser-pane",
        focusHistory: ["browser-pane"]
      ),
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 1)
    )
    let store = WorkspaceTabStore(restoredTabs: [tab], selectedTabID: "tab-1")

    expectEqual(
      store.selectedTabComposerTargetAvailability,
      .unavailable(.noTerminalLikeTarget)
    )
  }

  @Test func testExplicitComposerTargetResolutionReportsMissingWorkspaceTab() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))

    expectEqual(
      store.composerTargetAvailability(for: "missing-tab"),
      .unavailable(.noWorkspaceTab)
    )
  }

  @Test func testComposerTargetReportsStaleTerminalLikeID() {
    let tab = WorkspaceTabRecord(
      id: "tab-1",
      displayIndex: 1,
      fallbackTitle: "Tab 1",
      layoutState: .initial(
        slotID: "slot-1",
        paneContentID: "browser-pane",
        now: Date(timeIntervalSince1970: 1)
      ),
      paneContents: [
        PaneContentRecord(
          id: "browser-pane",
          displayIndex: 1,
          kind: .browser,
          fallbackTitle: "Web Pane"
        )
      ],
      focusState: WorkspaceTabFocusState(
        selectedPaneContentID: "browser-pane",
        lastFocusedTerminalLikePaneContentID: "closed-terminal",
        focusHistory: ["browser-pane", "closed-terminal"]
      ),
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 1)
    )
    let store = WorkspaceTabStore(restoredTabs: [tab], selectedTabID: "tab-1")

    expectEqual(
      store.selectedTabComposerTargetAvailability,
      .unavailable(.staleTerminalLikeTarget)
    )
  }

  @Test func testClosingLastTerminalLikeTargetFallsBackThroughExistingFocusPruning() throws {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane"),
      defaultTerminalCWD: "/workspace"
    )
    let placeholder = store.reservePlaceholderPaneIdentity()
    expectEqual(
      store.applyBonsplitLayoutSnapshot(
        oneSlotStackSnapshot(secondPaneID: placeholder.paneContent.id),
        appendingPaneContent: placeholder.paneContent
      ),
      .applied("tab-1")
    )
    expectEqual(store.focusPaneContent("pane-2", in: "tab-1"), .focused("pane-2"))

    expectEqual(
      store.closePaneContent("pane-2", in: "tab-1"),
      .closed(closedPaneContentID: "pane-2", selectedPaneContentID: "pane-1")
    )

    let target = try #require(store.selectedTabComposerTargetAvailability.target)
    expectEqual(target.paneContentID, "pane-1")
    expectEqual(target.paneKind, .terminal)
  }

  @Test func testExplicitComposerTargetResolutionDoesNotLeakAcrossTabs() throws {
    let tabWithTerminal = WorkspaceTabRecord(
      id: "tab-1",
      displayIndex: 1,
      fallbackTitle: "Tab 1",
      layoutState: .initial(
        slotID: "slot-1",
        paneContentID: "terminal-pane",
        now: Date(timeIntervalSince1970: 1)
      ),
      paneContents: [
        PaneContentRecord(
          id: "terminal-pane",
          displayIndex: 1,
          kind: .terminal,
          terminalContext: TerminalPaneContext(requestedCWD: "/tab-1"),
          fallbackTitle: "Terminal"
        )
      ],
      focusState: WorkspaceTabFocusState(
        selectedPaneContentID: "terminal-pane",
        lastFocusedTerminalLikePaneContentID: "terminal-pane",
        focusHistory: ["terminal-pane"]
      ),
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 1)
    )
    let tabWithStaleCrossTabID = WorkspaceTabRecord(
      id: "tab-2",
      displayIndex: 2,
      fallbackTitle: "Tab 2",
      layoutState: .initial(
        slotID: "slot-2",
        paneContentID: "browser-pane",
        now: Date(timeIntervalSince1970: 2)
      ),
      paneContents: [
        PaneContentRecord(
          id: "browser-pane",
          displayIndex: 1,
          kind: .browser,
          fallbackTitle: "Web Pane"
        )
      ],
      focusState: WorkspaceTabFocusState(
        selectedPaneContentID: "browser-pane",
        lastFocusedTerminalLikePaneContentID: "terminal-pane",
        focusHistory: ["browser-pane", "terminal-pane"]
      ),
      createdAt: Date(timeIntervalSince1970: 2),
      updatedAt: Date(timeIntervalSince1970: 2)
    )
    let store = WorkspaceTabStore(
      restoredTabs: [tabWithTerminal, tabWithStaleCrossTabID],
      selectedTabID: "tab-2"
    )

    expectEqual(
      store.selectedTabComposerTargetAvailability,
      .unavailable(.staleTerminalLikeTarget)
    )
    let tabOneTarget = try #require(store.composerTargetAvailability(for: "tab-1").target)
    expectEqual(tabOneTarget.workspaceTabID, "tab-1")
    expectEqual(tabOneTarget.paneContentID, "terminal-pane")
  }
}
