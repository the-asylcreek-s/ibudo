import Foundation
@testable import IbudoCore
import Testing

@Suite("ComposerDiffSelectionSwiftPMTests")
struct ComposerDiffSelectionSwiftPMTests {
  @Test func resolvesRenamedSidesAndPreservesBlankLines() throws {
    let old = try #require(
      ComposerDiffSelection.resolve(range(.old), in: document(), repoRoot: "/repo"))
    #expect(old.location.path == "/repo/Old.swift")
    #expect(old.lineRange.startLine == 7 && old.lineRange.endLine == 8)
    #expect(old.selectedText == "\nshared")
    #expect(old.displayLabel == "Old.swift:old:L7-L8")
    let new = try #require(
      ComposerDiffSelection.resolve(range(.new), in: document(), repoRoot: "/repo"))
    #expect(new.location.path == "/repo/New.swift")
    #expect(new.selectedText == "new\nshared")
    #expect(new.lineRange.startLine == 10 && new.lineRange.endLine == 11)
  }

  @Test func deletedAndAddedFilesOnlyAllowExistingSides() {
    #expect(
      ComposerDiffSelection.resolve(range(.old), in: document(status: .deleted), repoRoot: "/repo")
        != nil)
    #expect(
      ComposerDiffSelection.resolve(range(.new), in: document(status: .deleted), repoRoot: "/repo")
        == nil)
    #expect(
      ComposerDiffSelection.resolve(range(.old), in: document(status: .added), repoRoot: "/repo")
        == nil)
    #expect(
      ComposerDiffSelection.resolve(range(.new), in: document(status: .added), repoRoot: "/repo")
        != nil)
  }

  @Test func rejectsMixedInvalidUnavailableAndGappedRanges() {
    let old = range(.old)
    let new = range(.new)
    let invalid: [DiffSelectionAnchor] = [
      DiffSelectionAnchor(start: old.start, end: new.end),
      DiffSelectionAnchor(
        start: old.start,
        end: DiffLineAnchor(fileID: "another", lineID: "shared", side: .old, offset: 6)),
      DiffSelectionAnchor(start: old.end, end: old.start),
      DiffSelectionAnchor(
        start: DiffLineAnchor(fileID: "file", lineID: "added", side: .old, offset: 0), end: old.end),
      DiffSelectionAnchor(
        start: old.start,
        end: DiffLineAnchor(fileID: "file", lineID: "shared", side: .old, offset: 99)),
    ]
    for selection in invalid {
      #expect(ComposerDiffSelection.resolve(selection, in: document(), repoRoot: "/repo") == nil)
    }
    #expect(ComposerDiffSelection.resolve(old, in: document(gap: true), repoRoot: "/repo") == nil)
    #expect(
      ComposerDiffSelection.resolve(old, in: document(enabled: false), repoRoot: "/repo") == nil)
    #expect(
      ComposerDiffSelection.resolve(old, in: document(binary: true), repoRoot: "/repo") == nil)
    #expect(
      ComposerDiffSelection.resolve(old, in: document(loadState: .unloaded), repoRoot: "/repo")
        == nil)
    #expect(
      ComposerDiffSelection.resolve(old, in: document(path: "../escape"), repoRoot: "/repo") == nil)
  }

  @Test func diffCommentLabelsAndEditsKeepProvenanceAndBoundedSnapshot() throws {
    let selection = try #require(
      ComposerDiffSelection.resolve(range(.old), in: document(), repoRoot: "/repo"))
    let comment = try ComposerSourceComment(
      id: ComposerSourceCommentID("diff"), location: selection.location,
      lineRange: selection.lineRange, selectedText: String(repeating: "🙂", count: 20_000),
      commentText: " explain\nthis ", diffSide: selection.side)
    #expect(comment.location == .ownerFile(try LocalFileLocation(path: "/repo/Old.swift", rootPath: "/repo")))
    #expect(comment.displayLabel == "Old.swift:old:L7-L8")
    #expect(comment.selectedText.utf8.count == 65_536 && comment.selectedTextWasTruncated)
    let edited = try comment.updatingCommentText("updated")
    #expect(edited.diffSide == .old && edited.selectedText == comment.selectedText)
    #expect(
      ComposerDraft(sourceComments: [comment]).renderableText
        == "Comments:\n- /repo/Old.swift:old:L7-L8\n  explain\n  this")
  }

  @Test func bridgeEncodesCommentMutationAndRejectsUnknownNestedFields() throws {
    let intent = DiffRendererIntent.requestCommentChip(
      DiffCommentChipIntent(
        mutationID: "mutation", commentID: "comment", range: range(.old), commentText: "note"))
    let data = try JSONEncoder().encode(intent)
    #expect(try JSONDecoder().decode(DiffRendererIntent.self, from: data) == intent)
    let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(Set(object.keys) == ["type", "mutationID", "commentID", "range", "commentText"])
    var invalid = object
    invalid["body"] = "injected"
    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(
        DiffRendererIntent.self, from: JSONSerialization.data(withJSONObject: invalid))
    }
    var anchor = try #require(object["range"] as? [String: Any])
    var start = try #require(anchor["start"] as? [String: Any])
    start["path"] = "/injected"
    anchor["start"] = start
    invalid = object
    invalid["range"] = anchor
    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(
        DiffRendererIntent.self, from: JSONSerialization.data(withJSONObject: invalid))
    }
  }

  @Test func inlineProjectionRequiresSameSourceAndCapturedText() throws {
    let original = document()
    let anchor = range(.old)
    let selection = try #require(
      ComposerDiffSelection.resolve(anchor, in: original, repoRoot: "/repo"))
    let comment = try ComposerSourceComment(
      id: ComposerSourceCommentID("saved"), location: selection.location,
      lineRange: selection.lineRange, selectedText: selection.selectedText, commentText: "note",
      diffSide: .old,
      diffProvenance: ComposerDiffProvenance(
        sourceKey: original.sourceKey, anchor: anchor,
        selectedTextDigest: selection.selectedTextDigest))
    #expect(
      ComposerDiffCommentProjection.project(comment, in: original, repoRoot: "/repo")?.startLine
        == 7)
    #expect(
      ComposerDiffCommentProjection.project(
        comment, in: document(sourceKey: "staged"), repoRoot: "/repo") == nil)
    #expect(
      ComposerDiffCommentProjection.project(
        comment, in: document(content: "edited"), repoRoot: "/repo") == nil)
    #expect(
      ComposerDiffCommentProjection.project(
        comment, in: document(path: "Elsewhere.swift"), repoRoot: "/repo") == nil)
    #expect(
      ComposerDiffCommentProjection.project(comment, in: document(lane: .staged), repoRoot: "/repo")
        == nil)
    #expect(
      ComposerDiffCommentProjection.project(
        comment, in: document(enabled: false), repoRoot: "/repo")?.commentID == "saved")
    let hints = try #require(
      ComposerDiffCommentProjection.restoreHints(for: comment, in: original, repoRoot: "/repo"))
    #expect(hints.selection == anchor)
    #expect(
      ComposerDiffCommentProjection.restoreHints(
        for: comment, in: document(content: "edited"), repoRoot: "/repo") == nil)
    #expect(try comment.updatingCommentText("updated").diffProvenance == comment.diffProvenance)
  }

  @Test(arguments: ["git-changes:working_tree", "git-changes:staged", "git-changes:uncommitted"])
  func legacyScopeProvenanceDecodesAsUncommittedKeepingLane(legacyKey: String) throws {
    let provenance = ComposerDiffProvenance(
      sourceKey: legacyKey, anchor: range(.old), selectedTextDigest: "digest", lane: .staged)
    var object = try #require(
      try JSONSerialization.jsonObject(with: JSONEncoder().encode(provenance)) as? [String: Any])
    object.removeValue(forKey: "contextLines")

    let decoded = try JSONDecoder().decode(
      ComposerDiffProvenance.self, from: JSONSerialization.data(withJSONObject: object))

    #expect(decoded.sourceKey == CapturedDiffSource.uncommittedDocumentSourceKey)
    #expect(decoded.lane == .staged)
    #expect(decoded.anchor == provenance.anchor)
    #expect(decoded.contextLines == 3)
  }

  @Test func diffContextEncodesUnderItsNameAndDecodesFromThePreRenameKey() throws {
    let context = ChangesPaneContext(repoRoot: "/repo", repositoryID: GitRepositoryID(root: "/repo"),
      sourceWorkspaceID: "workspace", sourceWorkspaceTabID: "tab", sourcePaneContentID: "pane")
    let provenance = ComposerDiffProvenance(
      sourceKey: "local", anchor: range(.old), selectedTextDigest: "digest", changesContext: context)
    var object = try #require(
      try JSONSerialization.jsonObject(with: JSONEncoder().encode(provenance)) as? [String: Any])
    #expect(object["changesContext"] == nil)
    object["changesContext"] = object.removeValue(forKey: "diffContext")
    #expect(object["changesContext"] != nil)

    let decoded = try JSONDecoder().decode(
      ComposerDiffProvenance.self, from: JSONSerialization.data(withJSONObject: object))

    #expect(decoded == provenance)
  }

  @Test func remoteProjectionKeepsAuthorityAndHistoricalPaths() throws {
    let launch = SSHPaneLaunchIdentity.testProfile(address: "remote")
    let repository = GitRepositoryID(root: "/repo", endpoint: .ssh(launch))
    let target = TerminalContextTarget(locality: .remote, paneContentID: "ssh-a",
      cwdSource: .sshRemote, path: "/", remoteConnectionGeneration: .init(),
      remoteCapabilitySessionID: "session", remoteSession: nil, remoteTool: nil,
      registrationGeneration: nil, localToolInstanceID: nil)
    let selection = try #require(ComposerDiffSelection.resolve(range(.old), in: document(),
      repoRoot: repository.root, repositoryID: repository, remoteTarget: target))
    #expect(selection.location.local == nil)
    #expect(selection.location.path == "/repo/Old.swift")
    let comment = try ComposerSourceComment(id: .init("remote"), location: selection.location,
      lineRange: selection.lineRange, selectedText: selection.selectedText, commentText: "Review",
      diffSide: .old, diffProvenance: ComposerDiffProvenance(sourceKey: "local",
        anchor: range(.old), selectedTextDigest: selection.selectedTextDigest,
        changesContext: ChangesPaneContext(repoRoot: "/repo", repositoryID: repository,
          sourceWorkspaceID: "workspace", sourceWorkspaceTabID: "tab", sourcePaneContentID: "ssh-a",
          selectedFile: "New.swift")), remoteTarget: target)
    #expect(ComposerDiffCommentProjection.project(comment, in: document(), repoRoot: "/repo",
      repositoryID: repository, remoteTarget: target) != nil)
    #expect(ComposerDiffCommentProjection.project(comment, in: document(enabled: false), repoRoot: "/repo",
      repositoryID: repository, remoteTarget: target) != nil)
    #expect(ComposerDiffCommentProjection.project(comment, in: document(content: "edited"), repoRoot: "/repo",
      repositoryID: repository, remoteTarget: target) == nil)
    #expect(ComposerDiffCommentProjection.project(comment, in: document(), repoRoot: "/repo") == nil)
    let otherHost = GitRepositoryID(root: "/repo", endpoint: .ssh(.testProfile(address: "other")))
    #expect(ComposerDiffCommentProjection.project(comment, in: document(), repoRoot: "/repo",
      repositoryID: otherHost, remoteTarget: target) == nil)
    let reconnected = TerminalContextTarget(locality: .remote, paneContentID: "ssh-a",
      cwdSource: .sshRemote, path: "/", remoteConnectionGeneration: .init(),
      remoteCapabilitySessionID: "new-helper", remoteSession: nil, remoteTool: nil,
      registrationGeneration: nil, localToolInstanceID: nil)
    #expect(ComposerDiffCommentProjection.project(comment, in: document(), repoRoot: "/repo",
      repositoryID: repository, remoteTarget: reconnected) == nil)
    #expect(ComposerDiffSelection.resolve(range(.old), in: document(), repoRoot: "/repo",
      repositoryID: repository) == nil)
  }

  private func range(_ side: DiffLineSide) -> DiffSelectionAnchor {
    DiffSelectionAnchor(
      start: DiffLineAnchor(
        fileID: "file", lineID: side == .old ? "deleted" : "added", side: side, offset: 0),
      end: DiffLineAnchor(fileID: "file", lineID: "shared", side: side, offset: 6))
  }

  private func document(
    status: DiffFileStatus = .renamed, gap: Bool = false, enabled: Bool = true,
    binary: Bool = false, loadState: DiffFileLoadState? = nil, path: String = "Old.swift",
    sourceKey: String = "local", content: String = "shared", lane: DiffLaneIdentity? = nil
  ) -> DiffDocument {
    let lines = [
      DiffLine(
        lineID: "deleted", kind: .deletion, oldLineNumber: 7, newLineNumber: nil, content: ""),
      DiffLine(
        lineID: "added", kind: .addition, oldLineNumber: nil, newLineNumber: 10, content: "new"),
      DiffLine(
        lineID: "shared", kind: .context, oldLineNumber: gap ? 20 : 8, newLineNumber: 11,
        content: content),
    ]
    let file = DiffFile(
      fileID: "file", displayPath: "New.swift", oldDisplayPath: path, status: status,
      stats: DiffStats(additions: 1, deletions: 1), language: "swift", isBinary: binary,
      isGenerated: false, sizeClass: .renderable, sizeReasons: [],
      hunks: [
        DiffHunk(
          hunkID: "hunk", header: "", oldRange: DiffRange(start: 7, count: 2),
          newRange: DiffRange(start: 10, count: 2), lines: lines)
      ], fallback: nil, lane: lane, loadState: loadState)
    return DiffDocument(
      documentID: "document", sourceKey: sourceKey, generation: 1, files: [file],
      summary: DiffDocumentSummary(filesChanged: 1, additions: 1, deletions: 1),
      renderPolicy: DiffRenderPolicy(boundedFallbackBytes: 1024),
      capabilities: DiffRendererCapabilities(commentChip: enabled))
  }
}
