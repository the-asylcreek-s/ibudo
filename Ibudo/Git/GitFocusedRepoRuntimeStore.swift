import Foundation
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
  var models: [WorkspaceTabID: GitFocusedRepoRuntimeModel] = [:]
  var remoteSyncProjections: [GitRepositoryID: GitRemoteSyncProjection] = [:]
  var stashMutationOwnership = GitStashMutationOwnership()
  var stashMutationModelOwners: [GitOperationID: Set<WorkspaceTabID>] = [:]
  var issuedStashConfirmations: [String: GitFocusedRepoIssuedStashConfirmation] = [:]
  var followedWorkspaceTabID: WorkspaceTabID?
  @ObservationIgnored private let resolver: GitFocusedRepoRuntimeResolver
  @ObservationIgnored private let cacheLookup: GitFocusedRepoRuntimeCacheLookup
  @ObservationIgnored private let refresher: GitFocusedRepoRuntimeRefresher
  @ObservationIgnored let coordinatedRefresh: GitFocusedRepoCoordinatedRefresh?
  @ObservationIgnored let beginCoordinatedMutation: GitFocusedRepoCoordinatedMutationBoundary?
  @ObservationIgnored let endCoordinatedMutation: GitFocusedRepoCoordinatedMutationBoundary?
  @ObservationIgnored private let stageFile: GitFocusedRepoRuntimeFileMutation
  @ObservationIgnored private let unstageFile: GitFocusedRepoRuntimeFileMutation
  @ObservationIgnored private let stageFiles: GitFocusedRepoRuntimeFileBatchMutation
  @ObservationIgnored private let unstageFiles: GitFocusedRepoRuntimeFileBatchMutation
  @ObservationIgnored private let stageAll: GitFocusedRepoRuntimeBulkMutation
  @ObservationIgnored private let unstageAll: GitFocusedRepoRuntimeBulkMutation
  @ObservationIgnored private let commit: GitFocusedRepoRuntimeCommitMutation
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
        requestID: request.requestID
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
      : [.branch, .workingTree]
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
    guard stashMutationService != nil else {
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
      let stashMutationService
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
        sourceFingerprint: ChangesPaneRuntimeDiagnostic.repositoryIdentity(for: UUID().uuidString),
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
    guard let model = currentActionModel(context: context),
      let resolved = model.state.resolvedContext,
      let stashMutationService
    else {
      if case .confirmed(let id) = confirmation {
        issuedStashConfirmations[id] = nil
        _ = await self.stashMutationService?.cancelConfirmation(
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
        sourceFingerprint: ChangesPaneRuntimeDiagnostic.repositoryIdentity(for: target.id),
        presentationGeneration: target.presentationGeneration,
        originatingReceipt: originatingReceipt,
        startedAt: .now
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
            message:
              "The repository changed before Git could start. Review the current changes and try again."
          )
          _ = await model.revalidateNativeSlices(
            [.workingTree, .stash],
            trigger: .mutation,
            originatingReceipt: evidence.originatingReceipt
          )
          return .failed(stashFailure(actionID: action.actionID, error: error))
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
    issuedStashConfirmations[id] = nil
    _ = await stashMutationService?.cancelConfirmation(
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
          message:
            "The repository changed before Git could start. Review the current changes and try again."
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
      return .failed(stashFailure(actionID: actionID, error: error))
    case .commandStarted(let disposition, let refreshDomains):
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
            message: "Git refresh was not accepted."
          )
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
            confirmationPhase: "command_started",
            refreshSlices: [.workingTree, .stash],
            result: "refresh_not_accepted",
            diagnosticCode: error.diagnosticCode
          )
          recordStashActivity(
            actionID: actionID, operationID: operationID, evidence: evidence, succeeded: false,
            error: error, context: resolved)
          return .failed(stashFailure(actionID: actionID, error: error))
        }
        recordStashTrace(
          actionID: actionID,
          operationID: operationID,
          evidence: evidence,
          context: resolved,
          confirmationPhase: "command_started",
          refreshSlices: [.workingTree, .stash],
          result: "succeeded",
          diagnosticCode: nil
        )
        recordStashActivity(
          actionID: actionID, operationID: operationID, evidence: evidence, succeeded: true,
          error: nil, context: resolved)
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
          confirmationPhase: "command_started",
          refreshSlices: [.workingTree, .stash],
          result: error.code == .cancelled ? "cancelled" : "failed",
          diagnosticCode: error.diagnosticCode
        )
        recordStashActivity(
          actionID: actionID, operationID: operationID, evidence: evidence, succeeded: false,
          error: error, context: resolved)
        return .failed(stashFailure(actionID: actionID, error: error))
      }
    }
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
      return false
    }

    let accepted = await model.retargetAndResolve(target)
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
