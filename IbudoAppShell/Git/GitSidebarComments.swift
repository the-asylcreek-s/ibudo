import IbudoCore
import SwiftUI

public enum GitSidebarCommentMutation {
  case add(DiffSelectionAnchor, String)
  case update(ComposerSourceCommentID, String)
  case remove(ComposerSourceCommentID)
}

public struct GitSidebarCommentSource: Equatable {
  public let context: ChangesPaneContext
  public let document: DiffDocument
  public let remoteTarget: TerminalContextTarget?

  public init(context: GitFocusedRepoContext, file: DiffFile, remoteTarget: TerminalContextTarget?) {
    let mode: ChangesPaneDiffMode = file.lane == .staged ? .staged : .workingTree
    self.context = ChangesPaneContext(repoRoot: context.repoRoot, repositoryID: context.repositoryID,
      sourceWorkspaceID: context.workspaceID, sourceWorkspaceTabID: context.workspaceTabID,
      sourcePaneContentID: context.sourcePaneContentID, selectedFile: file.displayPath, diffMode: mode)
    document = DiffDocument(documentID: "git-sidebar", sourceKey: "git-changes:\(mode.rawValue)",
      generation: context.contextGeneration, files: [file],
      summary: DiffDocumentSummary(filesChanged: 1, additions: file.stats.additions, deletions: file.stats.deletions),
      renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 0),
      capabilities: DiffRendererCapabilities(commentChip: true))
    self.remoteTarget = remoteTarget
  }

  public func resolve(_ anchor: DiffSelectionAnchor) -> ComposerDiffSelection? {
    ComposerDiffSelection.resolve(anchor, in: document, repoRoot: context.repoRoot,
      repositoryID: context.repositoryID, remoteTarget: remoteTarget)
  }

  public func project(_ comment: ComposerSourceComment) -> DiffCommentProjection? {
    ComposerDiffCommentProjection.project(comment, in: document, repoRoot: context.repoRoot,
      repositoryID: context.repositoryID, remoteTarget: remoteTarget)
  }

  public func comment(anchor: DiffSelectionAnchor, text: String) -> ComposerSourceComment? {
    guard let selection = resolve(anchor) else { return nil }
    return try? ComposerSourceComment(id: ComposerSourceCommentID(UUID().uuidString),
      location: selection.location, lineRange: selection.lineRange, selectedText: selection.selectedText,
      commentText: text, diffSide: selection.side,
      diffProvenance: ComposerDiffProvenance(sourceKey: document.sourceKey, anchor: anchor,
        selectedTextDigest: selection.selectedTextDigest, lane: document.files.first?.lane, changesContext: context),
      remoteTarget: remoteTarget)
  }
}

public struct GitSidebarCommentSession {
  public let source: GitSidebarCommentSource
  public let mutate: @MainActor (GitSidebarCommentMutation) -> FilePreviewSourceCommentMutationResult

  public init(source: GitSidebarCommentSource,
    mutate: @escaping @MainActor (GitSidebarCommentMutation) -> FilePreviewSourceCommentMutationResult) {
    self.source = source
    self.mutate = mutate
  }
}

struct GitSidebarCommentSelection: Equatable {
  let anchor: DiffSelectionAnchor
  let rect: CGRect
  var opensExisting = false
}

struct GitSidebarCommentedDiff: View {
  let file: DiffFile
  let width: CGFloat
  let comments: [ComposerSourceComment]
  let session: GitSidebarCommentSession?
  @State private var selection: GitSidebarCommentSelection?
  @State private var focusRequest = 0

  private var projections: [DiffCommentProjection] {
    guard let session else { return [] }
    return comments.compactMap(session.source.project)
  }

  var body: some View {
    GitSidebarDiffText(hunks: file.hunks ?? [], fileID: file.fileID,
      comments: projections, allowsComments: session != nil, commentContext: session?.source.context,
      pendingSelection: selection?.opensExisting == false ? selection?.anchor : nil, focusRequest: focusRequest,
      onComment: { if session?.source.resolve($0.anchor) != nil { selection = $0 } })
      .frame(width: width)
      .popover(isPresented: Binding(get: { selection != nil }, set: { if !$0 { selection = nil } }),
        attachmentAnchor: .rect(.rect(selection?.rect ?? .zero)), arrowEdge: .trailing) {
        if let session, let selection, let resolved = session.source.resolve(selection.anchor) {
          editor(session: session, selection: selection, resolved: resolved)
            .frame(width: 340)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      .onChange(of: file) { selection = nil }
      .onChange(of: session?.source.context) { selection = nil }
      .onChange(of: session?.source.remoteTarget) { selection = nil }
  }

  private func editor(session: GitSidebarCommentSession, selection: GitSidebarCommentSelection,
    resolved: ComposerDiffSelection) -> some View {
    let comments = self.comments.filter { comment in
      guard let projection = session.source.project(comment) else { return false }
      if selection.opensExisting {
        guard let line = file.hunks?.lazy.flatMap(\.lines).first(where: { $0.lineID == selection.anchor.start.lineID }),
          let number = projection.side == .old ? line.oldLineNumber : line.newLineNumber else { return false }
        return projection.startLine <= number && projection.endLine >= number
      }
      return projection.side == resolved.side && projection.startLine <= resolved.lineRange.endLine
        && projection.endLine >= resolved.lineRange.startLine
    }
    let presentation: FilePreviewSourceCommentsPresentation = selection.opensExisting && !comments.isEmpty
      ? .management(location: resolved.location, logicalLine: resolved.lineRange.startLine)
      : .entry(location: resolved.location, entry: FilePreviewSourceCommentEntry(
        lineRange: resolved.lineRange, anchorY: 0, selectedText: resolved.selectedText))
    return FilePreviewSourceCommentsView(
      workspaceTabID: session.source.context.sourceWorkspaceTabID,
      paneContentID: session.source.context.sourcePaneContentID,
      presentation: presentation, remoteTarget: session.source.remoteTarget,
      comments: comments,
      actions: FilePreviewSourceCommentActions(
        add: { session.mutate(.add(selection.anchor, $0.commentText)) },
        update: { session.mutate(.update($0.commentID, $0.commentText)) },
        delete: { session.mutate(.remove($0.commentID)) }),
      close: { restoreFocus in
        self.selection = nil
        if restoreFocus { focusRequest += 1 }
      })
  }
}
