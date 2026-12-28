import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import Observation

typealias GitFocusedRepoCoordinatedMutationBoundary =
  @MainActor @Sendable (GitRepositoryID, GitOperationID) async -> Void

@MainActor
@Observable
final class GitFocusedRepoRuntimeStore {
  @ObservationIgnored var openSidebarFilePreview:
    (@MainActor (GitFocusedRepoContext, String) -> String?)?
  @ObservationIgnored var sidebarCommentOwner:
    ((GitFocusedRepoContext) -> DiffPaneCommentOwner?)?
  @ObservationIgnored var didUpdateResolvedContext: ((GitFocusedRepoContext) -> Void)?
  @ObservationIgnored var executionRuntime: GitRepositoryExecutionRuntime?
  /// The owner's layout record for a pane, so previews and diffs report their own folder.
  @ObservationIgnored var paneRecord: @MainActor (PaneContentID) -> PaneContentRecord? = { _ in nil }
  @ObservationIgnored var imagePreviews = GitImagePreviewCache()
  @ObservationIgnored var panelMemory = GitPanelMemory()
  var conflictSession = GitConflictSessionState()
  var allowsViewerFiles = true
  var models: [WorkspaceTabID: GitFocusedRepoRuntimeModel] = [:]
  var remoteSyncProjections: [GitRepositoryID: GitRemoteSyncProjection] = [:]
  var stashMutationOwnership = GitStashMutationOwnership()
  var stashMutationModelOwners: [GitOperationID: Set<WorkspaceTabID>] = [:]
  var issuedStashConfirmations: [String: GitFocusedRepoIssuedStashConfirmation] = [:]
  var followedWorkspaceTabID: WorkspaceTabID?
  @ObservationIgnored var visibleGitPanelTabID: @MainActor () -> WorkspaceTabID? = { nil }
  @ObservationIgnored let resolver: GitFocusedRepoRuntimeResolver
  @ObservationIgnored let cacheLookup: GitFocusedRepoRuntimeCacheLookup
  @ObservationIgnored let refresher: GitFocusedRepoRuntimeRefresher
  @ObservationIgnored let coordinatedRefresh: GitFocusedRepoCoordinatedRefresh?
  @ObservationIgnored let beginCoordinatedMutation: GitFocusedRepoCoordinatedMutationBoundary?
  @ObservationIgnored let endCoordinatedMutation: GitFocusedRepoCoordinatedMutationBoundary?
  @ObservationIgnored let stageFile: GitFocusedRepoRuntimeFileMutation
  @ObservationIgnored let unstageFile: GitFocusedRepoRuntimeFileMutation
  @ObservationIgnored let stageFiles: GitFocusedRepoRuntimeFileBatchMutation
  @ObservationIgnored let unstageFiles: GitFocusedRepoRuntimeFileBatchMutation
  @ObservationIgnored let stageAll: GitFocusedRepoRuntimeBulkMutation
  @ObservationIgnored let unstageAll: GitFocusedRepoRuntimeBulkMutation
  @ObservationIgnored let commit: GitFocusedRepoRuntimeCommitMutation
  @ObservationIgnored private let stashMutationService: GitStashMutationService?
  @ObservationIgnored let branchWorkflowCoordinator: GitBranchWorkflowCoordinator?
  @ObservationIgnored let traceRecorder: RuntimeTraceRecorder?
  @ObservationIgnored let recordActivity: GitFocusedRepoRuntimeActivityRecorder?
  @ObservationIgnored var branchPresentationHandler:
    (@MainActor (GitFocusedRepoBranchPresentation) -> Void)?
  @ObservationIgnored var branchOperationLifetimes:
    [GitOperationID: GitFocusedRepoBranchOperationLifetime] = [:]
  @ObservationIgnored var branchRuntimeIsTerminating = false

  var usesCoordinatedRefresh: Bool {
    coordinatedRefresh != nil
  }

  init(
    repositoryResolver: GitRepositoryResolver = GitRepositoryResolver(),
    repositoryRefreshService: GitRepositoryRefreshService,
    repositoryMutationService: GitRepositoryMutationService,
    stashMutationService: GitStashMutationService? = nil,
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
    self.beginCoordinatedMutation = nil
    self.endCoordinatedMutation = nil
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
        requestID: request.requestID,
        amend: request.amend,
        expectedHead: request.expectedHead, expectedBranch: request.expectedBranch
      )
    }
    self.stashMutationService = stashMutationService
    self.branchWorkflowCoordinator = GitBranchWorkflowCoordinator(
      mutationService: repositoryMutationService
    )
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
    stashMutationService: GitStashMutationService? = nil,
    branchMutationService: GitRepositoryMutationService? = nil,
    traceRecorder: RuntimeTraceRecorder?,
    recordActivity: GitFocusedRepoRuntimeActivityRecorder? = nil,
    coordinatedRefresh: GitFocusedRepoCoordinatedRefresh? = nil,
    beginCoordinatedMutation: GitFocusedRepoCoordinatedMutationBoundary? = nil,
    endCoordinatedMutation: GitFocusedRepoCoordinatedMutationBoundary? = nil
  ) {
    self.resolver = resolver
    self.cacheLookup = cacheLookup
    self.refresher = refresher
    self.coordinatedRefresh = coordinatedRefresh
    self.beginCoordinatedMutation = beginCoordinatedMutation
    self.endCoordinatedMutation = endCoordinatedMutation
    self.stageFile = stageFile
    self.unstageFile = unstageFile
    self.stageFiles = stageFiles
    self.unstageFiles = unstageFiles
    self.stageAll = stageAll
    self.unstageAll = unstageAll
    self.commit = commit
    self.stashMutationService = stashMutationService
    self.branchWorkflowCoordinator = branchMutationService.map(GitBranchWorkflowCoordinator.init)
    self.traceRecorder = traceRecorder
    self.recordActivity = recordActivity
  }

  /// The active tab's repository always has demand, so its metadata stays live; only the Git panel
  /// or the palette (`needsWorkingTree`) adds the working tree.
  func sidebarDemand(
    context: ActionContextSnapshot,
    needsWorkingTree: Bool
  ) -> GitRepositoryDemand? {
    guard let tabID = context.workspaceTab?.id,
      let model = models[tabID],
      sourceActionContext(context, matches: model),
      let resolved = model.state.resolvedContext,
      let receipt = model.sidebarReceipt(for: resolved)
    else {
      return nil
    }
    return try? GitRepositoryDemand(
      id: GitRepositoryDemandID("sidebar:\(resolved.workspaceTabID.rawValue)"),
      repositoryID: resolved.repositoryID,
      source: .sidebar(receipt),
      needsWorkingTree: needsWorkingTree
    )
  }

  func setCoordinatedRefreshActivity(
    _ isActive: Bool, consumerReceipts: Set<GitRefreshConsumerReceipt>,
    slices: Set<GitRepositoryRefreshSlice>
  ) {
    for receipt in consumerReceipts {
      guard case .sidebar(let sidebar) = receipt else { continue }
      models[sidebar.workspaceTabID]?.setCoordinatedRefreshActivity(
        isActive, receipt: sidebar, slices: slices)
    }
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
      if let context = model.state.resolvedContext { didUpdateResolvedContext?(context) }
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
    // History backs the Changes scope menu's Commits list. It is a materialized slice, so it
    // reloads on HEAD and ref changes, not on working-tree edits.
    return model.selectedPanelTab == .history
      ? Set(GitRepositoryRefreshSlice.allCases)
      : [.branch, .workingTree, .history]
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

  func commit(message: String?, context: ActionContextSnapshot, amend: Bool = false)
    -> GitActionResult
  {
    guard let tabID = context.workspaceTab?.id, let model = models[tabID] else {
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    guard actionContext(context, matches: model) else {
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    return model.commitFromUserAction(message: message, amend: amend)
  }

  func nativeHistorySource(
    targetID: String,
    context: ActionContextSnapshot
  ) async -> CapturedDiffSource? {
    guard let model = currentActionModel(context: context),
      let target = model.nativeHistoryTarget(id: targetID)
    else {
      if let model = currentActionModel(context: context) {
        _ = await model.revalidateNativeSlices([.history])
      }
      return nil
    }
    return target.source
  }

  func nativeStashTarget(
    targetID: String,
    context: ActionContextSnapshot
  ) async -> GitFocusedRepoStashActionTarget? {
    guard let model = currentActionModel(context: context),
      let target = model.nativeStashTarget(id: targetID)
    else {
      if let model = currentActionModel(context: context) {
        _ = await model.revalidateNativeSlices([.stash])
      }
      return nil
    }
    return target
  }

  func stashMutationAvailability(
    targetID: String?,
    context: ActionContextSnapshot
  ) -> ActionAvailability {
    guard let model = currentActionModel(context: context) else {
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    guard (model.executionBundle?.stash ?? stashMutationService) != nil else {
      return .unavailable(GitActionHandlers.unavailableRuntime())
    }
    guard let resolved = model.state.resolvedContext else {
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    guard !stashMutationOwnership.isPending(resolved.repositoryID) else {
      return .unavailable(
        ActionUnavailable(
          reason: "A stash operation is already in progress for this repository.",
          diagnosticCode: "git_stash_operation_pending"
        ))
    }
    return .available
  }

  func createStash(
    target: GitStashCreateTarget,
    message: String?,
    context: ActionContextSnapshot
  ) async -> GitActionResult {
    guard let model = currentActionModel(context: context),
      let resolved = model.state.resolvedContext,
      let stashMutationService = model.executionBundle?.stash ?? stashMutationService
    else {
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    let operationID = GitOperationID(UUID().uuidString)
    return await withStashMutation(
      operationID,
      model: model,
      repositoryID: resolved.repositoryID,
      unavailable: GitActionResult.unavailable(stashOperationPending())
    ) {
      let request = GitStashCreateRequest(
        repoRoot: resolved.repoRoot,
        target: target,
        message: message,
        operationID: operationID,
        requestID: GitRequestID(UUID().uuidString)
      )
      guard let originatingReceipt = stashOriginReceipt(resolved) else {
        return .unavailable(GitActionHandlers.missingResolvedRepo())
      }
      let evidence = GitStashMutationEvidence(
        requestID: request.requestID,
        sourceFingerprint: DiffPaneRuntimeDiagnostic.repositoryIdentity(for: UUID().uuidString),
        presentationGeneration: nil,
        originatingReceipt: originatingReceipt,
        startedAt: .now
      )
      recordStashTrace(
        actionID: "git.create_stash",
        operationID: operationID,
        evidence: evidence,
        context: resolved,
        confirmationPhase: "not_required",
        refreshSlices: [],
        result: "started",
        diagnosticCode: nil
      )
      GitBellRun(stash: "git.create_stash", operationID: operationID, context: resolved).began()
      let result = await stashMutationService.create(
        request,
        authorization: stashMutationAuthorization(for: originatingReceipt)
      )
      return await finishStashMutation(
        result,
        actionID: "git.create_stash",
        operationID: operationID,
        model: model,
        resolved: resolved,
        evidence: evidence
      )
    }
  }

  func performStashAction(
    _ action: GitStashActionKind,
    targetID: String,
    context: ActionContextSnapshot,
    confirmation: ActionDispatchConfirmation
  ) async -> ActionDispatchResult {
    let confirmedService: GitStashMutationService?
    if case .confirmed(let id) = confirmation {
      confirmedService = issuedStashConfirmations[id]?.service
    } else {
      confirmedService = nil
    }
    guard let model = currentActionModel(context: context),
      let resolved = model.state.resolvedContext,
      let stashMutationService = confirmedService ?? model.executionBundle?.stash
        ?? stashMutationService
    else {
      if case .confirmed(let id) = confirmation {
        let issued = issuedStashConfirmations.removeValue(forKey: id)
        _ = await (issued?.service ?? self.stashMutationService)?.cancelConfirmation(
          GitStashConfirmationID(rawValue: id)
        )
      }
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    let target: GitFocusedRepoStashActionTarget?
    switch confirmation {
    case .none:
      target = model.nativeStashTarget(id: targetID)
    case .confirmed(let id):
      let issued = issuedStashConfirmations.removeValue(forKey: id)
      target =
        issued?.action == action && issued?.target.id == targetID
        ? issued?.target
        : model.nativeStashTarget(id: targetID)
    }
    guard let target else {
      _ = await model.revalidateNativeSlices([.stash])
      return .unavailable(nativeTargetStale())
    }
    let operationID = GitOperationID(UUID().uuidString)
    return await withStashMutation(
      operationID,
      model: model,
      repositoryID: resolved.repositoryID,
      unavailable: ActionDispatchResult.unavailable(stashOperationPending())
    ) {
      let request = GitStashActionRequest(
        repoRoot: resolved.repoRoot,
        action: action,
        selector: target.entry.ref,
        objectID: target.entry.objectID,
        operationID: operationID,
        requestID: GitRequestID(UUID().uuidString)
      )
      guard let originatingReceipt = stashOriginReceipt(resolved) else {
        return .unavailable(GitActionHandlers.missingResolvedRepo())
      }
      let evidence = GitStashMutationEvidence(
        requestID: request.requestID,
        sourceFingerprint: DiffPaneRuntimeDiagnostic.repositoryIdentity(for: target.id),
        presentationGeneration: target.presentationGeneration,
        originatingReceipt: originatingReceipt,
        startedAt: .now,
        displayName: "\(target.entry.ref) · \(target.entry.objectID.rawValue.prefix(8))"
      )
      let confirmationPhase: String
      switch confirmation {
      case .none: confirmationPhase = "preflight"
      case .confirmed: confirmationPhase = "confirmed"
      }
      recordStashTrace(
        actionID: action.actionID,
        operationID: operationID,
        evidence: evidence,
        context: resolved,
        confirmationPhase: confirmationPhase,
        refreshSlices: [],
        result: "started",
        diagnosticCode: nil
      )
      switch confirmation {
      case .none:
        return await prepareOrPerformStashAction(
          request,
          target: target,
          service: stashMutationService,
          model: model,
          resolved: resolved,
          evidence: evidence
        )
      case .confirmed(let id):
        guard matchesCurrentFollowedReceipt(originatingReceipt) else {
          _ = await stashMutationService.cancelConfirmation(
            GitStashConfirmationID(rawValue: id)
          )
          return await finishStashMutationDispatch(
            .refused(stashAuthorizationStale(repoRoot: resolved.repoRoot)),
            actionID: action.actionID,
            operationID: operationID,
            model: model,
            resolved: resolved,
            evidence: evidence,
            originatingPresentationGeneration: target.presentationGeneration
          )
        }
        GitBellRun(stash: action.actionID, operationID: operationID, context: resolved).began()
        let result = await stashMutationService.perform(
          request,
          confirmationID: GitStashConfirmationID(rawValue: id),
          authorization: stashMutationAuthorization(for: originatingReceipt)
        )
        if case .refused(let error) = result,
          stashFinalPreflightChanged(error)
        {
          recordStashTrace(
            actionID: action.actionID,
            operationID: operationID,
            evidence: evidence,
            context: resolved,
            confirmationPhase: "final_preflight_refused",
            refreshSlices: [],
            result: "failed",
            diagnosticCode: error.diagnosticCode
          )
          recordStashActivity(
            actionID: action.actionID,
            operationID: operationID,
            evidence: evidence,
            succeeded: false,
            error: error,
            context: resolved
          )
          model.publishStashNotification(
            operationID: operationID,
            actionID: action.actionID,
            diagnosticCode: error.diagnosticCode,
            title: stashRefusalTitle(action),
            message: stashRepositoryChanged
          )
          _ = await model.revalidateNativeSlices(
            [.workingTree, .stash],
            trigger: .mutation,
            originatingReceipt: evidence.originatingReceipt
          )
          return .failed(
            toldStashFailure(
              error, actionID: action.actionID, operationID: operationID, model: model,
              context: resolved))
        }
        return await finishStashMutationDispatch(
          result,
          actionID: action.actionID,
          operationID: operationID,
          model: model,
          resolved: resolved,
          evidence: evidence,
          originatingPresentationGeneration: target.presentationGeneration
        )
      }
    }
  }

  func cancelStashConfirmation(_ id: String) async {
    let issued = issuedStashConfirmations.removeValue(forKey: id)
    _ = await (issued?.service ?? stashMutationService)?.cancelConfirmation(
      GitStashConfirmationID(rawValue: id)
    )
  }

  var issuedStashConfirmationCount: Int {
    issuedStashConfirmations.count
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
    let span = traceRecorder?.startSpan(
      name: "git.panel.select_tab", category: .action,
      attributes: ["panel.tab": .string(tab == .history ? "history" : "diff")])
    let result = withCurrentModel(context: context) { $0.selectPanelTab(tab) }
    span?.finish(status: result == .succeeded ? .succeeded : .failed)
    return result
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

  func currentActionModel(
    context: ActionContextSnapshot
  ) -> GitFocusedRepoRuntimeModel? {
    guard let tabID = context.workspaceTab?.id,
      followedWorkspaceTabID == tabID,
      let model = models[tabID],
      actionContext(context, matches: model)
    else {
      return nil
    }
    return model
  }

  func matchesCurrentFollowedReceipt(_ receipt: GitSidebarRefreshReceipt) -> Bool {
    followedWorkspaceTabID == receipt.workspaceTabID
      && models[receipt.workspaceTabID]?.matches(receipt) == true
  }

  func stashMutationAuthorization(
    for receipt: GitSidebarRefreshReceipt
  ) -> @Sendable () async -> Bool {
    { @MainActor [weak self] in
      self?.matchesCurrentFollowedReceipt(receipt) == true
    }
  }

  func finishStashMutationDispatch(
    _ result: GitStashMutationResult,
    actionID: ActionID,
    operationID: GitOperationID,
    model: GitFocusedRepoRuntimeModel,
    resolved: GitFocusedRepoContext,
    evidence: GitStashMutationEvidence,
    originatingPresentationGeneration: Int? = nil
  ) async -> ActionDispatchResult {
    switch await finishStashMutation(
      result,
      actionID: actionID,
      operationID: operationID,
      model: model,
      resolved: resolved,
      evidence: evidence,
      originatingPresentationGeneration: originatingPresentationGeneration
    ) {
    case .succeeded:
      return .succeeded(ActionDispatchReceipt(actionID: actionID))
    case .unavailable(let unavailable):
      return .unavailable(unavailable)
    case .failed(let failure):
      return .failed(failure)
    }
  }

  private func finishStashMutation(
    _ result: GitStashMutationResult,
    actionID: ActionID,
    operationID: GitOperationID,
    model: GitFocusedRepoRuntimeModel,
    resolved: GitFocusedRepoContext,
    evidence: GitStashMutationEvidence,
    originatingPresentationGeneration: Int? = nil
  ) async -> GitActionResult {
    switch result {
    case .refused(let error):
      recordStashTrace(
        actionID: actionID,
        operationID: operationID,
        evidence: evidence,
        context: resolved,
        confirmationPhase: "refused",
        refreshSlices: [],
        result: error.code == .cancelled ? "cancelled" : "failed",
        diagnosticCode: error.diagnosticCode
      )
      if stashFinalPreflightChanged(error) {
        model.publishStashNotification(
          operationID: operationID,
          actionID: actionID,
          diagnosticCode: error.diagnosticCode,
          title: stashFailureTitle(actionID),
          message: stashRepositoryChanged
        )
      } else {
        publishStashFailure(
          model: model,
          operationID: operationID,
          actionID: actionID,
          error: error
        )
      }
      recordStashActivity(
        actionID: actionID, operationID: operationID, evidence: evidence, succeeded: false,
        error: error, context: resolved)
      if error.diagnosticCode == "git_stash_selector_stale" {
        _ = await model.revalidateNativeSlices(
          [.stash],
          trigger: .mutation,
          originatingPresentationGeneration: originatingPresentationGeneration,
          originatingReceipt: evidence.originatingReceipt
        )
      }
      return .failed(
        toldStashFailure(
          error, actionID: actionID, operationID: operationID, model: model, context: resolved))
    case .commandStarted(let disposition, let refreshDomains),
      .possiblyDispatched(let disposition, let refreshDomains):
      let effect = GitRefreshRoutingPolicy.effect(
        for: refreshDomains,
        operationID: operationID,
        operationFamily: .stash
      )
      let refreshAcceptance = await model.revalidateNativeSlices(
        effect.requestedSlices(materializedSlices: [.stash]),
        trigger: .mutation,
        effect: effect,
        originatingPresentationGeneration: originatingPresentationGeneration,
        originatingReceipt: evidence.originatingReceipt
      )
      switch disposition {
      case .succeeded:
        guard refreshAcceptance.accepted else {
          let error = GitContractError(
            code: .commandFailed,
            repoRoot: resolved.repoRoot,
            operationFamily: .stash,
            diagnosticCode: refreshAcceptance.diagnosticCode ?? "git_refresh_not_accepted",
            retrySuitability: .retryAfterUserAction,
            message: "ibùdó could not refresh the repository afterwards."
          )
          publishStashFailure(
            model: model,
            operationID: operationID,
            actionID: actionID,
            error: error,
            finished: true
          )
          recordStashTrace(
            actionID: actionID,
            operationID: operationID,
            evidence: evidence,
            context: resolved,
            confirmationPhase: result.commandStarted ? "command_started" : "possibly_dispatched",
            refreshSlices: [.workingTree, .stash],
            result: "refresh_not_accepted",
            diagnosticCode: error.diagnosticCode
          )
          recordStashActivity(
            actionID: actionID, operationID: operationID, evidence: evidence, succeeded: false,
            error: error, finished: true, context: resolved)
          return .failed(
            toldStashFailure(
              error, actionID: actionID, operationID: operationID, model: model, context: resolved,
              finished: true))
        }
        recordStashTrace(
          actionID: actionID,
          operationID: operationID,
          evidence: evidence,
          context: resolved,
          confirmationPhase: result.commandStarted ? "command_started" : "possibly_dispatched",
          refreshSlices: [.workingTree, .stash],
          result: "succeeded",
          diagnosticCode: nil
        )
        recordStashActivity(
          actionID: actionID, operationID: operationID, evidence: evidence, succeeded: true,
          error: nil, context: resolved)
        GitBellRun(stash: actionID, operationID: operationID, context: resolved).succeeded()
        return .succeeded
      case .failed(let error):
        publishStashFailure(
          model: model,
          operationID: operationID,
          actionID: actionID,
          error: error
        )
        recordStashTrace(
          actionID: actionID,
          operationID: operationID,
          evidence: evidence,
          context: resolved,
          confirmationPhase: result.commandStarted ? "command_started" : "possibly_dispatched",
          refreshSlices: [.workingTree, .stash],
          result: error.code == .cancelled ? "cancelled" : "failed",
          diagnosticCode: error.diagnosticCode
        )
        recordStashActivity(
          actionID: actionID, operationID: operationID, evidence: evidence, succeeded: false,
          error: error, context: resolved)
        return .failed(
          toldStashFailure(
            error, actionID: actionID, operationID: operationID, model: model, context: resolved))
      }
    }
  }

}
