import Foundation

public enum ComposerDiffCommentProjection {
  public static func restoreHints(
    for comment: ComposerSourceComment, in document: DiffDocument, repoRoot: String,
    repositoryID: GitRepositoryID? = nil, remoteTarget: TerminalContextTarget? = nil
  ) -> DiffRestoreHints? {
    guard let projection = project(comment, in: document, repoRoot: repoRoot, repositoryID: repositoryID, remoteTarget: remoteTarget),
      let file = document.files.first(where: { $0.fileID == projection.fileID }),
      let lines = file.hunks?.flatMap(\.lines),
      let start = lines.first(where: {
        (projection.side == .old ? $0.oldLineNumber : $0.newLineNumber) == projection.startLine
      }),
      let end = lines.first(where: {
        (projection.side == .old ? $0.oldLineNumber : $0.newLineNumber) == projection.endLine
      })
    else { return nil }
    return DiffRestoreHints(
      focusedTarget: DiffFocusedTargetAnchor(
        fileID: file.fileID, hunkID: nil, lineID: start.lineID),
      selection: DiffSelectionAnchor(
        start: DiffLineAnchor(
          fileID: file.fileID, lineID: start.lineID, side: projection.side, offset: 0),
        end: DiffLineAnchor(
          fileID: file.fileID, lineID: end.lineID, side: projection.side,
          offset: end.content.utf16.count)))
  }

  public static func project(
    _ comment: ComposerSourceComment, in document: DiffDocument, repoRoot: String,
    repositoryID: GitRepositoryID? = nil, remoteTarget: TerminalContextTarget? = nil
  ) -> DiffCommentProjection? {
    guard comment.matchesLiveRemoteTarget(remoteTarget),
      comment.diffProvenance?.changesContext?.repositoryID == nil
        || comment.diffProvenance?.changesContext?.repositoryID == (repositoryID ?? GitRepositoryID(root: repoRoot)),
      let provenance = comment.diffProvenance,
      provenance.sourceKey == document.sourceKey, let side = comment.diffSide
    else { return nil }
    let candidates = document.files.compactMap { file -> DiffCommentProjection? in
      guard file.lane == provenance.lane else { return nil }
      let path = side == .old ? file.oldDisplayPath ?? file.displayPath : file.displayPath
      guard let location = ComposerDiffSelection.location(path: path, repoRoot: repoRoot, repositoryID: repositoryID, remoteTarget: remoteTarget),
        location == comment.location, let hunks = file.hunks
      else { return nil }
      let lines = hunks.flatMap(\.lines)
      let start = lines.filter {
        (side == .old ? $0.oldLineNumber : $0.newLineNumber) == comment.lineRange.startLine
      }
      let end = lines.filter {
        (side == .old ? $0.oldLineNumber : $0.newLineNumber) == comment.lineRange.endLine
      }
      guard start.count == 1, end.count == 1 else { return nil }
      let anchor = DiffSelectionAnchor(
        start: DiffLineAnchor(fileID: file.fileID, lineID: start[0].lineID, side: side, offset: 0),
        end: DiffLineAnchor(
          fileID: file.fileID, lineID: end[0].lineID, side: side, offset: end[0].content.utf16.count
        ))
      guard
        let selection = ComposerDiffSelection.resolveAnchor(
          anchor, in: document, repoRoot: repoRoot, repositoryID: repositoryID, remoteTarget: remoteTarget),
        selection.lineRange == comment.lineRange,
        selection.selectedTextDigest == provenance.selectedTextDigest
      else { return nil }
      return DiffCommentProjection(
        commentID: comment.id.rawValue, fileID: file.fileID, side: side,
        startLine: selection.lineRange.startLine, endLine: selection.lineRange.endLine,
        commentText: comment.commentText)
    }
    if let originalFile = candidates.first(where: { $0.fileID == provenance.anchor.start.fileID }) {
      return originalFile
    }
    return candidates.count == 1 ? candidates.first : nil
  }
}
