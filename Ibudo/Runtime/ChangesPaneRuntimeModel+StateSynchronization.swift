import Foundation
import IbudoCore
import IbudoDiffRuntime
import IbudoServices

extension ChangesPaneRuntimeModel {
  func ownsPresentation(identity: DiffRendererIdentity) -> Bool {
    if isWorkingTreeSource {
      return owns(identity: identity)
    }
    return !isClosed
      && identity == presentedCapturedProjectionIdentity
      && identity.requestID == requestID?.rawValue
      && presentedCapturedAcquisitionGeneration == generation
      && context.capturedSource.acquisitionIdentity == presentedCapturedSourceIdentity
  }

  func owns(generation: Int, requestID: GitRequestID) -> Bool {
    !isClosed && self.generation == generation && self.requestID == requestID
  }

  var canRefresh: Bool {
    !isClosed && lastSafeDocument != nil && presentationState != .unavailable
  }

  var canRetry: Bool {
    presentationState == .unavailable || presentationState == .failure
  }

  func synchronizeCurrentPresentation(
    restoreIntent: DiffRendererRestoreIntent = .preserveSession
  ) {
    guard let document = lastSafeDocument, presentedRequestID != nil else { return }
    pendingProjectionTask?.cancel()
    pendingProjectionTask = Task { @MainActor [weak self] in
      guard let self else { return }
      try? await handle.updateChangesPane(projectedDocument(document, includeFileRail: true))
      if case .native(let hints?) = restoreIntent { try? await handle.restore(hints) }
    }
  }

  func publishFileUpdate(_ file: DiffFile) {
    guard let document = lastSafeDocument, presentedRequestID != nil,
      let deliveryRequestID = requestID else { return }
    let deliveryGeneration = generation
    guard pendingFileUpdateTasks[file.fileID] == nil else { return }
    pendingFileUpdateTasks[file.fileID] = Task { @MainActor [weak self] in
      guard let self else { return }
      defer {
        if owns(generation: deliveryGeneration, requestID: deliveryRequestID) {
          pendingFileUpdateTasks[file.fileID] = nil
        }
      }
      guard owns(generation: deliveryGeneration, requestID: deliveryRequestID) else { return }
      let projected = projectedDocument(document, includeFileRail: true)
      do {
        try await handle.updateChangesPane(projected)
        try Task.checkCancellation()
        try await handle.replaceFile(file, in: projected)
        try Task.checkCancellation()
        recordDiagnostic(phase: .fileDelivery, result: .succeeded,
          diagnosticCode: "git_changes_file_diff_delivered",
          fileIdentity: ChangesPaneRuntimeDiagnostic.repositoryIdentity(for: file.displayPath))
      } catch {
        if !Task.isCancelled, owns(generation: deliveryGeneration, requestID: deliveryRequestID) {
          inlineFailure = ChangesPaneInlineFailure(
            message: "The diff could not be displayed.", diagnosticCode: "git_changes_file_diff_delivery_failed")
          presentationState = pendingFileOperations.isEmpty ? .failure : .pending
          publishProjection()
        }
        recordDiagnostic(phase: .fileDelivery, result: Task.isCancelled ? .cancelled : .failed,
          diagnosticCode: "git_changes_file_diff_delivery_failed",
          fileIdentity: ChangesPaneRuntimeDiagnostic.repositoryIdentity(for: file.displayPath))
        return
      }
      await restorePendingCommentReveal()
    }
  }

  func cancelPendingFileUpdateTasks() {
    pendingFileUpdateTasks.values.forEach { $0.cancel() }
    pendingFileUpdateTasks.removeAll()
  }

  func publishProjection(includeFileRail: Bool = false) {
    guard !isClosed, let requestID else { return }
    let document = lastSafeDocument ?? placeholderDocument()
    let projectionGeneration = generation
    let capturedSourceIdentity =
      isWorkingTreeSource ? nil : context.capturedSource.acquisitionIdentity
    let restoreIntent: DiffRendererRestoreIntent =
      lastSafeDocument == nil ? .native(nil) : .preserveSession
    pendingProjectionTask?.cancel()
    pendingProjectionTask = Task { @MainActor [weak self] in
      guard let self else { return }
      let projected = projectedDocument(document, includeFileRail: includeFileRail)
      let identity = DiffRendererIdentity(
        requestID: requestID.rawValue,
        paneID: paneContentID.rawValue,
        documentID: projected.documentID,
        generation: projected.generation
      )
      do {
        if capturedSourceIdentity != nil {
          if presentedCapturedProjectionIdentity == identity {
            try await handle.updateChangesPane(projected)
          } else {
            try await handle.render(
              projected, requestID: requestID.rawValue, restoreIntent: restoreIntent)
          }
        } else if presentedRequestID == nil {
          try await handle.render(
            projected, requestID: requestID.rawValue, restoreIntent: restoreIntent)
        } else {
          try await handle.updateChangesPane(projected)
        }
      } catch {
        return
      }
      guard !Task.isCancelled,
        !isClosed,
        self.requestID == requestID,
        generation == projectionGeneration,
        let capturedSourceIdentity,
        context.capturedSource.acquisitionIdentity == capturedSourceIdentity
      else {
        return
      }
      presentedCapturedProjectionIdentity = identity
      presentedCapturedSourceIdentity = capturedSourceIdentity
      presentedCapturedAcquisitionGeneration = projectionGeneration
    }
  }

  func invalidateCapturedProjectionOwnership() {
    presentedCapturedProjectionIdentity = nil
    presentedCapturedSourceIdentity = nil
    presentedCapturedAcquisitionGeneration = nil
  }

  func projectedDocument(
    _ document: DiffDocument,
    requestID projectionRequestID: GitRequestID? = nil,
    includeFileRail: Bool = true
  ) -> DiffDocument {
    projectionRevision += 1
    projectedCommentSourceIsCurrent = commentDependencies.commentSourceIsCurrent()
    let projected = ChangesPaneProjectionBuilder.projectedDocument(
      document,
      paneContentID: paneContentID,
      repositoryID: opaqueRepositoryID,
      repositoryDisplayLabel: statusSnapshot?.displayName
        ?? URL(fileURLWithPath: capturedRepoRoot).lastPathComponent,
      revision: projectionRevision,
      requestID: projectionRequestID ?? presentedRequestID ?? requestID
        ?? GitRequestID("unavailable"),
      context: context,
      phase: presentationState,
      canRefresh: canRefresh,
      canRetry: canRetry,
      pendingOperation: orderedPendingFileOperations.first,
      failure: inlineFailure,
      comments: projectedComments(in: document),
      commentSourceIsCurrent: projectedCommentSourceIsCurrent,
      commentMutationResult: commentMutationResult)
    guard !includeFileRail, let pane = projected.changesPane else { return projected }
    let state = ChangesPaneProjection(
      protocolVersion: pane.protocolVersion,
      paneContentID: pane.paneContentID,
      repositoryID: pane.repositoryID,
      repositoryDisplayLabel: pane.repositoryDisplayLabel,
      revision: pane.revision,
      requestID: pane.requestID,
      documentID: pane.documentID,
      generation: pane.generation,
      capturedSource: pane.capturedSource,
      selectedRelativeFile: pane.selectedRelativeFile,
      phase: pane.phase,
      contentState: pane.contentState,
      summary: pane.summary,
      fileRail: nil,
      capabilities: pane.capabilities,
      pendingOperation: pane.pendingOperation,
      failure: pane.failure,
      restoreValues: pane.restoreValues,
      comments: pane.comments, commentMutationResult: pane.commentMutationResult)
    return DiffDocument(
      documentID: projected.documentID,
      sourceKey: projected.sourceKey,
      generation: projected.generation,
      files: projected.files,
      summary: projected.summary,
      renderPolicy: projected.renderPolicy,
      capabilities: projected.capabilities,
      fileRail: projected.fileRail,
      changesPane: state)
  }

  private func placeholderDocument() -> DiffDocument {
    ChangesPaneProjectionBuilder.placeholderDocument(
      paneContentID: paneContentID,
      generation: generation,
      fileRailState: context.fileRailState)
  }
}
