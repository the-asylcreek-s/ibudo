import Foundation
import IbudoCommands
import IbudoCore
import Testing

struct LocalControlReadSwiftPMTests {
  @Test
  func readsRequireAnExplicitTargetAndValidateBounds() throws {
    let address = #"{"workspace_tab":"tab:active"}"#
    #expect(
      try decode(#"{"kind":"git.status","payload":{"path":"/repo/subdir"}}"#).readPayload
        == .gitStatus(path: "/repo/subdir"))
    #expect(
      try decode(#"{"kind":"git.status"}"#, address: address).readPayload
        == .gitStatus(path: nil))
    #expect(throws: LocalControlRequestError.self) { try decode(#"{"kind":"git.status"}"#) }
    #expect(throws: LocalControlRequestError.self) {
      try decode(#"{"kind":"git.status","payload":{"path":"relative"}}"#)
    }
    #expect(
      try decode(#"{"kind":"search.query","payload":{"query":"readme"}}"#, address: address)
        .readPayload == .searchQuery(query: "readme", limit: 20))
    #expect(throws: LocalControlRequestError.self) {
      try decode(#"{"kind":"search.query","payload":{"query":"readme"}}"#)
    }
    for limit in ["0", "51", "1.5", "true"] {
      #expect(throws: LocalControlRequestError.self) {
        try decode(
          #"{"kind":"search.query","payload":{"query":"readme","limit":\#(limit)}}"#,
          address: address)
      }
    }
  }

  @Test
  func gitStatusUsesRepositoryRelativePathsAndBothChangeStates() {
    let result = LocalControlReadProjection.gitStatus(
      repositoryID: GitRepositoryID(root: "/repo"),
      branch: GitBranchSnapshot(currentName: "main", upstreamName: "origin/main", aheadCount: 2),
      workingTree: GitWorkingTreeSnapshot(changedFiles: [
        GitChangedFile(path: "tracked", stagedState: .added, unstagedState: .modified),
        GitChangedFile(path: "new", status: .untracked, unstagedState: .untracked),
      ]))
    #expect(result["repository_id"] == .string("/repo"))
    #expect(result["branch_full_ref_name"] == .string("refs/heads/main"))
    #expect(result["ahead"] == .number(2))
    #expect(
      result["staged"]
        == .array([.object(["path": .string("tracked"), "status": .string("added")])]))
    #expect(
      result["unstaged"]
        == .array([.object(["path": .string("tracked"), "status": .string("modified")])]))
    #expect(
      result["untracked"]
        == .array([.object(["path": .string("new"), "status": .string("untracked")])]))
    #expect(
      LocalControlReadProjection.gitUnavailable(reason: "not_a_repository") == [
        "available": .bool(false), "reason": .string("not_a_repository"),
      ])
  }

  @Test
  func rankedSearchResultsExposeAnActionRunIntentAndEmptyMatches() {
    let action = RootSearchAction(
      title: "Open Preview", actionID: "file_preview.open",
      payload: ["path": .string("/repo/README.md")], enabled: true)
    let row = RootSearchRow(
      id: "readme", kind: .file, title: "README.md", subtitle: nil, category: "Files",
      typeLabel: "File", actionID: action.actionID, shortcutLabel: nil, primaryAction: action,
      secondaryActions: [])
    let engine = RootSearchEngine()
    let ranked = engine.search("readme", rows: [row], usage: [:], context: .empty, limit: 1)
    let result = LocalControlReadProjection.searchResults(ranked.sections.flatMap(\.rows))
    guard case .array(let rows) = result["results"], case .object(let first) = rows.first else {
      Issue.record("Expected one file result")
      return
    }
    #expect(
      first["request"]
        == .object([
          "kind": .string("action.run"),
          "action_id": .string("file_preview.open"),
          "payload": .object(["path": .string("/repo/README.md")]),
        ]))
    let empty = engine.search("zzzz", rows: [row], usage: [:], context: .empty, limit: 1)
    #expect(
      LocalControlReadProjection.searchResults(empty.sections.flatMap(\.rows)) == [
        "results": .array([])
      ])
  }

  private func decode(_ intent: String, address: String = "null") throws -> LocalControlRequest {
    try JSONDecoder().decode(
      LocalControlRequest.self,
      from: Data(
        """
        {"protocol":"ibudo-control","schema_version":1,"request_id":"read",
         "source":{"kind":"helper","tool":"test"},"address":\(address),"intent":\(intent)}
        """.utf8))
  }
}
