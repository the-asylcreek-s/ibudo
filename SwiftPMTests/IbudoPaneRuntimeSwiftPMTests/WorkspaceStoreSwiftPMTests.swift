import Foundation
import IbudoCore
@_spi(WorkspaceLifecycle) @testable import IbudoPaneRuntime
import Testing

@MainActor
struct WorkspaceStoreSwiftPMTests {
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

  @Test func testTabOwnedComposerAndSidebarStateStayOnOwnedWorkspaceTabStore() {
    let store = WorkspaceStore(
      idGenerator: .deterministic(prefix: "workspace"),
      tabIDGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane")
    )
    let baseTabID = store.selectedTabStore.selectedTabID
    expectEqual(
      store.selectedTabStore.updateComposerDraftBody("base draft", for: baseTabID),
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
    expectEqual(
      store.selectedTabStore.updateComposerDraftBody("feature draft", for: featureTabID),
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

  @Test func testRestoredInitializationBuildsMultiWorkspaceStoreWithOwnedTabStores() {
    let now = Date(timeIntervalSince1970: 1)
    let store = WorkspaceStore(
      restoredWorkspaces: [
        restoredWorkspace(
          id: "base",
          name: "base",
          isDefault: true,
          displayIndex: 1,
          selectedTabID: "tab-1",
          tab: restoredTab(tabID: "tab-1", paneID: "pane-1", slotID: "slot-1", now: now)
        ),
        restoredWorkspace(
          id: "workspace-2",
          name: "Feature",
          isDefault: false,
          displayIndex: 2,
          selectedTabID: "tab-9",
          tab: restoredTab(
            tabID: "tab-9",
            paneID: "pane-9",
            slotID: "slot-9",
            focusPaneID: "pane-9",
            sidebar: RightSidebarTabState(activeMode: .ports, isVisible: false),
            now: now
          )
        ),
      ],
      selectedWorkspaceID: "workspace-2",
      idGenerator: .deterministic(prefix: "workspace"),
      tabIDGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane"),
      defaultTerminalCWD: "/repo",
      now: now
    )

    expectEqual(store.workspaces.map(\.id), ["base", "workspace-2"])
    expectEqual(store.workspaces.map(\.displayIndex), [1, 2])
    expectEqual(store.workspaces.map(\.name), ["base", "Feature"])
    expectEqual(store.workspaces.map(\.isDefault), [true, false])
    expectEqual(store.selectedWorkspaceID, "workspace-2")
    expectEqual(store.workspaces[0].tabStore.selectedTabID, "tab-1")
    expectEqual(store.workspaces[1].tabStore.selectedTabID, "tab-9")
    #expect(store.workspaces[0].tabStore !== store.workspaces[1].tabStore)
    expectEqual(store.workspaces[1].tabStore.selectedTab?.focusState.selectedPaneContentID, "pane-9")
    expectEqual(store.workspaces[1].tabStore.selectedTab?.sidebarState.activeMode, .ports)
    expectEqual(store.workspaces[1].tabStore.selectedTab?.sidebarState.isVisible, false)
  }

  @Test func testRestoredInitializationFallsBackToBaseWhenSelectedWorkspaceIsMissing() {
    let now = Date(timeIntervalSince1970: 1)
    let store = WorkspaceStore(
      restoredWorkspaces: [
        restoredWorkspace(
          id: "base",
          name: "base",
          isDefault: true,
          displayIndex: 1,
          selectedTabID: "tab-1",
          tab: restoredTab(tabID: "tab-1", paneID: "pane-1", slotID: "slot-1", now: now)
        ),
        restoredWorkspace(
          id: "workspace-2",
          name: "Feature",
          isDefault: false,
          displayIndex: 2,
          selectedTabID: "tab-2",
          tab: restoredTab(tabID: "tab-2", paneID: "pane-2", slotID: "slot-2", now: now)
        ),
      ],
      selectedWorkspaceID: "missing",
      now: now
    )

    expectEqual(store.selectedWorkspaceID, WorkspaceStore.defaultWorkspaceID)
    expectEqual(store.selectedWorkspace?.id, WorkspaceStore.defaultWorkspaceID)
  }

  @Test func testRestoredInitializationRecoversCanonicalBaseWhenPlanOmitsBase() {
    let now = Date(timeIntervalSince1970: 1)
    let store = WorkspaceStore(
      restoredWorkspaces: [
        restoredWorkspace(
          id: "workspace-1",
          name: "Feature",
          isDefault: false,
          displayIndex: 8,
          selectedTabID: "tab-8",
          tab: restoredTab(tabID: "tab-8", paneID: "pane-8", slotID: "slot-8", now: now)
        )
      ],
      selectedWorkspaceID: "workspace-1",
      now: now
    )

    expectEqual(store.workspaces.map(\.id), ["base", "workspace-1"])
    expectEqual(store.workspaces.map(\.displayIndex), [1, 2])
    expectEqual(store.workspaces.map(\.isDefault), [true, false])
    expectEqual(store.workspaces[0].name, "base")
    expectEqual(store.selectedWorkspaceID, "workspace-1")
  }

  @Test func testRestoredInitializationDoesNotRecoverMissingSelectedWorkspace() {
    let now = Date(timeIntervalSince1970: 1)
    let store = WorkspaceStore(
      restoredWorkspaces: [
        restoredWorkspace(
          id: "base",
          name: "base",
          isDefault: true,
          displayIndex: 1,
          selectedTabID: "tab-1",
          tab: restoredTab(tabID: "tab-1", paneID: "pane-1", slotID: "slot-1", now: now)
        )
      ],
      selectedWorkspaceID: "workspace-1",
      now: now
    )

    expectEqual(store.workspaces.map(\.id), ["base"])
    expectEqual(store.workspaces.map(\.displayIndex), [1])
    expectEqual(store.selectedWorkspaceID, WorkspaceStore.defaultWorkspaceID)
  }

  @Test func testRestoredInitializationRecoversPresentNonDefaultEmptyWorkspace() {
    let now = Date(timeIntervalSince1970: 1)
    let store = WorkspaceStore(
      restoredWorkspaces: [
        restoredWorkspace(
          id: "base",
          name: "base",
          isDefault: true,
          displayIndex: 1,
          selectedTabID: "tab-1",
          tab: restoredTab(tabID: "tab-1", paneID: "pane-1", slotID: "slot-1", now: now)
        ),
        restoredWorkspace(
          id: "workspace-1",
          name: "Recovered",
          isDefault: false,
          displayIndex: 2,
          selectedTabID: "missing-tab",
          tabs: [],
          now: now
        ),
      ],
      selectedWorkspaceID: "workspace-1",
      now: now
    )

    expectEqual(store.workspaces.map(\.id), ["base", "workspace-1"])
    expectEqual(store.workspaces.map(\.displayIndex), [1, 2])
    expectEqual(store.workspaces[1].name, "Recovered")
    expectEqual(store.workspaces[1].isDefault, false)
    expectEqual(store.workspaces[1].tabStore.tabs.count, 1)
    #expect(store.workspaces[1].tabStore.selectedTabID.rawValue.hasPrefix("tab-restored-"))
    expectEqual(
      store.workspaces[1].tabStore.selectedTab?.paneContents.count,
      1
    )
    #expect(
      store.workspaces[1].tabStore.selectedTab?.paneContents[0].id.rawValue.hasPrefix(
        "pane-restored-") == true
    )
    expectEqual(store.selectedWorkspaceID, "workspace-1")
  }

  @Test func testRestoredInitializationRecoversEmptyCanonicalBaseWorkspace() {
    let now = Date(timeIntervalSince1970: 1)
    let store = WorkspaceStore(
      restoredWorkspaces: [
        restoredWorkspace(
          id: "base",
          name: "base",
          isDefault: true,
          displayIndex: 1,
          selectedTabID: "missing-tab",
          tabs: [],
          now: now
        )
      ],
      selectedWorkspaceID: "base",
      defaultTerminalCWD: "/workspace",
      now: now
    )

    expectEqual(store.workspaces.map(\.id), ["base"])
    expectEqual(store.workspaces[0].tabStore.tabs.count, 1)
    #expect(store.workspaces[0].tabStore.selectedTabID.rawValue.hasPrefix("tab-restored-"))
    expectEqual(
      store.workspaces[0].tabStore.selectedTab?.paneContents.count,
      1
    )
    #expect(
      store.workspaces[0].tabStore.selectedTab?.paneContents[0].id.rawValue.hasPrefix(
        "pane-restored-") == true
    )
    expectEqual(
      store.workspaces[0].tabStore.selectedTab?.paneContents[0].terminalContext?.requestedCWD,
      "/workspace"
    )
  }

  @Test func testRestoredInitializationRecoversDuplicateEmptyWorkspacePositionsWithUniqueIDs() {
    let now = Date(timeIntervalSince1970: 1)
    let store = WorkspaceStore(
      restoredWorkspaces: [
        restoredWorkspace(
          id: "base",
          name: "base",
          isDefault: true,
          displayIndex: 1,
          selectedTabID: "tab-base",
          tab: restoredTab(tabID: "tab-base", paneID: "pane-base", slotID: "slot-base", now: now)
        ),
        restoredWorkspace(
          id: "workspace-a",
          name: "A",
          isDefault: false,
          displayIndex: 20,
          selectedTabID: "missing-a",
          tabs: [],
          now: now
        ),
        restoredWorkspace(
          id: "workspace-b",
          name: "B",
          isDefault: false,
          displayIndex: 20,
          selectedTabID: "missing-b",
          tabs: [],
          now: now
        ),
      ],
      selectedWorkspaceID: "workspace-b",
      idGenerator: .deterministic(prefix: "workspace"),
      tabIDGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane"),
      defaultTerminalCWD: "/workspace",
      now: now
    )

    let tabIDs = store.workspaces.flatMap { $0.tabStore.tabs.map(\.id) }
    let paneIDs = store.workspaces.flatMap { workspace in
      workspace.tabStore.tabs.flatMap(\.paneContents).map(\.id)
    }

    expectEqual(store.workspaces.map(\.displayIndex), [1, 2, 3])
    expectEqual(Set(tabIDs).count, tabIDs.count)
    expectEqual(Set(paneIDs).count, paneIDs.count)
    #expect(store.workspaces[1].tabStore.selectedTabID.rawValue.hasPrefix("tab-restored-"))
    #expect(store.workspaces[2].tabStore.selectedTabID.rawValue.hasPrefix("tab-restored-"))
    expectEqual(store.createWorkspace(name: "Next", now: now), .created("workspace-1"))
    expectEqual(store.selectedTabStore.selectedTabID, "tab-1")
    expectEqual(store.selectedTabStore.selectedTab?.paneContents.map(\.id), ["pane-1"])
    expectEqual(Set(store.workspaces.flatMap { $0.tabStore.tabs.map(\.id) }).count, 4)
    expectEqual(
      Set(
        store.workspaces.flatMap { workspace in
          workspace.tabStore.tabs.flatMap(\.paneContents).map(\.id)
        }
      ).count,
      4
    )
  }

  @Test func testRestoredInitializationRecoversSanitizedWorkspaceIDCollisionsWithUniqueIDs() {
    let now = Date(timeIntervalSince1970: 1)
    let store = WorkspaceStore(
      restoredWorkspaces: [
        restoredWorkspace(
          id: "base",
          name: "base",
          isDefault: true,
          displayIndex: 1,
          selectedTabID: "tab-base",
          tab: restoredTab(tabID: "tab-base", paneID: "pane-base", slotID: "slot-base", now: now)
        ),
        restoredWorkspace(
          id: "workspace-a",
          name: "Hyphen",
          isDefault: false,
          displayIndex: 2,
          selectedTabID: "missing-hyphen",
          tabs: [],
          now: now
        ),
        restoredWorkspace(
          id: "workspace_a",
          name: "Underscore",
          isDefault: false,
          displayIndex: 3,
          selectedTabID: "missing-underscore",
          tabs: [],
          now: now
        ),
      ],
      selectedWorkspaceID: "workspace_a",
      defaultTerminalCWD: "/workspace",
      now: now
    )

    let tabIDs = store.workspaces.flatMap { $0.tabStore.tabs.map(\.id) }
    let paneIDs = store.workspaces.flatMap { workspace in
      workspace.tabStore.tabs.flatMap(\.paneContents).map(\.id)
    }

    expectEqual(Set(tabIDs).count, tabIDs.count)
    expectEqual(Set(paneIDs).count, paneIDs.count)
    #expect(
      store.workspaces[1].tabStore.selectedTabID != store.workspaces[2].tabStore.selectedTabID)
    #expect(
      store.workspaces[1].tabStore.selectedTab?.paneContents[0].id
        != store.workspaces[2].tabStore.selectedTab?.paneContents[0].id
    )
  }

  @Test func testRestoredInitializationAllocatesFreshWorkspaceTabsAndPanesAfterRestore() {
    let now = Date(timeIntervalSince1970: 1)
    let store = WorkspaceStore(
      restoredWorkspaces: [
        restoredWorkspace(
          id: "base",
          name: "base",
          isDefault: true,
          displayIndex: 1,
          selectedTabID: "tab-1",
          tab: restoredTab(tabID: "tab-1", paneID: "pane-1", slotID: "slot-1", now: now)
        ),
        restoredWorkspace(
          id: "workspace-9",
          name: "Feature",
          isDefault: false,
          displayIndex: 2,
          selectedTabID: "tab-9",
          tab: restoredTab(tabID: "tab-9", paneID: "pane-9", slotID: "slot-9", now: now)
        ),
      ],
      selectedWorkspaceID: "workspace-9",
      idGenerator: .deterministic(prefix: "workspace"),
      tabIDGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane"),
      now: now
    )

    expectEqual(store.createWorkspace(name: "Next", now: now), .created("workspace-10"))
    expectEqual(store.selectedTabStore.selectedTabID, "tab-10")
    expectEqual(store.selectedTabStore.selectedTab?.paneContents.map(\.id), ["pane-10"])
    expectEqual(store.selectedTabStore.createTab(now: now), .created("tab-11"))
    expectEqual(store.selectedTabStore.selectedTab?.paneContents.map(\.id), ["pane-11"])
  }

  @Test func testRestoredInitializationDoesNotRecordLifecycleEvents() {
    let recorder = CapturingWorkspaceLifecycleRecorder()
    let now = Date(timeIntervalSince1970: 1)

    _ = WorkspaceStore(
      restoredWorkspaces: [
        restoredWorkspace(
          id: "base",
          name: "base",
          isDefault: true,
          displayIndex: 1,
          selectedTabID: "tab-1",
          tab: restoredTab(tabID: "tab-1", paneID: "pane-1", slotID: "slot-1", now: now)
        ),
        restoredWorkspace(
          id: "workspace-2",
          name: "Feature",
          isDefault: false,
          displayIndex: 2,
          selectedTabID: "tab-2",
          tab: restoredTab(tabID: "tab-2", paneID: "pane-2", slotID: "slot-2", now: now)
        ),
      ],
      selectedWorkspaceID: "workspace-2",
      now: now,
      workspaceLifecycleRecorder: recorder
    )

    expectEqual(recorder.events, [])
  }
}

@MainActor
private func tryPlanned(_ result: WorkspaceStoreDeleteResult) -> WorkspaceDeletionPlan {
  guard case .planned(let plan) = result else {
    Issue.record("Expected deletion plan, got \(result)")
    return WorkspaceDeletionPlan(workspaceID: "missing", workspaceTabIDs: [], paneContentIDs: [])
  }
  return plan
}

private struct CapturedWorkspaceLifecycleEvent: Equatable {
  var name: String
  var workspaceID: WorkspaceID
  var index: Int?
  var selectedTabID: WorkspaceTabID?
  var diagnosticCode: String?
}

private final class CapturingWorkspaceLifecycleRecorder: WorkspaceLifecycleRecording {
  private(set) var events: [CapturedWorkspaceLifecycleEvent] = []

  func recordWorkspaceCreate(
    workspaceID: WorkspaceID,
    workspaceName: String,
    index: Int,
    selectedTabID: WorkspaceTabID?
  ) {
    record("create", workspaceID: workspaceID, index: index, selectedTabID: selectedTabID)
  }

  func recordWorkspaceSelect(
    workspaceID: WorkspaceID,
    workspaceName: String,
    index: Int,
    selectedTabID: WorkspaceTabID?
  ) {
    record("select", workspaceID: workspaceID, index: index, selectedTabID: selectedTabID)
  }

  func recordWorkspaceRename(
    workspaceID: WorkspaceID,
    workspaceName: String,
    index: Int,
    selectedTabID: WorkspaceTabID?
  ) {
    record("rename", workspaceID: workspaceID, index: index, selectedTabID: selectedTabID)
  }

  func recordWorkspaceDeleteRequest(
    workspaceID: WorkspaceID,
    workspaceName: String,
    index: Int,
    selectedTabID: WorkspaceTabID?
  ) {
    record("delete_request", workspaceID: workspaceID, index: index, selectedTabID: selectedTabID)
  }

  func recordWorkspaceDeleteBlocked(
    workspaceID: WorkspaceID,
    workspaceName: String?,
    index: Int?,
    selectedTabID: WorkspaceTabID?,
    diagnosticCode: String
  ) {
    record(
      "delete_blocked",
      workspaceID: workspaceID,
      index: index,
      selectedTabID: selectedTabID,
      diagnosticCode: diagnosticCode
    )
  }

  func recordWorkspaceDelete(
    workspaceID: WorkspaceID,
    workspaceName: String,
    index: Int,
    selectedTabID: WorkspaceTabID?
  ) {
    record("delete", workspaceID: workspaceID, index: index, selectedTabID: selectedTabID)
  }

  private func record(
    _ name: String,
    workspaceID: WorkspaceID,
    index: Int?,
    selectedTabID: WorkspaceTabID?,
    diagnosticCode: String? = nil
  ) {
    events.append(
      CapturedWorkspaceLifecycleEvent(
        name: name,
        workspaceID: workspaceID,
        index: index,
        selectedTabID: selectedTabID,
        diagnosticCode: diagnosticCode
      )
    )
  }
}

@MainActor
private func restoredWorkspace(
  id: WorkspaceID,
  name: String,
  isDefault: Bool,
  displayIndex: Int,
  selectedTabID: WorkspaceTabID,
  tab: WorkspaceTabRecord,
  now: Date = Date(timeIntervalSince1970: 1)
) -> RestoredWorkspaceRecord {
  RestoredWorkspaceRecord(
    id: id,
    displayIndex: displayIndex,
    name: name,
    isDefault: isDefault,
    selectedTabID: selectedTabID,
    tabs: [tab],
    createdAt: now,
    updatedAt: now
  )
}

@MainActor
private func restoredWorkspace(
  id: WorkspaceID,
  name: String,
  isDefault: Bool,
  displayIndex: Int,
  selectedTabID: WorkspaceTabID,
  tabs: [WorkspaceTabRecord],
  now: Date = Date(timeIntervalSince1970: 1)
) -> RestoredWorkspaceRecord {
  RestoredWorkspaceRecord(
    id: id,
    displayIndex: displayIndex,
    name: name,
    isDefault: isDefault,
    selectedTabID: selectedTabID,
    tabs: tabs,
    createdAt: now,
    updatedAt: now
  )
}

private func restoredTab(
  tabID: WorkspaceTabID,
  paneID: PaneContentID,
  slotID: PaneSlotID,
  focusPaneID: PaneContentID? = nil,
  sidebar: RightSidebarTabState = RightSidebarTabState(),
  now: Date
) -> WorkspaceTabRecord {
  WorkspaceTabRecord(
    id: tabID,
    displayIndex: 1,
    fallbackTitle: "Tab \(tabID.rawValue)",
    layoutState: .initial(slotID: slotID, paneContentID: paneID, now: now),
    paneContents: [
      PaneContentRecord(
        id: paneID,
        displayIndex: 1,
        kind: .terminal,
        terminalContext: TerminalPaneContext(requestedCWD: "/repo"),
        fallbackTitle: "Terminal"
      )
    ],
    sidebarState: sidebar,
    focusState: WorkspaceTabFocusState(
      selectedPaneContentID: focusPaneID ?? paneID,
      lastFocusedTerminalLikePaneContentID: focusPaneID ?? paneID,
      focusHistory: [focusPaneID ?? paneID]
    ),
    createdAt: now,
    updatedAt: now
  )
}
