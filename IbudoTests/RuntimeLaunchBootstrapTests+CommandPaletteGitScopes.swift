import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapTests {
  func testStashHistoryAndRemoteScopesLoadOnEnterAndRunTheirRows() async throws {
    let repository = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repository) }
    let root = canonicalPath(repository)
    let box = GitScopeModelBox(try Self.gitScopeModel(root: root, loaded: false))
    let runtime = try makeRuntime(
      defaultTerminalCWD: root,
      gitRepositoryCacheLookup: { _ in box.current() },
      gitRepositoryRefresh: { request in Self.gitScopeOutcome(request, box.current()) })
    await runtime.reconcileGitFocusedRepoRuntime()
    let palette = runtime.commandPaletteController
    let context = runtime.currentActionContext()
    XCTAssertEqual(try focusedGitModel(in: runtime).nativeStashTargets.count, 0)

    // Entering the scope loads the slices; rows arrive without the user typing.
    box.replace(try Self.gitScopeModel(root: root, loaded: true))
    palette.open(context: context, scope: try XCTUnwrap(PaletteScopes.scope(id: "stash")))
    try await waitUntilRows(palette) { $0.contains { $0.kind == .gitStash } }
    let stash = try XCTUnwrap(palette.flatRows.first)
    XCTAssertEqual(stash.title, "WIP on login")
    XCTAssertEqual(stash.primaryAction.actionID, "git.open_stash_diff")
    XCTAssertTrue(stash.primaryAction.enabled)
    XCTAssertEqual(
      stash.secondaryActions.map(\.actionID), ["git.apply_stash", "git.pop_stash", "git.drop_stash"])
    palette.close()

    palette.open(context: context, scope: try XCTUnwrap(PaletteScopes.scope(id: "history")))
    try await waitUntilRows(palette) { $0.contains { $0.kind == .gitCommit } }
    XCTAssertEqual(palette.flatRows.map(\.title), ["Fix login", "Older change"])
    XCTAssertEqual(palette.flatRows.first?.primaryAction.actionID, "git.open_commit_diff")
    XCTAssertEqual(palette.flatRows.first?.primaryAction.enabled, true)
    palette.close()

    palette.open(context: context, scope: try XCTUnwrap(PaletteScopes.scope(id: "remotes")))
    try await waitUntilRows(palette) { $0.contains { $0.kind == .gitRemote } }
    XCTAssertEqual(palette.flatRows.map(\.title), ["origin", "backup"])
    XCTAssertEqual(palette.flatRows.first?.primaryAction.actionID, "git.fetch")
    XCTAssertEqual(palette.flatRows.first?.primaryAction.payload, ["remote": .string("origin")])
    XCTAssertEqual(
      palette.flatRows.first?.secondaryActions.map(\.actionID),
      ["git.fetch_prune", "git.publish", "git.copy_remote_url"])
    // With two remotes and no upstream, both can be named explicitly.
    XCTAssertEqual(palette.flatRows.map(\.primaryAction.enabled), [true, true])
    XCTAssertEqual(
      palette.flatRows.compactMap { $0.secondaryActions.first { $0.actionID == "git.publish" }?.enabled },
      [true, true])
    palette.close()

    // Leaving the scopes withdraws the palette's claim on history targets.
    let model = try focusedGitModel(in: runtime)
    XCTAssertFalse(model.scopeData.historyPresented)
  }

  // The Git sidebar is closed here, so only the scope's own claim keeps history targets valid.
  func testStashAndOlderCommitRowsRunWithTheGitSidebarClosed() async throws {
    let repository = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repository) }
    let root = canonicalPath(repository)
    // Opening a stash diff resolves the stash in the real repository.
    let stashID = try makeCapturedStashObjectID(in: repository)
    let box = GitScopeModelBox(
      try Self.gitScopeModel(root: root, loaded: true, stashObjectID: stashID))
    let runtime = try makeRuntime(
      defaultTerminalCWD: root,
      gitRepositoryCacheLookup: { _ in box.current() },
      gitRepositoryRefresh: { request in Self.gitScopeOutcome(request, box.current()) })
    await runtime.reconcileGitFocusedRepoRuntime()
    let palette = runtime.commandPaletteController
    let refusals = PaletteRefusals(palette)
    let context = runtime.currentActionContext()
    let model = try focusedGitModel(in: runtime)
    XCTAssertNotEqual(model.selectedPanelTab, .history)

    palette.open(context: context, scope: try XCTUnwrap(PaletteScopes.scope(id: "stash")))
    try await waitUntilRows(palette) { $0.contains { $0.kind == .gitStash } }
    palette.runSelected()
    await palette.waitForPendingDispatchForTesting()
    XCTAssertNil(refusals.last)
    XCTAssertFalse(palette.isOpen)

    palette.open(context: context, scope: try XCTUnwrap(PaletteScopes.scope(id: "stash")))
    try await waitUntilRows(palette) { $0.contains { $0.kind == .gitStash } }
    palette.openActionList()
    let apply = try XCTUnwrap(
      palette.actionListActions.firstIndex { $0.actionID == "git.apply_stash" })
    palette.selectActionListRow(apply)
    palette.runActionListSelected()
    await palette.waitForPendingDispatchForTesting()
    XCTAssertNotEqual(refusals.last, Self.staleTargetMessage)
    palette.close()
    let historyRefusals = PaletteRefusals(palette)

    // Opening the stash diff focused its pane; the palette is reopened from the terminal.
    let tabID = runtime.workspaceTabStore.selectedTabID
    let terminalID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID)
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.focus",
        payload: ["workspace_tab_id": .string(tabID.rawValue), "pane_id": .string(terminalID.rawValue)]),
      context: runtime.currentActionContext())
    await runtime.reconcileGitFocusedRepoRuntime()
    palette.open(
      context: runtime.currentActionContext(),
      scope: try XCTUnwrap(PaletteScopes.scope(id: "history")))
    try await waitUntilRows(palette) { $0.filter { $0.kind == .gitCommit }.count == 2 }
    palette.moveSelection(1)
    XCTAssertEqual(palette.selectedRow?.title, "Older change")
    palette.runSelected()
    await palette.waitForPendingDispatchForTesting()
    XCTAssertNil(historyRefusals.last)
    XCTAssertFalse(palette.isOpen)

    // The claim is released once the dispatch has finished.
    XCTAssertFalse(model.scopeData.historyPresented)
  }

  private static let staleTargetMessage =
    "The selected Git item is no longer current. Refresh and use the current row."

  func testGitScopesHaveNoRowOutsideARepositoryAndExplainWhy() async throws {
    let plain = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: plain) }
    let runtime = try makeRuntime(defaultTerminalCWD: canonicalPath(plain))
    let palette = runtime.commandPaletteController
    let context = runtime.currentActionContext()

    for (query, id, reason) in [
      ("pul", "pull_requests", "Not in a GitHub repository"),
      ("sta", "stash", "Not in a git repository"),
      ("git", "history", "Not in a git repository"),
      ("rem", "remotes", "Not in a git repository"),
    ] {
      palette.open(context: context)
      palette.updateQuery(query)
      await palette.waitForPendingSearchForTesting()
      XCTAssertFalse(palette.flatRows.contains { $0.kind == .scope }, id)
      palette.close()
      palette.open(context: context, scope: try XCTUnwrap(PaletteScopes.scope(id: id)))
      await palette.waitForPendingSearchForTesting()
      XCTAssertEqual(palette.renderModel.emptyResultsMessage, reason, id)
      palette.close()
    }
  }

  private func waitUntilRows(
    _ palette: CommandPaletteController, _ predicate: ([RootSearchRow]) -> Bool
  ) async throws {
    for _ in 0..<200 {
      await palette.waitForPendingSearchForTesting()
      if predicate(palette.flatRows) { return }
      try await Task.sleep(nanoseconds: 25_000_000)
    }
    XCTFail("Rows never arrived: \(palette.flatRows.map(\.title))")
  }

  private static func gitScopeModel(
    root: String, loaded: Bool, stashObjectID: GitObjectID? = nil
  ) throws -> GitRepositoryStoreModel {
    let objectID = try GitObjectID(String(repeating: "a", count: 40))
    let snapshot = GitRepositorySnapshot(
      repositoryID: GitRepositoryID(root: root), displayName: "repo",
      branch: GitBranchSnapshot(currentName: "main"),
      branches: [
        GitBranchEntry(
          fullRefName: "refs/heads/main", displayName: "main", kind: .local, objectID: objectID,
          isCurrent: true)
      ],
      configuredRemoteNames: try [GitRemoteName("origin"), GitRemoteName("backup")],
      recentHistory: loaded
        ? [
          GitHistoryEntry(objectID: objectID, shortHash: "aaaaaaa", authorName: "Ada", subject: "Fix login"),
          GitHistoryEntry(
            objectID: try GitObjectID(String(repeating: "b", count: 40)), shortHash: "bbbbbbb",
            authorName: "Ada", subject: "Older change"),
        ]
        : [],
      stashes: loaded
        ? [
          GitStashEntry(
            ref: "stash@{0}", index: 0, objectID: stashObjectID ?? objectID, subject: "WIP on login")
        ]
        : [],
      availability: GitRepositoryAvailability(state: .available))
    return GitRepositoryStoreModel(
      repoRoot: root, currentSnapshot: snapshot, lastKnownGoodSnapshot: snapshot,
      branchRefresh: GitRepositorySliceRefreshState(
        freshness: GitRepositoryStoreFreshness(lastKnownGoodUpdatedAt: Date(timeIntervalSince1970: 1))))
  }

  private nonisolated static func gitScopeOutcome(
    _ request: GitFocusedRepoRuntimeRefreshRequest, _ model: GitRepositoryStoreModel
  ) -> GitRepositoryRefreshOutcome {
    GitRepositoryRefreshOutcome(
      request: GitRefreshRequest(
        repoRoot: request.repoRoot, requestID: GitRequestID(UUID().uuidString),
        refreshGeneration: 1, operationID: request.operationID,
        workspaceID: request.workspaceID, workspaceTabID: request.workspaceTabID,
        paneContentID: request.sourcePaneContentID, panelMode: request.panelMode.rawValue,
        diffSource: request.diffSource),
      snapshot: model.currentSnapshot, model: model, error: nil)
  }
}

private final class GitScopeModelBox: @unchecked Sendable {
  private let lock = NSLock()
  private var model: GitRepositoryStoreModel

  init(_ model: GitRepositoryStoreModel) { self.model = model }

  func current() -> GitRepositoryStoreModel {
    lock.lock()
    defer { lock.unlock() }
    return model
  }

  func replace(_ model: GitRepositoryStoreModel) {
    lock.lock()
    self.model = model
    lock.unlock()
  }
}
