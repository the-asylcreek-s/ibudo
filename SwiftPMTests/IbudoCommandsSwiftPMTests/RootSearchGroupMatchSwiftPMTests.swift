import IbudoCommands
import IbudoCore
import Testing

struct RootSearchGroupMatchSwiftPMTests {
  @Test
  func groupWordMatchesExactlyOrByPrefix() {
    let comment = Self.row(title: "Fix the bug", typeLabel: "Comment", category: "Composer")
    let ssh = Self.row(title: "prod box", typeLabel: "SSH", category: "SSH")

    expectEqual(
      RootSearchFuzzy.match(query: "comment", row: comment),
      RootSearchMatch(score: 600, ranges: []))
    expectEqual(
      RootSearchFuzzy.match(query: "comm", row: comment),
      RootSearchMatch(score: 600, ranges: []))
    expectEqual(RootSearchFuzzy.score(query: "ssh", row: ssh), 600)
    expectEqual(RootSearchFuzzy.score(query: "composer", row: comment), 600)
  }

  @Test
  func multiWordGroupLabelMatchesByWordAndFullLabelPrefix() {
    let row = Self.row(title: "readme", typeLabel: "File Preview", category: "Preview Pane")

    expectEqual(RootSearchFuzzy.score(query: "preview", row: row), 600)
    expectEqual(RootSearchFuzzy.score(query: "file prev", row: row), 600)
    expectEqual(RootSearchFuzzy.score(query: "file xx", row: row), nil)
    // A one-character word is dropped, so "file x" matches as "file" does.
    expectEqual(RootSearchFuzzy.score(query: "file x", row: row), 600)
  }

  @Test
  func genericCommandAndNavigationLabelsAreExcluded() {
    let row = Self.row(title: "Open Settings", typeLabel: "Command", category: "Navigation")

    for query in ["com", "command", "nav", "navigation"] {
      expectEqual(RootSearchFuzzy.score(query: query, row: row), nil, query)
    }
  }

  @Test
  func shortQueriesDoNotMatchGroups() {
    let comment = Self.row(title: "Fix the bug", typeLabel: "Comment", category: "Composer")

    expectEqual(RootSearchFuzzy.score(query: "co", row: comment), nil)
    expectEqual(RootSearchFuzzy.score(query: "com", row: comment), 600)
  }

  @Test
  func fileRowsHaveNoGroupMatch() {
    let file = Self.row(kind: .file, title: "Event.swift", typeLabel: "File", category: "Files")

    for query in ["fil", "file", "files"] {
      expectEqual(RootSearchFuzzy.score(query: query, row: file), nil, query)
    }
  }

  @Test
  func groupMatchRanksBelowTitleAndHaystackMatches() {
    let groupOnly = Self.row(title: "Fix the bug", typeLabel: "Comment", category: "Composer")
    let textMatch = Self.row(
      title: "Fix the bug", typeLabel: "Comment", category: "Composer",
      searchableText: "this comment is about a bug")
    let titleMatch = Self.row(title: "Comment Out Line", typeLabel: "Other", category: "Other")

    expectEqual(RootSearchFuzzy.score(query: "comment", row: groupOnly), 600)
    expectEqual(RootSearchFuzzy.score(query: "comment", row: textMatch), 700)
    expectEqual(RootSearchFuzzy.score(query: "comment", row: titleMatch), 900)
  }

  @Test
  func engineListsEveryGroupRowWithTextMatchesFirst() {
    var rows = (0..<5).map {
      Self.row(
        id: "plain:\($0)", title: "Note \($0)", typeLabel: "Comment", category: "Composer")
    }
    rows.append(
      Self.row(
        id: "text", title: "Zebra", typeLabel: "Comment", category: "Composer",
        searchableText: "a comment about zebras"))

    let result = RootSearchEngine().search(
      RootSearchQuery("comment"), rows: rows, usage: [:], context: .empty, limit: 50)
    let ids = result.sections.flatMap(\.rows).map(\.id)

    expectEqual(ids.count, 6)
    expectEqual(ids.first, "text")
  }

  @Test
  func scoredRowKeepsGroupMatching() {
    let row = Self.row(title: "Fix the bug", typeLabel: "Comment", category: "Composer")
      .scored(0, matchedRanges: [])

    expectEqual(RootSearchFuzzy.score(query: "comm", row: row), 600)
  }

  private static func row(
    id: String = "row",
    kind: RootSearchResultKind = .action,
    title: String,
    typeLabel: String,
    category: String,
    searchableText: String? = nil
  ) -> RootSearchRow {
    RootSearchRow(
      id: id,
      kind: kind,
      title: title,
      subtitle: nil,
      category: category,
      typeLabel: typeLabel,
      actionID: nil,
      primaryAction: RootSearchAction(title: "Open", actionID: nil, enabled: true),
      secondaryActions: [],
      searchableText: searchableText
    )
  }
}
