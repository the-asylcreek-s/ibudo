import Foundation
import IbudoCore
import IbudoDiffRuntime
import IbudoServices

struct DiffPaneAutomaticRefresh {
  let status: GitRepositorySnapshot
  let executionReceipt: GitRemoteExecutionReceipt?
  let userInitiated: Bool
  let recordsFailureActivity: Bool
  /// The files a watcher named; `.all` re-reads every loaded file.
  var changedPaths: GitChangedPaths
}

extension DiffPaneRuntimeModel {
  var canRevalidateAcceptedSnapshot: Bool {
    guard isWorkingTreeSource, !nativeExecutionInvalidated, (pendingFileOperations.isEmpty || isExecutingQueuedManualRefresh || isPublishingNativeMutationRefresh),
      (nativeMutationOperationID == nil || isPublishingNativeMutationRefresh),
      presentationState == .ready || presentationState == .clean || ((isExecutingQueuedManualRefresh || isPublishingNativeMutationRefresh) && presentationState == .pending),
      !dependencies.isExecutionStarting(context), commentDependencies.commentSourceIsCurrent(),
      let request = currentDiffRequest, let snapshot = baseSnapshot else { return false }
    return snapshot.requestID == request.requestID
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
    // A dropped refresh never named its files to a later one.
    if pendingAutomaticRefresh != nil || automaticRefreshTask != nil { unscopedNextRefresh = true }
    automaticRefreshTask?.cancel()
    automaticRefreshTask = nil
    automaticRefreshID = nil
    pendingAutomaticRefresh = nil
    isApplyingAutomaticRefresh = false
    deferredFileDiffPaths.removeAll()
  }

  func enqueueAutomaticRefresh(
    status: GitRepositorySnapshot,
    executionReceipt: GitRemoteExecutionReceipt?, userInitiated: Bool = false, recordsFailureActivity: Bool = false,
    changedPaths: GitChangedPaths = .all
  ) {
    var paths = changedPaths
    if unscopedNextRefresh {
      paths = .all
      unscopedNextRefresh = false
    } else if let pending = pendingAutomaticRefresh {
      paths = pending.changedPaths.union(changedPaths)
    }
    pendingAutomaticRefresh = DiffPaneAutomaticRefresh(
      status: status, executionReceipt: executionReceipt, userInitiated: userInitiated, recordsFailureActivity: recordsFailureActivity,
      changedPaths: paths)
    guard automaticRefreshTask == nil else {
      recordDiagnostic(phase: .refresh, result: .started,
        diagnosticCode: "git_diff_poll_coalesced")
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
          guard var next = pendingAutomaticRefresh else { return }
          pendingAutomaticRefresh = nil
          // A refresh that failed or was dropped never named its files to this one.
          if unscopedNextRefresh {
            next.changedPaths = .all
            unscopedNextRefresh = false
          }
          activeUserInitiated = next.userInitiated
          activeRecordsFailureActivity = next.recordsFailureActivity
          try await revalidateAutomatically(next)
        } catch {
          unscopedNextRefresh = true
          guard !Task.isCancelled, automaticRefreshID == refreshID else { return }
          reportRevalidationFailure(error, userInitiated: activeUserInitiated, recordsFailureActivity: activeRecordsFailureActivity)
        }
      }
    }
  }

  private func reportRevalidationFailure(_ error: Error, userInitiated: Bool, recordsFailureActivity: Bool) {
    let cancelled = error is CancellationError || error as? GitWorkingTreeDiffError == .cancelled
    let code: String
    if cancelled { code = "git_diff_diff_cancelled" }
    else if userInitiated, error as? GitWorkingTreeDiffError == .timeout { code = "git_diff_diff_timeout" }
    else if userInitiated, error as? GitWorkingTreeDiffError == .commandFailed { code = "git_diff_diff_command_failed" }
    else { code = "git_diff_revalidation_failed" }
    if !cancelled {
      inlineFailure = DiffPaneInlineFailure(message: "The diff could not be refreshed.", diagnosticCode: code)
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
      executionInvalid = [.unavailable, .missingGit, .staleContext, .invalidRepository].contains(
        error)
    } else {
      executionInvalid = error is DiffPaneRuntimeError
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

  private func revalidateAutomatically(_ refresh: DiffPaneAutomaticRefresh) async throws {
    guard let previousRequest = currentDiffRequest,
      owns(generation: previousRequest.generation, requestID: previousRequest.requestID)
    else { return }
    guard refresh.status.repositoryID == capturedRepositoryID,
      refresh.status.availability.state == .available
    else { throw DiffPaneRuntimeError.unavailableRepository }
    var request = GitWorkingTreeDiffRequest(
      repoRoot: capturedRepoRoot, repositoryID: capturedRepositoryID,
      paneContentID: paneContentID, requestID: previousRequest.requestID,
      documentID: previousRequest.documentID, generation: generation,
      workingTree: refresh.status.workingTree,
      statusIdentity: GitWorkingTreeStatusIdentity(UUID().uuidString),
      pendingOperations: orderedPendingFileOperations)
    let bound = dependencies.bindRefreshExecution?(nil, refresh.executionReceipt) ?? dependencies
    recordDiagnostic(phase: .refresh, result: .started,
      diagnosticCode: "git_diff_revalidation_started")
    let metadata = try await bound.acquireDiff(request)
    try Task.checkCancellation()
    guard owns(snapshot: metadata, request: request) else { return }
    var hydrated: [String: DiffFile] = [:]
    var hydratedContext: [String: Int] = [:]
    // Watcher paths are content-change signals; status and numstat cannot identify same-sized
    // edits, so a named file is always read again. Files the watcher did not name keep their content.
    // Finish foreground deliveries first; never replace an open file with a placeholder.
    while true {
      try await finishActiveFileDelivery()
      let loaded = Dictionary(
        (baseSnapshot?.document.files ?? []).filter { $0.loadState == nil }.map { ($0.fileID, $0) },
        uniquingKeysWith: { first, _ in first })
      for placeholder in metadata.document.files
      where hydrated[placeholder.fileID] == nil && !refresh.changedPaths.contains(placeholder.displayPath) {
        hydrated[placeholder.fileID] = loaded[placeholder.fileID]
      }
      let paths = Set(baseSnapshot?.document.files.filter { $0.loadState == nil }.map(\.displayPath) ?? [])
      let next = metadata.document.files.first {
        guard $0.loadState != nil, paths.contains($0.displayPath), let path = RepositoryRelativePath(rawValue: $0.displayPath) else { return false }
        return hydrated[$0.fileID] == nil
          || requestIncludingCommentContext(request, path: path).contextLines > (hydratedContext[$0.displayPath] ?? 3)
      }
      guard let next, let path = RepositoryRelativePath(rawValue: next.displayPath) else { break }
      let acquisition = requestIncludingCommentContext(request, path: path)
      let acquired = try await bound.acquireFileDiff(acquisition, path)
      try Task.checkCancellation()
      guard owns(generation: request.generation, requestID: request.requestID) else { return }
      let placeholders = metadata.document.files.filter { $0.displayPath == next.displayPath }
      for file in loadedLaneFiles(acquired, retaining: placeholders) { hydrated[file.fileID] = file }
      hydratedContext[next.displayPath] = acquisition.contextLines
    }
    guard owns(generation: request.generation, requestID: request.requestID) else { return }
    contentChanges.record(refresh.changedPaths)
    let files = metadata.document.files.map { hydrated[$0.fileID] ?? $0 }
    let rail = updatedFileRail(
      metadata.document.fileRail, files: files, paths: Set(hydrated.values.map(\.displayPath)))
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
      request = GitWorkingTreeDiffRequest(
        repoRoot: request.repoRoot, repositoryID: request.repositoryID,
        paneContentID: request.paneContentID, requestID: GitRequestID(UUID().uuidString),
        documentID: request.documentID, generation: request.generation,
        workingTree: request.workingTree,
        statusIdentity: request.statusIdentity, pendingOperations: request.pendingOperations)
      snapshot = GitWorkingTreeDiffSnapshot(
        repoRoot: snapshot.repoRoot, repositoryID: snapshot.repositoryID,
        requestID: request.requestID,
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
      diagnosticCode: contentChanged ? "git_diff_revalidation_changed" : "git_diff_revalidation_unchanged")
  }
}
