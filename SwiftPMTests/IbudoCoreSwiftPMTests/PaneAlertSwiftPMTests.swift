import Foundation
import Testing

@testable import IbudoCore

struct PaneAlertSwiftPMTests {
  private func record(
    _ state: ProgramStatusRecord.State, at updatedAt: Int64, id: String = "r",
    kind: ProgramStatusRecord.BlockedKind? = nil, app: String? = nil, message: String? = nil
  ) -> ProgramStatusRecord {
    ProgramStatusRecord(
      id: id, state: state, kind: kind, app: app, message: message, updatedAt: updatedAt)
  }

  private func row(_ id: String, pane: String = "p1", title: String = "Done") -> PaneAlertDetector.NotificationRow {
    .init(
      id: id, paneID: PaneContentID(pane), title: title, body: "body",
      deliveredAt: Date(timeIntervalSince1970: 100))
  }

  private func alert(
    _ kind: PaneAlert.Kind, _ source: PaneAlert.Source = .record, at updatedAt: Int64 = 1,
    pane: String = "p1", message: String? = nil
  ) -> PaneAlert {
    PaneAlert(
      paneID: PaneContentID(pane), kind: kind, source: source, message: message,
      updatedAt: updatedAt)
  }

  private let start = Date(timeIntervalSince1970: 1000)

  // MARK: Detector, program status

  @Test func theFirstSnapshotIsOnlyABaseline() {
    var detector = PaneAlertDetector()
    #expect(detector.ingest(programStatus: ["p1": [record(.blocked, at: 5)]]).isEmpty)
    #expect(detector.ingest(programStatus: ["p1": [record(.blocked, at: 5)]]).isEmpty)
  }

  @Test func aNewerBlockedDoneOrErrorRecordRaisesOnce() {
    var detector = PaneAlertDetector()
    _ = detector.ingest(programStatus: ["p1": [record(.working, at: 1)]])

    let blocked = detector.ingest(
      programStatus: ["p1": [record(.blocked, at: 5, kind: .permission, app: "claude", message: "Run rm?")]])
    #expect(
      blocked == [
        PaneAlert(
          paneID: "p1", kind: .blocked, source: .record, app: "claude", blockedKind: .permission,
          message: "Run rm?", updatedAt: 5)
      ])
    #expect(detector.ingest(programStatus: ["p1": [record(.blocked, at: 5)]]).isEmpty)
    #expect(detector.ingest(programStatus: ["p1": [record(.error, at: 6)]]).map(\.kind) == [.failed])
    #expect(detector.ingest(programStatus: ["p1": [record(.done, at: 7)]]).map(\.kind) == [.done])
  }

  @Test func workingTicksNeverRaiseAndAnUnchangedBlockedRecordStaysQuiet() {
    var detector = PaneAlertDetector()
    _ = detector.ingest(programStatus: [:])
    let blocked = record(.blocked, at: 5, id: "a")
    #expect(detector.ingest(programStatus: ["p1": [blocked]]).count == 1)
    #expect(
      detector.ingest(programStatus: ["p1": [blocked, record(.working, at: 6, id: "b")]]).isEmpty)
    #expect(
      detector.ingest(programStatus: ["p1": [blocked, record(.working, at: 7, id: "b")]]).isEmpty)
  }

  @Test func aDoneRecordThatWasRemovedAndComesBackNewerRaisesAgain() {
    var detector = PaneAlertDetector()
    _ = detector.ingest(programStatus: [:])
    #expect(detector.ingest(programStatus: ["p1": [record(.done, at: 5)]]).count == 1)
    #expect(detector.ingest(programStatus: [:]).isEmpty)
    #expect(detector.ingest(programStatus: ["p1": [record(.done, at: 9)]]).count == 1)
    #expect(detector.ingest(programStatus: ["p1": [record(.done, at: 9)]]).isEmpty)
  }

  @Test func aCopiedDetectorKeepsTheBaselineSoAReplacementStaysQuiet() {
    var original = PaneAlertDetector()
    _ = original.ingest(programStatus: ["p1": [record(.blocked, at: 5)]])
    _ = original.ingest(unreadNotifications: [row("n1")])
    var replacement = original
    #expect(replacement.ingest(programStatus: ["p1": [record(.blocked, at: 5)]]).isEmpty)
    #expect(replacement.ingest(unreadNotifications: [row("n1")]).isEmpty)
    #expect(replacement.ingest(programStatus: ["p1": [record(.done, at: 6)]]).count == 1)
  }

  // MARK: Detector, notification rows

  @Test func notificationRowsBaselineThenRaiseOnlyNewIds() {
    var detector = PaneAlertDetector()
    #expect(detector.ingest(unreadNotifications: [row("n1")]).isEmpty)
    #expect(detector.ingest(unreadNotifications: [row("n1")]).isEmpty)

    let raised = detector.ingest(unreadNotifications: [row("n2", title: "Build"), row("n1")])
    #expect(raised.map(\.app) == ["Build"])
    #expect(raised.first?.kind == .blocked)
    #expect(raised.first?.source == .notification)
    #expect(detector.ingest(unreadNotifications: [row("n2"), row("n1")]).isEmpty)
  }

  @Test func aRowThatLeftTheUnreadSetIsForgottenSoItsIdIsNotKeptForever() {
    var detector = PaneAlertDetector()
    _ = detector.ingest(unreadNotifications: [])
    #expect(detector.ingest(unreadNotifications: [row("n1")]).count == 1)
    #expect(detector.ingest(unreadNotifications: []).isEmpty)
    #expect(detector.ingest(unreadNotifications: [row("n1")]).count == 1)
  }

  // MARK: Scheduler

  @Test func anOsc9AndABlockedRecordForOneEventMakeOneBannerAndTheRecordWins() {
    var scheduler = PaneAlertScheduler()
    scheduler.submit(alert(.blocked, .notification, at: 10), now: start)
    scheduler.submit(alert(.blocked, .record, at: 9), now: start.addingTimeInterval(1))
    #expect(scheduler.flush(now: start.addingTimeInterval(1.9), shouldPost: { _ in true }).isEmpty)

    let ready = scheduler.flush(now: start.addingTimeInterval(2), shouldPost: { _ in true })
    #expect(ready.map(\.source) == [.record])
  }

  @Test func theStrongerKindWinsWithinTheWindowAndTheNewerOneOnATie() {
    var scheduler = PaneAlertScheduler()
    scheduler.submit(alert(.done, at: 1), now: start)
    scheduler.submit(alert(.failed, at: 2), now: start)
    scheduler.submit(alert(.done, at: 3), now: start)
    scheduler.submit(alert(.failed, at: 4), now: start)
    let ready = scheduler.flush(now: start.addingTimeInterval(2), shouldPost: { _ in true })
    #expect(ready.map(\.updatedAt) == [4])
  }

  @Test func aPaneGetsOneBannerPerThirtySecondsAndTheLatestStrongestWins() {
    var scheduler = PaneAlertScheduler()
    scheduler.submit(alert(.done, at: 1), now: start)
    #expect(scheduler.flush(now: start.addingTimeInterval(2), shouldPost: { _ in true }).count == 1)

    scheduler.submit(alert(.done, at: 2), now: start.addingTimeInterval(10))
    scheduler.submit(alert(.done, at: 3), now: start.addingTimeInterval(20))
    #expect(scheduler.nextReadyAt == start.addingTimeInterval(32))
    #expect(scheduler.flush(now: start.addingTimeInterval(31), shouldPost: { _ in true }).isEmpty)
    let later = scheduler.flush(now: start.addingTimeInterval(32), shouldPost: { _ in true })
    #expect(later.map(\.updatedAt) == [3])

    scheduler.submit(alert(.done, at: 4), now: start.addingTimeInterval(100))
    #expect(scheduler.nextReadyAt == start.addingTimeInterval(102))
  }

  @Test func aNewerAlertReplacesAStaleStrongerOneWhileThePaneWaitsOutItsQuietInterval() {
    var scheduler = PaneAlertScheduler()
    scheduler.submit(alert(.done, at: 1), now: start)
    #expect(scheduler.flush(now: start.addingTimeInterval(2), shouldPost: { _ in true }).count == 1)

    scheduler.submit(alert(.blocked, at: 2), now: start.addingTimeInterval(10))
    scheduler.submit(alert(.done, at: 3), now: start.addingTimeInterval(20))
    let later = scheduler.flush(now: start.addingTimeInterval(32), shouldPost: { _ in true })
    #expect(later.map(\.kind) == [.done])
  }

  @Test func panesAreIndependent() {
    var scheduler = PaneAlertScheduler()
    scheduler.submit(alert(.done, at: 1, pane: "a"), now: start)
    scheduler.submit(alert(.blocked, at: 2, pane: "b"), now: start.addingTimeInterval(1))
    #expect(scheduler.flush(now: start.addingTimeInterval(2), shouldPost: { _ in true }).map(\.paneID) == ["a"])
    #expect(scheduler.flush(now: start.addingTimeInterval(3), shouldPost: { _ in true }).map(\.paneID) == ["b"])
  }

  @Test func anAlertTheCallerRefusesIsDroppedAndDoesNotStartTheQuietInterval() {
    var scheduler = PaneAlertScheduler()
    scheduler.submit(alert(.done, at: 1), now: start)
    #expect(scheduler.flush(now: start.addingTimeInterval(2), shouldPost: { _ in false }).isEmpty)
    #expect(scheduler.nextReadyAt == nil)

    scheduler.submit(alert(.done, at: 2), now: start.addingTimeInterval(3))
    #expect(scheduler.nextReadyAt == start.addingTimeInterval(5))
  }

  // MARK: Content

  private let location = PaneAttentionLocation(
    machine: "dev-box", workspaceName: "api", tabTitle: "server", paneTitle: "server")

  @Test func titlesNameTheAppAndWhatItWants() {
    func title(_ kind: PaneAlert.Kind, blocked: ProgramStatusRecord.BlockedKind? = nil, app: String? = "claude")
      -> String
    {
      PaneAlertContent.make(
        PaneAlert(paneID: "p1", kind: kind, source: .record, app: app, blockedKind: blocked, updatedAt: 1),
        location: location
      ).title
    }
    #expect(title(.blocked, blocked: .permission) == "claude needs permission")
    #expect(title(.blocked, blocked: .question) == "claude has a question")
    #expect(title(.blocked, blocked: .auth) == "claude needs you to sign in")
    #expect(title(.blocked) == "claude needs you")
    #expect(title(.done) == "claude finished")
    #expect(title(.failed) == "claude failed")
    #expect(title(.done, app: nil) == "A program finished")
  }

  @Test func theSubtitleIsThePathAndTheBodyFallsBackToTheTitle() {
    let withMessage = PaneAlertContent.make(
      alert(.done, message: "42 passed"), location: location)
    #expect(withMessage.subtitle == "dev-box › api › server")
    #expect(withMessage.body == "42 passed")
    #expect(PaneAlertContent.make(alert(.done), location: location).body == "A program finished")
  }

  @Test func notificationRowsUseTheirOwnTitleAndFallBack() {
    func make(_ title: String?) -> (title: String, subtitle: String, body: String) {
      PaneAlertContent.make(
        PaneAlert(paneID: "p1", kind: .blocked, source: .notification, app: title, updatedAt: 1),
        location: location)
    }
    #expect(make("Build").title == "Build")
    #expect(make(nil).title == "Terminal notification")
  }

  @Test func textIsRedactedAndCapped() {
    let content = PaneAlertContent.make(
      alert(.done, message: "token=secret-value " + String(repeating: "x", count: 500)),
      location: location)
    #expect(content.body.hasPrefix("token=[redacted]"))
    #expect(!content.body.contains("secret-value"))
    #expect(content.body.count <= PaneAlertContent.maxLength + 1)
  }
}
