import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
extension RuntimeLaunchBootstrapGitContextTests {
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
