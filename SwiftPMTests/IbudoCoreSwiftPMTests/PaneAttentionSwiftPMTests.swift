import Foundation
import Testing

@testable import IbudoCore

struct PaneAttentionSwiftPMTests {
  private func record(
    _ state: ProgramStatusRecord.State, progress: Int? = nil, at updatedAt: Int64 = 1,
    app: String? = nil, message: String? = nil
  ) -> ProgramStatusRecord {
    ProgramStatusRecord(
      id: "r\(updatedAt)", state: state, progress: progress, app: app, message: message,
      updatedAt: updatedAt)
  }

  private let notification = PaneNotificationAttention(
    id: "n", title: "Build", body: "Passed", deliveredAt: Date(timeIntervalSince1970: 5))
  private let osc94 = PaneStatus(progress: .init(state: .set, percent: 30))

  // MARK: Merge

  @Test func glyphTakesTheHighestRankAcrossSources() {
    func indicator(_ sources: PaneStatusSources) -> PaneStatusIndicator? {
      PaneStatus(sources: sources).indicator
    }
    #expect(indicator(.init(progress: osc94)) == .ring(percent: 30, tone: .accent))
    #expect(
      indicator(.init(progress: osc94, records: [record(.working)]))
        == .ring(percent: 30, tone: .accent))
    #expect(indicator(.init(records: [record(.done)])) == .done)
    #expect(indicator(.init(progress: osc94, records: [record(.done)])) == .done)
    #expect(
      indicator(.init(progress: .init(indicator: .failed), records: [record(.done)])) == .failed)
    #expect(indicator(.init(records: [record(.done), record(.error)])) == .failed)
    #expect(indicator(.init(records: [record(.error), record(.blocked)])) == .needsYou)
    #expect(indicator(.init(records: [record(.done)], notification: notification)) == .needsYou)
  }

  @Test func idleRecordsShowNothing() {
    #expect(PaneStatus(sources: .init(records: [record(.idle)])) == .none)
  }

  @Test func workingRecordWithoutPercentSpins() {
    #expect(PaneStatus(sources: .init(records: [record(.working)])).indicator == .spinner)
  }

  @Test func barComesFromTheNewestWorkingRecordWithPercentElseFromOSC94() {
    let older = record(.working, progress: 10, at: 1)
    let newer = record(.working, progress: 80, at: 2)
    let status = PaneStatus(sources: .init(progress: osc94, records: [older, newer]))
    #expect(status.bar == PaneProgressBar(percent: 80, tone: .accent))
    #expect(status.indicator == .ring(percent: 80, tone: .accent))
    #expect(
      PaneStatus(sources: .init(progress: osc94, records: [record(.working)])).bar
        == PaneProgressBar(percent: 30, tone: .accent))
    #expect(
      PaneStatus(sources: .init(progress: osc94, records: [record(.done, progress: 100)])).bar
        == PaneProgressBar(percent: 30, tone: .accent))
  }

  @Test func uploadShowsItsRingAndBarOnlyWhenNothingElseDoes() {
    let alone = PaneStatus(sources: .init(upload: 40))
    #expect(alone.bar == PaneProgressBar(percent: 40, tone: .accent))
    #expect(alone.indicator == .ring(percent: 40, tone: .accent))
    #expect(
      PaneStatus(sources: .init(progress: osc94, upload: 40)).indicator
        == .ring(percent: 30, tone: .accent))
    #expect(
      PaneStatus(sources: .init(progress: osc94, upload: 40)).bar
        == PaneProgressBar(percent: 30, tone: .accent))
    #expect(
      PaneStatus(sources: .init(records: [record(.working, progress: 80)], upload: 40)).bar
        == PaneProgressBar(percent: 80, tone: .accent))
    #expect(!PaneStatusSources(upload: 0).isEmpty)
  }

  // MARK: Items

  @Test func uploadContributesNoItem() {
    #expect(PaneAttentionItem(paneID: "p", sources: .init(upload: 40)) == nil)
  }

  @Test func osc94AloneContributesNoItem() {
    #expect(PaneAttentionItem(paneID: "p", sources: .init(progress: osc94)) == nil)
    #expect(PaneAttentionItem(paneID: "p", sources: .init(records: [record(.idle)])) == nil)
  }

  @Test func itemComesFromTheTopRankedSourceAndNewestWinsTies() throws {
    let blocked = PaneAttentionItem(
      paneID: "p", sources: .init(records: [record(.done, at: 9), record(.blocked, at: 3)]))
    #expect(blocked?.level == .needsYou)
    #expect(blocked?.ackThrough == nil)

    let failed = PaneAttentionItem(
      paneID: "p", sources: .init(records: [record(.done, at: 9), record(.error, at: 3)]))
    #expect(failed?.level == .finished(.failed))

    let newestDone = try #require(
      PaneAttentionItem(
        paneID: "p",
        sources: .init(records: [
          record(.done, at: 2, app: "old"), record(.done, at: 7, app: "new"),
        ])))
    #expect(newestDone.app == "new")

    let fromNotification = try #require(
      PaneAttentionItem(
        paneID: "p", sources: .init(records: [record(.working)], notification: notification)))
    #expect(fromNotification.level == .needsYou)
    #expect(fromNotification.app == "Build")
    #expect(fromNotification.message == "Passed")
  }

  @Test func ackThroughIsTheFinishedRecordsUpdatedAtOnly() throws {
    let done = try #require(
      PaneAttentionItem(paneID: "p", sources: .init(records: [record(.done, at: 42)])))
    #expect(done.ackThrough == 42)
    let working = try #require(
      PaneAttentionItem(paneID: "p", sources: .init(records: [record(.working, at: 42)])))
    #expect(working.level == .working)
    #expect(working.ackThrough == nil)
  }

  // MARK: Inbox

  @Test func inboxGroupsAcrossPanesAndCounts() {
    let items = [
      PaneAttentionItem(paneID: "a", level: .working, updatedAt: 1),
      PaneAttentionItem(paneID: "b", level: .finished(.done), updatedAt: 2, ackThrough: 2),
      PaneAttentionItem(paneID: "c", level: .needsYou, updatedAt: 3),
      PaneAttentionItem(paneID: "d", level: .needsYou, updatedAt: 6),
      PaneAttentionItem(paneID: "e", level: .finished(.failed), updatedAt: 5, ackThrough: 5),
      PaneAttentionItem(paneID: "gone", level: .needsYou, updatedAt: 9),
    ]
    let inbox = PaneAttentionInbox(items: items) { id in
      id == "gone"
        ? nil : PaneAttentionLocation(workspaceName: "w", tabTitle: "t", paneTitle: id.rawValue)
    }
    #expect(inbox.needsYou.map(\.item.paneID) == ["d", "c"])
    #expect(inbox.finished.map(\.item.paneID) == ["e", "b"])
    #expect(inbox.working.map(\.item.paneID) == ["a"])
    #expect(inbox.count == 4)
    #expect(inbox.needsYouCount == 2)
  }

  @Test func theWalkFollowsTheBellAndStartsOver() {
    var items = [
      PaneAttentionItem(paneID: "working", level: .working, updatedAt: 9),
      PaneAttentionItem(paneID: "failed", level: .finished(.failed), updatedAt: 8, ackThrough: 8),
      PaneAttentionItem(paneID: "notice", level: .finished(.done), updatedAt: 7, noticeID: "n"),
      PaneAttentionItem(paneID: "done", level: .finished(.done), updatedAt: 6, ackThrough: 6),
      PaneAttentionItem(paneID: "older", level: .needsYou, updatedAt: 1),
      PaneAttentionItem(paneID: "newer", level: .needsYou, updatedAt: 2),
    ]
    var walk = PaneAttentionWalk()
    func next(from current: PaneContentID?) -> PaneContentID? {
      walk.next(
        in: PaneAttentionInbox(items: items) { _ in
          PaneAttentionLocation(workspaceName: "w", tabTitle: "t", paneTitle: "p")
        }, from: current)
    }
    #expect(next(from: "elsewhere") == "newer")
    #expect(next(from: "newer") == "older")
    #expect(next(from: "older") == "failed")
    // Seeing a finished pane takes it out of the bell.
    items.removeAll { $0.paneID == "failed" }
    #expect(next(from: "failed") == "done")
    items.removeAll { $0.paneID == "done" }
    #expect(next(from: "done") == "newer")
    // A pane that needs you again comes before the ones not shown yet.
    items.append(PaneAttentionItem(paneID: "working", level: .needsYou, updatedAt: 10))
    #expect(next(from: "newer") == "working")
    #expect(next(from: "working") == "older")
    #expect(next(from: "older") == "working")

    items.removeAll { $0.paneID != "newer" }
    #expect(next(from: "newer") == nil)
  }

  @Test func theWalkStartsAfterThePaneYouAreIn() {
    let items = [
      PaneAttentionItem(paneID: "a", level: .needsYou, updatedAt: 3),
      PaneAttentionItem(paneID: "b", level: .needsYou, updatedAt: 2),
      PaneAttentionItem(paneID: "c", level: .needsYou, updatedAt: 1),
    ]
    let inbox = PaneAttentionInbox(items: items) { _ in
      PaneAttentionLocation(workspaceName: "w", tabTitle: "t", paneTitle: "p")
    }
    var walk = PaneAttentionWalk()
    #expect(walk.next(in: inbox, from: "a") == "b")
    #expect(walk.next(in: inbox, from: "b") == "c")
    #expect(walk.next(in: inbox, from: "c") == "a")
  }

  @Test func aNoticeOutlivesItsPaneAndNamesItsPlace() {
    let items = [
      PaneAttentionItem(
        paneID: "gone", level: .finished(.done), updatedAt: 2, noticeID: "n", place: "repo"),
      PaneAttentionItem(paneID: "gone", level: .finished(.done), updatedAt: 1),
    ]
    let inbox = PaneAttentionInbox(items: items) { _ in nil }
    #expect(inbox.finished.map(\.item.id) == ["n"])
    #expect(inbox.finished.map(\.location.path) == ["repo"])
  }

  @Test func theBellStaysBrightForAFailureOrAQuestionButNotForDone() {
    func bright(_ level: PaneAttentionLevel) -> Bool {
      PaneAttentionInbox(items: [PaneAttentionItem(level: level, updatedAt: 1, noticeID: "n")]) {
        _ in nil
      }.keepsBellBright
    }
    #expect(bright(.needsYou))
    #expect(bright(.finished(.failed)))
    #expect(!bright(.finished(.done)))
  }

  @Test func workspaceSummaryTakesTheTopGlyphAndCountsNeedsYou() {
    let items = [
      PaneAttentionItem(paneID: "a", level: .needsYou, updatedAt: 1),
      PaneAttentionItem(paneID: "b", level: .finished(.done), updatedAt: 2),
    ]
    let summary = WorkspaceAttentionSummary(
      statuses: [PaneStatus(indicator: .done), PaneStatus(indicator: .needsYou), .none],
      items: items)
    #expect(summary == WorkspaceAttentionSummary(top: .needsYou, needsYou: 1))
    #expect(WorkspaceAttentionSummary(statuses: [], items: []) == .init())
  }

  // MARK: Row text

  @Test func locationPathNamesEachLevelAndSkipsAPaneNamedLikeItsTab() {
    let local = PaneAttentionLocation(workspaceName: "api", tabTitle: "zsh", paneTitle: "claude")
    #expect(local.path == "api › zsh › claude")
    #expect(
      PaneAttentionLocation(workspaceName: "api", tabTitle: "zsh", paneTitle: "zsh").path
        == "api › zsh")
    let forwarded = PaneAttentionLocation(
      machine: "book", workspaceName: "api", tabTitle: "zsh", paneTitle: "claude")
    #expect(forwarded.path == "book › api › zsh › claude")
  }

  @Test func ageLabelRoundsDownToTheLargestUnit() {
    let now = Date(timeIntervalSince1970: 100_000)
    func label(secondsAgo: Int64) -> String {
      PaneAttentionItem(
        paneID: "a", level: .working, updatedAt: (100_000 - secondsAgo) * 1000
      ).ageLabel(now: now)
    }
    #expect(label(secondsAgo: 0) == "now")
    #expect(label(secondsAgo: 59) == "now")
    #expect(label(secondsAgo: 240) == "4m")
    #expect(label(secondsAgo: 7_300) == "2h")
    #expect(label(secondsAgo: 90_000) == "1d")
    // A clock that is behind the owner's must not print a negative age.
    #expect(label(secondsAgo: -30) == "now")
  }
}
