import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import Observation
import XCTest
import os

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapGitContextTests {
  func testMutationCompletionInvalidatesNativePanelAfterReadbackWithoutAnotherRefresh()
    async throws
  {
    for operation in [GitFocusedRepoRowOperation.stage, .unstage] {
      for scope in ["file", "folder", "bulk"] {
        let label = "\(operation.rawValue) \(scope)"
        let repo = try makeGitRepository()
        defer { try? FileManager.default.removeItem(at: repo) }
        let paths = ["Sources/first.swift", "Sources/second.swift"]
        let initialFiles = paths.map {
          GitChangedFile(
            path: $0,
            stagedState: operation == .unstage ? .modified : .none,
            unstagedState: operation == .stage ? .modified : .none,
            bucket: operation == .stage ? .unstaged : .staged
          )
        }
        let completedFiles = initialFiles.enumerated().map { index, file in
          if scope == "file", index != 0 { return file }
          return GitChangedFile(
            path: file.path,
            stagedState: operation == .stage ? .modified : .none,
            unstagedState: operation == .unstage ? .modified : .none,
            bucket: operation == .stage ? .staged : .unstaged
          )
        }
        let refresher = RecordingGitRefreshService(
          snapshots: [
            snapshot(repoRoot: canonicalPath(repo), files: initialFiles),
            snapshot(repoRoot: canonicalPath(repo), files: completedFiles),
          ]
        )
        let runtime = try makeRuntime(
          defaultTerminalCWD: repo.path,
          gitRepositoryRefresh: { request in await refresher.refresh(request) }
        )
        await runtime.reconcileGitFocusedRepoRuntime()
        let model = try focusedGitModel(in: runtime)
        let coordinator = model.mutationCoordinator
        let context = try resolvedContext(in: runtime)
        let tabID = runtime.workspaceTabStore.selectedTabID
        let startInvalidated = OSAllocatedUnfairLock(initialState: false)
        withObservationTracking {
          _ = nativeWorkspaceTabGitPanelTransientState(tabID: tabID, runtime: runtime)
        } onChange: {
          startInvalidated.withLock { $0 = true }
        }
        let preparation: GitFocusedRepoMutationPreparation
        switch scope {
        case "file":
          preparation = coordinator.prepareFile(
            context: context, path: paths[0], operation: operation
          )
        case "folder":
          preparation = coordinator.prepareFolder(
            context: context, path: "Sources",
            sectionID: "tracked", operation: operation
          )
        default:
          preparation = coordinator.prepareBulk(context: context, operation: operation)
        }
        guard case .started(let mutation) = preparation else {
          XCTFail("Expected mutation to start: \(label)")
          continue
        }
        XCTAssertTrue(startInvalidated.withLock { $0 }, label)

        await model.refreshAfterMutation(
          mutation, completion: GitOperationCompletion(refreshDomains: [.status])
        )
        XCTAssertEqual(
          model.state.resolvedContext?.snapshot?.workingTree.changedFiles, completedFiles, label
        )
        let invalidated = OSAllocatedUnfairLock(initialState: false)
        let pending = withObservationTracking {
          nativeWorkspaceTabGitPanelTransientState(tabID: tabID, runtime: runtime)
        } onChange: {
          invalidated.withLock { $0 = true }
        }
        XCTAssertEqual(pending.isBulkOperationPending, scope == "bulk", label)
        XCTAssertEqual(
          Set(pending.pendingRowOperations.keys),
          scope == "bulk" ? [] : Set(scope == "file" ? [paths[0]] : paths), label
        )

        coordinator.finish(mutation)

        XCTAssertTrue(invalidated.withLock { $0 }, label)
        let completed = nativeWorkspaceTabGitPanelTransientState(tabID: tabID, runtime: runtime)
        XCTAssertFalse(completed.isBulkOperationPending, label)
        XCTAssertTrue(completed.pendingRowOperations.isEmpty, label)
        let requests = await refresher.requests()
        XCTAssertEqual(requests.count, 2, label)
      }
    }
  }

  func testSuccessfulMutationRefreshesCapturedRepoAfterSidebarRetargetOrClose() async throws {
    for transition in SidebarMutationLifetimeTransition.allCases {
      let originalRepo = try makeGitRepository()
      let secondRepo = try makeGitRepository()
      defer {
        try? FileManager.default.removeItem(at: originalRepo)
        try? FileManager.default.removeItem(at: secondRepo)
      }
      let originalRoot = canonicalPath(originalRepo)
      let file = GitChangedFile(
        path: "App.swift",
        status: .modified,
        unstagedState: .modified,
        bucket: .unstaged
      )
      let harness = RuntimeGitRefreshHarness(files: [file])
      let mutations = DeferredGitMutationService()
      let runtime = try makeMutationLifetimeRuntime(
        repositoryURL: originalRepo,
        harness: harness,
        stageFile: { request in try await mutations.stage(request) }
      )

      await runtime.reconcileGitFocusedRepoRuntime()
      dispatchMutationLifetime("workspace_tab.toggle_git_sidebar", in: runtime)
      let sidebarReady = await harness.waitForAcquisitionCount(1)
      XCTAssertTrue(sidebarReady, transition.rawValue)
      let terminalPaneID = try XCTUnwrap(
        runtime.workspaceTabStore.selectedTab?.focusState.lastFocusedTerminalLikePaneContentID
      )
      try realizeMutationLifetimeChanges(path: file.path, in: runtime)
      let changesReady = await harness.waitForChangesReceiptCount(1)
      XCTAssertTrue(changesReady, transition.rawValue)
      let initialChangesGeneration = await harness.latestChangesGeneration()

      XCTAssertEqual(
        runtime.actionDispatcher.dispatch(
          ActionRequest(id: "git.stage_file", payload: ["path": .string(file.path)]),
          context: runtime.currentActionContext()
        ),
        .succeeded(ActionDispatchReceipt(actionID: "git.stage_file"))
      )
      await mutations.waitForStageCount(1)
      let requests = await mutations.stageRequests()
      let mutationRequest = try XCTUnwrap(requests.first)

      switch transition {
      case .retarget:
        runtime.recordNvimTerminalContextProvider(
          localProvider(workingDirectory: secondRepo.path),
          for: terminalPaneID
        )
        await runtime.reconcileGitFocusedRepoRuntime()
        XCTAssertEqual(try resolvedContext(in: runtime).repoRoot, canonicalPath(secondRepo))
      case .close:
        try focusedGitModel(in: runtime).close()
      }

      await mutations.completeStage(
        at: 0,
        with: .success(GitOperationCompletion(refreshDomains: [.status]))
      )
      let refreshCompleted = await harness.waitForRequest(
        operationID: mutationRequest.operationID
      )
      XCTAssertTrue(refreshCompleted, transition.rawValue)
      let recordedRequest = await harness.request(operationID: mutationRequest.operationID)
      let completedRequest = try XCTUnwrap(recordedRequest)
      XCTAssertEqual(
        completedRequest.acquisition.repositoryID,
        GitRepositoryID(root: originalRoot),
        transition.rawValue
      )
      XCTAssertEqual(completedRequest.requestedSlices, [.workingTree], transition.rawValue)
      XCTAssertEqual(
        completedRequest.effect.operationIDs,
        [mutationRequest.operationID],
        transition.rawValue
      )
      XCTAssertTrue(completedRequest.hasChangesReceipt, transition.rawValue)
      XCTAssertGreaterThan(
        completedRequest.latestChangesGeneration ?? 0,
        initialChangesGeneration ?? 0,
        transition.rawValue
      )
      let emittedSignalCount = await harness.emittedSignalCount()
      XCTAssertEqual(emittedSignalCount, 0, transition.rawValue)
    }
  }

  private func dispatchMutationLifetime(
    _ actionID: ActionID,
    payload: [String: ActionPayload] = [:],
    in runtime: IbudoRuntime
  ) {
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: actionID, payload: payload),
      context: runtime.currentActionContext()
    )
  }

  private func realizeMutationLifetimeChanges(
    path: String,
    in runtime: IbudoRuntime
  ) throws {
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    _ = try XCTUnwrap(projection.selectedBonsplitSurface())
    dispatchMutationLifetime(
      "git.open_changes",
      payload: ["path": .string(path)],
      in: runtime
    )
    let pane = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first { $0.kind == .changes }
    )
    let surface = try XCTUnwrap(
      runtime.bonsplitWorkspaceTabSurfaceRegistry.surface(
        for: runtime.workspaceTabStore.selectedTabID
      )
    )
    let paneID = try XCTUnwrap(surface.paneID(for: pane.id))
    let tabID = try XCTUnwrap(surface.tabID(for: pane.id))
    let request = try XCTUnwrap(surface.renderRequest(for: tabID, in: paneID))
    _ = runtime.diffPaneContentRenderer()(request)
  }

  private func makeMutationLifetimeRuntime(
    repositoryURL: URL,
    harness: RuntimeGitRefreshHarness,
    stageFile: @escaping GitFocusedRepoRuntimeFileMutation
  ) throws -> IbudoRuntime {
    try makeRuntime(
      defaultTerminalCWD: repositoryURL.path,
      gitCoordinatedRepositoryRefresh: { request, store in
        await harness.acquire(request, store: store)
      },
      gitWatchLayoutResolver: { repositoryID, _ in
        try RuntimeGitRefreshHarness.layout(repositoryID)
      },
      gitWatchStarter: { _ in await harness.startWatching() },
      gitStageFile: stageFile
    )
  }
}

private enum SidebarMutationLifetimeTransition: String, CaseIterable {
  case retarget
  case close
}
