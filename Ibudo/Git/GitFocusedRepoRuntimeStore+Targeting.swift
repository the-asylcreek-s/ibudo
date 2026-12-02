import Foundation
import IbudoCommands
import IbudoCore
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
      model.markUnavailable(
        unavailableReason(from: context),
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID
      )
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
      recordActivity: recordActivity
    )
    model.executionRuntime = executionRuntime
    models[workspaceTabID] = model
    return model
  }

  private func closeRemovedModels(liveTabIDs: Set<WorkspaceTabID>) {
    for tabID in models.keys where !liveTabIDs.contains(tabID) {
      models[tabID]?.close()
      models[tabID] = nil
      sidebarDiffScopes[tabID] = nil
    }
  }

  func target(
    from context: ActionContextSnapshot,
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID
  ) -> GitFocusedRepoTarget? {
    guard
      let pane = context.lastTerminalLikePane,
      let resolved = pane.resolvedTerminalContext
    else {
      return nil
    }
    let endpoint: GitRepositoryEndpoint?
    let executionID: String?
    let cwd: String?
    if resolved.paneKind == .sshTerminal {
      guard let remoteCWD = resolved.remoteCWD?.path,
        let source = try? executionRuntime?.remoteSource(for: resolved)
      else { return nil }
      executionID = source.0
      endpoint = source.1
      cwd = remoteCWD
    } else {
      endpoint = nil
      executionID = nil
      cwd = resolved.localCWD
    }
    guard let localCWD = cwd else { return nil }

    return GitFocusedRepoTarget(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      sourcePaneContentID: pane.id,
      sourcePaneTitle: boundedSourceTitle(pane.sourcePaneTitle),
      sourcePaneIndex: pane.sourcePaneIndex ?? 0,
      localCWD: localCWD,
      cwdSource: resolved.cwdSource,
      terminalProviderGeneration: resolved.resourceGeneration,
      endpoint: endpoint, executionID: executionID
    )
  }

  private func boundedSourceTitle(_ title: String?) -> String {
    guard let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty
    else {
      return ""
    }
    return String(trimmed.prefix(80))
  }

  private func unavailableReason(
    from context: ActionContextSnapshot
  ) -> GitFocusedRepoUnavailableReason {
    guard let pane = context.lastTerminalLikePane else {
      return .noTerminalContext
    }
    guard let resolved = pane.resolvedTerminalContext else {
      return .noTerminalContext
    }
    if resolved.paneKind == .sshTerminal {
      if resolved.remoteCapabilitySessionID != nil, resolved.remoteCWD == nil { return .noRemoteCWD }
      return .remoteGitUnavailable
    }
    if resolved.remoteCWD != nil { return .remoteGitUnavailable }
    if resolved.localCWD == nil {
      return .noLocalCWD
    }
    return .noTerminalContext
  }

}
