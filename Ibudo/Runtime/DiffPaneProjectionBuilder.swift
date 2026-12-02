import CryptoKit
import Foundation
import IbudoCore
import IbudoServices

enum DiffPaneProjectionBuilder {
  static func opaqueRepositoryID(for repoRoot: String) -> String {
    let digest = SHA256.hash(data: Data(repoRoot.utf8))
    return "repository-" + digest.map { String(format: "%02x", $0) }.joined()
  }

  static func placeholderDocument(
    paneContentID: PaneContentID,
    generation: Int,
    fileRailState: DiffPaneFileRailState
  ) -> DiffDocument {
    let rail = try? DiffFileRailSnapshot(
      rows: [], isVisible: fileRailState.isVisible,
      filterText: fileRailState.filterText, selectedPath: nil)
    return DiffDocument(
      documentID: "diff-document:\(paneContentID.rawValue)",
      sourceKey: "diff-pane",
      generation: generation,
      files: [],
      summary: DiffDocumentSummary(filesChanged: 0, additions: 0, deletions: 0),
      renderPolicy: GitWorkingTreeDiffService.defaultRenderPolicy,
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
    context: DiffPaneContext,
    phase: DiffPanePresentationState,
    canRefresh: Bool,
    canRetry: Bool,
    pendingOperation: GitWorkingTreePendingFileOperation?,
    failure: DiffPaneInlineFailure?,
    comments: [DiffCommentProjection] = [],
    commentSourceIsCurrent: Bool = true,
    commentMutationResult: DiffCommentMutationResult? = nil
  ) -> DiffDocument {
    let contentState: DiffRendererContentState =
      document.fileRail?.rows.contains { $0.contentState == .stale } == true
      ? .stale : .current
    let projection = DiffPaneProjection(
      protocolVersion: .current,
      paneContentID: paneContentID.rawValue,
      repositoryID: repositoryID,
      repositoryDisplayLabel: repositoryDisplayLabel,
      revision: revision,
      requestID: requestID.rawValue,
      documentID: document.documentID,
      generation: document.generation,
      capturedSource: context.capturedSource,
      selectedRelativeFile: context.selectedFile,
      phase: phase.projectionPhase,
      contentState: contentState,
      summary: document.summary,
      fileRail: document.fileRail,
      capabilities: DiffPaneProjectionCapabilities(
        canRefresh: canRefresh,
        canRetry: canRetry,
        canToggleFileRail: true),
      pendingOperation: pendingOperation.map {
        DiffPanePendingOperationProjection(
          operationID: $0.operationID.rawValue, family: $0.family)
      },
      failure: failure.map {
        DiffPaneFailureProjection(message: $0.message, diagnosticCode: $0.diagnosticCode)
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
      diffPane: projection)
  }
}

extension DiffPanePresentationState {
  fileprivate var projectionPhase: DiffPaneProjectionPhase {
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
