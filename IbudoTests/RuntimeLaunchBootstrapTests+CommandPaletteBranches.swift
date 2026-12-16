import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest

@testable import IbudoAppShell

extension RuntimeLaunchBootstrapTests {
  func testCommandPaletteBranchModalTransfersCapturedFocusUntilModalCancellation() async throws {
    let repository = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repository) }
    let repoRoot = canonicalPath(repository)
    let model = try paletteBranchModel(repoRoot: repoRoot, branchName: "topic")
    let runtime = try makeRuntime(
      defaultTerminalCWD: repoRoot,
      gitRepositoryCacheLookup: { root in
        root == GitRepositoryID(root: repoRoot) ? model : nil
      },
      gitRepositoryRefresh: { request in
        paletteBranchOutcome(request: request, model: model)
      }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    let capturedContext = runtime.currentActionContext()
    runtime.commandPaletteController.open(context: capturedContext)
    runtime.commandPaletteController.updateQuery("main")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    XCTAssertEqual(
      runtime.commandPaletteController.flatRows.first?.kind,
      .gitBranch
    )
    XCTAssertEqual(
      runtime.focusTransitionCoordinator.activeRestorationCountForTesting,
      1
    )

    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    runtime.commandPaletteController.openActionList()
    runtime.commandPaletteController.runActionListSelected()

    XCTAssertFalse(runtime.commandPaletteController.isOpen)
    XCTAssertEqual(
      try XCTUnwrap(focusedGitModel(in: runtime).branchPresentation).capturedContext,
      capturedContext
    )
    XCTAssertEqual(
      runtime.focusTransitionCoordinator.activeRestorationCountForTesting,
      1
    )

    let claim = try XCTUnwrap(
      runtime.commandPaletteController.claimTransferredFocus()
    )
    try focusedGitModel(in: runtime).cancelBranchPresentation()
    XCTAssertTrue(
      runtime.commandPaletteController.finishTransferredFocus(claim)
    )
    XCTAssertEqual(
      runtime.focusTransitionCoordinator.activeRestorationCountForTesting,
      0
    )
    XCTAssertFalse(
      runtime.commandPaletteController.finishTransferredFocus(claim)
    )
  }

  func testCommandPaletteUsesOnlyCapturedRepositoryCachedBranchSlice() async throws {
    let repository = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repository) }
    let repoRoot = canonicalPath(repository)
    let cachedSnapshot = GitRepositorySnapshot(
      repositoryID: GitRepositoryID(root: repoRoot),
      displayName: repository.lastPathComponent,
      branch: GitBranchSnapshot(currentName: "main"),
      branches: [
        GitBranchEntry(
          fullRefName: "refs/heads/main",
          displayName: "main",
          kind: .local,
          objectID: try GitObjectID(String(repeating: "a", count: 40)),
          isCurrent: true
        ),
        GitBranchEntry(
          fullRefName: "refs/heads/topic",
          displayName: "topic",
          kind: .local,
          objectID: try GitObjectID(String(repeating: "b", count: 40))
        ),
      ],
      availability: GitRepositoryAvailability(state: .available)
    )
    let cachedModel = GitRepositoryStoreModel(
      repoRoot: repoRoot,
      currentSnapshot: cachedSnapshot,
      lastKnownGoodSnapshot: cachedSnapshot,
      branchRefresh: GitRepositorySliceRefreshState(
        freshness: GitRepositoryStoreFreshness(
          lastKnownGoodUpdatedAt: Date(timeIntervalSince1970: 1)
        )
      )
    )
    let runtime = try makeRuntime(
      defaultTerminalCWD: repoRoot,
      gitRepositoryCacheLookup: { root in
        root == GitRepositoryID(root: repoRoot) ? cachedModel : nil
      },
      gitRepositoryRefresh: { request in
        GitRepositoryRefreshOutcome(
          request: GitRefreshRequest(
            repoRoot: request.repoRoot,
            requestID: GitRequestID("palette-branch-refresh"),
            refreshGeneration: 1,
            operationID: request.operationID,
            workspaceID: request.workspaceID,
            workspaceTabID: request.workspaceTabID,
            paneContentID: request.sourcePaneContentID,
            panelMode: request.panelMode.rawValue,
            diffSource: request.diffSource
          ),
          snapshot: cachedSnapshot,
          model: cachedModel,
          error: nil
        )
      }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    let context = runtime.currentActionContext()
    runtime.commandPaletteController.open(context: context)
    runtime.commandPaletteController.updateQuery("topic")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()

    let rows = runtime.commandPaletteController.flatRows
    XCTAssertEqual(rows.filter { $0.kind == .gitBranch }.map(\.title), ["topic"])
    XCTAssertEqual(
      rows.first { $0.kind == .gitBranch }?.primaryAction.actionID,
      "git.switch_branch"
    )
    XCTAssertFalse(
      rows.contains {
        $0.kind == .action
          && [
            "git.create_branch",
            "git.switch_branch",
            "git.open_rename_current_branch_modal",
            "git.open_checkout_remote_branch_modal",
          ].contains($0.primaryAction.actionID?.rawValue)
      }
    )

    let model = try focusedGitModel(in: runtime)
    let operationID = GitOperationID("palette-pending")
    let coordinator = try XCTUnwrap(
      runtime.gitFocusedRepoRuntimeStore.branchWorkflowCoordinator
    )
    XCTAssertTrue(
      coordinator.claim(
        GitRepositoryID(root: repoRoot),
        operationID: operationID
      )
    )
    model.beginBranchOperation(operationID)
    let pendingBecameUnavailable = await waitUntilGitContext {
      runtime.commandPaletteController.flatRows
        .first { $0.kind == .gitBranch }?
        .primaryAction.enabled == false
    }
    XCTAssertTrue(pendingBecameUnavailable)

    coordinator.release(
      GitRepositoryID(root: repoRoot),
      operationID: operationID
    )
    model.finishBranchOperation(operationID)
    let availableAfterPending = await waitUntilGitContext {
      runtime.commandPaletteController.flatRows
        .first { $0.kind == .gitBranch }?
        .primaryAction.actionID == "git.switch_branch"
    }
    XCTAssertTrue(availableAfterPending)
  }

  func testCommandPaletteBranchActionListIgnoresUnrelatedAcceptedRefresh() async throws {
    let repository = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repository) }
    let repoRoot = canonicalPath(repository)
    let initialModel = try paletteBranchModel(repoRoot: repoRoot, branchName: "topic")
    let unrelatedModel = try paletteBranchModel(
      repoRoot: repoRoot,
      branchName: "topic",
      workingTree: GitWorkingTreeSnapshot(statusBuckets: [.unstaged])
    )
    let changedBranchModel = try paletteBranchModel(
      repoRoot: repoRoot,
      branchName: "renamed-topic"
    )
    let refreshModel = PaletteBranchRefreshModelBox(initialModel)
    let runtime = try makeRuntime(
      defaultTerminalCWD: repoRoot,
      gitRepositoryCacheLookup: { root in
        root == GitRepositoryID(root: repoRoot) ? initialModel : nil
      },
      gitRepositoryRefresh: { request in
        paletteBranchOutcome(request: request, model: refreshModel.current())
      }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    runtime.commandPaletteController.open(context: runtime.currentActionContext())
    runtime.commandPaletteController.updateQuery("topic")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    runtime.commandPaletteController.openActionList()
    XCTAssertTrue(runtime.commandPaletteController.isActionListOpen)
    let branchPaletteRevision = try focusedGitModel(in: runtime).branchPaletteRevision

    refreshModel.replace(with: unrelatedModel)
    try await focusedGitModel(in: runtime).refreshSnapshot(
      kind: .automatic,
      operationID: nil,
      slices: [.workingTree, .history, .stash]
    )
    await Task.yield()
    await Task.yield()

    XCTAssertEqual(
      try focusedGitModel(in: runtime).branchPaletteRevision,
      branchPaletteRevision
    )
    XCTAssertTrue(runtime.commandPaletteController.isActionListOpen)
    XCTAssertEqual(runtime.commandPaletteController.actionListRow?.title, "topic")

    let rowsRevision = runtime.commandPaletteController.searchRowsRevision
    refreshModel.replace(with: changedBranchModel)
    try await focusedGitModel(in: runtime).refreshSnapshot(
      kind: .automatic,
      operationID: nil,
      slices: [.branch]
    )
    let branchRowsRefreshed = await waitUntilGitContext {
      !runtime.commandPaletteController.isActionListOpen
        && runtime.commandPaletteController.flatRows
          .filter { $0.kind == .gitBranch }
          .map(\.title) == ["renamed-topic"]
    }
    XCTAssertTrue(branchRowsRefreshed)
    XCTAssertEqual(runtime.commandPaletteController.searchRowsRevision, rowsRevision)
  }

  func testReacceptingIdenticalBranchesKeepsRevisionAndRenamingBumpsIt() async throws {
    let repository = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repository) }
    let repoRoot = canonicalPath(repository)
    let initialModel = try paletteBranchModel(repoRoot: repoRoot, branchName: "topic")
    let reacceptedModel = try paletteBranchModel(
      repoRoot: repoRoot, branchName: "topic", acceptedAt: 2)
    let renamedModel = try paletteBranchModel(
      repoRoot: repoRoot, branchName: "renamed-topic", acceptedAt: 3)
    let refreshModel = PaletteBranchRefreshModelBox(initialModel)
    let runtime = try makeRuntime(
      defaultTerminalCWD: repoRoot,
      gitRepositoryCacheLookup: { root in
        root == GitRepositoryID(root: repoRoot) ? initialModel : nil
      },
      gitRepositoryRefresh: { request in
        paletteBranchOutcome(request: request, model: refreshModel.current())
      }
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    let model = try focusedGitModel(in: runtime)
    let revision = model.branchPaletteRevision

    refreshModel.replace(with: reacceptedModel)
    try await model.refreshSnapshot(kind: .automatic, operationID: nil, slices: [.branch])
    XCTAssertEqual(
      model.branchPaletteValue.acceptedBranchValueAt, Date(timeIntervalSince1970: 2))
    XCTAssertEqual(model.branchPaletteRevision, revision)

    refreshModel.replace(with: renamedModel)
    try await model.refreshSnapshot(kind: .automatic, operationID: nil, slices: [.branch])
    XCTAssertGreaterThan(model.branchPaletteRevision, revision)
  }

  func testBranchRowsAppearWhileTypingBeforeTheGitPhaseAnswers() async throws {
    let repository = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repository) }
    let repoRoot = canonicalPath(repository)
    let cachedModel = try paletteBranchModel(repoRoot: repoRoot, branchName: "topic")
    let runtime = try makeRuntime(
      defaultTerminalCWD: repoRoot,
      gitRepositoryCacheLookup: { root in
        root == GitRepositoryID(root: repoRoot) ? cachedModel : nil
      },
      gitRepositoryRefresh: { request in
        paletteBranchOutcome(request: request, model: cachedModel)
      }
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    let palette = runtime.commandPaletteController
    palette.open(context: runtime.currentActionContext())
    // A query no branch matches publishes no branch rows, yet the prepared candidates stay known.
    palette.updateQuery("zzzz-no-branch")
    await palette.waitForPendingSearchForTesting()
    XCTAssertTrue(palette.flatRows.filter { $0.kind == .gitBranch }.isEmpty)

    palette.updateQuery("topic")

    XCTAssertEqual(palette.flatRows.filter { $0.kind == .gitBranch }.map(\.title), ["topic"])
  }

  func testStagingAChangeKeepsTheSourceIdentityAndTheBranchRows() async throws {
    let repository = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repository) }
    let repoRoot = canonicalPath(repository)
    let cachedModel = try paletteBranchModel(repoRoot: repoRoot, branchName: "topic")
    let runtime = try makeRuntime(
      defaultTerminalCWD: repoRoot,
      gitRepositoryCacheLookup: { root in
        root == GitRepositoryID(root: repoRoot) ? cachedModel : nil
      },
      gitRepositoryRefresh: { request in
        paletteBranchOutcome(request: request, model: cachedModel)
      }
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    let palette = runtime.commandPaletteController
    let opened = runtime.currentActionContext()
    palette.open(context: opened)
    palette.updateQuery("topic")
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(palette.flatRows.filter { $0.kind == .gitBranch }.map(\.title), ["topic"])
    let identity = palette.searchState.sourceIdentity()
    let repo = try XCTUnwrap(opened.repo)
    XCTAssertFalse(repo.hasStagedChanges)

    palette.refreshResultsIfOpen(
      updatingRepo: RepoActionContext(
        root: repo.root, repositoryID: repo.repositoryID, branch: repo.branch,
        contextGeneration: repo.contextGeneration, hasStagedChanges: true,
        hasUnstagedChanges: repo.hasUnstagedChanges, selectedTarget: repo.selectedTarget,
        sourcePaneContentID: repo.sourcePaneContentID))

    XCTAssertEqual(palette.searchState.sourceIdentity(), identity)
    // The ready pass reads the retained branches before any async search answers.
    XCTAssertEqual(palette.flatRows.filter { $0.kind == .gitBranch }.map(\.title), ["topic"])
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(palette.flatRows.filter { $0.kind == .gitBranch }.map(\.title), ["topic"])
  }

  func testBranchStatusTickKeepsTheOpenBranchActionList() async throws {
    let repository = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repository) }
    let repoRoot = canonicalPath(repository)
    let initialModel = try paletteBranchModel(repoRoot: repoRoot, branchName: "topic")
    let committedModel = try paletteBranchModel(
      repoRoot: repoRoot, branchName: "topic", acceptedAt: 2, aheadCount: 1)
    let refreshModel = PaletteBranchRefreshModelBox(initialModel)
    let runtime = try makeRuntime(
      defaultTerminalCWD: repoRoot,
      gitRepositoryCacheLookup: { root in
        root == GitRepositoryID(root: repoRoot) ? initialModel : nil
      },
      gitRepositoryRefresh: { request in
        paletteBranchOutcome(request: request, model: refreshModel.current())
      }
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    let palette = runtime.commandPaletteController
    palette.open(context: runtime.currentActionContext())
    palette.updateQuery("topic")
    await palette.waitForPendingSearchForTesting()
    palette.openActionList()
    XCTAssertEqual(palette.actionListRow?.title, "topic")
    let revision = try focusedGitModel(in: runtime).branchPaletteRevision

    // A commit moves the branch status; the same branch rows stay until the git phase answers.
    refreshModel.replace(with: committedModel)
    try await focusedGitModel(in: runtime).refreshSnapshot(
      kind: .automatic, operationID: nil, slices: [.branch])
    XCTAssertGreaterThan(try focusedGitModel(in: runtime).branchPaletteRevision, revision)
    await Task.yield()
    await Task.yield()
    await palette.waitForPendingSearchForTesting()

    XCTAssertTrue(palette.isActionListOpen)
    XCTAssertEqual(palette.actionListRow?.title, "topic")
  }

  func testCommandPaletteRejectsCapturedBranchRowsAfterSameRepoGenerationReturns() async throws {
    let firstRepository = try makeGitRepository()
    let secondRepository = try makeGitRepository()
    defer {
      try? FileManager.default.removeItem(at: firstRepository)
      try? FileManager.default.removeItem(at: secondRepository)
    }
    let firstRoot = canonicalPath(firstRepository)
    let secondRoot = canonicalPath(secondRepository)
    let models = [
      GitRepositoryID(root: firstRoot): try paletteBranchModel(repoRoot: firstRoot, branchName: "first-topic"),
      GitRepositoryID(root: secondRoot): try paletteBranchModel(repoRoot: secondRoot, branchName: "second-topic"),
    ]
    let runtime = try makeRuntime(
      defaultTerminalCWD: firstRoot,
      gitRepositoryCacheLookup: { models[$0] },
      gitRepositoryRefresh: { request in
        paletteBranchOutcome(
          request: request,
          model: models[GitRepositoryID(root: request.repoRoot)]
        )
      }
    )

    await runtime.reconcileGitFocusedRepoRuntime()
    let firstContext = runtime.currentActionContext()
    let firstGeneration = try XCTUnwrap(firstContext.repo?.contextGeneration)
    runtime.commandPaletteController.open(context: firstContext)
    runtime.commandPaletteController.updateQuery("topic")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    XCTAssertEqual(
      runtime.commandPaletteController.flatRows.filter { $0.kind == .gitBranch }.map(\.title),
      ["first-topic"]
    )

    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID
    )
    runtime.recordToolCWD(
      localProvider(workingDirectory: secondRoot),
      for: paneID
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    let removedAfterSecondRepo = await waitForPaletteBranchRows(
      runtime,
      expectedTitles: []
    )
    XCTAssertTrue(removedAfterSecondRepo)

    runtime.recordToolCWD(
      localProvider(workingDirectory: firstRoot),
      for: paneID
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    let returnedToFirst = await waitUntilGitContext {
      guard
        let resolved = runtime.gitFocusedRepoRuntimeStore
          .model(for: runtime.workspaceTabStore.selectedTabID)?
          .state.resolvedContext
      else {
        return false
      }
      return resolved.repoRoot == firstRoot
        && resolved.contextGeneration != firstGeneration
    }
    XCTAssertTrue(returnedToFirst)
    let remainedInvalidAfterReturn = await waitForPaletteBranchRows(
      runtime,
      expectedTitles: []
    )
    XCTAssertTrue(remainedInvalidAfterReturn)

    runtime.commandPaletteController.close()
    runtime.commandPaletteController.open(context: runtime.currentActionContext())
    runtime.commandPaletteController.updateQuery("topic")
    await runtime.commandPaletteController.waitForPendingSearchForTesting()
    XCTAssertEqual(
      runtime.commandPaletteController.flatRows.filter { $0.kind == .gitBranch }.map(\.title),
      ["first-topic"]
    )
  }

  func testBranchScopeListsOnlyBranchesAndExplainsAMissingRepository() async throws {
    let repository = try makeGitRepository()
    defer { try? FileManager.default.removeItem(at: repository) }
    let repoRoot = canonicalPath(repository)
    let model = try paletteBranchModel(repoRoot: repoRoot, branchName: "topic")
    let runtime = try makeRuntime(
      defaultTerminalCWD: repoRoot,
      gitRepositoryCacheLookup: { root in
        root == GitRepositoryID(root: repoRoot) ? model : nil
      },
      gitRepositoryRefresh: { request in
        paletteBranchOutcome(request: request, model: model)
      }
    )
    await runtime.reconcileGitFocusedRepoRuntime()
    let palette = runtime.commandPaletteController
    let context = runtime.currentActionContext()

    palette.open(context: context)
    palette.updateQuery("bra")
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(palette.selectedRow?.kind, .scope)
    palette.tab()
    await palette.waitForPendingSearchForTesting()
    XCTAssertEqual(palette.query, "")
    XCTAssertEqual(Set(palette.flatRows.map(\.title)), ["main", "topic"])
    XCTAssertTrue(palette.flatRows.allSatisfy { $0.kind == .gitBranch })
    palette.escape()
    XCTAssertEqual(palette.query, "bra")
    XCTAssertNil(palette.activeScope)
    palette.close()

    let branches = try XCTUnwrap(PaletteScopes.scope(id: "branches"))
    palette.open(context: context, scope: branches)
    await palette.waitForPendingSearchForTesting()
    XCTAssertTrue(palette.flatRows.allSatisfy { $0.kind == .gitBranch })
    palette.escape()
    XCTAssertFalse(palette.isOpen)

    let plain = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: plain) }
    let outside = try makeRuntime(defaultTerminalCWD: canonicalPath(plain))
    let outsidePalette = outside.commandPaletteController
    let outsideContext = outside.currentActionContext()
    outsidePalette.open(context: outsideContext)
    outsidePalette.updateQuery("bra")
    await outsidePalette.waitForPendingSearchForTesting()
    XCTAssertFalse(outsidePalette.flatRows.contains { $0.kind == .scope })
    outsidePalette.close()
    outsidePalette.open(context: outsideContext, scope: branches)
    await outsidePalette.waitForPendingSearchForTesting()
    XCTAssertEqual(outsidePalette.renderModel.emptyResultsMessage, "Not in a git repository")
    XCTAssertNil(outsidePalette.feedback)
  }
}

private func paletteBranchModel(
  repoRoot: String,
  branchName: String,
  workingTree: GitWorkingTreeSnapshot = GitWorkingTreeSnapshot(),
  acceptedAt: TimeInterval = 1,
  aheadCount: Int = 0
) throws -> GitRepositoryStoreModel {
  let snapshot = GitRepositorySnapshot(
    repositoryID: GitRepositoryID(root: repoRoot),
    displayName: URL(fileURLWithPath: repoRoot).lastPathComponent,
    branch: GitBranchSnapshot(currentName: "main", aheadCount: aheadCount),
    branches: [
      GitBranchEntry(
        fullRefName: "refs/heads/main",
        displayName: "main",
        kind: .local,
        objectID: try GitObjectID(String(repeating: "a", count: 40)),
        isCurrent: true
      ),
      GitBranchEntry(
        fullRefName: "refs/heads/\(branchName)",
        displayName: branchName,
        kind: .local,
        objectID: try GitObjectID(String(repeating: "b", count: 40))
      ),
    ],
    workingTree: workingTree,
    availability: GitRepositoryAvailability(state: .available)
  )
  return GitRepositoryStoreModel(
    repoRoot: repoRoot,
    currentSnapshot: snapshot,
    lastKnownGoodSnapshot: snapshot,
    branchRefresh: GitRepositorySliceRefreshState(
      freshness: GitRepositoryStoreFreshness(
        lastKnownGoodUpdatedAt: Date(timeIntervalSince1970: acceptedAt)
      )
    )
  )
}

private func paletteBranchOutcome(
  request: GitFocusedRepoRuntimeRefreshRequest,
  model: GitRepositoryStoreModel?
) -> GitRepositoryRefreshOutcome {
  GitRepositoryRefreshOutcome(
    request: GitRefreshRequest(
      repoRoot: request.repoRoot,
      requestID: GitRequestID(UUID().uuidString),
      refreshGeneration: 1,
      operationID: request.operationID,
      workspaceID: request.workspaceID,
      workspaceTabID: request.workspaceTabID,
      paneContentID: request.sourcePaneContentID,
      panelMode: request.panelMode.rawValue,
      diffSource: request.diffSource
    ),
    snapshot: model?.currentSnapshot,
    model: model,
    error: nil
  )
}

private final class PaletteBranchRefreshModelBox: @unchecked Sendable {
  private let lock = NSLock()
  private var model: GitRepositoryStoreModel

  init(_ model: GitRepositoryStoreModel) {
    self.model = model
  }

  func current() -> GitRepositoryStoreModel {
    lock.lock()
    defer { lock.unlock() }
    return model
  }

  func replace(with model: GitRepositoryStoreModel) {
    lock.lock()
    self.model = model
    lock.unlock()
  }
}

@MainActor
private func waitForPaletteBranchRows(
  _ runtime: IbudoRuntime,
  expectedTitles: [String]
) async -> Bool {
  await waitUntilGitContext {
    runtime.commandPaletteController.flatRows
      .filter { $0.kind == .gitBranch }
      .map(\.title) == expectedTitles
  }
}
