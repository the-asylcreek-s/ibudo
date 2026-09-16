import Foundation
import IbudoCore
import Testing

@_spi(WorkspaceLifecycle) @testable import IbudoPaneRuntime

@MainActor
struct WorkspaceStoreSwiftPMTests {
  @Test func sshCapabilityProjectionOwnsCurrentSessionAcrossReplacementDegradeAndEnd() throws {
    let store = WorkspaceStore(paneContentIDGenerator: .deterministic(prefix: "pane"))
    let tabStore = try #require(store.selectedWorkspace?.tabStore)
    let tabID = tabStore.selectedTabID
    let created = tabStore.createSSHTerminalPane(
      launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod"),
      in: tabID
    )
    guard case .created(let paneID) = created else {
      Issue.record("Expected SSH pane creation")
      return
    }
    let oldGeneration = SSHCapabilityConnectionGeneration()
    let newGeneration = SSHCapabilityConnectionGeneration()
    let ready = readyCapabilitySnapshot(
      paneID: paneID,
      generation: oldGeneration,
      sessionID: "pane-session-old"
    )

    #expect(tabStore.updateSSHTerminalRemoteCapability(ready, for: paneID))
    #expect(
      tabStore.tabs.flatMap(\.paneContents).first(where: { $0.id == paneID })?
        .sshTerminalContext?.remoteCapabilitySessionID == "pane-session-old"
    )
    #expect(
      tabStore.updateSSHTerminalRemoteCapability(
        SSHRemoteCapabilitySnapshot(paneContentID: paneID, generation: newGeneration),
        for: paneID
      ))
    #expect(!tabStore.updateSSHTerminalRemoteCapability(ready, for: paneID))
    #expect(
      tabStore.tabs.flatMap(\.paneContents).first(where: { $0.id == paneID })?
        .sshTerminalContext?.remoteCapabilitySessionID == nil
    )
    let newReady = readyCapabilitySnapshot(
      paneID: paneID,
      generation: newGeneration,
      sessionID: "pane-session-new"
    )
    #expect(tabStore.updateSSHTerminalRemoteCapability(newReady, for: paneID))
    let degraded = SSHRemoteCapabilityReducer.reduce(
      newReady,
      event: .requiredTransportFailed(
        paneContentID: paneID,
        generation: newGeneration,
        diagnostic: .malformedFrame
      )
    )!
    #expect(tabStore.updateSSHTerminalRemoteCapability(degraded, for: paneID))
    #expect(
      tabStore.tabs.flatMap(\.paneContents).first(where: { $0.id == paneID })?
        .sshTerminalContext?.remoteCapabilitySessionID == "pane-session-new"
    )
    let ended = SSHRemoteCapabilityReducer.reduce(
      degraded,
      event: .owningEnded(paneContentID: paneID, generation: newGeneration)
    )!
    #expect(tabStore.updateSSHTerminalRemoteCapability(ended, for: paneID))

    let context = tabStore.tabs.flatMap(\.paneContents)
      .first(where: { $0.id == paneID })?.sshTerminalContext
    #expect(context?.remoteCapabilityState == .ended)
    #expect(context?.remoteCapabilitySessionID == nil)
    #expect(context?.remoteCapabilitySummary == nil)
    #expect(context?.remoteCapabilityDiagnostic == nil)
  }

  @Test func testDefaultInitializationCreatesSelectedBaseWorkspace() {
    let store = WorkspaceStore(
      idGenerator: .deterministic(prefix: "workspace"),
      tabIDGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane"),
      now: Date(timeIntervalSince1970: 10)
    )

    expectEqual(store.selectedWorkspaceID, WorkspaceStore.defaultWorkspaceID)
    expectEqual(store.workspaces.map(\.id), [WorkspaceStore.defaultWorkspaceID])
    expectEqual(store.selectedWorkspace?.id, WorkspaceStore.defaultWorkspaceID)
    expectEqual(store.selectedWorkspace?.displayIndex, 1)
    expectEqual(store.selectedWorkspace?.name, "base")
    expectEqual(store.selectedWorkspace?.isDefault, true)
  }

  @Test func testBaseWorkspaceCannotBeRenamedOrPlannedForDeletion() {
    let store = WorkspaceStore()

    expectEqual(
      store.renameWorkspace(WorkspaceStore.defaultWorkspaceID, name: "Renamed"),
      .protectedDefault(WorkspaceStore.defaultWorkspaceID)
    )
    let result = store.deletionPlan(for: WorkspaceStore.defaultWorkspaceID)

    expectEqual(result, .protectedDefault(WorkspaceStore.defaultWorkspaceID))
    expectEqual(store.workspaces.map(\.id), [WorkspaceStore.defaultWorkspaceID])
  }

  @Test func testCreateWorkspaceAppendsSelectsAndKeepsIndexesCompact() {
    let store = WorkspaceStore(
      idGenerator: .deterministic(prefix: "workspace"),
      tabIDGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane")
    )

    let result = store.createWorkspace(name: "Feature")

    expectEqual(result, .created(WorkspaceID("workspace-1")))
    expectEqual(store.selectedWorkspaceID, "workspace-1")
    expectEqual(store.workspaces.map(\.id), [WorkspaceStore.defaultWorkspaceID, "workspace-1"])
    expectEqual(store.workspaces.map(\.displayIndex), [1, 2])
    expectEqual(store.workspaces.map(\.name), ["base", "Feature"])
    expectEqual(store.workspaces.map(\.isDefault), [true, false])
  }

  @Test func testSelectingMissingWorkspaceIsNonMutating() {
    let store = WorkspaceStore(idGenerator: .deterministic(prefix: "workspace"))
    _ = store.createWorkspace(name: "Feature")
    let beforeIDs = store.workspaces.map(\.id)
    let beforeIndexes = store.workspaces.map(\.displayIndex)
    let beforeSelection = store.selectedWorkspaceID

    let result = store.selectWorkspace("missing")

    expectEqual(result, .notFound("missing"))
    expectEqual(store.workspaces.map(\.id), beforeIDs)
    expectEqual(store.workspaces.map(\.displayIndex), beforeIndexes)
    expectEqual(store.selectedWorkspaceID, beforeSelection)
  }

  @Test func testNextAndPreviousWorkspaceSelectionWrapsDisplayOrder() {
    let store = WorkspaceStore(idGenerator: .deterministic(prefix: "workspace"))
    _ = store.createWorkspace(name: "One")
    _ = store.createWorkspace(name: "Two")

    expectEqual(store.selectedWorkspaceID, "workspace-2")
    expectEqual(store.selectNextWorkspace(), .selected(WorkspaceStore.defaultWorkspaceID))
    expectEqual(store.selectedWorkspaceID, WorkspaceStore.defaultWorkspaceID)
    expectEqual(store.selectPreviousWorkspace(), .selected("workspace-2"))
    expectEqual(store.selectedWorkspaceID, "workspace-2")
    expectEqual(store.selectPreviousWorkspace(), .selected("workspace-1"))
    expectEqual(store.selectedWorkspaceID, "workspace-1")
    expectEqual(store.selectNextWorkspace(), .selected("workspace-2"))
    expectEqual(store.selectedWorkspaceID, "workspace-2")
  }

  @Test func testNextAndPreviousWorkspaceSelectionDoNotMutateSingleWorkspaceStore() {
    let store = WorkspaceStore(idGenerator: .deterministic(prefix: "workspace"))
    let beforeIDs = store.workspaces.map(\.id)
    let beforeSelection = store.selectedWorkspaceID

    expectEqual(store.selectNextWorkspace(), .singleWorkspace(beforeSelection))
    expectEqual(store.selectPreviousWorkspace(), .singleWorkspace(beforeSelection))
    expectEqual(store.workspaces.map(\.id), beforeIDs)
    expectEqual(store.selectedWorkspaceID, beforeSelection)
  }

  @Test func testRenameWorkspaceUpdatesDisplayMetadataOnly() {
    let store = WorkspaceStore(idGenerator: .deterministic(prefix: "workspace"))
    _ = store.createWorkspace(name: "Feature")
    let beforeID = store.selectedWorkspaceID
    let beforeIndex = store.selectedWorkspace?.displayIndex
    let beforeCreatedAt = store.selectedWorkspace?.createdAt
    let renameDate = Date(timeIntervalSince1970: 20)

    let result = store.renameWorkspace(beforeID, name: "  Focused Work  ", now: renameDate)

    expectEqual(result, .renamed(beforeID))
    expectEqual(store.selectedWorkspace?.id, beforeID)
    expectEqual(store.selectedWorkspace?.displayIndex, beforeIndex)
    expectEqual(store.selectedWorkspace?.createdAt, beforeCreatedAt)
    expectEqual(store.selectedWorkspace?.updatedAt, renameDate)
    expectEqual(store.selectedWorkspace?.name, "Focused Work")
  }

  @Test func testRenameWorkspaceRejectsEmptyMissingAndProtectedBase() {
    let store = WorkspaceStore(idGenerator: .deterministic(prefix: "workspace"))
    _ = store.createWorkspace(name: "Feature")
    let workspaceID = store.selectedWorkspaceID
    let beforeNames = store.workspaces.map(\.name)

    expectEqual(store.renameWorkspace(workspaceID, name: "  \n "), .invalidName)
    expectEqual(store.renameWorkspace("missing", name: "Name"), .notFound("missing"))
    expectEqual(
      store.renameWorkspace(WorkspaceStore.defaultWorkspaceID, name: "Name"),
      .protectedDefault(WorkspaceStore.defaultWorkspaceID)
    )
    expectEqual(store.workspaces.map(\.name), beforeNames)
  }

  @Test func testDeletePlanningDescribesOwnedTabsAndPanesWithoutRemoval() {
    let store = WorkspaceStore(
      idGenerator: .deterministic(prefix: "workspace"),
      tabIDGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane")
    )
    _ = store.createWorkspace(name: "Feature")
    let workspaceID = store.selectedWorkspaceID
    _ = store.selectedTabStore.createTab()
    let ownedTabIDs = store.selectedTabStore.tabs.map(\.id)
    let ownedPaneIDs = store.selectedTabStore.tabs.flatMap(\.paneContents).map(\.id)

    let result = store.deletionPlan(for: workspaceID)

    expectEqual(
      result,
      .planned(
        WorkspaceDeletionPlan(
          workspaceID: workspaceID,
          workspaceTabIDs: ownedTabIDs,
          paneContentIDs: ownedPaneIDs
        )
      )
    )
    expectEqual(store.workspaces.map(\.id), [WorkspaceStore.defaultWorkspaceID, workspaceID])
  }

  @Test func testDeletePlanningRejectsMissingWorkspaceWithoutMutation() {
    let store = WorkspaceStore(idGenerator: .deterministic(prefix: "workspace"))
    _ = store.createWorkspace(name: "Feature")
    let beforeIDs = store.workspaces.map(\.id)
    let beforeSelection = store.selectedWorkspaceID

    let result = store.deletionPlan(for: "missing")

    expectEqual(result, .notFound("missing"))
    expectEqual(store.workspaces.map(\.id), beforeIDs)
    expectEqual(store.selectedWorkspaceID, beforeSelection)
  }

  @Test func testCommitDeletionRejectsMatchingPlanBeforeCleanup() {
    let store = WorkspaceStore(
      idGenerator: .deterministic(prefix: "workspace"),
      tabIDGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane")
    )
    _ = store.createWorkspace(name: "Feature")
    let workspaceID = store.selectedWorkspaceID
    let plan = tryPlanned(store.deletionPlan(for: workspaceID))
    let beforeIDs = store.workspaces.map(\.id)
    let beforeSelection = store.selectedWorkspaceID

    let result = store.commitDeletion(plan)

    expectEqual(result, .cleanupIncomplete(workspaceID))
    expectEqual(store.workspaces.map(\.id), beforeIDs)
    expectEqual(store.selectedWorkspaceID, beforeSelection)
  }

  @Test func testCommitDeletionRequiresMatchingPlanCleanupAndCompactsIndexes() {
    let store = WorkspaceStore(
      idGenerator: .deterministic(prefix: "workspace"),
      tabIDGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane")
    )
    _ = store.createWorkspace(name: "Feature")
    let workspaceID = store.selectedWorkspaceID
    let plan = tryPlanned(store.deletionPlan(for: workspaceID))
    store.selectedTabStore.closeTabsForWorkspaceDeletion()

    let result = store.commitDeletion(plan)

    expectEqual(
      result, .deleted(workspaceID, selectedWorkspaceID: WorkspaceStore.defaultWorkspaceID))
    expectEqual(store.workspaces.map(\.id), [WorkspaceStore.defaultWorkspaceID])
    expectEqual(store.workspaces.map(\.displayIndex), [1])
    expectEqual(store.selectedWorkspaceID, WorkspaceStore.defaultWorkspaceID)
  }

  @Test func testCommitDeletionRejectsStalePlanWithoutMutation() {
    let store = WorkspaceStore(
      idGenerator: .deterministic(prefix: "workspace"),
      tabIDGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane")
    )
    _ = store.createWorkspace(name: "Feature")
    let workspaceID = store.selectedWorkspaceID
    let stalePlan = WorkspaceDeletionPlan(
      workspaceID: workspaceID,
      workspaceTabIDs: ["different-tab"],
      paneContentIDs: []
    )
    let beforeIDs = store.workspaces.map(\.id)
    let beforeSelection = store.selectedWorkspaceID

    let result = store.commitDeletion(stalePlan)

    expectEqual(result, .stalePlan(workspaceID))
    expectEqual(store.workspaces.map(\.id), beforeIDs)
    expectEqual(store.selectedWorkspaceID, beforeSelection)
  }

  @Test func testCommitDeletionRejectsUnplannedPlanAfterCleanup() {
    let store = WorkspaceStore(
      idGenerator: .deterministic(prefix: "workspace"),
      tabIDGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane")
    )
    _ = store.createWorkspace(name: "Feature")
    let workspaceID = store.selectedWorkspaceID
    let stalePlan = WorkspaceDeletionPlan(
      workspaceID: workspaceID,
      workspaceTabIDs: ["different-tab"],
      paneContentIDs: []
    )
    let beforeIDs = store.workspaces.map(\.id)
    let beforeSelection = store.selectedWorkspaceID
    store.selectedTabStore.closeTabsForWorkspaceDeletion()

    let result = store.commitDeletion(stalePlan)

    expectEqual(result, .stalePlan(workspaceID))
    expectEqual(store.workspaces.map(\.id), beforeIDs)
    expectEqual(store.selectedWorkspaceID, beforeSelection)
  }

  @Test func testSelectedDeletionChoosesPreviousNearestWorkspace() {
    let store = WorkspaceStore(idGenerator: .deterministic(prefix: "workspace"))
    _ = store.createWorkspace(name: "One")
    _ = store.createWorkspace(name: "Two")
    let selectedID = store.selectedWorkspaceID
    let plan = tryPlanned(store.deletionPlan(for: selectedID))
    store.selectedTabStore.closeTabsForWorkspaceDeletion()

    let result = store.commitDeletion(plan)

    expectEqual(result, .deleted(selectedID, selectedWorkspaceID: "workspace-1"))
    expectEqual(store.workspaces.map(\.id), [WorkspaceStore.defaultWorkspaceID, "workspace-1"])
    expectEqual(store.workspaces.map(\.displayIndex), [1, 2])
    expectEqual(store.selectedWorkspaceID, "workspace-1")
  }

  @Test func testNonSelectedDeletionPreservesCurrentSelection() {
    let store = WorkspaceStore(idGenerator: .deterministic(prefix: "workspace"))
    _ = store.createWorkspace(name: "One")
    let deletedID = store.selectedWorkspaceID
    _ = store.createWorkspace(name: "Two")
    let selectedID = store.selectedWorkspaceID
    let plan = tryPlanned(store.deletionPlan(for: deletedID))
    store.workspaces
      .first { $0.id == deletedID }?
      .tabStore
      .closeTabsForWorkspaceDeletion()

    let result = store.commitDeletion(plan)

    expectEqual(result, .deleted(deletedID, selectedWorkspaceID: selectedID))
    expectEqual(store.workspaces.map(\.id), [WorkspaceStore.defaultWorkspaceID, selectedID])
    expectEqual(store.workspaces.map(\.displayIndex), [1, 2])
    expectEqual(store.selectedWorkspaceID, selectedID)
  }

  @Test func testEachWorkspaceOwnsDistinctTabStoreWithUniqueTabAndPaneContentIDs() {
    let store = WorkspaceStore(
      idGenerator: .deterministic(prefix: "workspace"),
      tabIDGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane")
    )
    let baseTabStore = store.selectedTabStore
    _ = store.createWorkspace(name: "Feature")
    let featureTabStore = store.selectedTabStore

    #expect(baseTabStore !== featureTabStore)
    expectEqual(Set(store.workspaces.flatMap { $0.tabStore.tabs.map(\.id) }).count, 2)
    expectEqual(
      Set(store.workspaces.flatMap { $0.tabStore.tabs.flatMap(\.paneContents).map(\.id) }).count,
      2
    )
    expectEqual(
      store.workspace(containingTabID: baseTabStore.selectedTabID)?.workspaceID,
      WorkspaceStore.defaultWorkspaceID
    )
    expectEqual(
      (store.workspace(containingPaneContentID: featureTabStore.selectedTab!.paneContents[0].id))?
        .workspaceID,
      "workspace-1"
    )
  }

  @Test func testRepeatingTabIDGeneratorDoesNotCollideAcrossOwnedTabStores() {
    let store = WorkspaceStore(
      idGenerator: .deterministic(prefix: "workspace"),
      tabIDGenerator: WorkspaceTabIDGenerator { _ in "repeated-tab" },
      paneContentIDGenerator: .deterministic(prefix: "pane")
    )

    _ = store.createWorkspace(name: "Feature")
    _ = store.selectedTabStore.createTab()
    let tabIDs = store.workspaces.flatMap { $0.tabStore.tabs.map(\.id) }

    expectEqual(Set(tabIDs).count, tabIDs.count)
    expectEqual(
      store.workspace(containingTabID: "repeated-tab")?.workspaceID,
      WorkspaceStore.defaultWorkspaceID
    )
  }

  @Test func testRepeatingPaneContentIDGeneratorDoesNotCollideAcrossOwnedTabStores() {
    let store = WorkspaceStore(
      idGenerator: .deterministic(prefix: "workspace"),
      tabIDGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: PaneContentIDGenerator { _ in "repeated-pane" }
    )

    _ = store.createWorkspace(name: "Feature")
    let placeholder = store.selectedTabStore.reservePlaceholderPaneIdentity()
    _ = store.selectedTabStore.applyBonsplitLayoutSnapshot(
      WorkspaceTabLayoutState(
        root: .split(
          SerializedSplitLayoutBranch(
            id: "split-1",
            axis: .horizontal,
            ratio: 0.5,
            first: .leaf(slotID: "slot-1"),
            second: .leaf(slotID: placeholder.slotID)
          )
        ),
        selectedSlotID: placeholder.slotID,
        slotRecords: [
          PaneSlotRecord(
            id: "slot-1",
            contentIDs: [store.selectedTabStore.selectedTab!.paneContents[0].id],
            selectedContentID: store.selectedTabStore.selectedTab!.paneContents[0].id,
            createdAt: Date(timeIntervalSince1970: 1),
            updatedAt: Date(timeIntervalSince1970: 1)
          ),
          PaneSlotRecord(
            id: placeholder.slotID,
            contentIDs: [placeholder.paneContent.id],
            selectedContentID: placeholder.paneContent.id,
            createdAt: Date(timeIntervalSince1970: 2),
            updatedAt: Date(timeIntervalSince1970: 2)
          ),
        ]
      ),
      appendingPaneContent: placeholder.paneContent
    )
    let paneIDs = store.workspaces.flatMap { $0.tabStore.tabs.flatMap(\.paneContents).map(\.id) }

    expectEqual(Set(paneIDs).count, paneIDs.count)
    expectEqual(
      store.workspace(containingPaneContentID: "repeated-pane")?.workspaceID,
      WorkspaceStore.defaultWorkspaceID
    )
  }

  @Test func testPaneSlotIDsRemainScopedToOwningTabLayout() {
    let store = WorkspaceStore(idGenerator: .deterministic(prefix: "workspace"))
    let baseSlotID = store.selectedTabStore.selectedTab?.layoutState.selectedSlotID
    _ = store.createWorkspace(name: "Feature")
    let featureSlotID = store.selectedTabStore.selectedTab?.layoutState.selectedSlotID

    expectEqual(baseSlotID, "slot-1")
    expectEqual(featureSlotID, "slot-1")
    expectEqual(store.workspaces.count, 2)
  }

  @Test func testTabOwnedComposerAndSidebarStateStayOnOwnedWorkspaceTabStore() throws {
    let store = WorkspaceStore(
      idGenerator: .deterministic(prefix: "workspace"),
      tabIDGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane")
    )
    let baseTabID = store.selectedTabStore.selectedTabID
    let baseComment = try ComposerSourceComment(
      id: ComposerSourceCommentID("base-comment"),
      location: LocalFileLocation(path: "/base/Sources/Base.swift", rootPath: "/base"),
      lineRange: ComposerSourceLineRange(startLine: 2, endLine: 3),
      selectedText: "let base = true",
      commentText: "Base comment"
    )
    expectEqual(
      store.selectedTabStore.updateComposerDraftBody("base draft", for: baseTabID),
      .updated(baseTabID)
    )
    expectEqual(
      store.selectedTabStore.addComposerSourceComment(baseComment, for: baseTabID),
      .updated(baseTabID)
    )
    expectEqual(
      store.selectedTabStore.updateComposerPresentation(
        ComposerPresentationState(drawerState: .expanded),
        for: baseTabID
      ),
      .updated(baseTabID)
    )
    store.selectedTabStore.updateSidebarMode(.git, for: baseTabID)
    _ = store.createWorkspace(name: "Feature")
    let featureTabID = store.selectedTabStore.selectedTabID
    let featureComment = try ComposerSourceComment(
      id: ComposerSourceCommentID("feature-comment"),
      location: LocalFileLocation(path: "/feature/Sources/Feature.swift", rootPath: "/feature"),
      lineRange: ComposerSourceLineRange(startLine: 8, endLine: 8),
      selectedText: "let feature = true",
      commentText: "Feature comment"
    )
    expectEqual(
      store.selectedTabStore.updateComposerDraftBody("feature draft", for: featureTabID),
      .updated(featureTabID)
    )
    expectEqual(
      store.selectedTabStore.addComposerSourceComment(featureComment, for: featureTabID),
      .updated(featureTabID)
    )
    expectEqual(
      store.selectedTabStore.updateComposerPresentation(
        ComposerPresentationState(drawerState: .compact),
        for: featureTabID
      ),
      .updated(featureTabID)
    )
    store.selectedTabStore.updateSidebarMode(.ports, for: featureTabID)

    _ = store.selectWorkspace(WorkspaceStore.defaultWorkspaceID)
    expectEqual(
      store.selectedTabStore.selectedTabComposerState?.composerDraft.bodyText,
      "base draft"
    )
    expectEqual(
      store.selectedTabStore.selectedTabComposerState?.composerDraft.sourceComments,
      [baseComment]
    )
    expectEqual(
      store.selectedTabStore.selectedTabComposerState?.presentation.drawerState,
      .expanded
    )
    expectEqual(store.selectedTabStore.selectedTab?.sidebarState.activeMode, .git)

    _ = store.selectWorkspace("workspace-1")
    expectEqual(
      store.selectedTabStore.selectedTabComposerState?.composerDraft.bodyText,
      "feature draft"
    )
    expectEqual(
      store.selectedTabStore.selectedTabComposerState?.composerDraft.sourceComments,
      [featureComment]
    )
    expectEqual(
      store.selectedTabStore.selectedTabComposerState?.presentation.drawerState,
      .compact
    )
    expectEqual(store.selectedTabStore.selectedTab?.sidebarState.activeMode, .ports)
  }

  @Test func testLifecycleRecorderReceivesWorkspaceOperations() {
    let recorder = CapturingWorkspaceLifecycleRecorder()
    let store = WorkspaceStore(
      idGenerator: .deterministic(prefix: "workspace"),
      tabIDGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane"),
      workspaceLifecycleRecorder: recorder
    )

    expectEqual(store.createWorkspace(name: "Feature"), .created("workspace-1"))
    expectEqual(store.selectWorkspace(WorkspaceStore.defaultWorkspaceID), .selected("base"))
    expectEqual(store.selectWorkspace("workspace-1"), .selected("workspace-1"))
    expectEqual(store.renameWorkspace("workspace-1", name: "Renamed"), .renamed("workspace-1"))
    expectEqual(
      store.deletionPlan(for: WorkspaceStore.defaultWorkspaceID), .protectedDefault("base"))
    store.recordDeleteBlocked(
      for: "workspace-1",
      diagnosticCode: "terminal_close_requires_confirmation"
    )
    let plan = tryPlanned(store.deletionPlan(for: "workspace-1"))
    store.selectedTabStore.closeTabsForWorkspaceDeletion()
    expectEqual(store.commitDeletion(plan), .deleted("workspace-1", selectedWorkspaceID: "base"))

    expectEqual(
      recorder.events,
      [
        CapturedWorkspaceLifecycleEvent(
          name: "create",
          workspaceID: "workspace-1",
          index: 2,
          selectedTabID: "tab-2"
        ),
        CapturedWorkspaceLifecycleEvent(
          name: "select",
          workspaceID: "base",
          index: 1,
          selectedTabID: "tab-1"
        ),
        CapturedWorkspaceLifecycleEvent(
          name: "select",
          workspaceID: "workspace-1",
          index: 2,
          selectedTabID: "tab-2"
        ),
        CapturedWorkspaceLifecycleEvent(
          name: "rename",
          workspaceID: "workspace-1",
          index: 2,
          selectedTabID: "tab-2"
        ),
        CapturedWorkspaceLifecycleEvent(
          name: "delete_blocked",
          workspaceID: "base",
          index: 1,
          selectedTabID: "tab-1",
          diagnosticCode: "protected_default"
        ),
        CapturedWorkspaceLifecycleEvent(
          name: "delete_blocked",
          workspaceID: "workspace-1",
          index: 2,
          selectedTabID: "tab-2",
          diagnosticCode: "terminal_close_requires_confirmation"
        ),
        CapturedWorkspaceLifecycleEvent(
          name: "delete_request",
          workspaceID: "workspace-1",
          index: 2,
          selectedTabID: "tab-2"
        ),
        CapturedWorkspaceLifecycleEvent(
          name: "delete",
          workspaceID: "workspace-1",
          index: 2,
          selectedTabID: "tab-2"
        ),
      ]
    )
  }

}

private func readyCapabilitySnapshot(
  paneID: PaneContentID,
  generation: SSHCapabilityConnectionGeneration,
  sessionID: String = "pane-session"
) -> SSHRemoteCapabilitySnapshot {
  let summary = try! SSHRemoteCapabilitySessionSummary(
    protocolCategory: .version1,
    helperVersionCategory: .bundledCompatible,
    capabilities: [.control, .filesystemTransport]
  )
  var snapshot = SSHRemoteCapabilitySnapshot(paneContentID: paneID, generation: generation)
  let events: [SSHRemoteCapabilityEvent] = [
    .evaluationStarted(paneContentID: paneID, generation: generation),
    .probeStarted(paneContentID: paneID, generation: generation),
    .bootstrapStarted(paneContentID: paneID, generation: generation),
    .helperStartBegan(paneContentID: paneID, generation: generation),
    .becameReady(
      paneContentID: paneID,
      generation: generation,
      sessionID: sessionID,
      summary: summary
    ),
  ]
  for event in events {
    snapshot = SSHRemoteCapabilityReducer.reduce(snapshot, event: event)!
  }
  return snapshot
}
