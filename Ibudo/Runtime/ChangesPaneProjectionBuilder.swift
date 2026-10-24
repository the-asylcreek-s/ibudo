import CryptoKit
import Foundation
import IbudoCore
import IbudoServices

enum ChangesPaneProjectionBuilder {
  static func opaqueRepositoryID(for repoRoot: String) -> String {
    let digest = SHA256.hash(data: Data(repoRoot.utf8))
    return "repository-" + digest.map { String(format: "%02x", $0) }.joined()
  }

  static func placeholderDocument(
    paneContentID: PaneContentID,
    generation: Int,
    fileRailState: ChangesPaneFileRailState
  ) -> DiffDocument {
    let rail = try? DiffFileRailSnapshot(
      rows: [], isVisible: fileRailState.isVisible,
      filterText: fileRailState.filterText, selectedPath: nil)
    return DiffDocument(
      documentID: "changes-document:\(paneContentID.rawValue)",
      sourceKey: "changes-pane",
      generation: generation,
      files: [],
      summary: DiffDocumentSummary(filesChanged: 0, additions: 0, deletions: 0),
      renderPolicy: GitChangesDiffService.defaultRenderPolicy,
      capabilities: .disabled,
      fileRail: rail)
  }

  static func projectedDocument(
    _ document: DiffDocument,
    paneContentID: PaneContentID,
    repositoryID: String,
    repositoryDisplayLabel: String,
    revision: Int,
    requestID: GitRequestID,
    context: ChangesPaneContext,
    phase: ChangesPanePresentationState,
    canRefresh: Bool,
    canRetry: Bool,
    pendingOperation: GitChangesPendingFileOperation?,
    failure: ChangesPaneInlineFailure?,
    comments: [DiffCommentProjection] = [],
    commentSourceIsCurrent: Bool = true,
    commentMutationResult: DiffCommentMutationResult? = nil
  ) -> DiffDocument {
    let contentState: DiffRendererContentState =
      document.fileRail?.rows.contains { $0.contentState == .stale } == true
      ? .stale : .current
    let projection = ChangesPaneProjection(
      protocolVersion: .current,
      paneContentID: paneContentID.rawValue,
      repositoryID: repositoryID,
      repositoryDisplayLabel: repositoryDisplayLabel,
      revision: revision,
      requestID: requestID.rawValue,
      documentID: document.documentID,
      generation: document.generation,
      sourceMode: context.diffMode,
      selectedRelativeFile: context.selectedFile,
      phase: phase.projectionPhase,
      contentState: contentState,
      summary: document.summary,
      fileRail: document.fileRail,
      capabilities: ChangesPaneProjectionCapabilities(
        availableSourceModes: isWorkingTree(context.capturedSource)
          ? ChangesPaneDiffMode.allCases : [],
        canRefresh: canRefresh,
        canRetry: canRetry,
        canToggleFileRail: true),
      pendingOperation: pendingOperation.map {
        ChangesPanePendingOperationProjection(
          operationID: $0.operationID.rawValue, family: $0.family)
      },
      failure: failure.map {
        ChangesPaneFailureProjection(message: $0.message, diagnosticCode: $0.diagnosticCode)
      },
      restoreValues: context.rendererRestoreState.values,
      comments: comments, commentMutationResult: commentMutationResult)
    return DiffDocument(
      documentID: document.documentID,
      sourceKey: document.sourceKey,
      generation: document.generation,
      files: document.files,
      summary: document.summary,
      renderPolicy: document.renderPolicy,
      capabilities: DiffRendererCapabilities(
        navigation: document.capabilities.navigation, copy: document.capabilities.copy,
        fileAction: document.capabilities.fileAction,
        discardHunk: document.capabilities.discardHunk,
        commentChip: document.capabilities.commentChip && [.ready, .pending, .refreshing].contains(phase) && commentSourceIsCurrent),
      fileRail: document.fileRail,
      changesPane: projection)
  }

  private static func isWorkingTree(_ source: CapturedDiffSource) -> Bool {
    if case .workingTree = source { return true }
    return false
  }
}

extension ChangesPanePresentationState {
  fileprivate var projectionPhase: ChangesPaneProjectionPhase {
    switch self {
    case .loading: .loading
    case .clean: .clean
    case .ready: .ready
    case .refreshing: .refreshing
    case .pending: .pending
    case .unavailable: .unavailable
    case .failure: .failure
    case .degraded: .degraded
    }
  }
}
