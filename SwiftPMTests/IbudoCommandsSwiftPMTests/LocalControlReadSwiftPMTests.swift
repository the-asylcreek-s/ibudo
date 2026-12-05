import Foundation
import IbudoCommands
import IbudoCore
import Testing

struct LocalControlReadSwiftPMTests {
  @Test
  func readsRequireAnExplicitTargetAndValidateBounds() throws {
    let address = #"{"workspace_tab":"tab:active"}"#
    #expect(try decode(#"{"kind":"git.status"}"#, address: address).readPayload == .gitStatus)
    #expect(throws: LocalControlRequestError.self) { try decode(#"{"kind":"git.status"}"#) }
    for target in ["null", address] {
      #expect(throws: LocalControlRequestError.self) {
        try decode(#"{"kind":"git.status","payload":{"path":"/repo/subdir"}}"#, address: target)
      }
    }
    #expect(throws: LocalControlRequestError.self) {
      try decode(
        #"{"kind":"git.status"}"#, address: #"{"workspace_tab":"tab:active","pane":"pane:focused"}"#
      )
    }
    #expect(
      try decode(#"{"kind":"search.query","payload":{"query":"readme"}}"#, address: address)
        .readPayload == .searchQuery(query: "readme", limit: 20, scope: nil))
    #expect(
      try decode(
        #"{"kind":"search.query","payload":{"query":"readme","scope":"files"}}"#, address: address
      ).readPayload == .searchQuery(query: "readme", limit: 20, scope: "files"))
    for scope in [#""branches""#, "5", "null"] {
      #expect(throws: LocalControlRequestError.self) {
        try decode(
          #"{"kind":"search.query","payload":{"query":"readme","scope":\#(scope)}}"#,
          address: address)
      }
    }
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
  func rankedSearchResultsExposeAnActionRunIntentAndEmptyMatches() throws {
    let registry = try registry(for: "workspace_tab.create")
    let action = RootSearchAction(
      title: "New Tab", actionID: "workspace_tab.create", enabled: true)
    let row = RootSearchRow(
      id: "readme", kind: .file, title: "README.md", subtitle: nil, category: "Files",
      typeLabel: "File", actionID: action.actionID, primaryAction: action,
      secondaryActions: [])
    let engine = RootSearchEngine()
    let ranked = engine.search("readme", rows: [row], usage: [:], context: .empty, limit: 1)
    let address: [String: LocalControlJSONValue] = ["workspace_tab": .string("tab:example")]
    let result = LocalControlReadProjection.searchResults(
      ranked.sections.flatMap(\.rows), registry: registry
    ) { _ in address }
    guard case .array(let rows) = result["results"], case .object(let first) = rows.first else {
      Issue.record("Expected one file result")
      return
    }
    #expect(
      first["request"]
        == .object([
          "address": .object(address),
          "kind": .string("action.run"),
          "action_id": .string("workspace_tab.create"),
          "payload": .object([:]),
        ]))
    let empty = engine.search("zzzz", rows: [row], usage: [:], context: .empty, limit: 1)
    #expect(
      LocalControlReadProjection.searchResults(empty.sections.flatMap(\.rows), registry: registry) {
        _ in nil
      }
        == [
          "results": .array([])
        ])
  }

  @Test
  func snippetMatchIsVisibleWithoutAnUnallowlistedRequest() throws {
    let snippet = try Snippet(
      id: "demo", title: "Deploy checklist", body: "Example",
      createdAt: Date(timeIntervalSince1970: 1), updatedAt: Date(timeIntervalSince1970: 1))
    let rows = SnippetRootSearchSource(snippets: [snippet]).rows(context: .empty)
    let ranked = RootSearchEngine().search(
      "deploy", rows: rows, usage: [:], context: .empty, limit: 1)
    let matches = ranked.sections.flatMap(\.rows)
    #expect(matches.first?.primaryAction.actionID == "snippet.paste")
    let data = LocalControlReadProjection.searchResults(
      matches, registry: try registry(for: "snippet.paste")
    ) { _ in ["workspace_tab": .string("tab:example")] }
    #expect(
      data["results"]
        == .array([
          .object([
            "id": .string("snippet:demo"), "type": .string("Snippet"),
            "title": .string("Deploy checklist"), "subtitle": .string("Example"),
            "replayable": .bool(false),
          ])
        ]))
  }

  @Test
  func confirmedActionRemainsVisibleWithoutAReplayRequest() throws {
    let id: ActionID = "workspace.delete"
    let registry = try registry(for: id)
    #expect(LocalControlActionAllowlist.allows(actionID: id, registry: registry))
    let row = RootSearchRow(
      id: "action:workspace.delete", kind: .action, title: "Delete Workspace", subtitle: nil,
      category: "Workspace", typeLabel: "Command", actionID: id,
      primaryAction: RootSearchAction(title: "Delete Workspace", actionID: id, enabled: true),
      secondaryActions: [])
    let data = LocalControlReadProjection.searchResults([row], registry: registry) { _ in
      ["workspace_tab": .string("tab:example")]
    }
    #expect(
      data["results"]
        == .array([
          .object([
            "id": .string("action:workspace.delete"), "type": .string("Command"),
            "title": .string("Delete Workspace"), "subtitle": .null, "replayable": .bool(false),
          ])
        ]))
  }

  @Test
  func detachedHeadClearsTrackingFields() {
    let result = LocalControlReadProjection.gitStatus(
      repositoryID: GitRepositoryID(root: "/repo"),
      branch: GitBranchSnapshot(
        upstreamName: "old", aheadCount: 2, behindCount: 3, isDetached: true),
      workingTree: GitWorkingTreeSnapshot())
    #expect(result["detached"] == .bool(true))
    #expect(result["upstream"] == .null)
    #expect(result["ahead"] == .number(0))
    #expect(result["behind"] == .number(0))
  }

  private func registry(for id: ActionID) throws -> ActionRegistry {
    try ActionRegistry(descriptors: [
      ActionDescriptor(
        id: id, title: "Test action", category: .system, context: .workspace,
        payloadSchema: .empty, sideEffects: [], requiresConfirmation: false, recordsActivity: false,
        availability: { _, _ in .available },
        handler: { request, _, _ in .succeeded(ActionDispatchReceipt(actionID: request.id)) })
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
