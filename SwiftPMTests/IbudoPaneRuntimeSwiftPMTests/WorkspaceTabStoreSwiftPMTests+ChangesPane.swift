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

  @Test func reusesSameRepoPaneAndUpdatesMutableIntent() throws {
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

    #expect(second == .focusedExisting(firstPaneID))
    #expect(store.selectedTab?.paneContents.filter { $0.kind == .changes }.count == 1)
    #expect(
      store.selectedTab?.paneContents.first { $0.id == firstPaneID }?.changesContext?.selectedFile
        == "Sources/App.swift"
    )
  }

  @Test func reusesOnlyExactCapturedSourceIdentity() throws {
    let store = WorkspaceTabStore(
      idGenerator: .deterministic(prefix: "tab"),
      paneContentIDGenerator: .deterministic(prefix: "pane"),
      defaultTerminalCWD: "/workspace"
    )
    func context(_ source: CapturedDiffSource) -> ChangesPaneContext {
      ChangesPaneContext(
        repoRoot: "/workspace/project",
        sourceWorkspaceID: "workspace-1",
        sourceWorkspaceTabID: "tab-1",
        sourcePaneContentID: "pane-1",
        capturedSource: source
      )
    }
    let objectID = try GitObjectID("aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    guard case .created(let commitPane) = store.createOrFocusChangesPane(
      context: context(.commit(objectID: objectID))
    ) else {
      Issue.record("Expected commit pane")
      return
    }

    #expect(
      store.createOrFocusChangesPane(context: context(.commit(objectID: objectID)))
        == .focusedExisting(commitPane)
    )
    guard case .created(let stashPane) = store.createOrFocusChangesPane(
      context: context(.stash(ref: "stash@{0}", objectID: objectID))
    ) else {
      Issue.record("Expected distinct stash pane")
      return
    }
    #expect(stashPane != commitPane)
    #expect(
      store.createOrFocusChangesPane(
        context: context(.stash(ref: "stash@{8}", objectID: objectID))
      ) == .focusedExisting(stashPane)
    )
    #expect(
      store.selectedTab?.paneContents.first { $0.id == stashPane }?
        .changesContext?.capturedSource
        == .stash(ref: "stash@{8}", objectID: objectID)
    )
    guard case .created(let otherCommitPane) = store.createOrFocusChangesPane(
      context: context(
        .commit(
          objectID: try GitObjectID("bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")
        )
      )
    ) else {
      Issue.record("Expected distinct commit pane")
      return
    }
    #expect(otherCommitPane != commitPane)
    guard case .created(let workingTreePane) = store.createOrFocusChangesPane(
      context: context(.workingTree(.workingTree))
    ) else {
      Issue.record("Expected distinct working-tree pane")
      return
    }
    #expect(workingTreePane != commitPane)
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

  @Test func duplicateChangesPanesPreferFocusedThenMostRecentWithoutMutatingOthers() throws {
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
    guard case .created(let firstID) = store.createOrFocusChangesPane(context: context),
      case .created(let secondID) = store.createBrowserPane(context: BrowserPaneContext()),
      let browser = store.selectedTab?.paneContents.first(where: { $0.id == secondID })
    else {
      Issue.record("Expected duplicate Changes pane fixtures")
      return
    }
    let second = PaneContentRecord(
      id: browser.id,
      displayIndex: browser.displayIndex,
      kind: .changes,
      changesContext: context,
      fallbackTitle: browser.fallbackTitle
    )
    #expect(
      store.replacePaneContent(secondID, with: second, in: "tab-1")
        == .replaced(oldPaneContentID: secondID, newPaneContentID: secondID)
    )

    _ = store.focusPaneContent(firstID, in: "tab-1")
    let focusedContext = context.replacingSelectedFile("Focused.swift")
    #expect(store.createOrFocusChangesPane(context: focusedContext) == .focusedExisting(firstID))
    #expect(
      store.selectedTab?.paneContents.first { $0.id == firstID }?.changesContext?.selectedFile
        == "Focused.swift"
    )
    #expect(
      store.selectedTab?.paneContents.first { $0.id == second.id }?.changesContext?.selectedFile
        == nil
    )

    _ = store.focusPaneContent(second.id, in: "tab-1")
    _ = store.focusPaneContent("pane-1", in: "tab-1")
    let recentContext = context.replacingSelectedFile("Recent.swift")
    #expect(
      store.createOrFocusChangesPane(context: recentContext) == .focusedExisting(second.id)
    )
    #expect(
      store.selectedTab?.paneContents.first { $0.id == second.id }?.changesContext?.selectedFile
        == "Recent.swift"
    )
    #expect(
      store.selectedTab?.paneContents.first { $0.id == firstID }?.changesContext?.selectedFile
        == "Focused.swift"
    )
  }
}
