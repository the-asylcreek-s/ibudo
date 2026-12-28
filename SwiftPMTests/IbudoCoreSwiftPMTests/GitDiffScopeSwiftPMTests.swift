import Foundation
import IbudoCore
import Testing

@Suite("GitDiffScopeSwiftPMTests")
struct GitDiffScopeSwiftPMTests {
  private let now = Date(timeIntervalSince1970: 1_000_000_000)

  @Test
  func commitRowCarriesSubjectAndRelativeTime() throws {
    let entry = try entry("a1b2c3d4e5f60718293a4b5c6d7e8f9012345678", hoursAgo: 3)
    let commits = GitDiffScopeCommits(history: [entry], phase: .loaded, now: now)

    let row = try #require(commits.commits.first)
    #expect(row.subject == "Subject")
    #expect(row.relativeTime == "3h ago")
    #expect(commits.statusTitle == nil)
  }

  @Test
  func longSubjectsAreShortenedWithAnEllipsis() throws {
    let long = String(repeating: "word ", count: 20)
    let row = try #require(GitDiffScopeCommits(
      history: [try entry(String(repeating: "a", count: 40), hoursAgo: 1, subject: long)], phase: .loaded, now: now
    ).commits.first)
    #expect(row.subject.count <= GitDiffScopeCommit.subjectLimit)
    #expect(row.subject.hasSuffix("…"))
    #expect(!row.subject.dropLast().hasSuffix(" "))
    let exact = String(repeating: "x", count: GitDiffScopeCommit.subjectLimit)
    #expect(GitDiffScopeCommit(try entry(String(repeating: "b", count: 40), hoursAgo: 1, subject: exact), now: now)
      .subject == exact)
  }

  @Test
  func statusRowsFollowTheHistoryPhase() throws {
    func status(_ history: [GitHistoryEntry], _ phase: GitDiffScopeHistoryPhase, limit: Int = 50) -> String? {
      GitDiffScopeCommits(history: history, phase: phase, limit: limit, now: now).statusTitle
    }
    #expect(status([], .loading) == "Loading commits…")
    #expect(status([], .failed) == "Commits unavailable")
    #expect(status([], .loaded) == "No commits")
    let history = try (0..<2).map { try entry(String(repeating: "\($0)", count: 40), hoursAgo: 1) }
    #expect(status(history, .loaded, limit: 2) == "Showing latest 2 commits")
    #expect(status(history, .loaded, limit: 3) == nil)
    // Cached commits stay listed while reloading or after a failed refresh.
    #expect(status(history, .failed, limit: 3) == nil)
    #expect(status(history, .loading, limit: 3) == nil)
  }

  @Test
  func historyPhaseComesFromTheSliceRefreshState() {
    #expect(GitDiffScopeHistoryPhase(hasSuccessfulValue: false, isFailed: false) == .loading)
    #expect(GitDiffScopeHistoryPhase(hasSuccessfulValue: false, isFailed: true) == .failed)
    #expect(GitDiffScopeHistoryPhase(hasSuccessfulValue: true, isFailed: true) == .loaded)
  }

  @Test
  func readOnlyScopesHideMutationsAndCommitsHideRefresh() throws {
    let commit = CapturedDiffSource.commit(objectID: try GitObjectID(String(repeating: "c", count: 40)))
    #expect(CapturedDiffSource.uncommitted.scopeCapabilities
      == GitDiffScopeCapabilities(mutatesWorkingTree: true, canRefresh: true))
    #expect(commit.scopeCapabilities == GitDiffScopeCapabilities(mutatesWorkingTree: false, canRefresh: false))
    let stash = CapturedDiffSource.stash(ref: "stash@{0}", objectID: try GitObjectID(String(repeating: "d", count: 40)))
    #expect(stash.scopeCapabilities.mutatesWorkingTree == false)
  }

  @Test
  func buttonShowsTheScopeFileCountWhenKnown() throws {
    #expect(GitDiffScope.buttonTitle(for: .uncommitted, uncommittedCount: 4) == "Uncommitted (4)")
    #expect(GitDiffScope.buttonTitle(for: .uncommitted, uncommittedCount: nil) == "Uncommitted")
    let commit = CapturedDiffSource.commit(objectID: try GitObjectID(String(repeating: "f", count: 40)))
    #expect(GitDiffScope.buttonTitle(for: commit, uncommittedCount: 4) == "fffffff")
    #expect(GitDiffScope.buttonTitle(for: commit, uncommittedCount: 4, capturedFileCount: 3) == "fffffff (3)")
  }

  @Test
  func relativeTimeUsesCompactUnits() {
    let cases: [(TimeInterval, String)] = [
      (30, "just now"), (5 * 60, "5m ago"), (3 * 3_600, "3h ago"), (2 * 86_400, "2d ago"),
      (14 * 86_400, "2w ago"), (90 * 86_400, "3mo ago"), (800 * 86_400, "2y ago"), (-60, "just now"),
    ]
    for (age, expected) in cases {
      #expect(GitDiffScope.relativeTime(now.addingTimeInterval(-age), now: now) == expected)
    }
    #expect(GitDiffScope.age(now.addingTimeInterval(-30), now: now) == "now")
    #expect(GitDiffScope.age(now.addingTimeInterval(-3 * 3_600), now: now) == "3h")
  }

  @Test
  func historyBuildsRowsWhenAsked() throws {
    let history = GitDiffScopeHistory(
      entries: [try entry(String(repeating: "a", count: 40), hoursAgo: 1)], phase: .loaded)
    #expect(history.commits(now: now).commits.first?.relativeTime == "1h ago")
    #expect(history.commits(now: now.addingTimeInterval(2 * 3_600)).commits.first?.relativeTime == "3h ago")
    #expect(GitDiffScopeHistory.loading.commits() == .loading)
    #expect(GitDiffScopeHistory.unavailable.commits() == .unavailable)
  }

  private func entry(_ hash: String, hoursAgo: Double, subject: String = "Subject") throws -> GitHistoryEntry {
    GitHistoryEntry(
      objectID: try GitObjectID(hash), authorName: "A",
      authoredAt: now.addingTimeInterval(-hoursAgo * 3_600), subject: subject)
  }
}
