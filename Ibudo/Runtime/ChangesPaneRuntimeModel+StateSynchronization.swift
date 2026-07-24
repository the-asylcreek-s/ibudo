import Foundation
import IbudoCore
import IbudoDiffRuntime
import IbudoServices

extension ChangesPaneRuntimeModel {
  func owns(generation: Int, requestID: GitRequestID) -> Bool {
    !isClosed && self.generation == generation && self.requestID == requestID
  }

  var canRefresh: Bool {
    presentationState == .clean || presentationState == .ready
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
    guard let document = lastSafeDocument, presentedRequestID != nil else { return }
    guard pendingFileUpdateTasks[file.fileID] == nil else { return }
    pendingFileUpdateTasks[file.fileID] = Task { @MainActor [weak self] in
      guard let self else { return }
      defer { pendingFileUpdateTasks[file.fileID] = nil }
      let projected = projectedDocument(document, includeFileRail: true)
      try? await handle.updateChangesPane(projected)
      guard !Task.isCancelled else { return }
      try? await handle.replaceFile(file, in: projected)
    }
  }

  func cancelPendingFileUpdateTasks() {
    pendingFileUpdateTasks.values.forEach { $0.cancel() }
    pendingFileUpdateTasks.removeAll()
  }

  func publishProjection(includeFileRail: Bool = false) {
    guard !isClosed, let requestID else { return }
    let document = lastSafeDocument ?? placeholderDocument()
    let restoreIntent: DiffRendererRestoreIntent =
      lastSafeDocument == nil ? .native(nil) : .preserveSession
    pendingProjectionTask?.cancel()
    pendingProjectionTask = Task { @MainActor [weak self] in
      guard let self else { return }
      let projected = projectedDocument(document, includeFileRail: includeFileRail)
      if presentedRequestID == nil {
        try? await handle.render(
          projected, requestID: requestID.rawValue, restoreIntent: restoreIntent)
      } else {
        try? await handle.updateChangesPane(projected)
      }
    }
  }

  func projectedDocument(
    _ document: DiffDocument,
    requestID projectionRequestID: GitRequestID? = nil,
    includeFileRail: Bool = true
  ) -> DiffDocument {
    projectionRevision += 1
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
      failure: inlineFailure)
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
      sourceMode: pane.sourceMode,
      selectedRelativeFile: pane.selectedRelativeFile,
      phase: pane.phase,
      contentState: pane.contentState,
      summary: pane.summary,
      fileRail: nil,
      capabilities: pane.capabilities,
      pendingOperation: pane.pendingOperation,
      failure: pane.failure,
      restoreValues: pane.restoreValues)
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
