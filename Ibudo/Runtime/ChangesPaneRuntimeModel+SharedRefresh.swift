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
    guard isWorkingTreeSource else {
      pendingCapturedUserReadIntent = manualCapturedUserReadIntent()
      startCapturedRefresh(trigger: .userAction)
      return
    }
    if let bridge = dependencies.sharedRefreshBridge {
      bridge.requestRefresh(for: paneContentID, trigger: .manual)
      return
    }
    startRefresh(operationID: nil, trigger: .userAction)
  }

  func retry() {
    refresh()
  }

  func selectMode(_ mode: ChangesPaneDiffMode) {
    pendingCommentReveal = nil
    guard isWorkingTreeSource else { return }
    guard context.diffMode != mode else { return }
    updateContext(context.replacingDiffMode(mode))
    if let bridge = dependencies.sharedRefreshBridge {
      bridge.requestRefresh(for: paneContentID, trigger: .context)
      return
    }
    startRefresh(operationID: nil, trigger: .userAction)
  }

  func setSharedVisibility(_ isVisible: Bool) {
    guard isWorkingTreeSource, !isClosed, dependencies.sharedRefreshBridge != nil else { return }
    self.isVisible = isVisible
    if isVisible {
      prepareSharedAcquisition()
    } else {
      if presentationState == .loading || presentationState == .refreshing {
        recordDiagnostic(
          phase: .sharedStatus,
          result: .cancelled,
          diagnosticCode: "git_changes_shared_refresh_cancelled"
        )
      }
      cancelSharedDiffWork()
    }
  }

  func prepareSharedAcquisition() {
    guard !isClosed, isVisible else { return }
    cancelSharedDiffWork()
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
      let diagnosticCode = outcome.error?.diagnosticCode ?? "git_changes_refresh_failed"
      recordDiagnostic(
        phase: .sharedStatus,
        result: .failed,
        requestID: outcome.request.requestID,
        diagnosticCode: diagnosticCode
      )
      handleSharedRefreshFailure(diagnosticCode: diagnosticCode, trigger: trigger)
      return
    }
    recordDiagnostic(
      phase: .sharedStatus,
      result: .succeeded,
      requestID: outcome.request.requestID,
      diagnosticCode: "git_changes_shared_refresh_accepted"
    )
    if trigger == .watcher, refreshTask != nil || currentDiffRequest != nil {
      enqueueAutomaticRefresh(status: status, executionReceipt: outcome.executionReceipt)
      return
    }
    startRefresh(
      operationID: trigger == .mutation ? outcome.request.operationID : nil,
      trigger: ChangesPaneRefreshTrigger(trigger),
      acceptedStatus: status,
      executionReceipt: outcome.executionReceipt
    )
  }

  private func cancelSharedDiffWork() {
    cancelAutomaticRefresh()
    refreshTask?.cancel()
    refreshTask = nil
    fileActivationTask?.cancel()
    fileActivationTask = nil
    fileActivationTaskID = nil
    fileDiffTasks.values.forEach { $0.cancel() }
    fileDiffTasks.removeAll()
    currentDiffRequest = nil
    currentDiffDependencies = nil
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
    diagnosticCode: String,
    trigger: GitRepositoryRefreshTrigger
  ) {
    guard !isClosed, isVisible else { return }
    inlineFailure = ChangesPaneInlineFailure(
      message: "Changes could not be refreshed.",
      diagnosticCode: diagnosticCode)
    presentationState = pendingFileOperations.isEmpty ? .failure : .pending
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
