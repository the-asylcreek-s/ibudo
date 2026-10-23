import Foundation
import IbudoCore
import IbudoDiffRuntime
import IbudoServices

extension ChangesPaneRuntimeModel {
  func switchModeUsingAcceptedStatus(_ mode: ChangesPaneDiffMode) -> Bool {
    guard let accepted = currentDiffRequest, owns(generation: accepted.generation, requestID: accepted.requestID),
      baseSnapshot?.requestID == accepted.requestID, let status = statusSnapshot,
      status.repositoryID == capturedRepositoryID, status.availability.state == .available,
      let bound = currentDiffDependencies else { return false }
    let nextGeneration = generation + 1
    let nextID = GitRequestID(UUID().uuidString)
    let request = GitChangesDiffRequest(
      repoRoot: capturedRepoRoot, repositoryID: capturedRepositoryID, paneContentID: paneContentID,
      requestID: nextID, documentID: "changes-document:\(paneContentID.rawValue)", generation: nextGeneration,
      sourceMode: mode.gitChangesSourceMode, workingTree: status.workingTree,
      statusIdentity: GitChangesStatusIdentity(nextID.rawValue), pendingOperations: orderedPendingFileOperations)
    guard let metadata = try? GitChangesDiffService().projectMetadata(request) else { return false }
    cancelBackgroundRevalidation()
    refreshTask?.cancel()
    refreshTask = nil
    fileActivationTask?.cancel()
    fileActivationTask = nil
    fileActivationTaskID = nil
    cancelFileDiffReads()
    pendingProjectionTask?.cancel()
    cancelPendingFileUpdateTasks()
    updateContext(context.replacingDiffMode(mode))
    generation = nextGeneration
    requestID = nextID
    presentedRequestID = nextID
    recordDiagnostic(phase: .acquisition, result: .started, diagnosticCode: "git_changes_mode_projection_started")
    currentDiffRequest = request
    currentDiffDependencies = bound
    commentDocumentDependencies = bound
    inlineFailure = nil
    resetRendererIntentRevisions()
    let snapshot = applyingPaneRailState(to: metadata)
    accept(snapshot: snapshot, status: status, publish: false, isFreshRead: false)
    dependencies.sharedRefreshBridge?.reconcileDemands()
    // The originating native intent is cancelled when its old identity is replaced.
    refreshTask = Task { @MainActor [weak self] in
      guard let self, !Task.isCancelled, owns(generation: nextGeneration, requestID: nextID) else { return }
      do {
        try await handle.render(projectedDocument(snapshot.document, requestID: nextID),
          requestID: nextID.rawValue, restoreIntent: .native(nil))
        try Task.checkCancellation()
        guard owns(generation: nextGeneration, requestID: nextID) else { return }
        recordDiagnostic(phase: .acquisition, result: .succeeded,
          diagnosticCode: "git_changes_mode_projection_accepted")
        publishProjection(includeFileRail: true)
      } catch {
        guard !Task.isCancelled, owns(generation: nextGeneration, requestID: nextID) else { return }
        inlineFailure = ChangesPaneInlineFailure(
          message: "The diff could not be displayed.", diagnosticCode: "git_changes_render_failed")
        presentationState = .failure
        publishProjection()
      }
    }
    return true
  }
}
