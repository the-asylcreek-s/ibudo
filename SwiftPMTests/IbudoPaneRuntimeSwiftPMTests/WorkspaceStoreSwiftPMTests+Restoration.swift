import Foundation
import IbudoCore
import Testing

@_spi(WorkspaceLifecycle) @testable import IbudoPaneRuntime

@MainActor
extension WorkspaceStoreSwiftPMTests {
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
    expectEqual(
      store.workspaces[1].tabStore.selectedTab?.focusState.selectedPaneContentID, "pane-9")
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
extension WorkspaceStoreSwiftPMTests {
  @Test func passiveInstallKeepsStoresDraftsAndSelectionByID() throws {
    let now = Date(timeIntervalSince1970: 1)
    let base = layoutWorkspace("base", index: 1, selected: "base-tab", tabs: ["base-tab"])
    let first = layoutWorkspace("first", index: 2, selected: "first-tab", tabs: ["first-tab"])
    let selected = layoutWorkspace(
      "selected", index: 3, selected: "draft", tabs: ["previous", "draft", "deleted"])
    let removed = layoutWorkspace("removed", index: 4, selected: "removed-tab", tabs: ["removed-tab"])
    let store = WorkspaceStore(
      restoredWorkspaces: [base, first, selected, removed], selectedWorkspaceID: selected.id)
    let workspace = try #require(store.selectedWorkspace)
    let tabStore = workspace.tabStore
    _ = tabStore.updateComposerDraftBody("local draft", for: "draft")
    var draftNotifications = 0
    _ = tabStore.observeComposerDraft { _ in draftNotifications += 1 }

    var renamed = layoutWorkspace(
      "selected", index: 2, selected: "added", tabs: ["draft", "previous", "added"])
    renamed.name = "Renamed workspace"
    renamed.tabs[0].userTitleOverride = "Renamed tab"
    var reordered = first
    reordered.displayIndex = 3
    let added = layoutWorkspace("added", index: 4, selected: "new-tab", tabs: ["new-tab"])
    store.installRestoredWorkspaces([base, reordered, added, renamed], now: now)

    #expect(store.workspaces.map(\.id) == ["base", "selected", "first", "added"])
    #expect(store.selectedWorkspace === workspace)
    #expect(store.selectedTabStore === tabStore)
    #expect(workspace.name == "Renamed workspace")
    #expect(tabStore.tabs.map(\.id) == ["draft", "previous", "added"])
    #expect(tabStore.selectedTabID == "draft")
    #expect(tabStore.selectedTab?.effectiveTitle == "Renamed tab")
    #expect(tabStore.selectedTab?.composerState.composerDraft.bodyText == "local draft")
    #expect(draftNotifications == 0)

    // Both surviving neighbours move relative to the selected tab as it is removed.
    _ = tabStore.selectTab("previous")
    renamed.tabs = [renamed.tabs[2], renamed.tabs[0]]
    store.installRestoredWorkspaces([base, reordered, added, renamed], now: now)
    #expect(tabStore.selectedTabID == "draft")

    _ = store.selectWorkspace("first")
    store.installRestoredWorkspaces([base, added, renamed], now: now)
    #expect(store.selectedWorkspace === workspace)
  }

  @Test func passiveInstallKeepsLiveProgramTitleWhenRowsCarryNone() throws {
    let now = Date(timeIntervalSince1970: 1)
    let workspace = layoutWorkspace("base", index: 1, selected: "tab", tabs: ["tab"])
    let store = WorkspaceStore(restoredWorkspaces: [workspace], selectedWorkspaceID: workspace.id)
    let tabStore = try #require(store.selectedWorkspace).tabStore
    tabStore.recordTerminalProgramTitle("asyl@asyl:~/Documents/ibudo", for: "pane-tab")

    // Server-owned metadata is stripped from rows; the title returns in a later metadata apply.
    store.installRestoredWorkspaces([workspace], now: now)
    #expect(tabStore.selectedTab?.paneContents.first?.effectiveTitle == "ibudo")

    var retitled = workspace
    retitled.tabs[0].paneContents[0].terminalContext?.titleMetadata =
      TerminalTitleMetadata(programTitle: "vim", lastReportedTitle: "vim", lastAcceptedAt: now)
    store.installRestoredWorkspaces([retitled], now: now)
    #expect(tabStore.selectedTab?.paneContents.first?.effectiveTitle == "vim")
  }

  private func layoutWorkspace(
    _ id: WorkspaceID, index: Int, selected: WorkspaceTabID, tabs: [WorkspaceTabID]
  ) -> RestoredWorkspaceRecord {
    let now = Date(timeIntervalSince1970: 1)
    return restoredWorkspace(
      id: id, name: id.rawValue, isDefault: id == "base", displayIndex: index,
      selectedTabID: selected,
      tabs: tabs.enumerated().map { index, id in
        var tab = restoredTab(
          tabID: id, paneID: PaneContentID("pane-\(id.rawValue)"),
          slotID: PaneSlotID("slot-\(id.rawValue)"), now: now)
        tab.displayIndex = index + 1
        return tab
      }, now: now)
  }
}
