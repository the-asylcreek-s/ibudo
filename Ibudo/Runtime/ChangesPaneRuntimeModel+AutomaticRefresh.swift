import Foundation
import IbudoCore
import IbudoDiffRuntime
import IbudoServices

struct ChangesPaneAutomaticRefresh {
  let status: GitRepositorySnapshot
  let executionReceipt: GitRemoteExecutionReceipt?
  let userInitiated: Bool
  let recordsFailureActivity: Bool
}

extension ChangesPaneRuntimeModel {
  var canRevalidateAcceptedSnapshot: Bool {
    guard isWorkingTreeSource, !nativeExecutionInvalidated, (pendingFileOperations.isEmpty || isExecutingQueuedManualRefresh || isPublishingNativeMutationRefresh),
      (nativeMutationOperationID == nil || isPublishingNativeMutationRefresh),
      presentationState == .ready || presentationState == .clean || ((isExecutingQueuedManualRefresh || isPublishingNativeMutationRefresh) && presentationState == .pending),
      !dependencies.isExecutionStarting(context), commentDependencies.commentSourceIsCurrent(),
      let request = currentDiffRequest, let snapshot = baseSnapshot else { return false }
    return snapshot.sourceMode == context.diffMode.gitChangesSourceMode
      && snapshot.requestID == request.requestID
      && owns(generation: request.generation, requestID: request.requestID)
  }

  func startBackgroundRevalidation(status: GitRepositorySnapshot?, executionReceipt: GitRemoteExecutionReceipt?, userInitiated: Bool, operationID: GitOperationID? = nil, recordsFailureActivity: Bool = false) {
    cancelBackgroundRevalidation()
    if let status {
      enqueueAutomaticRefresh(status: status, executionReceipt: executionReceipt, userInitiated: userInitiated, recordsFailureActivity: recordsFailureActivity)
      return
    }
    let refreshID = UUID()
    backgroundStatusRefreshID = refreshID
    refreshTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        if backgroundStatusRefreshID == refreshID {
          backgroundStatusRefreshID = nil
          refreshTask = nil
        }
      }
      do {
        let status = try await dependencies.refreshStatus(capturedRepoRoot, operationID)
        try Task.checkCancellation()
        guard backgroundStatusRefreshID == refreshID, canRevalidateAcceptedSnapshot else { return }
        enqueueAutomaticRefresh(status: status, executionReceipt: executionReceipt, userInitiated: userInitiated, recordsFailureActivity: recordsFailureActivity)
      } catch {
        guard !Task.isCancelled, backgroundStatusRefreshID == refreshID else { return }
        reportRevalidationFailure(error, userInitiated: userInitiated, recordsFailureActivity: recordsFailureActivity)
      }
    }
  }

  func cancelBackgroundRevalidation() {
    if backgroundStatusRefreshID != nil {
      refreshTask?.cancel()
      refreshTask = nil
      backgroundStatusRefreshID = nil
    }
    cancelAutomaticRefresh()
  }

  func cancelAutomaticRefresh() {
    automaticRefreshTask?.cancel()
    automaticRefreshTask = nil
    automaticRefreshID = nil
    pendingAutomaticRefresh = nil
    isApplyingAutomaticRefresh = false
    deferredFileDiffPaths.removeAll()
  }

  func enqueueAutomaticRefresh(
    status: GitRepositorySnapshot,
    executionReceipt: GitRemoteExecutionReceipt?, userInitiated: Bool = false, recordsFailureActivity: Bool = false
  ) {
    pendingAutomaticRefresh = ChangesPaneAutomaticRefresh(
      status: status, executionReceipt: executionReceipt, userInitiated: userInitiated, recordsFailureActivity: recordsFailureActivity)
    guard automaticRefreshTask == nil else {
      recordDiagnostic(phase: .refresh, result: .started,
        diagnosticCode: "git_changes_poll_coalesced")
      return
    }
    let refreshID = UUID()
    automaticRefreshID = refreshID
    automaticRefreshTask = Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        if automaticRefreshID == refreshID {
          automaticRefreshTask = nil
          automaticRefreshID = nil
        }
      }
      await refreshTask?.value
      while !Task.isCancelled, automaticRefreshID == refreshID {
        var activeUserInitiated = false
        var activeRecordsFailureActivity = false
        do {
          try await finishActiveFileDelivery()
          guard let next = pendingAutomaticRefresh else { return }
          pendingAutomaticRefresh = nil
          activeUserInitiated = next.userInitiated
          activeRecordsFailureActivity = next.recordsFailureActivity
          try await revalidateAutomatically(next)
        } catch {
          guard !Task.isCancelled, automaticRefreshID == refreshID else { return }
          reportRevalidationFailure(error, userInitiated: activeUserInitiated, recordsFailureActivity: activeRecordsFailureActivity)
        }
      }
    }
  }

  private func reportRevalidationFailure(_ error: Error, userInitiated: Bool, recordsFailureActivity: Bool) {
    let cancelled = error is CancellationError || error as? GitChangesDiffError == .cancelled
    let code: String
    if cancelled { code = "git_changes_diff_cancelled" }
    else if userInitiated, error as? GitChangesDiffError == .timeout { code = "git_changes_diff_timeout" }
    else if userInitiated, error as? GitChangesDiffError == .commandFailed { code = "git_changes_diff_command_failed" }
    else { code = "git_changes_revalidation_failed" }
    if !cancelled {
      inlineFailure = ChangesPaneInlineFailure(message: "Changes could not be refreshed.", diagnosticCode: code)
      retainAcceptedPresentationAfterRefreshFailure(error)
      publishProjection()
      if userInitiated || recordsFailureActivity { dependencies.recordAcquisitionFailure() }
    }
    recordDiagnostic(phase: userInitiated ? .acquisition : .refresh,
      result: cancelled ? .cancelled : .failed, diagnosticCode: code)
  }

  func retainAcceptedPresentationAfterRefreshFailure(_ error: Error?) {
    let executionInvalid: Bool
    if let error = error as? GitContractError {
      executionInvalid = [GitErrorCode.gitUnavailable, .pathNotAbsolute, .pathMissing, .notARepository,
        .repoUnavailable, .remoteGitUnavailable, .staleResult].contains(error.code)
    } else if let error = error as? GitRemoteTransportError {
      executionInvalid = error == .unavailable || error == .staleContext || error == .invalidRepository
    } else {
      executionInvalid = error is ChangesPaneRuntimeError
    }
    if executionInvalid { nativeExecutionInvalidated = true }
    // A failed read does not revoke the accepted snapshot. Execution changes do.
    guard canRevalidateAcceptedSnapshot, !executionInvalid else {
      presentationState = nativeExecutionInvalidated || pendingFileOperations.isEmpty ? .failure : .pending
      markRetainedContentStale()
      return
    }
  }

  private func finishActiveFileDelivery() async throws {
    repeat {
      for task in Array(fileDiffTasks.values) { await task.value }
      for task in Array(pendingFileUpdateTasks.values) { await task.value }
      try Task.checkCancellation()
    } while !fileDiffTasks.isEmpty || !pendingFileUpdateTasks.isEmpty
  }

  private func revalidateAutomatically(_ refresh: ChangesPaneAutomaticRefresh) async throws {
    guard let previousRequest = currentDiffRequest,
      owns(generation: previousRequest.generation, requestID: previousRequest.requestID)
    else { return }
    guard refresh.status.repositoryID == capturedRepositoryID,
      refresh.status.availability.state == .available
    else { throw ChangesPaneRuntimeError.unavailableRepository }
    var request = GitChangesDiffRequest(
      repoRoot: capturedRepoRoot, repositoryID: capturedRepositoryID,
      paneContentID: paneContentID, requestID: previousRequest.requestID,
      documentID: previousRequest.documentID, generation: generation,
      sourceMode: context.diffMode.gitChangesSourceMode, workingTree: refresh.status.workingTree,
      statusIdentity: GitChangesStatusIdentity(UUID().uuidString),
      pendingOperations: orderedPendingFileOperations)
    let bound = dependencies.bindRefreshExecution?(nil, refresh.executionReceipt) ?? dependencies
    recordDiagnostic(phase: .refresh, result: .started,
      diagnosticCode: "git_changes_revalidation_started")
    let metadata = try await bound.acquireDiff(request)
    try Task.checkCancellation()
    guard owns(snapshot: metadata, request: request) else { return }
    var hydrated: [String: DiffFile] = [:]
    var hydratedContext: [String: Int] = [:]
    // Status and numstat do not identify content: same-sized edits must still be read.
    // Finish foreground deliveries first; never replace an open file with a placeholder.
    while true {
      try await finishActiveFileDelivery()
      let paths = Set(baseSnapshot?.document.files.filter { $0.loadState == nil }.map(\.displayPath) ?? [])
      let next = metadata.document.files.first {
        guard $0.loadState != nil, paths.contains($0.displayPath), let path = RepositoryRelativePath(rawValue: $0.displayPath) else { return false }
        return hydrated[$0.displayPath] == nil
          || requestIncludingCommentContext(request, path: path).contextLines > (hydratedContext[$0.displayPath] ?? 3)
      }
      guard let next, let path = RepositoryRelativePath(rawValue: next.displayPath) else { break }
      let acquisition = requestIncludingCommentContext(request, path: path)
      let file = try await bound.acquireFileDiff(acquisition, path)
      try Task.checkCancellation()
      guard owns(generation: request.generation, requestID: request.requestID) else { return }
      hydrated[next.displayPath] = loadedFile(file, retaining: next)
      hydratedContext[next.displayPath] = acquisition.contextLines
    }
    guard owns(generation: request.generation, requestID: request.requestID) else { return }
    let files = metadata.document.files.map { hydrated[$0.displayPath] ?? $0 }
    var rail = metadata.document.fileRail
    for file in hydrated.values { rail = updatedFileRail(rail, with: file) }
    let document = DiffDocument(
      documentID: metadata.document.documentID, sourceKey: metadata.document.sourceKey,
      generation: metadata.document.generation, files: files, summary: metadata.document.summary,
      renderPolicy: metadata.document.renderPolicy, capabilities: metadata.document.capabilities,
      fileRail: rail)
    reconcileSelection(oldPaths: lastSafeDocument?.fileRail?.rows.map(\.path.rawValue) ?? [],
      newPaths: document.fileRail?.rows.map(\.path.rawValue) ?? [])
    var snapshot = applyingPaneRailState(to: replacingSnapshot(
      metadata, document: document, actions: metadata.fileActionsByID))
    let contentChanged = snapshot.document != baseSnapshot?.document
      || snapshot.fileActionsByID != baseSnapshot?.fileActionsByID
      || presentationState == .failure || presentationState == .degraded
    if contentChanged {
      // A reordered rail can reuse action IDs for a different file. Reject old DOM intents.
      request = GitChangesDiffRequest(
        repoRoot: request.repoRoot, repositoryID: request.repositoryID,
        paneContentID: request.paneContentID, requestID: GitRequestID(UUID().uuidString),
        documentID: request.documentID, generation: request.generation,
        sourceMode: request.sourceMode, workingTree: request.workingTree,
        statusIdentity: request.statusIdentity, pendingOperations: request.pendingOperations)
      snapshot = GitChangesDiffSnapshot(
        repoRoot: snapshot.repoRoot, repositoryID: snapshot.repositoryID,
        sourceMode: snapshot.sourceMode, requestID: request.requestID,
        statusIdentity: snapshot.statusIdentity, classification: snapshot.classification,
        document: snapshot.document, fileActionsByID: snapshot.fileActionsByID)
      requestID = request.requestID
      presentedRequestID = request.requestID
      currentDiffRequest = request
      currentDiffDependencies = bound
    }
    defer {
      if owns(generation: request.generation, requestID: request.requestID) {
        isApplyingAutomaticRefresh = false
        let paths = deferredFileDiffPaths
        deferredFileDiffPaths.removeAll()
        for path in paths { _ = requestFileDiff(path, revealContext: pendingCommentReveal != nil) }
        Task { @MainActor [weak self] in await self?.restorePendingCommentReveal() }
      }
    }
    if contentChanged {
      // Commit the acquired snapshot before mounting so synchronous native support uses its identity.
      commentDocumentDependencies = bound
      accept(snapshot: snapshot, status: refresh.status, publish: false)
      try await handle.render(
        projectedDocument(snapshot.document, requestID: request.requestID),
        requestID: request.requestID.rawValue, restoreIntent: .preserveSession)
      try Task.checkCancellation()
      guard owns(generation: request.generation, requestID: request.requestID) else { return }
      presentedRequestID = request.requestID
      resetRendererIntentRevisions()
    }
    currentDiffRequest = request
    currentDiffDependencies = bound
    commentDocumentDependencies = bound
    inlineFailure = nil
    isApplyingAutomaticRefresh = false
    if contentChanged {
      // Foreground file reads may have completed while the renderer was mounting.
      publishProjection()
    } else {
      accept(snapshot: applyingPaneRailState(to: snapshot), status: refresh.status)
    }
    deliverPendingFileActivation()
    recordDiagnostic(phase: .refresh, result: .succeeded,
      diagnosticCode: contentChanged ? "git_changes_revalidation_changed" : "git_changes_revalidation_unchanged")
  }
}
