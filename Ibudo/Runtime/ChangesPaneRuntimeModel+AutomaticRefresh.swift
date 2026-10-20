import Foundation
import IbudoCore
import IbudoDiffRuntime
import IbudoServices

struct ChangesPaneAutomaticRefresh {
  let status: GitRepositorySnapshot
  let executionReceipt: GitRemoteExecutionReceipt?
}

extension ChangesPaneRuntimeModel {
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
    executionReceipt: GitRemoteExecutionReceipt?
  ) {
    pendingAutomaticRefresh = ChangesPaneAutomaticRefresh(
      status: status, executionReceipt: executionReceipt)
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
        do {
          try await finishActiveFileDelivery()
          guard let next = pendingAutomaticRefresh else { return }
          pendingAutomaticRefresh = nil
          try await revalidateAutomatically(next)
        } catch {
          guard !Task.isCancelled, automaticRefreshID == refreshID else { return }
          inlineFailure = ChangesPaneInlineFailure(
            message: "Changes could not be refreshed.", diagnosticCode: "git_changes_revalidation_failed")
          presentationState = pendingFileOperations.isEmpty ? .failure : .pending
          markRetainedContentStale()
          publishProjection()
          recordDiagnostic(phase: .refresh, result: .failed,
            diagnosticCode: "git_changes_revalidation_failed")
        }
      }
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
        guard paths.contains($0.displayPath), let path = RepositoryRelativePath(rawValue: $0.displayPath) else { return false }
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
      isApplyingAutomaticRefresh = true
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
    accept(snapshot: applyingPaneRailState(to: snapshot), status: refresh.status)
    deliverPendingFileActivation()
    recordDiagnostic(phase: .refresh, result: .succeeded,
      diagnosticCode: contentChanged ? "git_changes_revalidation_changed" : "git_changes_revalidation_unchanged")
  }
}
