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
  @ObservationIgnored private let cacheLookup: GitFocusedRepoRuntimeCacheLookup
  @ObservationIgnored private let refresher: GitFocusedRepoRuntimeRefresher
  @ObservationIgnored private let coordinatedRefresh: GitFocusedRepoCoordinatedRefresh?
  @ObservationIgnored private let stageFile: GitFocusedRepoRuntimeFileMutation
  @ObservationIgnored private let unstageFile: GitFocusedRepoRuntimeFileMutation
  @ObservationIgnored private let stageFiles: GitFocusedRepoRuntimeFileBatchMutation
  @ObservationIgnored private let unstageFiles: GitFocusedRepoRuntimeFileBatchMutation
  @ObservationIgnored private let stageAll: GitFocusedRepoRuntimeBulkMutation
  @ObservationIgnored private let unstageAll: GitFocusedRepoRuntimeBulkMutation
  @ObservationIgnored private let commit: GitFocusedRepoRuntimeCommitMutation
  @ObservationIgnored private let traceRecorder: RuntimeTraceRecorder?
  @ObservationIgnored private let recordActivity: GitFocusedRepoRuntimeActivityRecorder?

  var usesCoordinatedRefresh: Bool {
    coordinatedRefresh != nil
  }

  init(
    repositoryResolver: GitRepositoryResolver = GitRepositoryResolver(),
    repositoryRefreshService: GitRepositoryRefreshService,
    repositoryMutationService: GitRepositoryMutationService,
    traceRecorder: RuntimeTraceRecorder?
  ) {
    self.resolver = { path, requestID in
      await repositoryResolver.resolve(path: path, requestID: requestID)
    }
    self.cacheLookup = { repoRoot in
      await repositoryRefreshService.cachedModel(for: repoRoot)
    }
    self.refresher = { request in
      await repositoryRefreshService.refresh(
        repoRoot: request.repoRoot,
        slices: request.slices,
        operationID: request.operationID,
        workspaceID: request.workspaceID,
        workspaceTabID: request.workspaceTabID,
        paneContentID: request.sourcePaneContentID,
        panelMode: request.panelMode.rawValue,
        diffSource: request.diffSource
      )
    }
    self.coordinatedRefresh = nil
    self.stageFile = { request in
      try await repositoryMutationService.stageFile(
        repoRoot: request.repoRoot,
        file: request.file,
        operationID: request.operationID,
        requestID: request.requestID
      )
    }
    self.unstageFile = { request in
      try await repositoryMutationService.unstageFile(
        repoRoot: request.repoRoot,
        file: request.file,
        operationID: request.operationID,
        requestID: request.requestID
      )
    }
    self.stageFiles = { request in
      try await repositoryMutationService.stageFiles(
        repoRoot: request.repoRoot,
        files: request.files,
        operationID: request.operationID,
        requestID: request.requestID
      )
    }
    self.unstageFiles = { request in
      try await repositoryMutationService.unstageFiles(
        repoRoot: request.repoRoot,
        files: request.files,
        operationID: request.operationID,
        requestID: request.requestID
      )
    }
    self.stageAll = { request in
      try await repositoryMutationService.stageAll(
        repoRoot: request.repoRoot,
        operationID: request.operationID,
        requestID: request.requestID
      )
    }
    self.unstageAll = { request in
      try await repositoryMutationService.unstageAll(
        repoRoot: request.repoRoot,
        operationID: request.operationID,
        requestID: request.requestID
      )
    }
    self.commit = { request in
      try await repositoryMutationService.commit(
        repoRoot: request.repoRoot,
        message: request.message,
        operationID: request.operationID,
        requestID: request.requestID
      )
    }
    self.traceRecorder = traceRecorder
    self.recordActivity = nil
  }

  init(
    resolver: @escaping GitFocusedRepoRuntimeResolver,
    cacheLookup: @escaping GitFocusedRepoRuntimeCacheLookup,
    refresher: @escaping GitFocusedRepoRuntimeRefresher,
    stageFile: @escaping GitFocusedRepoRuntimeFileMutation,
    unstageFile: @escaping GitFocusedRepoRuntimeFileMutation,
    stageFiles: @escaping GitFocusedRepoRuntimeFileBatchMutation,
    unstageFiles: @escaping GitFocusedRepoRuntimeFileBatchMutation,
    stageAll: @escaping GitFocusedRepoRuntimeBulkMutation,
    unstageAll: @escaping GitFocusedRepoRuntimeBulkMutation,
    commit: @escaping GitFocusedRepoRuntimeCommitMutation,
    traceRecorder: RuntimeTraceRecorder?,
    recordActivity: GitFocusedRepoRuntimeActivityRecorder? = nil,
    coordinatedRefresh: GitFocusedRepoCoordinatedRefresh? = nil
  ) {
    self.resolver = resolver
    self.cacheLookup = cacheLookup
    self.refresher = refresher
    self.coordinatedRefresh = coordinatedRefresh
    self.stageFile = stageFile
    self.unstageFile = unstageFile
    self.stageFiles = stageFiles
    self.unstageFiles = unstageFiles
    self.stageAll = stageAll
    self.unstageAll = unstageAll
    self.commit = commit
    self.traceRecorder = traceRecorder
    self.recordActivity = recordActivity
  }

  func sidebarDemand(
    context: ActionContextSnapshot,
    requiresVisiblePanel: Bool = true
  ) -> GitRepositoryDemand? {
    guard !requiresVisiblePanel || context.activePanelMode == .git,
      let tabID = context.workspaceTab?.id,
      let model = models[tabID],
      sourceActionContext(context, matches: model),
      let resolved = model.state.resolvedContext,
      let receipt = try? GitSidebarRefreshReceipt(
        workspaceID: resolved.workspaceID,
        workspaceTabID: resolved.workspaceTabID,
        sourcePaneContentID: resolved.sourcePaneContentID,
        resolvedContextGeneration: resolved.contextGeneration,
        terminalProviderGeneration: resolved.terminalProviderGeneration,
        repositoryID: resolved.repositoryID,
        repoRoot: resolved.repoRoot
      )
    else {
      return nil
    }
    return try? GitRepositoryDemand(
      id: GitRepositoryDemandID("sidebar:\(resolved.workspaceTabID.rawValue)"),
      repositoryID: resolved.repositoryID,
      source: .sidebar(receipt)
    )
  }

  func publishCoordinatedRefresh(
    _ result: GitCoalescedRefreshResult,
    consumerReceipts: Set<GitRefreshConsumerReceipt>
  ) {
    guard let outcome = result.outcome else { return }
    for receipt in consumerReceipts {
      guard case .sidebar(let sidebar) = receipt,
        let model = models[sidebar.workspaceTabID]
      else {
        continue
      }
      model.publishCoordinatedRefresh(
        outcome,
        receipt: sidebar,
        effect: result.request.effect,
        slices: result.request.requestedSlices
      )
    }
  }

  func sidebarPresentedSlices(context: ActionContextSnapshot)
    -> Set<GitRepositoryRefreshSlice>
  {
    guard let tabID = context.workspaceTab?.id,
      let model = models[tabID],
      sourceActionContext(context, matches: model)
    else {
      return []
    }
    return model.selectedPanelTab == .history
      ? Set(GitRepositoryRefreshSlice.allCases)
      : [.workingTree]
  }

  func refreshFocusedRepo(context: ActionContextSnapshot) -> GitActionResult {
    guard
      let tabID = context.workspaceTab?.id,
      let model = models[tabID],
      actionContext(context, matches: model)
    else {
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    model.refreshFromUserAction()
    return .succeeded
  }

  func stageFile(path: String, context: ActionContextSnapshot) -> GitActionResult {
    guard let tabID = context.workspaceTab?.id, let model = models[tabID] else {
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    guard actionContext(context, matches: model) else {
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    return model.stageFileFromUserAction(path: path)
  }

  func unstageFile(path: String, context: ActionContextSnapshot) -> GitActionResult {
    guard let tabID = context.workspaceTab?.id, let model = models[tabID] else {
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    guard actionContext(context, matches: model) else {
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    return model.unstageFileFromUserAction(path: path)
  }

  func stageFolder(
    path: String,
    sectionID: String,
    context: ActionContextSnapshot
  ) -> GitActionResult {
    guard let tabID = context.workspaceTab?.id, let model = models[tabID] else {
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    guard actionContext(context, matches: model) else {
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    return model.stageFolderFromUserAction(path: path, sectionID: sectionID)
  }

  func unstageFolder(
    path: String,
    sectionID: String,
    context: ActionContextSnapshot
  ) -> GitActionResult {
    guard let tabID = context.workspaceTab?.id, let model = models[tabID] else {
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    guard actionContext(context, matches: model) else {
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    return model.unstageFolderFromUserAction(path: path, sectionID: sectionID)
  }

  func stageAll(context: ActionContextSnapshot) -> GitActionResult {
    guard let tabID = context.workspaceTab?.id, let model = models[tabID] else {
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    guard actionContext(context, matches: model) else {
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    return model.stageAllFromUserAction()
  }

  func unstageAll(context: ActionContextSnapshot) -> GitActionResult {
    guard let tabID = context.workspaceTab?.id, let model = models[tabID] else {
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    guard actionContext(context, matches: model) else {
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    return model.unstageAllFromUserAction()
  }

  func commit(message: String?, context: ActionContextSnapshot) -> GitActionResult {
    guard let tabID = context.workspaceTab?.id, let model = models[tabID] else {
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    guard actionContext(context, matches: model) else {
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    return model.commitFromUserAction(message: message)
  }

  func updateCommitDraft(_ draft: String, context: ActionContextSnapshot) -> GitActionResult {
    guard let tabID = context.workspaceTab?.id, let model = models[tabID] else {
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    guard actionContext(context, matches: model) else {
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    model.updateCommitDraft(draft)
    return .succeeded
  }

  func selectPanelTab(
    _ tab: GitFocusedRepoPanelTab,
    context: ActionContextSnapshot
  ) -> GitActionResult {
    withCurrentModel(context: context) { $0.selectPanelTab(tab) }
  }

  func selectPanelPath(_ path: String?, context: ActionContextSnapshot) -> GitActionResult {
    withCurrentModel(context: context) { $0.selectPanelPath(path) }
  }

  func setExpandedPanelNodeIDs(
    _ nodeIDs: Set<String>,
    context: ActionContextSnapshot
  ) -> GitActionResult {
    withCurrentModel(context: context) { $0.setExpandedPanelNodeIDs(nodeIDs) }
  }

  func toggleExpandedPanelNodeID(
    _ nodeID: String,
    defaultNodeIDs: Set<String>,
    context: ActionContextSnapshot
  ) -> GitActionResult {
    withCurrentModel(context: context) {
      $0.toggleExpandedPanelNodeID(nodeID, defaultNodeIDs: defaultNodeIDs)
    }
  }

  func setPanelScrollAnchor(
    _ anchor: String?,
    context: ActionContextSnapshot
  ) -> GitActionResult {
    withCurrentModel(context: context) { $0.setPanelScrollAnchor(anchor) }
  }

  func model(for tabID: WorkspaceTabID) -> GitFocusedRepoRuntimeModel? {
    models[tabID]
  }

  private func withCurrentModel(
    context: ActionContextSnapshot,
    update: (GitFocusedRepoRuntimeModel) -> Void
  ) -> GitActionResult {
    guard let tabID = context.workspaceTab?.id, let model = models[tabID] else {
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    guard actionContext(context, matches: model) else {
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    update(model)
    return .succeeded
  }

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

    let model = model(workspaceID: workspaceID, workspaceTabID: workspaceTabID)
    guard
      let target = target(from: context, workspaceID: workspaceID, workspaceTabID: workspaceTabID)
    else {
      model.markUnavailable(
        unavailableReason(from: context),
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID
      )
      return false
    }

    return await model.retargetAndResolve(target)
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

  private func actionContext(
    _ actionContext: ActionContextSnapshot,
    matches model: GitFocusedRepoRuntimeModel
  ) -> Bool {
    guard
      let repo = actionContext.repo,
      sourceActionContext(actionContext, matches: model),
      let context = model.state.resolvedContext,
      GitRepositoryPath.canonicalRoot(repo.root) == context.repoRoot
    else {
      return false
    }
    return true
  }

  private func sourceActionContext(
    _ actionContext: ActionContextSnapshot,
    matches model: GitFocusedRepoRuntimeModel
  ) -> Bool {
    guard
      let context = model.state.resolvedContext,
      actionContext.workspace?.id == context.workspaceID,
      actionContext.workspaceTab?.id == context.workspaceTabID,
      let pane = actionContext.lastTerminalLikePane,
      pane.id == context.sourcePaneContentID,
      let resolved = pane.resolvedTerminalContext,
      resolved.workspaceID == context.workspaceID,
      resolved.workspaceTabID == context.workspaceTabID,
      resolved.paneContentID == context.sourcePaneContentID,
      resolved.paneKind != .sshTerminal,
      resolved.remoteCWD == nil,
      resolved.localCWD == context.localCWD,
      resolved.cwdSource == context.cwdSource,
      resolved.providerGeneration == context.terminalProviderGeneration
    else {
      return false
    }
    return true
  }
}
