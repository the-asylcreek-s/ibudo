import Foundation
import IbudoCore
import Testing

struct DiffRendererBridgeContractSwiftPMTests {
  @Test
  func hunkMutationIntentsAreNotRendererAuthority() {
    for type in ["stageHunk", "unstageHunk"] {
      let data = Data(
        "{\"type\":\"\(type)\",\"fileID\":\"file-1\",\"hunkID\":\"hunk-1\"}".utf8
      )

      #expect(throws: (any Error).self) {
        try JSONDecoder().decode(DiffRendererIntent.self, from: data)
      }
    }
  }

  @Test
  func fileRailIntentsAreStrictOriginTaggedAndCurrent() throws {
    let actionID = try DiffOpaqueActionID("action-1")
    let selection = try DiffRendererIntent.selectFile(
      DiffFileSelectionIntent(path: RepositoryRelativePath("Sources/App.swift"), origin: .tree)
    )
    let filter = try DiffRendererIntent.changeFileRailFilter(
      DiffFileRailFilterState(filterText: "App", origin: .tree)
    )
    let action = DiffRendererIntent.invokeFileAction(DiffFileActionIntent(actionID: actionID))
    let fileDiff = try DiffRendererIntent.requestFileDiff(
      DiffFileDiffRequestIntent(path: RepositoryRelativePath("Sources/App.swift"))
    )

    for intent in [selection, filter, action, fileDiff] {
      #expect(try roundTrip(intent) == intent)
    }
  }

  @Test
  func everyIntentUsesStableDiscriminatedJSON() throws {
    let range = DiffSelectionAnchor(
      start: DiffLineAnchor(fileID: "file-1", lineID: "line-1", side: .old, offset: 0),
      end: DiffLineAnchor(fileID: "file-1", lineID: "line-2", side: .new, offset: 3)
    )
    let fixtures: [(DiffRendererIntent, String)] = [
      (
        .navigate(DiffNavigationIntent(target: .nextHunk)),
        "{\"target\":\"nextHunk\",\"type\":\"navigate\"}"
      ),
      (
        .copy(DiffCopyIntent(range: range)),
        "{\"range\":{\"end\":{\"fileID\":\"file-1\",\"lineID\":\"line-2\",\"offset\":3,\"side\":\"new\"},\"start\":{\"fileID\":\"file-1\",\"lineID\":\"line-1\",\"offset\":0,\"side\":\"old\"}},\"type\":\"copy\"}"
      ),
      (
        .discardHunk(DiffHunkIntent(fileID: "file-1", hunkID: "hunk-1")),
        "{\"fileID\":\"file-1\",\"hunkID\":\"hunk-1\",\"type\":\"discardHunk\"}"
      ),
      (
        .requestCommentChip(
          DiffCommentChipIntent(
            mutationID: "mutation-1", commentID: "comment-1", range: range, commentText: "note")),
        "{\"commentID\":\"comment-1\",\"commentText\":\"note\",\"mutationID\":\"mutation-1\",\"range\":{\"end\":{\"fileID\":\"file-1\",\"lineID\":\"line-2\",\"offset\":3,\"side\":\"new\"},\"start\":{\"fileID\":\"file-1\",\"lineID\":\"line-1\",\"offset\":0,\"side\":\"old\"}},\"type\":\"requestCommentChip\"}"
      ),
    ]

    for (intent, fixture) in fixtures {
      #expect(try sortedJSON(intent) == fixture)
      #expect(try roundTrip(intent) == intent)
    }
  }

}
