import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices

extension GitFocusedRepoRuntimeStore {
  func reconcileSelectedTab(
    context: ActionContextSnapshot,
    liveTabIDs: Set<WorkspaceTabID>
  ) async -> Bool {
    closeRemovedModels(liveTabIDs: liveTabIDs)

    guard
      let workspaceID = context.workspace?.id,
      let workspaceTabID = context.workspaceTab?.id
    else {
      return false
    }

    if followedWorkspaceTabID != workspaceTabID {
      if let previousModel = followedWorkspaceTabID.flatMap({ models[$0] }) {
        previousModel.invalidateStashOperationPresentationOwnership()
        previousModel.invalidateBranchActionContextEpoch()
      }
      followedWorkspaceTabID = workspaceTabID
    }
    let model = model(workspaceID: workspaceID, workspaceTabID: workspaceTabID)
    guard
      let target = target(from: context, workspaceID: workspaceID, workspaceTabID: workspaceTabID)
    else {
      if holdsContent(of: model, context: context) {
        model.holdDisconnected(showsError: !awaitsFolderReport(of: model))
      } else {
        model.markUnavailable(
          unavailableReason(from: context),
          workspaceID: workspaceID,
          workspaceTabID: workspaceTabID
        )
      }
      resetSidebarDiffScopeIfRetargeted(workspaceTabID)
      return false
    }

    let accepted = await model.retargetAndResolve(target)
    resetSidebarDiffScopeIfRetargeted(workspaceTabID)
    if let resolved = model.state.resolvedContext { didUpdateResolvedContext?(resolved) }
    reprojectRemoteSync(model)
    if let repositoryID = model.state.resolvedContext?.repositoryID,
      let operationID = stashMutationOwnership.operationID(for: repositoryID),
      model.mutationCoordinator.beginStashMutation(operationID)
    {
      model.beginStashOperation(operationID)
      stashMutationModelOwners[operationID, default: []].insert(workspaceTabID)
    }
    if !model.isRetargeting,
      let repositoryID = model.state.resolvedContext?.repositoryID,
      let operationID = branchWorkflowCoordinator?.operationID(for: repositoryID)
    {
      model.beginBranchOperation(operationID)
    }
    return accepted
  }

  private func model(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID
  ) -> GitFocusedRepoRuntimeModel {
    if let model = models[workspaceTabID] {
      return model
    }
    let model = GitFocusedRepoRuntimeModel(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      resolver: resolver,
      cacheLookup: cacheLookup,
      refresher: refresher,
      coordinatedRefresh: coordinatedRefresh,
      beginCoordinatedMutation: beginCoordinatedMutation,
      endCoordinatedMutation: endCoordinatedMutation,
      stageFile: stageFile,
      unstageFile: unstageFile,
      stageFiles: stageFiles,
      unstageFiles: unstageFiles,
      stageAll: stageAll,
      unstageAll: unstageAll,
      commit: commit,
      traceRecorder: traceRecorder,
      recordActivity: recordActivity,
      memory: panelMemory.tab(workspaceTabID)
    )
    model.executionRuntime = executionRuntime
    model.isPanelInFront = { [weak self] in
      GitRuntimeComposition.notices?.isInFront() == true
        && self?.visibleGitPanelTabID() == workspaceTabID
    }
    models[workspaceTabID] = model
    return model
  }

  private func closeRemovedModels(liveTabIDs: Set<WorkspaceTabID>) {
    for tabID in models.keys where !liveTabIDs.contains(tabID) {
      models[tabID]?.close()
      models[tabID] = nil
    }
    panelMemory.forgetTabs(except: liveTabIDs)
  }

  func target(
    from context: ActionContextSnapshot,
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID
  ) -> GitFocusedRepoTarget? {
    guard case .source(let source) = focusedSource(context) else { return nil }
    var endpoint: GitRepositoryEndpoint?
    var executionID: String?
    if let remote = source.remote {
      guard let captured = try? executionRuntime?.remoteSource(for: remote) else { return nil }
      executionID = captured.0
      endpoint = captured.1
    }
    return GitFocusedRepoTarget(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      sourcePaneContentID: source.paneID,
      sourcePaneTitle: source.title,
      sourcePaneIndex: source.index,
      localCWD: source.cwd,
      cwdSource: source.cwdSource,
      terminalProviderGeneration: source.providerGeneration,
      endpoint: endpoint, executionID: executionID
    )
  }

  private func holdsContent(
    of model: GitFocusedRepoRuntimeModel, context: ActionContextSnapshot
  ) -> Bool {
    guard let shown = model.state.resolvedContext,
      case .ssh(let launch) = shown.repositoryID.endpoint
    else { return false }
    return FocusedPaneFolder.holdsRemoteContent(
      focused: context.selectedPane.flatMap { paneRecord($0.id) },
      source: paneRecord(shown.sourcePaneContentID), launch: launch, root: shown.localCWD)
  }

  private func awaitsFolderReport(of model: GitFocusedRepoRuntimeModel) -> Bool {
    let source = model.state.resolvedContext.flatMap { paneRecord($0.sourcePaneContentID) }
    return source?.sshTerminalContext?.awaitsFolderReport == true
  }

  private func unavailableReason(
    from context: ActionContextSnapshot
  ) -> GitFocusedRepoUnavailableReason {
    switch focusedSource(context) {
    case .unavailable(let reason): reason
    // The source resolved but the SSH session could not be captured.
    case .source(let source): source.remote != nil ? .remoteGitUnavailable : .noTerminalContext
    }
  }
}
