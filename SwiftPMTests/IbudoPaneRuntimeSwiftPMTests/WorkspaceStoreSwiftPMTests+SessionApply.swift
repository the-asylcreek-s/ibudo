import Foundation
import IbudoCore
import Testing

@testable import IbudoPaneRuntime

private let applyNow = Date(timeIntervalSince1970: 1)

private typealias SlotSpec = (id: PaneSlotID, panes: [PaneContentRecord], selected: PaneContentID?)

private func terminal(_ id: PaneContentID) -> PaneContentRecord {
  PaneContentRecord(
    id: id, displayIndex: 1, kind: .terminal,
    terminalContext: TerminalPaneContext(requestedCWD: "/repo"), fallbackTitle: "Terminal")
}

private func preview(_ id: PaneContentID) throws -> PaneContentRecord {
  PaneContentRecord(
    id: id, displayIndex: 1, kind: .filePreview,
    filePreviewContext: FilePreviewPaneContext(
      location: try LocalFileLocation(path: "/repo/a.txt")),
    fallbackTitle: "a.txt")
}

private func diff(_ id: PaneContentID) -> PaneContentRecord {
  PaneContentRecord(
    id: id, displayIndex: 1, kind: .diff,
    diffContext: DiffPaneContext(
      repoRoot: "/repo", sourceWorkspaceID: "base", sourceWorkspaceTabID: "tab-1",
      sourcePaneContentID: "pane-1"),
    fallbackTitle: "Diff")
}

private func browser(_ id: PaneContentID) -> PaneContentRecord {
  PaneContentRecord(
    id: id, displayIndex: 1, kind: .browser, browserContext: BrowserPaneContext(),
    fallbackTitle: "Browser")
}

/// One slot per spec, split in a chain with the given ratio.
private func layoutTab(
  _ tabID: WorkspaceTabID, slots: [SlotSpec], ratio: Double = 0.5, focus: PaneContentID?,
  selectedSlot: PaneSlotID? = nil
) -> WorkspaceTabRecord {
  let slotIDs = slots.map(\.id)
  let root = slotIDs.dropFirst().reduce(SerializedSplitLayoutNode.leaf(slotID: slotIDs[0])) {
    partial, slotID in
    .split(
      SerializedSplitLayoutBranch(
        id: "branch-\(slotID.rawValue)", axis: .horizontal, ratio: ratio, first: partial,
        second: .leaf(slotID: slotID)))
  }
  let panes = slots.flatMap(\.panes)
  return WorkspaceTabRecord(
    id: tabID, displayIndex: 1, fallbackTitle: "Tab 1",
    layoutState: WorkspaceTabLayoutState(
      root: root, selectedSlotID: selectedSlot,
      slotRecords: slots.map {
        PaneSlotRecord(
          id: $0.id, contentIDs: $0.panes.map(\.id), selectedContentID: $0.selected,
          createdAt: applyNow, updatedAt: applyNow)
      }),
    paneContents: panes,
    focusState: WorkspaceTabFocusState(
      selectedPaneContentID: focus,
      lastFocusedTerminalLikePaneContentID: panes.first { $0.kind.isTerminalLike }?.id,
      focusHistory: focus.map { [$0] } ?? []),
    createdAt: applyNow, updatedAt: applyNow)
}

@MainActor
private func store(
  _ tabs: [WorkspaceTabRecord], selectedTab: WorkspaceTabID,
  selectedWorkspace: WorkspaceID = "base",
  extra: [RestoredWorkspaceRecord] = []
) -> WorkspaceStore {
  WorkspaceStore(
    restoredWorkspaces: [
      restoredWorkspace(
        id: "base", name: "base", isDefault: true, displayIndex: 1, selectedTabID: selectedTab,
        tabs: tabs)
    ] + extra,
    selectedWorkspaceID: selectedWorkspace, idGenerator: .deterministic(prefix: "workspace"),
    tabIDGenerator: .deterministic(prefix: "tab"),
    paneContentIDGenerator: .deterministic(prefix: "pane"), defaultTerminalCWD: "/repo",
    now: applyNow)
}

@MainActor
extension WorkspaceStoreSwiftPMTests {
  @Test func installingTabWithAddedPaneChangesOnlyThatTab() {
    let store = store(
      [
        restoredTab(tabID: "tab-1", paneID: "pane-1", slotID: "slot-1", now: applyNow),
        restoredTab(tabID: "tab-2", paneID: "pane-2", slotID: "slot-2", now: applyNow),
      ], selectedTab: "tab-1")
    let tabStore = store.workspaces[0].tabStore
    let otherBefore = tabStore.tabs[1]
    let before = store.sessionPanes()

    let grown = layoutTab(
      "tab-1",
      slots: [("slot-1", [terminal("pane-1")], nil), ("slot-3", [terminal("pane-3")], nil)],
      focus: "pane-1")
    #expect(tabStore.installSessionTab(grown, saved: SessionSavedValues()))

    #expect(tabStore.tabs[1] == otherBefore)
    #expect(tabStore.tabs[0].paneContents.map(\.id) == ["pane-1", "pane-3"])
    let delta = SessionPaneDelta.between(
      before: before, after: store.sessionPanes(),
      authoritative: ["pane-1", "pane-2", "pane-3"])
    #expect(delta.inserted.map(\.content.id) == ["pane-3"])
    #expect(delta.inserted.map(\.tabID) == ["tab-1"])
    #expect(delta.removed.isEmpty)
  }

  @Test func installKeepsViewerState() throws {
    var previous = layoutTab(
      "tab-1",
      slots: [
        ("slot-1", [terminal("pane-1"), terminal("pane-5")], "pane-5"),
        ("slot-2", [try preview("pane-2")], "pane-2"),
        ("slot-3", [diff("pane-3")], "pane-3"),
        ("slot-4", [browser("pane-4")], "pane-4"),
      ], focus: "pane-2", selectedSlot: "slot-2")
    previous.composerState.draft = "draft"
    previous.focusState.focusHistory = ["pane-2", "pane-1"]
    previous.layoutState.lastGeometrySnapshot = LayoutGeometrySnapshot(
      frames: [
        LayoutFrame(slotID: "slot-1", x: 0, y: 0, width: 10, height: 10),
        LayoutFrame(slotID: "slot-9", x: 10, y: 0, width: 10, height: 10),
      ], capturedAt: applyNow)
    previous.paneContents[2].filePreviewContext?.scroll = FilePreviewScrollPosition(line: 7)
    previous.paneContents[2].filePreviewContext?.selection = FilePreviewSelection(start: 1, end: 4)
    previous.paneContents[3].diffContext = previous.paneContents[3].diffContext?
      .replacingSelectedFile("a.swift")
      .replacingFileRailState(try DiffPaneFileRailState(isVisible: true, filterText: "x"))
    previous.paneContents[4].browserContext?.isLoading = true
    previous.paneContents[4].browserContext?.canGoBack = true
    let other = restoredTab(tabID: "tab-2", paneID: "pane-9", slotID: "slot-8", now: applyNow)
    let store = store(
      [previous, other], selectedTab: "tab-1", selectedWorkspace: "workspace-2",
      extra: [
        restoredWorkspace(
          id: "workspace-2", name: "Two", isDefault: false, displayIndex: 2,
          selectedTabID: "tab-7",
          tab: restoredTab(tabID: "tab-7", paneID: "pane-7", slotID: "slot-7", now: applyNow))
      ])
    let tabStore = store.workspaces[0].tabStore

    let fresh = layoutTab(
      "tab-1",
      slots: [
        ("slot-1", [terminal("pane-1"), terminal("pane-5")], nil),
        ("slot-2", [try preview("pane-2")], nil),
        ("slot-3", [diff("pane-3")], nil),
        ("slot-4", [browser("pane-4")], nil),
      ], ratio: 0.3, focus: "pane-1")
    tabStore.installSessionTab(fresh, saved: SessionSavedValues())

    let installed = try #require(tabStore.tabs.first { $0.id == "tab-1" })
    #expect(store.selectedWorkspaceID == "workspace-2")
    #expect(tabStore.selectedTabID == "tab-1")
    #expect(installed.layoutState.root == fresh.layoutState.root)
    #expect(installed.layoutState.selectedSlotID == "slot-2")
    #expect(installed.layoutState.lastGeometrySnapshot?.frames.map(\.slotID) == ["slot-1"])
    #expect(installed.layoutState.slotRecords[0].selectedContentID == "pane-5")
    #expect(installed.focusState == previous.focusState)
    #expect(installed.composerState.draft == "draft")
    #expect(installed.paneContents[2].filePreviewContext?.scroll.line == 7)
    #expect(
      installed.paneContents[2].filePreviewContext?.selection
        == FilePreviewSelection(start: 1, end: 4))
    #expect(installed.paneContents[3].diffContext?.selectedFile == "a.swift")
    #expect(installed.paneContents[3].diffContext?.fileRailState.filterText == "x")
    #expect(installed.paneContents[4].browserContext?.isLoading == true)
    #expect(installed.paneContents[4].browserContext?.canGoBack == true)
  }

  @Test func installKeepsTheLiveStateOfAPaneMovedFromAnotherTab() throws {
    var source = restoredTab(tabID: "tab-2", paneID: "pane-2", slotID: "slot-2", now: applyNow)
    source.paneContents[0].terminalContext?.reportedCWD = "/live/folder"
    source.paneContents[0].terminalContext?.titleMetadata.programTitle = "lazygit"
    let tabStore = store(
      [restoredTab(tabID: "tab-1", paneID: "pane-1", slotID: "slot-1", now: applyNow), source],
      selectedTab: "tab-1"
    ).workspaces[0].tabStore

    tabStore.installSessionTab(
      layoutTab(
        "tab-1", slots: [("slot-1", [terminal("pane-1"), terminal("pane-2")], nil)],
        focus: "pane-1"),
      saved: SessionSavedValues(), panesElsewhere: source.paneContents)

    let moved = try #require(tabStore.tabs[0].paneContents.first { $0.id == "pane-2" })
    #expect(moved.terminalContext?.reportedCWD == "/live/folder")
    #expect(moved.terminalContext?.titleMetadata.programTitle == "lazygit")
  }

  @Test func installFallsBackFocusWhenFocusedPaneRemoved() {
    var previous = layoutTab(
      "tab-1",
      slots: [
        ("slot-1", [terminal("pane-1")], "pane-1"), ("slot-2", [terminal("pane-2")], "pane-2"),
      ],
      focus: "pane-2", selectedSlot: "slot-2")
    previous.focusState.focusHistory = ["pane-2", "pane-1"]
    let store = store([previous], selectedTab: "tab-1")
    let tabStore = store.workspaces[0].tabStore

    tabStore.installSessionTab(
      layoutTab("tab-1", slots: [("slot-1", [terminal("pane-1")], nil)], focus: "pane-1"),
      saved: SessionSavedValues())

    let installed = tabStore.tabs[0]
    #expect(installed.focusState.selectedPaneContentID == "pane-1")
    #expect(installed.focusState.focusHistory == ["pane-1"])
    #expect(installed.layoutState.selectedSlotID == "slot-1")
  }

  @Test func removeTabMovesSelectionAndRefusesLast() {
    func tab(_ name: String) -> WorkspaceTabRecord {
      restoredTab(
        tabID: WorkspaceTabID("tab-\(name)"), paneID: PaneContentID("pane-\(name)"),
        slotID: PaneSlotID("slot-\(name)"), now: applyNow)
    }
    let tabStore = store([tab("a"), tab("b"), tab("c")], selectedTab: "tab-b").workspaces[0]
      .tabStore

    #expect(tabStore.removeSessionTab("tab-b"))
    #expect(tabStore.selectedTabID == "tab-a")
    #expect(tabStore.tabs.map(\.displayIndex) == [1, 2])
    #expect(!tabStore.removeSessionTab("tab-missing"))
    #expect(tabStore.removeSessionTab("tab-a"))
    #expect(tabStore.selectedTabID == "tab-c")
    #expect(!tabStore.removeSessionTab("tab-c"))
    #expect(tabStore.tabs.map(\.id) == ["tab-c"])
  }

  @Test func orderTabsReindexesAndKeepsSelection() {
    func tab(_ name: String) -> WorkspaceTabRecord {
      restoredTab(
        tabID: WorkspaceTabID("tab-\(name)"), paneID: PaneContentID("pane-\(name)"),
        slotID: PaneSlotID("slot-\(name)"), now: applyNow)
    }
    let tabStore = store([tab("a"), tab("b"), tab("c")], selectedTab: "tab-b").workspaces[0]
      .tabStore

    tabStore.orderSessionTabs(["tab-c", "tab-a"])

    #expect(tabStore.tabs.map(\.id) == ["tab-c", "tab-a", "tab-b"])
    #expect(tabStore.tabs.map(\.displayIndex) == [1, 2, 3])
    #expect(tabStore.tabs.map(\.fallbackTitle) == ["Tab 1", "Tab 2", "Tab 3"])
    #expect(tabStore.selectedTabID == "tab-b")
  }

  @Test func workspaceAddRenameRemove() {
    let two = restoredWorkspace(
      id: "workspace-2", name: "Two", isDefault: false, displayIndex: 2, selectedTabID: "tab-2",
      tab: layoutTab(
        "tab-2",
        slots: [("slot-2a", [terminal("pane-2a")], nil), ("slot-2b", [terminal("pane-2b")], nil)],
        focus: "pane-2a"))
    let store = store(
      [restoredTab(tabID: "tab-1", paneID: "pane-1", slotID: "slot-1", now: applyNow)],
      selectedTab: "tab-1", selectedWorkspace: "workspace-2", extra: [two])
    let three = restoredWorkspace(
      id: "workspace-3", name: "Three", isDefault: false, displayIndex: 3, selectedTabID: "tab-3",
      tab: restoredTab(tabID: "tab-3", paneID: "pane-3", slotID: "slot-3", now: applyNow))

    #expect(store.addSessionWorkspace(three))
    #expect(!store.addSessionWorkspace(three))
    #expect(store.workspaces.map(\.id) == ["base", "workspace-2", "workspace-3"])
    #expect(store.workspaces.map(\.displayIndex) == [1, 2, 3])
    #expect(store.selectedWorkspaceID == "workspace-2")

    #expect(store.renameSessionWorkspace("workspace-3", name: "Renamed", updatedAt: applyNow))
    #expect(store.workspaces[2].name == "Renamed")
    #expect(!store.renameSessionWorkspace("base", name: "Nope", updatedAt: applyNow))
    #expect(!store.renameSessionWorkspace("missing", name: "Nope", updatedAt: applyNow))

    let before = store.sessionPanes()
    #expect(store.removeSessionWorkspace("workspace-2"))
    let delta = SessionPaneDelta.between(
      before: before, after: store.sessionPanes(),
      authoritative: Set(store.sessionPanes().map(\.content.id)))
    #expect(delta.removed.map(\.content.id) == ["pane-2a", "pane-2b"])
    #expect(delta.inserted.isEmpty)
    #expect(store.selectedWorkspaceID == "base")
    #expect(store.workspaces.map(\.displayIndex) == [1, 2])
    #expect(!store.removeSessionWorkspace("base"))
    #expect(!store.removeSessionWorkspace("missing"))
  }

  @Test func preserveViewerStateDropsSSHAttemptStateWhenGenerationChanges() throws {
    let profile = try SSHProfile(
      id: try #require(UUID(uuidString: "A6C24E85-1D43-4B74-915E-2C8993F9A103")),
      profileRevision: 1, displayName: "Prod", address: "prod.example.com",
      createdAt: applyNow, updatedAt: applyNow)
    let identity = try SSHPaneLaunchIdentity(profile: profile)
    let owner = ServerIdentity(serverID: "owner", epoch: "epoch")
    let firstResource = ServerSSHConnectionResource(
      owner: owner, connectionID: UUID().uuidString, generation: UUID().uuidString,
      terminalID: "ssh-first", profileID: profile.id.uuidString, profileRevision: 1)
    let secondResource = ServerSSHConnectionResource(
      owner: owner, connectionID: UUID().uuidString, generation: UUID().uuidString,
      terminalID: "ssh-second", profileID: profile.id.uuidString, profileRevision: 1)
    let resourceJSON = try JSONSerialization.jsonObject(
      with: JSONEncoder().encode(firstResource))
    let snapshotData = try JSONSerialization.data(withJSONObject: [
      "paneID": "pane-ssh", "closed": false, "state": "failed", "error": "process_exited",
      "resource": resourceJSON,
    ] as [String: Any])
    let failedSnapshot = try JSONDecoder().decode(ServerSSHConnectionSnapshot.self, from: snapshotData)
    let stoppedProgress = SSHStartupProgress(paneContentID: "pane-ssh", managed: failedSnapshot)
    let reportedCWD = RemoteLocation(
      authority: "prod.example.com", path: "/srv/app", trust: .reported)

    var liveContext = SSHTerminalPaneContext(
      launchIdentity: identity, resolvedDisplayLabel: "Prod",
      titleMetadata: TerminalTitleMetadata(programTitle: "live-title"),
      serverResource: firstResource,
      connection: SSHConnectionRowState(state: .failed, error: "process_exited"))
    liveContext.startupProgress = stoppedProgress
    liveContext.reportedRemoteCWD = reportedCWD
    liveContext.remoteCapabilityState = .ready

    let livePane = PaneContentRecord(
      id: "pane-ssh", displayIndex: 1, kind: .sshTerminal,
      sshTerminalContext: liveContext, fallbackTitle: "Prod")
    let tabStore = store(
      [layoutTab("tab-1", slots: [("slot-1", [livePane], "pane-ssh")], focus: "pane-ssh")],
      selectedTab: "tab-1"
    ).workspaces[0].tabStore

    // Same generation keeps viewer-local SSH state.
    let sameGenPane = PaneContentRecord(
      id: "pane-ssh", displayIndex: 1, kind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(
        launchIdentity: identity, resolvedDisplayLabel: "Prod",
        serverResource: firstResource,
        connection: SSHConnectionRowState(state: .failed, error: "process_exited")),
      fallbackTitle: "Prod")
    tabStore.installRestoredTabs(
      [layoutTab("tab-1", slots: [("slot-1", [sameGenPane], "pane-ssh")], focus: "pane-ssh")],
      savedTerminalDirectories: [:], savedWorkspaceTabTitles: [:])
    let kept = try #require(tabStore.tabs[0].paneContents[0].sshTerminalContext)
    #expect(kept.startupProgress == stoppedProgress)
    #expect(kept.reportedRemoteCWD == reportedCWD)
    #expect(kept.remoteCapabilityState == .ready)
    #expect(kept.titleMetadata.programTitle == "live-title")

    // New generation drops viewer-local SSH attempt state, keeping titleMetadata.
    let nextGenPane = PaneContentRecord(
      id: "pane-ssh", displayIndex: 1, kind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(
        launchIdentity: identity, resolvedDisplayLabel: "Prod",
        serverResource: secondResource,
        connection: SSHConnectionRowState(state: .accepted)),
      fallbackTitle: "Prod")
    tabStore.installRestoredTabs(
      [layoutTab("tab-1", slots: [("slot-1", [nextGenPane], "pane-ssh")], focus: "pane-ssh")],
      savedTerminalDirectories: [:], savedWorkspaceTabTitles: [:])
    let reset = try #require(tabStore.tabs[0].paneContents[0].sshTerminalContext)
    #expect(reset.startupProgress == nil)
    #expect(reset.reportedRemoteCWD == nil)
    #expect(reset.remoteCapabilityState == .notStarted)
    #expect(reset.titleMetadata.programTitle == "live-title")
  }
}
