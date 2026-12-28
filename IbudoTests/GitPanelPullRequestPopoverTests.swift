import IbudoCommands
import IbudoCore
import IbudoServices
import XCTest
import os

@testable import IbudoAppShell

@MainActor
final class GitPanelPullRequestPopoverTests: XCTestCase {
  private let now = Date(timeIntervalSince1970: 1_000_000)

  func testChecksListWhatNeedsAttentionAndCountTheRest() throws {
    func lines(_ checks: GitHubCheckSummary?) throws -> [GitPanelPullRequestLine] {
      GitPanelPullRequestPage(.checks, row: try row(checks: checks), answer: nil, now: now).lines
    }
    XCTAssertEqual(try lines(nil), [.message("Checks not loaded yet")])
    XCTAssertEqual(try lines(checks()), [.message("No checks")])
    XCTAssertEqual(try lines(checks(pass: 5)), [.rest("All 5 passed", isEverything: true)])
    XCTAssertEqual(try lines(checks(pass: 1)), [.rest("1 passed", isEverything: true)])
    XCTAssertEqual(
      try lines(checks(pass: 4, skipping: 1)),
      [.rest("4 passed, 1 skipped", isEverything: true)])
    XCTAssertEqual(try lines(checks(skipping: 2)), [.rest("2 skipped", isEverything: true)])

    let attention = [
      GitHubCheck(name: "App tests", outcome: .failed),
      GitHubCheck(name: "Lint", outcome: .cancelled),
      GitHubCheck(name: "Server tests", outcome: .running, startedAt: now.addingTimeInterval(-180)),
      GitHubCheck(name: "Deploy", outcome: .running),
    ]
    XCTAssertEqual(
      try lines(checks(pass: 3, fail: 1, pending: 2, cancelled: 1, attention: attention)),
      [
        .check(name: "App tests", outcome: .failed, note: nil, url: nil),
        .check(name: "Lint", outcome: .cancelled, note: "cancelled", url: nil),
        .check(name: "Server tests", outcome: .running, note: "running 3m", url: nil),
        .check(name: "Deploy", outcome: .running, note: "running", url: nil),
        .rest("3 others passed", isEverything: false),
      ])
    XCTAssertEqual(
      try lines(checks(fail: 1, attention: [attention[0]])),
      [.check(name: "App tests", outcome: .failed, note: nil, url: nil)])
  }

  func testAnswerAddsLinksAndTimesToTheRowsChecksByName() throws {
    func url(_ path: String) -> URL { URL(string: "https://ci.example.com/\(path)")! }
    let held = try checks(
      fail: 2, pending: 1,
      attention: [
        GitHubCheck(name: "build", outcome: .failed),
        GitHubCheck(name: "build", outcome: .failed),
        GitHubCheck(name: "test", outcome: .running),
      ])
    let answered = try checks(
      fail: 2, pending: 1, cancelled: 1,
      attention: [
        GitHubCheck(name: "new", outcome: .failed, url: url("new")),
        GitHubCheck(name: "build", outcome: .failed, url: url("1")),
        GitHubCheck(name: "build", outcome: .failed, url: url("2")),
        GitHubCheck(
          name: "test", outcome: .running, startedAt: now.addingTimeInterval(-7_200),
          url: url("test")),
      ])

    let page = GitPanelPullRequestPage(
      .checks, row: try row(checks: held), answer: try answer(checks: answered), now: now)

    XCTAssertEqual(
      page.lines,
      [
        .check(name: "build", outcome: .failed, note: nil, url: url("1")),
        .check(name: "build", outcome: .failed, note: nil, url: url("2")),
        // Only a failed check offers its link.
        .check(name: "test", outcome: .running, note: "running 2h", url: nil),
      ])
  }

  func testAnAnswerAboutTheCommitBeforeAPushIsNotTakenForTheNewOne() throws {
    let failed = GitHubCheck(name: "build", outcome: .failed)
    let old = try answer(
      checks: checks(
        fail: 1, head: String(repeating: "b", count: 40),
        attention: [
          GitHubCheck(
            name: "build", outcome: .failed, url: URL(string: "https://ci.example.com/old"))
        ]))
    func lines(_ checks: GitHubCheckSummary?) throws -> [GitPanelPullRequestLine] {
      GitPanelPullRequestPage(.checks, row: try row(checks: checks), answer: old, now: now).lines
    }
    XCTAssertEqual(
      try lines(checks(fail: 1, attention: [failed])),
      [.check(name: "build", outcome: .failed, note: nil, url: nil)])
    XCTAssertEqual(try lines(nil), [.message("Checks not loaded yet")])
  }

  func testReviewNamesEachVerdictAndWhoIsStillAsked() throws {
    func page(
      _ row: GitPanelPullRequestRow, _ answer: GitHubPullRequestStatusDetail?
    ) -> GitPanelPullRequestPage {
      GitPanelPullRequestPage(.review, row: row, answer: answer, now: now)
    }
    let open = try row(decision: .reviewRequired, base: "dev")
    XCTAssertEqual(
      page(open, nil).lines, [.message("No approvals yet", detail: "dev needs an approval")])
    XCTAssertNil(page(open, nil).footer)
    XCTAssertEqual(page(try row(), nil).lines, [.message("No approvals yet")])

    let draft = try row(draft: true)
    XCTAssertEqual(page(draft, nil).lines, [.message("Still a draft")])
    XCTAssertEqual(
      page(draft, try answer()).lines,
      [.message("Still a draft", detail: "No review asked for yet")])
    XCTAssertEqual(
      page(draft, try answer(requested: [.team("core")])).lines,
      [
        .message("Still a draft"),
        .person(name: "core", avatarURL: nil, verdict: "waiting for a review"),
      ])

    let photo = URL(string: "https://avatars.githubusercontent.com/u/2")!
    let held = try row(reviews: [GitHubReview(author: .init(login: "old"), outcome: .approved)])
    XCTAssertEqual(
      page(held, nil).lines,
      [.person(name: "old", avatarURL: nil, verdict: "approved")])
    let answered = page(
      held,
      try answer(
        reviews: [
          GitHubReview(
            author: .init(login: "sam", avatarURL: photo), outcome: .changesRequested,
            submittedAt: now.addingTimeInterval(-3_600), body: "Scroll jumps."),
          GitHubReview(author: .init(login: "gone"), outcome: .dismissed),
          GitHubReview(author: nil, outcome: .approved),
        ],
        requested: [.user(.init(login: "kim")), .unnamed], comments: 4))
    XCTAssertEqual(
      answered.lines,
      [
        .person(
          name: "sam", avatarURL: photo, verdict: "asked for changes", requestsChanges: true,
          age: "1h", body: "Scroll jumps."),
        .person(name: "ghost", avatarURL: nil, verdict: "approved"),
        .person(name: "kim", avatarURL: nil, verdict: "waiting for a review"),
        .person(name: "Someone", avatarURL: nil, verdict: "waiting for a review"),
      ])
    XCTAssertEqual(answered.footer, "4 comments")
    XCTAssertEqual(page(open, try answer(comments: 1)).footer, "1 comment")
  }

  func testMergeSaysWhatIsInTheWayAndOffersOnlyWhatTheRowCan() throws {
    func line(
      _ blockers: [GitHubMergeBlocker]?, hasChecks: Bool = true, draft: Bool = false,
      forwarded: Set<ActionID>? = nil, isCurrent: Bool = false, isLoading: Bool = false
    ) throws -> [GitPanelPullRequestLine] {
      var row = try row(
        checks: hasChecks ? checks(pass: 1) : nil, draft: draft, base: "dev", blockers: blockers,
        isCurrent: isCurrent)
      row.forwardedActions = forwarded
      return GitPanelPullRequestPage(
        .merge, row: row, answer: nil, isLoading: isLoading, now: now
      ).lines
    }
    XCTAssertEqual(
      try line([.draft], draft: true),
      [.message("Still a draft", detail: "Mark it ready on GitHub first")])
    XCTAssertEqual(
      try line([]),
      [
        .message(
          "Nothing in the way", detail: "feature into dev",
          action: "github.open_merge_pull_request_modal")
      ])
    XCTAssertEqual(
      try line([], forwarded: []),
      [.message("Nothing in the way", detail: "feature into dev")])
    XCTAssertEqual(
      try line([.conflicts, .reviewRequired]),
      [
        .message(
          "Conflicts with dev", detail: "Check it out here to fix them",
          action: "github.checkout_pull_request")
      ])
    XCTAssertEqual(
      try line([.conflicts], isCurrent: true),
      [.message("Conflicts with dev", detail: "Fix them in this checkout")])
    for (blockers, waiting) in [
      ([GitHubMergeBlocker.checksRunning(done: 1, total: 2)], "checks"),
      ([.checksFailing(failed: 1, total: 2)], "checks"),
      ([.reviewRequired], "the review"),
      ([.changesRequested], "the requested changes"),
      ([.reviewRequired, .checksRunning(done: 1, total: 2)], "checks and the review"),
    ] {
      XCTAssertEqual(
        try line(blockers),
        [.message("No conflicts with dev", detail: "Waiting for \(waiting)")])
    }
    XCTAssertEqual(
      try line([.reviewRequired, .behind]),
      [.message("Behind dev", detail: "Update the branch first")])
    XCTAssertEqual(try line([.blockedByRules]), [.message("Blocked by dev's rules")])
    XCTAssertEqual(
      try line([.checkingMergeability, .reviewRequired]),
      [.message("GitHub is checking for conflicts")])
    // The merge status comes with the checks.
    for blockers in [nil, [GitHubMergeBlocker.checkingMergeability]] {
      XCTAssertEqual(
        try line(blockers, hasChecks: false, isLoading: true), [.loading("Loading merge status…")])
      XCTAssertEqual(
        try line(blockers, hasChecks: false), [.message("Merge status not loaded yet")])
    }
  }

  func testAnswerShowsWhenTheRowIsOutOfDate() throws {
    let approved = GitHubReview(author: .init(login: "sam"), outcome: .approved)
    let held = try row(
      checks: checks(pass: 1, mergeState: .blocked), reviews: [approved])
    func isOutOfDate(
      pass: Int = 1, head: String = String(repeating: "a", count: 40),
      mergeState: GitHubPullRequestMergeState? = .blocked, reviews: [GitHubReview] = [approved]
    ) throws -> Bool {
      held.isOutOfDate(
        comparedWith: try answer(
          checks: try checks(pass: pass, head: head, mergeState: mergeState), reviews: reviews))
    }
    XCTAssertFalse(try isOutOfDate())
    XCTAssertFalse(try isOutOfDate(mergeState: .unknown))
    // Only the outcome and who gave it count; the detail adds times and texts.
    XCTAssertFalse(
      try isOutOfDate(reviews: [
        GitHubReview(author: .init(login: "sam"), outcome: .approved, body: "Nice.")
      ]))
    XCTAssertTrue(try isOutOfDate(pass: 2))
    XCTAssertTrue(try isOutOfDate(head: String(repeating: "b", count: 40)))
    XCTAssertTrue(try isOutOfDate(mergeState: .clean))
    XCTAssertTrue(try isOutOfDate(reviews: []))
    XCTAssertTrue(
      try isOutOfDate(reviews: [
        GitHubReview(author: .init(login: "sam"), outcome: .changesRequested)
      ]))
  }

  func testTheFirstReadShowsThatItIsLoadingAndLaterOnesStayQuiet() async throws {
    let failed = [GitHubCheck(name: "App tests", outcome: .failed)]
    func lines(
      _ tab: GitPanelPullRequestTab, _ row: GitPanelPullRequestRow, isLoading: Bool = true
    ) -> [GitPanelPullRequestLine] {
      GitPanelPullRequestPage(tab, row: row, answer: nil, isLoading: isLoading, now: now).lines
    }
    XCTAssertEqual(lines(.review, try row()), [.loading("Loading reviews…")])
    XCTAssertEqual(
      lines(.review, try row(draft: true)),
      [.message("Still a draft"), .loading("Loading reviews…")])
    XCTAssertEqual(
      lines(.review, try row(reviews: [GitHubReview(author: nil, outcome: .approved)])),
      [
        .person(name: "ghost", avatarURL: nil, verdict: "approved"), .loading("Loading reviews…"),
      ])
    XCTAssertEqual(lines(.checks, try row()), [.loading("Loading checks…")])
    XCTAssertEqual(
      lines(.checks, try row(checks: checks(fail: 1, attention: failed))),
      [.check(name: "App tests", outcome: .failed, note: nil, url: nil, awaitsLink: true)])
    XCTAssertEqual(
      lines(.checks, try row(checks: checks(pass: 1))), [.rest("1 passed", isEverything: true)])

    let details = GitPanelPullRequestDetails()
    let held = try row()
    XCTAssertTrue(details.isLoading(held))
    _ = await details.read(held, now: now) { nil }
    XCTAssertFalse(details.isLoading(held))
    _ = await details.read(held, now: now.addingTimeInterval(5)) {
      XCTAssertTrue(details.isLoading(held))
      return try? self.answer()
    }
    _ = await details.read(held, now: now.addingTimeInterval(10)) {
      XCTAssertFalse(details.isLoading(held))
      return nil
    }
    XCTAssertFalse(details.isLoading(held))
  }

  func testAReadAfterAPushShowsThatItIsLoading() async throws {
    let old = try answer(checks: checks(pass: 1, head: String(repeating: "b", count: 40)))
    let details = GitPanelPullRequestDetails()
    let pushed = try row()
    _ = await details.read(pushed, now: now) { old }
    XCTAssertFalse(details.isLoading(pushed))
    func lines(_ tab: GitPanelPullRequestTab) -> [GitPanelPullRequestLine] {
      GitPanelPullRequestPage(
        tab, row: pushed, answer: details.answer(for: pushed),
        isLoading: details.isLoading(pushed), now: now
      ).lines
    }

    _ = await details.read(pushed, now: now.addingTimeInterval(5)) {
      XCTAssertEqual(lines(.checks), [.loading("Loading checks…")])
      // Reviews outlive a push.
      XCTAssertEqual(lines(.review), [.message("No approvals yet")])
      return nil
    }
    XCTAssertEqual(lines(.checks), [.message("Checks not loaded yet")])
  }

  func testDetailsAreReadOnEveryLookExceptARepeatWithUnchangedChecks() async throws {
    let details = GitPanelPullRequestDetails()
    let first = try row(checks: checks(pending: 1))
    var reads = 0
    func read(
      _ row: GitPanelPullRequestRow, after seconds: TimeInterval, comments: Int?
    ) async -> Bool {
      await details.read(row, now: now.addingTimeInterval(seconds)) {
        reads += 1
        return comments.flatMap { try? self.answer(comments: $0) }
      }
    }

    let answered = await read(first, after: 0, comments: 1)
    XCTAssertTrue(answered)
    let repeated = await read(first, after: 4.9, comments: 2)
    XCTAssertFalse(repeated)
    XCTAssertEqual(reads, 1)

    let changed = await read(try row(checks: checks(pass: 1)), after: 4.9, comments: 3)
    XCTAssertTrue(changed)
    XCTAssertEqual(details.answer(for: first)?.commentCount, 3)

    // The whole panel reads the answers for its photos, so a look that brings nothing new must
    // not redraw it.
    let redraws = OSAllocatedUnfairLock(initialState: 0)
    withObservationTracking {
      _ = details.answer(for: first)
    } onChange: {
      redraws.withLock { $0 += 1 }
    }
    _ = await read(try row(checks: checks(pass: 1)), after: 9.9, comments: 3)
    XCTAssertEqual(reads, 3)
    XCTAssertEqual(redraws.withLock { $0 }, 0)

    let failed = await read(try row(checks: checks(pass: 1)), after: 15, comments: nil)
    XCTAssertFalse(failed)
    XCTAssertEqual(reads, 4)
    XCTAssertEqual(details.answer(for: first)?.commentCount, 3)
  }

  func testReviewsThatReachTheRowAfterTheAnswerWin() async throws {
    func review(_ outcome: GitHubReviewOutcome, body: String? = nil) -> GitHubReview {
      GitHubReview(author: .init(login: "sam"), outcome: outcome, body: body)
    }
    let details = GitPanelPullRequestDetails()
    let held = try row(reviews: [])
    _ = await details.read(held, now: now) {
      try? self.answer(reviews: [review(.changesRequested, body: "Not yet.")])
    }
    XCTAssertEqual(details.answer(for: held)?.reviews.first?.body, "Not yet.")

    // The row catches up with the answer, which still knows the text.
    let caughtUp = try row(reviews: [review(.changesRequested)])
    XCTAssertEqual(details.answer(for: caughtUp)?.reviews.first?.body, "Not yet.")

    let approved = try row(reviews: [review(.approved)])
    XCTAssertEqual(details.answer(for: approved)?.reviews, approved.summary.reviews)
  }

  func testANewReviewLeavesWhatIsKnownAboutTheOtherReviewers() async throws {
    func review(_ login: String, body: String? = nil) -> GitHubReview {
      GitHubReview(author: .init(login: login), outcome: .approved, body: body)
    }
    let sam = GitHubRequestedReviewer.user(.init(login: "sam"))
    let kim = GitHubRequestedReviewer.user(.init(login: "kim"))
    // Reviewed before and was asked again.
    let ada = GitHubRequestedReviewer.user(.init(login: "ada"))
    let team = GitHubRequestedReviewer.team("core")
    let details = GitPanelPullRequestDetails()
    let before = try row(reviews: [review("ada")])
    _ = await details.read(before, now: now) {
      try? self.answer(reviews: [review("ada", body: "Nice.")], requested: [ada, sam, kim, team])
    }

    let after = try row(reviews: [review("ada"), review("sam")])
    let shown = try XCTUnwrap(details.answer(for: after))
    XCTAssertEqual(shown.reviews.map(\.body), ["Nice.", nil])
    XCTAssertEqual(shown.requestedReviewers, [ada, kim, team])

    // An open popover reads again at once, however recent its last read is.
    let isReadAgain = await details.read(after, now: now) {
      try? self.answer(reviews: after.summary.reviews, requested: [kim, team])
    }
    XCTAssertTrue(isReadAgain)
  }

  func testARowIsOutOfDateUntilItCatchesUp() async throws {
    let details = GitPanelPullRequestDetails()
    let held = try row(checks: checks(pending: 1))
    XCTAssertFalse(details.showsOutOfDate(held))
    let passed = try checks(pass: 1)
    _ = await details.read(held, now: now) { try? self.answer(checks: passed) }

    // A catch-up can find that the list was read moments ago, so the next look asks again.
    for _ in 0..<2 { XCTAssertTrue(details.showsOutOfDate(held)) }
    XCTAssertFalse(details.showsOutOfDate(try row(checks: passed)))
  }

  func testAPinnedPopoverIgnoresOtherRows() throws {
    let popovers = GitPanelPullRequestPopovers()
    let first = try row(number: 1).id
    let second = try row(number: 2).id

    popovers.pin(.review, of: first)
    popovers.hover(.checks, of: second, isInside: true)
    XCTAssertEqual(popovers.selection, .init(id: first, tab: .review, isPinned: true))
    popovers.hover(.merge, of: first, isInside: true)
    XCTAssertEqual(popovers.selection, .init(id: first, tab: .merge, isPinned: true))
    popovers.close(second)
    XCTAssertNotNil(popovers.selection)
    popovers.close(first)
    XCTAssertNil(popovers.selection)
  }

  func testAPinForgetsTheBarThePointerRestsOnInAnotherRow() throws {
    let popovers = GitPanelPullRequestPopovers()
    let first = try row(number: 1).id
    let second = try row(number: 2).id

    // The keyboard opens the second row's popover while the pointer is on the first row.
    popovers.hover(.checks, of: first, isInside: true)
    popovers.pin(.merge, of: second)
    popovers.hover(.checks, of: first, isInside: false)
    popovers.pin(.review, of: first)
    popovers.hoverCard(true)
    XCTAssertEqual(popovers.selection, .init(id: first, tab: .review, isPinned: true))
  }

  private func row(
    number: Int = 1, checks: GitHubCheckSummary? = nil, draft: Bool = false,
    decision: GitHubReviewDecision? = nil, reviews: [GitHubReview] = [], base: String = "main",
    blockers: [GitHubMergeBlocker]? = nil, isCurrent: Bool = false
  ) throws -> GitPanelPullRequestRow {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "acme/widgets")
    let summary = try GitHubPullRequestSummary(
      id: GitHubPullRequestID(repositoryID: repository, number: number), title: "Title",
      state: .open, isDraft: draft, baseRefName: base, headRefName: "feature",
      headObjectID: GitObjectID(String(repeating: "a", count: 40)), headRepositoryID: repository,
      crossRepository: .no, mergeability: .mergeable, reviewDecision: decision, reviews: reviews,
      url: URL(string: "https://github.com/acme/widgets/pull/\(number)")!, updatedAt: now)
    return GitPanelPullRequestRow(
      summary: summary, targetID: "target", checks: checks, isCurrent: isCurrent,
      isUnsettled: false, blockers: blockers, age: "now")
  }

  private func checks(
    pass: Int = 0, fail: Int = 0, pending: Int = 0, skipping: Int = 0, cancelled: Int = 0,
    head: String = String(repeating: "a", count: 40),
    mergeState: GitHubPullRequestMergeState? = nil, attention: [GitHubCheck] = []
  ) throws -> GitHubCheckSummary {
    GitHubCheckSummary(
      counts: try GitHubCheckCounts(
        pass: pass, fail: fail, pending: pending, skipping: skipping, cancelled: cancelled),
      headObjectID: try GitObjectID(head), mergeState: mergeState, attentionChecks: attention)
  }

  private func answer(
    checks: GitHubCheckSummary? = nil, reviews: [GitHubReview] = [],
    requested: [GitHubRequestedReviewer] = [], comments: Int = 0
  ) throws -> GitHubPullRequestStatusDetail {
    GitHubPullRequestStatusDetail(
      checks: try checks ?? self.checks(), reviews: reviews,
      requestedReviewers: requested, commentCount: comments)
  }
}

@MainActor
final class GitPanelPullRequestDetailRoutingTests: ForwardedGitWorkspaceTestCase {
  func testForwardedDetailsComeFromTheOwnerOrNotAtAll() async throws {
    let fixture = try await makeLocalGitFixture(
      githubMethods: ServerGitHubService.listMethods
        .union(ServerGitHubService.journalMethods).union(["github.pr.statusDetail"]))
    let graph = try fixture.activateRemote()
    assertSuccess(graph.dispatch(ActionRequest(id: "workspace_tab.toggle_git_sidebar")))
    try await waitUntil { graph.actionContext().repo != nil }
    let context = graph.actionContext()
    let repository = try XCTUnwrap(context.repo?.repositoryID)
    let id = try GitHubPullRequestID(
      repositoryID: GitHubRepositoryID(host: "github.com", nameWithOwner: "mini/fixture"),
      number: 7)
    let viewerReads = ViewerGitHubReads()

    let answer = await fixture.runtime.pullRequestStatusDetail(
      id, in: repository, executor: viewerReads)
    XCTAssertEqual(answer?.commentCount, 2)

    var opened: [URL] = []
    graph.openGitHubURL = {
      opened.append($0)
      return true
    }
    let link = URL(string: "https://ci.example.com/run/1")!
    fixture.runtime.gitPullRequestDetailProvider.openCheckLink(
      link, try XCTUnwrap(context.workspaceTab?.id))
    XCTAssertEqual(opened, [link])

    try fixture.applyListing(connected: false)
    let offline = await fixture.runtime.pullRequestStatusDetail(
      id, in: repository, executor: viewerReads)
    XCTAssertNil(offline)
    let ownerReads = await fixture.remote.githubRequests.filter { $0 == "github.pr.statusDetail" }
    XCTAssertEqual(ownerReads.count, 1)
    XCTAssertEqual(viewerReads.count, 0, "A forwarded workspace never reads on this Mac")
  }
}

private final class ViewerGitHubReads: GitHubHTTPExecuting {
  private let reads = OSAllocatedUnfairLock(initialState: 0)
  var count: Int { reads.withLock { $0 } }

  func execute(_ request: GitHubHTTPRequest) async -> GitHubHTTPResult {
    reads.withLock { $0 += 1 }
    return .init(outcome: .notDispatched, failure: .environmentUnavailable)
  }
}
