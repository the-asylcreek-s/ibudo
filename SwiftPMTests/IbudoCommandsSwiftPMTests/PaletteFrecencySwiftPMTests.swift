import Foundation
import IbudoCommands
import IbudoCore
import Testing

struct PaletteFrecencySwiftPMTests {
  @Test(arguments: [
    RootSearchResultKind.action, .snippet, .file, .ssh, .pane, .gitBranch, .recentLocation,
    .diagnostic,
  ])
  func dynamicItemsRankByTheirOwnHistory(kind: RootSearchResultKind) {
    let alpha = row("alpha", kind: kind, title: "Open Alpha")
    let zulu = row("zulu", kind: kind, title: "Open Zulu")
    let usage = [alpha.usageID: 110, zulu.usageID: 180]
    for query in ["open", ""] {
      let result = RootSearchEngine().search(
        RootSearchQuery(query), rows: [alpha, zulu], usage: usage, context: .empty, limit: 1)
      #expect(result.sections.first?.rows.first?.id == zulu.id)
      #expect(result.sections.first?.rows.first?.usageID == zulu.usageID)
    }
  }

  @Test func strongerTextMatchWinsOverAnyFrecency() {
    let exact = row("exact", kind: .snippet, title: "Open")
    let prefix = row("prefix", kind: .snippet, title: "Open Zulu")
    let result = RootSearchEngine().search(
      "open", rows: [prefix, exact], usage: [prefix.usageID: 10_000], context: .empty, limit: 2)
    #expect(result.sections.flatMap(\.rows).map(\.id) == [exact.id, prefix.id])
  }

  @Test func existingCommandHistoryUsesItsOriginalKey() {
    let alpha = RootSearchRowFixture.action(actionID: "test.alpha", title: "Open Alpha")
    let zulu = RootSearchRowFixture.action(actionID: "test.zulu", title: "Open Zulu")
    #expect(zulu.usageID == "test.zulu")
    let result = RootSearchEngine().search(
      "open", rows: [alpha, zulu], usage: ["test.alpha": 110, "test.zulu": 120], context: .empty,
      limit: 2)
    #expect(result.sections.first?.rows.first?.id == zulu.id)
  }

  @Test func branchUsageIsScopedAndSurvivesMaterialization() throws {
    let branch = GitBranchEntry(
      fullRefName: "refs/heads/topic", displayName: "topic", kind: .local,
      objectID: try GitObjectID(String(repeating: "a", count: 40)))
    let first = try GitBranchSearchSnapshot(
      repositoryID: GitRepositoryID(root: "/one"),
      branches: [branch], status: GitBranchSnapshot(currentName: "main"))
    let second = try GitBranchSearchSnapshot(
      repositoryID: GitRepositoryID(root: "/two"),
      branches: [branch], status: GitBranchSnapshot(currentName: "main"))
    let candidate = try #require(first.candidates.first)
    #expect(candidate.usageID != second.candidates.first?.usageID)
    let materialized = first.materialize(
      candidate,
      context: ActionContextSnapshot(repo: RepoActionContext(root: "/one", contextGeneration: 1)),
      availability: { _, _ in .available })
    #expect(candidate.usageID == materialized?.usageID)
  }

  @Test func itemKeyComponentsCannotCollideAtSeparators() {
    #expect(RootSearchRow.itemUsageID("a:b", "c") != RootSearchRow.itemUsageID("a", "b:c"))
  }

  private func row(_ id: String, kind: RootSearchResultKind, title: String) -> RootSearchRow {
    RootSearchRow(
      id: id, kind: kind, title: title, subtitle: nil, category: "Test", typeLabel: "Test",
      actionID: nil, shortcutLabel: nil,
      primaryAction: RootSearchAction(title: "Open", actionID: "test.open", enabled: true),
      secondaryActions: [])
  }
}
