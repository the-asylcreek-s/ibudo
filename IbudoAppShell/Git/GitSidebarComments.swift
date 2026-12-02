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
  public let contextLines: Int

  /// `source` and `sourceKey` name a read-only scope's document; the default is Uncommitted.
  public init(context: GitFocusedRepoContext, file: DiffFile, remoteTarget: TerminalContextTarget?, contextLines: Int = 3,
    source: CapturedDiffSource = .uncommitted, sourceKey: String = CapturedDiffSource.uncommittedDocumentSourceKey) {
    self.context = ChangesPaneContext(repoRoot: context.repoRoot, repositoryID: context.repositoryID,
      sourceWorkspaceID: context.workspaceID, sourceWorkspaceTabID: context.workspaceTabID,
      sourcePaneContentID: context.sourcePaneContentID, selectedFile: file.displayPath, capturedSource: source)
    document = DiffDocument(documentID: "git-sidebar", sourceKey: sourceKey,
      generation: context.contextGeneration, files: [file],
      summary: DiffDocumentSummary(filesChanged: 1, additions: file.stats.additions, deletions: file.stats.deletions),
      renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 0),
      capabilities: DiffRendererCapabilities(commentChip: true))
    self.remoteTarget = remoteTarget
    self.contextLines = contextLines
  }

  public init(context: ChangesPaneContext, document: DiffDocument,
    remoteTarget: TerminalContextTarget?, contextLines: Int = 3) {
    self.context = context
    self.document = document
    self.remoteTarget = remoteTarget
    self.contextLines = contextLines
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
        selectedTextDigest: selection.selectedTextDigest, lane: document.files.first?.lane, changesContext: context, contextLines: contextLines),
      remoteTarget: remoteTarget)
  }
}

public struct GitSidebarCommentSession {
  public let source: GitSidebarCommentSource
  public let canMutate: Bool
  public let canEdit: Bool
  public let mutate: @MainActor (GitSidebarCommentMutation) async -> FilePreviewSourceCommentMutationResult

  public init(source: GitSidebarCommentSource, canMutate: Bool = true, canEdit: Bool = true,
    mutate: @escaping @MainActor (GitSidebarCommentMutation) async -> FilePreviewSourceCommentMutationResult) {
    self.source = source
    self.canMutate = canMutate
    self.canEdit = canEdit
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
  var isActive = true
  var displayedHunks: [DiffHunk]?
  var syntaxHighlights: [String: [NativeSyntaxToken]] = [:]
  var selectionGroup: GitSidebarGutterSelection?
  var hunkAction: GitSidebarHunkAction?
  var prepareSelection: (@MainActor (GitSidebarCommentSelection) async -> (GitSidebarCommentSession, GitSidebarCommentSelection)?)?
  var nativeInteraction: GitDiffNativeInteraction?
  @State private var preparedSession: GitSidebarCommentSession?
  @State private var selectionTask: Task<Void, Never>?
  @State private var selection: GitSidebarCommentSelection?
  @State private var focusRequest = 0

  private var projections: [DiffCommentProjection] {
    guard let session else { return [] }
    return comments.compactMap(session.source.project)
  }

  var body: some View {
    GitSidebarDiffText(hunks: displayedHunks ?? file.hunks ?? [], fileID: file.fileID,
      comments: projections, allowsComments: isActive && session?.canMutate == true, commentContext: session?.source.context,
      pendingSelection: selection?.opensExisting == false ? selection?.anchor : nil, focusRequest: focusRequest,
      selectionGroup: selectionGroup, selectionFile: file, syntaxHighlights: syntaxHighlights, hunkAction: hunkAction, onComment: receiveSelection,
      restoredSelection: nativeInteraction?.selection(in: file, hunks: displayedHunks ?? file.hunks ?? []),
      restoreRevision: nativeInteraction?.revision ?? 0,
      scrollRestoredSelection: selection == nil && nativeInteraction?.shouldScroll(hunks: displayedHunks ?? file.hunks ?? []) == true,
      restoredLineID: nativeInteraction?.hints.focusedTarget?.fileID == file.fileID ? nativeInteraction?.hints.focusedTarget?.lineID : nil,
      onSelection: nativeInteraction.map { interaction in { interaction.selectionChanged(file, $0) } })
      .frame(width: width)
      .popover(isPresented: Binding(get: { selection != nil }, set: { if !$0 { selection = nil } }),
        attachmentAnchor: .rect(.rect(selection?.rect ?? .zero)), arrowEdge: .trailing) {
        if let session = preparedSession ?? session, let selection, let resolved = session.source.resolve(selection.anchor) {
          editor(session: session, selection: selection, resolved: resolved)
            .frame(width: 340)
            .fixedSize(horizontal: false, vertical: true)
            .background {
              if let nativeInteraction {
                GitDiffEditorWindowReader(changed: nativeInteraction.editorWindowChanged).frame(width: 0, height: 0)
              }
            }
        }
      }
      .onChange(of: file) { resetSelection() }
      .onChange(of: session?.source.context) { resetSelection() }
      .onChange(of: session?.canMutate) { _, canMutate in
        if canMutate != true, nativeInteraction == nil { resetSelection() }
      }
      .onChange(of: session?.source.document.generation) {
        if nativeInteraction != nil {
          selectionTask?.cancel()
          selectionTask = nil
          preparedSession = nil
        }
      }
      .onChange(of: nativeInteraction?.authorityID) {
        selectionTask?.cancel()
        selectionTask = nil
        preparedSession = nil
      }
      .onChange(of: session?.source.remoteTarget) { resetSelection() }
      .onChange(of: selection) { if selection == nil { selectionGroup?.clear() } }
      .onChange(of: isActive) { _, active in
        if !active { resetSelection() }
      }
      .onDisappear { resetSelection() }
  }

  private func receiveSelection(_ candidate: GitSidebarCommentSelection) {
    guard isActive, session?.canMutate == true else { return }
    nativeInteraction?.selectionChanged(file, candidate.anchor)
    selectionTask?.cancel()
    preparedSession = nil
    if let prepareSelection {
      selectionTask = Task { @MainActor in
        let result = await prepareSelection(candidate)
        guard !Task.isCancelled else { return }
        if let (session, selection) = result {
          preparedSession = session
          self.selection = selection
        } else { selectionGroup?.clear() }
      }
    } else if session?.source.resolve(candidate.anchor) != nil { selection = candidate }
  }

  private func resetSelection() {
    selectionTask?.cancel()
    selectionTask = nil
    preparedSession = nil
    selection = nil
    selectionGroup?.clear()
  }

  private func editor(session: GitSidebarCommentSession, selection: GitSidebarCommentSelection,
    resolved: ComposerDiffSelection) -> some View {
    let comments = self.comments.filter { comment in
      guard let projection = session.source.project(comment) else { return false }
      if selection.opensExisting {
        guard let line = session.source.document.files.first?.hunks?.lazy.flatMap(\.lines).first(where: { $0.lineID == selection.anchor.start.lineID }),
          let number = projection.side == .old ? line.oldLineNumber : line.newLineNumber else { return false }
        return projection.startLine <= number && projection.endLine >= number
      }
      return projection.side == resolved.side && projection.startLine <= resolved.lineRange.endLine
        && projection.endLine >= resolved.lineRange.startLine
    }
    let presentation: FilePreviewSourceCommentsPresentation = selection.opensExisting && !comments.isEmpty
      ? .management(location: resolved.location.previewLocation, logicalLine: resolved.lineRange.startLine)
      : .entry(location: resolved.location.previewLocation, entry: FilePreviewSourceCommentEntry(
        lineRange: resolved.lineRange, anchorY: 0, selectedText: resolved.selectedText))
    return FilePreviewSourceCommentsView(
      workspaceTabID: session.source.context.sourceWorkspaceTabID,
      paneContentID: session.source.context.sourcePaneContentID,
      presentation: presentation, remoteTarget: session.source.remoteTarget,
      comments: comments,
      actions: FilePreviewSourceCommentActions(
        add: { await session.mutate(.add(selection.anchor, $0.commentText)) },
        update: { await session.mutate(.update($0.commentID, $0.commentText)) },
        delete: { await session.mutate(.remove($0.commentID)) }, canEdit: session.canEdit),
      close: { restoreFocus in
        self.selection = nil
        if restoreFocus { focusRequest += 1 }
      })
  }
}
