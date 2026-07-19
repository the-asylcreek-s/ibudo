import Foundation
import IbudoCore
import IbudoPaneRuntime
import Testing

extension WorkspaceTabStoreSwiftPMTests {
  @Test func createsCapturedChangesPaneFromResolvedRepoContext() throws {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane"),
      defaultTerminalCWD: "/workspace",
      now: Date(timeIntervalSince1970: 10)
    )
    let terminalPaneID = try #require(store.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID)
    let context = ChangesPaneContext(
      repoRoot: "/workspace/project/./",
      sourceWorkspaceID: "workspace-1",
      sourceWorkspaceTabID: "tab-1",
      sourcePaneContentID: terminalPaneID
    )

    let result = store.createOrFocusChangesPane(
      context: context,
      now: Date(timeIntervalSince1970: 20)
    )

    guard case .created(let paneID) = result else {
      Issue.record("Expected Changes pane creation, got \(result)")
      return
    }

    let tab = try #require(store.selectedTab)
    let pane = try #require(tab.paneContents.first { $0.id == paneID })
    #expect(pane.kind == .changes)
    #expect(pane.changesContext == context)
    #expect(pane.terminalContext == nil)
    #expect(pane.sshTerminalContext == nil)
    #expect(pane.filePreviewContext == nil)
    #expect(pane.browserContext == nil)
    #expect(pane.effectiveTitle == "Changes project")
    #expect(tab.focusState.selectedPaneContentID == paneID)
    #expect(tab.focusState.lastFocusedTerminalLikePaneContentID == terminalPaneID)
    #expect(PaneKind.changes.isTerminalLike == false)
  }

  @Test func focusesExistingChangesPaneOnlyWhenCapturedContextIsUnchanged() throws {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane"),
      defaultTerminalCWD: "/workspace"
    )
    let context = ChangesPaneContext(
      repoRoot: "/workspace/project",
      sourceWorkspaceID: "workspace-1",
      sourceWorkspaceTabID: "tab-1",
      sourcePaneContentID: "pane-1"
    )
    let created = store.createOrFocusChangesPane(context: context)
    guard case .created(let firstPaneID) = created else {
      Issue.record("Expected first Changes pane creation, got \(created)")
      return
    }
    _ = store.focusPaneContent("pane-1", in: "tab-1")

    let focused = store.createOrFocusChangesPane(context: context)

    #expect(focused == .focusedExisting(firstPaneID))
    #expect(store.selectedTab?.paneContents.filter { $0.kind == .changes }.count == 1)
    #expect(store.selectedTab?.focusState.selectedPaneContentID == firstPaneID)

    let restoredContext = ChangesPaneContext(
      repoRoot: "/workspace/project",
      sourceWorkspaceID: "workspace-1",
      sourceWorkspaceTabID: "tab-1",
      sourcePaneContentID: "pane-1",
      rendererRestoreState: ChangesPaneRendererRestoreState(values: ["focused_file": "file-1"])
    )
    let restored = store.createOrFocusChangesPane(context: restoredContext)

    #expect(restored == .focusedExisting(firstPaneID))
    #expect(store.selectedTab?.paneContents.filter { $0.kind == .changes }.count == 1)

    let fileScopedContext = ChangesPaneContext(
      repoRoot: "/workspace/project",
      sourceWorkspaceID: "workspace-1",
      sourceWorkspaceTabID: "tab-1",
      sourcePaneContentID: "pane-1",
      selectedFile: "Sources/App.swift"
    )
    let second = store.createOrFocusChangesPane(context: fileScopedContext)

    guard case .created(let secondPaneID) = second else {
      Issue.record("Expected second Changes pane creation, got \(second)")
      return
    }
    #expect(secondPaneID != firstPaneID)
    #expect(store.selectedTab?.paneContents.filter { $0.kind == .changes }.count == 2)
  }

  @Test func refusesChangesPaneCreationWithoutResolvedRepoContext() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))

    let result = store.createOrFocusChangesPane(context: nil, in: "tab-1")

    #expect(result == .invalidContext)
    #expect(store.selectedTab?.paneContents.allSatisfy { $0.kind != .changes } == true)
  }

  @Test func reportsMissingTabWithoutCreatingChangesPane() {
    let store = WorkspaceTabStore(idGenerator: .deterministic(prefix: "tab"))
    let context = ChangesPaneContext(
      repoRoot: "/workspace/project",
      sourceWorkspaceID: "workspace-1",
      sourceWorkspaceTabID: "tab-1",
      sourcePaneContentID: "pane-1"
    )

    let result = store.createOrFocusChangesPane(context: context, in: "missing-tab")

    #expect(result == .tabNotFound("missing-tab"))
    #expect(store.tabs.flatMap(\.paneContents).allSatisfy { $0.kind != .changes })
  }
}
