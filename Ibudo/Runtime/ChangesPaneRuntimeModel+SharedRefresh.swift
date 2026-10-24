import Foundation
import IbudoCore
import IbudoServices

extension ChangesPaneRefreshTrigger {
  init(_ trigger: GitRepositoryRefreshTrigger) {
    switch trigger {
    case .manual: self = .userAction
    case .mutation: self = .mutation
    case .context, .discovery, .watcher: self = .automaticRestore
    }
  }
}

extension ChangesPaneRuntimeModel {
  func load() {
    guard !hasLoaded else { return }
    hasLoaded = true
    guard isWorkingTreeSource else {
      startCapturedRefresh(trigger: .automaticRestore)
      return
    }
    guard dependencies.sharedRefreshBridge == nil else { return }
    startRefresh(operationID: nil, trigger: .automaticRestore)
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
      startCapturedRefresh(trigger: .userAction)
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

  func selectMode(_ mode: ChangesPaneDiffMode) {
    pendingCommentReveal = nil
    guard isWorkingTreeSource else { return }
    guard context.diffMode != mode else { return }
    if switchModeUsingAcceptedStatus(mode) { return }
    updateContext(context.replacingDiffMode(mode))
    if let bridge = dependencies.sharedRefreshBridge {
      bridge.requestRefresh(for: paneContentID, trigger: .context)
      return
    }
    startRefresh(operationID: nil, trigger: .userAction)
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
          diagnosticCode: "git_changes_shared_refresh_cancelled"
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
      diagnosticCode: "git_changes_shared_refresh_requested"
    )
  }

  var sharedRefreshDemand: GitRepositoryDemand? {
    guard isWorkingTreeSource, !isClosed, isVisible else { return nil }
    let receipt = GitChangesPaneRefreshReceipt(
      paneContentID: paneContentID,
      capturedRepositoryID: capturedRepositoryID,
      paneAcquisitionGeneration: generation,
      activeSourceMode: context.diffMode
    )
    return try? GitRepositoryDemand(
      id: GitRepositoryDemandID("changes:\(paneContentID.rawValue)"),
      repositoryID: capturedRepositoryID,
      source: .changesPane(receipt)
    )
  }

  func acceptSharedRefresh(
    _ outcome: GitRepositoryRefreshOutcome?,
    receipt: GitChangesPaneRefreshReceipt,
    slices: Set<GitRepositoryRefreshSlice>,
    trigger: GitRepositoryRefreshTrigger
  ) {
    guard slices.contains(.workingTree) else { return }
    guard matchesSharedReceipt(receipt) else { return }
    guard pendingFileOperations.isEmpty || trigger == .mutation
      || (trigger == .manual && isExecutingQueuedManualRefresh) else { return }
    guard let outcome else {
      recordDiagnostic(
        phase: .sharedStatus,
        result: .cancelled,
        diagnosticCode: "git_changes_shared_refresh_cancelled"
      )
      return
    }
    if outcome.error?.code == .staleResult || outcome.error?.code == .cancelled {
      recordDiagnostic(
        phase: .sharedStatus,
        result: .cancelled,
        requestID: outcome.request.requestID,
        diagnosticCode: outcome.error?.diagnosticCode
          ?? "git_changes_shared_refresh_cancelled"
      )
      return
    }
    guard let status = outcome.snapshot,
      outcome.error == nil || outcome.successfulSlices.contains(.workingTree) else {
      if let error = outcome.error,
        waitForExecutionStartup(error: error, isMutation: trigger == .mutation) { return }
      let diagnosticCode = outcome.error?.diagnosticCode ?? "git_changes_refresh_failed"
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
      diagnosticCode: "git_changes_shared_refresh_accepted"
    )
    if (trigger == .watcher && (refreshTask != nil || currentDiffRequest != nil))
      || canRevalidateAcceptedSnapshot {
      enqueueAutomaticRefresh(status: status, executionReceipt: outcome.executionReceipt, userInitiated: trigger == .manual,
        recordsFailureActivity: ChangesPaneRefreshTrigger(trigger).recordsFailureActivity(for: capturedRepositoryID))
      return
    }
    startRefresh(
      operationID: trigger == .mutation ? outcome.request.operationID : nil,
      trigger: ChangesPaneRefreshTrigger(trigger),
      acceptedStatus: status,
      executionReceipt: outcome.executionReceipt
    )
  }

  var executionStartupIsPending: Bool {
    isWorkingTreeSource && capturedRepositoryID.endpoint != .local && pendingFileOperations.isEmpty
      && dependencies.isExecutionStarting(context)
  }

  func resumeAfterExecutionStartup() {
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
      unavailable = transport == .unavailable || transport == .staleContext
    } else { unavailable = false }
    guard unavailable else { return false }
    isWaitingForExecution = true
    inlineFailure = nil
    presentationState = lastSafeDocument == nil ? .loading : .refreshing
    recordDiagnostic(phase: .acquisition, result: .started,
      diagnosticCode: "git_changes_execution_starting")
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

  private func matchesSharedReceipt(_ receipt: GitChangesPaneRefreshReceipt) -> Bool {
    !isClosed
      && isVisible
      && receipt.paneContentID == paneContentID
      && receipt.capturedRepositoryID == capturedRepositoryID
      && receipt.paneAcquisitionGeneration == generation
      && receipt.activeSourceMode == context.diffMode
  }

  private func handleSharedRefreshFailure(
    error: GitContractError?,
    diagnosticCode: String,
    trigger: GitRepositoryRefreshTrigger
  ) {
    guard !isClosed, isVisible else { return }
    isWaitingForExecution = false
    inlineFailure = ChangesPaneInlineFailure(
      message: "Changes could not be refreshed.",
      diagnosticCode: diagnosticCode)
    retainAcceptedPresentationAfterRefreshFailure(error)
    publishProjection()
    if trigger == .manual || (trigger == .mutation && capturedRepositoryID.endpoint == .local) {
      dependencies.recordAcquisitionFailure()
    }
  }
}

enum ChangesPaneRefreshTrigger {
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
