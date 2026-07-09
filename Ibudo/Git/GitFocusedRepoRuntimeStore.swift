import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import Observation

@MainActor
@Observable
final class GitFocusedRepoRuntimeStore {
  private var models: [WorkspaceTabID: GitFocusedRepoRuntimeModel] = [:]
  @ObservationIgnored private let resolver: GitFocusedRepoRuntimeResolver
  @ObservationIgnored private let traceRecorder: RuntimeTraceRecorder?

  init(
    repositoryResolver: GitRepositoryResolver = GitRepositoryResolver(),
    traceRecorder: RuntimeTraceRecorder?
  ) {
    self.resolver = { path, requestID in
      await repositoryResolver.resolve(path: path, requestID: requestID)
    }
    self.traceRecorder = traceRecorder
  }

  init(
    resolver: @escaping GitFocusedRepoRuntimeResolver,
    traceRecorder: RuntimeTraceRecorder?
  ) {
    self.resolver = resolver
    self.traceRecorder = traceRecorder
  }

  func model(for tabID: WorkspaceTabID) -> GitFocusedRepoRuntimeModel? {
    models[tabID]
  }

  func reconcileSelectedTab(
    context: ActionContextSnapshot,
    liveTabIDs: Set<WorkspaceTabID>
  ) async {
    closeRemovedModels(liveTabIDs: liveTabIDs)

    guard
      let workspaceID = context.workspace?.id,
      let workspaceTabID = context.workspaceTab?.id
    else {
      return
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
      return
    }

    await model.retargetAndResolve(target)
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
      traceRecorder: traceRecorder
    )
    models[workspaceTabID] = model
    return model
  }

  private func closeRemovedModels(liveTabIDs: Set<WorkspaceTabID>) {
    for tabID in models.keys where !liveTabIDs.contains(tabID) {
      models[tabID]?.close()
      models[tabID] = nil
    }
  }

  private func target(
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
    guard resolved.paneKind != .sshTerminal, resolved.remoteCWD == nil else {
      return nil
    }
    guard let localCWD = resolved.localCWD else {
      return nil
    }

    return GitFocusedRepoTarget(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      sourcePaneContentID: pane.id,
      sourcePaneTitle: boundedSourceTitle(pane.sourcePaneTitle),
      sourcePaneIndex: pane.sourcePaneIndex ?? 0,
      localCWD: localCWD,
      cwdSource: resolved.cwdSource,
      terminalProviderGeneration: resolved.providerGeneration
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
    if resolved.paneKind == .sshTerminal || resolved.remoteCWD != nil {
      return .remoteGitUnavailable
    }
    if resolved.localCWD == nil {
      return .noLocalCWD
    }
    return .noTerminalContext
  }
}
