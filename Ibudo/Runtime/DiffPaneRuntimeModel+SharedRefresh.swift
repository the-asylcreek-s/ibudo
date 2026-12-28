import Foundation
import IbudoCore
import IbudoServices

extension DiffPaneRefreshTrigger {
  init(_ trigger: GitRepositoryRefreshTrigger) {
    switch trigger {
    case .manual: self = .userAction
    case .mutation: self = .mutation
    case .context, .discovery, .watcher: self = .automaticRestore
    }
  }
}

extension DiffPaneRuntimeModel {
  func load() {
    guard !hasLoaded else { return }
    hasLoaded = true
    guard isWorkingTreeSource else {
      startCapturedRefresh(trigger: .automaticRestore)
      loadScopeHistory()
      return
    }
    guard dependencies.sharedRefreshBridge == nil else { return }
    startRefresh(operationID: nil, trigger: .automaticRestore)
  }

  /// Commit, branch and stash diffs take no shared refreshes, so a hidden Mac's read again when shown.
  func rereadCapturedSource() {
    guard hasLoaded, !isWorkingTreeSource else { return }
    scopeHistoryTask?.cancel()
    scopeHistoryTask = nil
    startCapturedRefresh(trigger: .automaticRestore)
    loadScopeHistory()
  }

  /// An SSH pane can connect after its diff was read. Asking first keeps a diff that still has no
  /// connection from showing a read that cannot succeed.
  func readMissedCapturedSource() {
    guard missedCapturedSource, capturedRefreshRequestID == nil, !isClosed else { return }
    Task { @MainActor [weak self] in
      guard let self, (try? await dependencies.validateCapturedContext(context)) == true,
        missedCapturedSource, capturedRefreshRequestID == nil, !isClosed
      else { return }
      rereadCapturedSource()
    }
  }

  func refresh() {
    guard !isClosed, queuedManualRefreshTask == nil else { return }
    guard !pendingFileOperations.isEmpty || nativeConflictTask != nil || !mutationTasks.isEmpty else {
      performRequestedRefresh()
      return
    }
    let previous = nativeActionTail
    let task = Task { @MainActor [weak self] in
      await previous?.value
      guard let self, !self.isClosed else { return }
      self.isExecutingQueuedManualRefresh = true
      defer {
        self.isExecutingQueuedManualRefresh = false
        self.queuedManualRefreshTask = nil
      }
      await self.performRequestedRefresh()?.value
      await self.awaitNativeRefreshPublication()
    }
    queuedManualRefreshTask = task
    nativeActionTail = task
  }

  @discardableResult
  private func performRequestedRefresh() -> Task<Void, Never>? {
    guard isWorkingTreeSource else {
      pendingCapturedUserReadIntent = manualCapturedUserReadIntent()
      branchRefList = nil
      startCapturedRefresh(trigger: .userAction)
      loadScopeHistory()
      return nil
    }
    if let bridge = dependencies.sharedRefreshBridge {
      return bridge.requestRefresh(for: paneContentID, trigger: .manual)
    }
    startRefresh(operationID: nil, trigger: .userAction)
    return nil
  }

  func awaitNativeRefreshPublication() async {
    await refreshTask?.value
    await automaticRefreshTask?.value
    await pendingProjectionTask?.value
  }

  func retry() {
    refresh()
  }

  func setSharedVisibility(_ isVisible: Bool) {
    guard !isClosed else { return }
    let wasVisible = self.isVisible
    self.isVisible = isVisible
    guard isWorkingTreeSource else { return }
    guard dependencies.sharedRefreshBridge != nil else {
      if isVisible, !wasVisible, hasLoaded, presentationState == .loading || presentationState == .refreshing {
        startRefresh(operationID: nil, trigger: .automaticRestore)
      }
      return
    }
    if isVisible {
      prepareSharedAcquisition()
    } else {
      isWaitingForExecution = false
      if presentationState == .loading || presentationState == .refreshing {
        recordDiagnostic(
          phase: .sharedStatus,
          result: .cancelled,
          diagnosticCode: "git_diff_shared_refresh_cancelled"
        )
      }
      cancelSharedDiffWork(retainAcceptedRequest: canRevalidateAcceptedSnapshot)
    }
  }

  func prepareSharedAcquisition(trigger: GitRepositoryRefreshTrigger = .context) {
    guard !isClosed, isVisible else { return }
    if canRevalidateAcceptedSnapshot {
      publishProjection()
      return
    }
    cancelSharedDiffWork()
    isWaitingForExecution = executionStartupIsPending
    generation += 1
    requestID = GitRequestID(UUID().uuidString)
    markRetainedContentStale()
    presentationState =
      pendingFileOperations.isEmpty
      ? (lastSafeDocument == nil ? .loading : .refreshing) : .pending
    inlineFailure = nil
    publishProjection(includeFileRail: true)
    recordDiagnostic(
      phase: .sharedStatus,
      result: .started,
      diagnosticCode: "git_diff_shared_refresh_requested"
    )
  }

  var sharedRefreshDemand: GitRepositoryDemand? {
    guard isWorkingTreeSource, !isClosed, isVisible else { return nil }
    let receipt = GitDiffPaneRefreshReceipt(
      paneContentID: paneContentID,
      capturedRepositoryID: capturedRepositoryID,
      paneAcquisitionGeneration: generation,
      capturedSource: context.capturedSource
    )
    return try? GitRepositoryDemand(
      id: GitRepositoryDemandID("diff:\(paneContentID.rawValue)"),
      repositoryID: capturedRepositoryID,
      source: .diffPane(receipt)
    )
  }

  func acceptSharedRefresh(
    _ outcome: GitRepositoryRefreshOutcome?,
    receipt: GitDiffPaneRefreshReceipt,
    slices: Set<GitRepositoryRefreshSlice>,
    trigger: GitRepositoryRefreshTrigger,
    changedPaths: GitChangedPaths = .all
  ) {
    guard slices.contains(.workingTree) else { return }
    // A refresh dropped here never named its files to a later one, so the next re-reads them all.
    var accepted = false
    defer { if !accepted { unscopedNextRefresh = true } }
    guard matchesSharedReceipt(receipt) else { return }
    guard pendingFileOperations.isEmpty || trigger == .mutation
      || (trigger == .manual && isExecutingQueuedManualRefresh) else { return }
    guard let outcome else {
      recordDiagnostic(
        phase: .sharedStatus,
        result: .cancelled,
        diagnosticCode: "git_diff_shared_refresh_cancelled"
      )
      return
    }
    if outcome.error?.code == .staleResult || outcome.error?.code == .cancelled {
      recordDiagnostic(
        phase: .sharedStatus,
        result: .cancelled,
        requestID: outcome.request.requestID,
        diagnosticCode: outcome.error?.diagnosticCode
          ?? "git_diff_shared_refresh_cancelled"
      )
      return
    }
    guard let status = outcome.snapshot,
      outcome.error == nil || outcome.successfulSlices.contains(.workingTree) else {
      if let error = outcome.error,
        waitForExecutionStartup(error: error, isMutation: trigger == .mutation) { return }
      let diagnosticCode = outcome.error?.diagnosticCode ?? "git_diff_refresh_failed"
      recordDiagnostic(
        phase: .sharedStatus,
        result: .failed,
        requestID: outcome.request.requestID,
        diagnosticCode: diagnosticCode
      )
      handleSharedRefreshFailure(error: outcome.error, diagnosticCode: diagnosticCode, trigger: trigger)
      return
    }
    recordDiagnostic(
      phase: .sharedStatus,
      result: .succeeded,
      requestID: outcome.request.requestID,
      diagnosticCode: "git_diff_shared_refresh_accepted"
    )
    accepted = true
    if (trigger == .watcher && (refreshTask != nil || currentDiffRequest != nil))
      || canRevalidateAcceptedSnapshot {
      enqueueAutomaticRefresh(status: status, executionReceipt: outcome.executionReceipt, userInitiated: trigger == .manual,
        recordsFailureActivity: DiffPaneRefreshTrigger(trigger).recordsFailureActivity(for: capturedRepositoryID),
        changedPaths: changedPaths)
      return
    }
    startRefresh(
      operationID: trigger == .mutation ? outcome.request.operationID : nil,
      trigger: DiffPaneRefreshTrigger(trigger),
      acceptedStatus: status,
      executionReceipt: outcome.executionReceipt
    )
  }

  var executionStartupIsPending: Bool {
    isWorkingTreeSource && capturedRepositoryID.endpoint != .local && pendingFileOperations.isEmpty
      && dependencies.isExecutionStarting(context)
  }

  func resumeAfterExecutionStartup() {
    if scopeHistory?.phase == .failed, !dependencies.isExecutionStarting(context) { loadScopeHistory() }
    guard isWaitingForExecution, isVisible, !isClosed,
      !dependencies.isExecutionStarting(context) else { return }
    isWaitingForExecution = false
    if let bridge = dependencies.sharedRefreshBridge {
      bridge.requestRefresh(for: paneContentID, trigger: .context)
    } else {
      startRefresh(operationID: nil, trigger: .automaticRestore)
    }
  }

  func waitForExecutionStartup(error: Error, isMutation: Bool) -> Bool {
    guard !isClosed, !isMutation, executionStartupIsPending else { return false }
    let unavailable: Bool
    if let contract = error as? GitContractError {
      unavailable = contract.code == .remoteGitUnavailable && contract.diagnosticCode == "git_execution_unavailable"
    } else if let transport = error as? GitRemoteTransportError {
      unavailable = [.unavailable, .missingGit, .staleContext].contains(transport)
    } else { unavailable = false }
    guard unavailable else { return false }
    isWaitingForExecution = true
    inlineFailure = nil
    presentationState = lastSafeDocument == nil ? .loading : .refreshing
    recordDiagnostic(phase: .acquisition, result: .started,
      diagnosticCode: "git_diff_execution_starting")
    publishProjection()
    return true
  }

  private func cancelSharedDiffWork(retainAcceptedRequest: Bool = false) {
    cancelAutomaticRefresh()
    refreshTask?.cancel()
    refreshTask = nil
    fileActivationTask?.cancel()
    fileActivationTask = nil
    fileActivationTaskID = nil
    cancelFileDiffReads()
    if !retainAcceptedRequest {
      currentDiffRequest = nil
      currentDiffDependencies = nil
    }
    pendingProjectionTask?.cancel()
    cancelPendingFileUpdateTasks()
  }

  private func matchesSharedReceipt(_ receipt: GitDiffPaneRefreshReceipt) -> Bool {
    !isClosed
      && isVisible
      && receipt.paneContentID == paneContentID
      && receipt.capturedRepositoryID == capturedRepositoryID
      && receipt.paneAcquisitionGeneration == generation
      && receipt.capturedSourceIdentity == context.capturedSource.acquisitionIdentity
  }

  private func handleSharedRefreshFailure(
    error: GitContractError?,
    diagnosticCode: String,
    trigger: GitRepositoryRefreshTrigger
  ) {
    guard !isClosed, isVisible else { return }
    isWaitingForExecution = false
    inlineFailure = DiffPaneInlineFailure(
      message: "The diff could not be refreshed.",
      diagnosticCode: diagnosticCode)
    retainAcceptedPresentationAfterRefreshFailure(error)
    publishProjection()
    if trigger == .manual || (trigger == .mutation && capturedRepositoryID.endpoint == .local) {
      dependencies.recordAcquisitionFailure()
    }
  }
}

enum DiffPaneRefreshTrigger {
  case automaticRestore
  case userAction
  case mutation

  func recordsFailureActivity(for repositoryID: GitRepositoryID) -> Bool {
    if repositoryID.endpoint != .local, self == .mutation { return false }
    return switch self {
    case .automaticRestore: false
    case .userAction, .mutation: true
    }
  }
}
