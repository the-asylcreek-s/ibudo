import Foundation
import IbudoCommands
import IbudoCore
import Testing

struct SnippetRootSearchSourceSwiftPMTests {
  @Test
  func pasteFollowsAvailabilityAndCarriesItsReason() throws {
    let reason = "Snippet paste requires a terminal-like target pane."
    let refused = try #require(
      SnippetRootSearchSource(
        snippets: [try Self.snippet()],
        availability: { request, _ in
          request.id == "snippet.paste"
            ? .unavailable(ActionUnavailable(reason: reason, diagnosticCode: "missing_terminal_like_target"))
            : .available
        }
      ).rows(context: .empty).first)
    #expect(refused.primaryAction.actionID == "snippet.paste")
    #expect(!refused.primaryAction.enabled)
    #expect(refused.primaryAction.unavailableReason == reason)
    #expect(refused.secondaryActions.first { $0.actionID == "snippet.copy" }?.enabled == true)

    let allowed = try #require(
      SnippetRootSearchSource(snippets: [try Self.snippet()]).rows(context: .empty).first)
    #expect(allowed.primaryAction.enabled)
    #expect(allowed.primaryAction.unavailableReason == nil)
  }

  @Test
  func editRefusalDisablesEditAndCarriesItsReason() throws {
    let refusal = ActionUnavailable(reason: "Update the server.", diagnosticCode: "x")
    let row = try #require(
      SnippetRootSearchSource(snippets: [try Self.snippet()], editRefusal: refusal)
        .rows(context: .empty).first)
    let edit = try #require(row.secondaryActions.first { $0.actionID == "snippet.edit" })
    #expect(!edit.enabled)
    #expect(edit.unavailableReason == "Update the server.")
  }

  @Test
  func snippetsBecomeRowsWithPasteCopyAndEditActions() throws {
    let source = SnippetRootSearchSource(snippets: [try Self.snippet()])

    let row = try #require(source.rows(context: .empty).first)

    expectEqual(row.id, "snippet:snippet-1")
    expectEqual(row.kind, .snippet)
    expectEqual(row.typeLabel, "Snippet")
    expectEqual(row.category, "Snippets")
    expectEqual(row.title, "Deploy checklist")
    expectEqual(row.actionID, nil)
    expectEqual(row.context, .workspace)
    expectEqual(row.primaryAction.title, "Paste")
    expectEqual(row.primaryAction.actionID, "snippet.paste")
    expectEqual(row.primaryAction.payload, ["snippet_id": .string("snippet-1")])
    expectEqual(
      row.secondaryActions,
      [
        RootSearchAction(
          title: "Copy",
          actionID: "snippet.copy",
          payload: ["snippet_id": .string("snippet-1")],
          enabled: true
        ),
        RootSearchAction(
          title: "Edit",
          actionID: "snippet.edit",
          payload: ["snippet_id": .string("snippet-1")],
          enabled: true
        ),
      ])
    expectFalse(row.secondaryActions.contains { $0.title == "Delete" })
  }

  @Test
  func snippetRowsUseSnippetsPanelContextWhenPanelIsActive() throws {
    let rows = SnippetRootSearchSource(snippets: [try Self.snippet()])
      .rows(
        context: RootSearchContext(
          capturedActionContext: ActionContextSnapshot(activePanelMode: .snippets),
          activeContexts: [.snippetsPanel, .workspace],
          paletteOpen: false
        ))

    expectEqual(rows.first?.context, .snippetsPanel)
  }

  @Test
  func snippetPreviewIsSingleLineAndBounded() throws {
    let source = SnippetRootSearchSource(snippets: [
      try Self.snippet(
        body:
          "first line with enough content to need truncation and hide the later secret token\nsecond line secret-body-token"
      )
    ])

    let subtitle = try #require(source.rows(context: .empty).first?.subtitle)

    expectFalse(subtitle.contains("\n"))
    expectLessThanOrEqual(subtitle.count, 80)
    expectFalse(subtitle.contains("secret-body-token"))
  }

  @Test
  func snippetRowsSearchTitleVisiblePreviewAndFullBodyBeyondPreview() throws {
    let rows = SnippetRootSearchSource(snippets: [
      try Self.snippet(title: "Deploy checklist", body: "visible preview text\nhidden tail token")
    ]).rows(context: .empty)
    let engine = RootSearchEngine()

    expectEqual(
      Self.ids(engine.search("deploy", rows: rows, usage: [:], context: .empty, limit: 10)),
      ["snippet:snippet-1"]
    )
    expectEqual(
      Self.ids(engine.search("visible", rows: rows, usage: [:], context: .empty, limit: 10)),
      ["snippet:snippet-1"]
    )
    expectEqual(
      Self.ids(engine.search("hidden tail", rows: rows, usage: [:], context: .empty, limit: 10)),
      ["snippet:snippet-1"]
    )
  }

  @Test
  func hiddenActionIDsDoNotMatchEverySnippetRow() throws {
    let rows = SnippetRootSearchSource(snippets: [
      try Self.snippet(id: "snippet-1", title: "Alpha", body: "one"),
      try Self.snippet(id: "snippet-2", title: "Beta", body: "two"),
    ]).rows(context: .empty)
    let engine = RootSearchEngine()

    for query in ["paste", "copy", "edit"] {
      expectTrue(
        Self.ids(
          engine.search(RootSearchQuery(query), rows: rows, usage: [:], context: .empty, limit: 10)
        )
        .isEmpty,
        "query \(query) should not match snippet rows through hidden action IDs"
      )
    }
    // "snippet" matches every row through the group label, not through hidden action IDs.
    expectEqual(
      Self.ids(
        engine.search(
          RootSearchQuery("snippet"), rows: rows, usage: [:], context: .empty, limit: 10)
      ).count,
      2)
  }

  private static func ids(_ result: RootSearchResult) -> [String] {
    result.sections.flatMap(\.rows).map(\.id)
  }

  private static func snippet(
    id: SnippetID = "snippet-1",
    title: String = "Deploy checklist",
    body: String = "echo deploy"
  ) throws -> Snippet {
    try Snippet(
      id: id,
      title: title,
      body: body,
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 2)
    )
  }
}
