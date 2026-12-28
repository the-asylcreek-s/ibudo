import IbudoCore
import UserNotifications
import XCTest

@testable import IbudoAppShell

@MainActor
final class GitRemoteSyncNotificationServiceTests: XCTestCase {
  private let notice = GitRemoteSyncNotice(
    title: "Pushed main", subtitle: "repo", body: "main is up to date with origin/main",
    isFailure: false)

  private func service(
    status: UNAuthorizationStatus = .authorized, bell: BellStore,
    requests: @escaping @MainActor (UNNotificationRequest) -> Void
  ) -> ImagePasteNotificationService {
    ImagePasteNotificationService(
      client: .init(
        authorization: { status }, requestAuthorization: { false }, add: { requests($0) }),
      bell: bell)
  }

  func testBannerIsKeyedByOperationAndGroupedByRepository() async throws {
    var requests: [UNNotificationRequest] = []
    let service = service(bell: BellStore()) { requests.append($0) }

    await service.notify(
      notice, action: .push, repositoryID: GitRepositoryID(root: "/repo"),
      operationID: GitOperationID("op1"))

    let request = try XCTUnwrap(requests.first)
    XCTAssertEqual(requests.count, 1)
    XCTAssertEqual(request.identifier, "git-remote-op1")
    XCTAssertEqual(request.content.categoryIdentifier, "git-remote-sync")
    XCTAssertEqual(request.content.threadIdentifier, "git-remote-sync-/repo")
    XCTAssertEqual(request.content.title, "Pushed main")
    XCTAssertEqual(request.content.subtitle, "repo")
    XCTAssertEqual(request.content.body, "main is up to date with origin/main")
    XCTAssertNil(request.content.sound)
    XCTAssertNil(request.trigger)
  }

  func testASuccessWithoutPermissionPostsNothingAndKeepsARow() async {
    let bell = BellStore()
    var requests: [UNNotificationRequest] = []
    let service = service(status: .denied, bell: bell) { requests.append($0) }

    await service.notify(
      notice, action: .push, repositoryID: GitRepositoryID(root: "/repo"),
      operationID: GitOperationID("op1"))

    XCTAssertTrue(requests.isEmpty)
    XCTAssertEqual(bell.items.map(\.app), ["Pushed main"])
  }

  func testInFrontNothingIsAskedOrPostedAndOnlyAFailureLeavesARow() async {
    let bell = BellStore()
    let service = ImagePasteNotificationService(
      client: .init(
        authorization: {
          XCTFail("Read the permission while in front")
          return .notDetermined
        },
        requestAuthorization: {
          XCTFail("Asked for permission while in front")
          return false
        },
        add: { _ in XCTFail("Posted while in front") }),
      bell: bell)
    service.isInFront = { true }

    await service.announce(BellNotice(id: "done", title: "Copied"), .done)
    await service.announce(BellNotice(id: "refused", title: "Action unavailable"), .refused)
    await service.announce(BellNotice(id: "failed", title: "Pull failed"), .failed)

    XCTAssertEqual(bell.items.map(\.noticeID), ["failed"])
  }

  func testWithMacOSNotificationsOffNothingIsAskedOrPostedAndTheRowStays() async {
    let bell = BellStore()
    var alerts: [String] = []
    let service = ImagePasteNotificationService(
      client: .init(
        authorization: { .notDetermined },
        requestAuthorization: {
          XCTFail("Asked for permission with the setting off")
          return true
        },
        add: { _ in XCTFail("Posted with the setting off") }),
      bell: bell, presentAlert: { title, _ in alerts.append(title) })
    service.isMacOSEnabled = { false }

    await service.announce(BellNotice(id: "done", title: "Pushed main"), .done)
    XCTAssertEqual(bell.items.map(\.noticeID), ["done"])
    XCTAssertEqual(alerts, [])

    await service.notifySessionLayoutUnsaved()
    XCTAssertEqual(alerts, ["Workspace layout stopped updating"])
  }

  func testAGitResultKeepsItsPaneUntilTheNextRunOfThatAction() async {
    let bell = BellStore()
    let service = service(bell: bell) { _ in }
    let repository = GitRepositoryID(root: "/work/repo")

    service.began(
      "Pushing main…", action: .push, repositoryID: repository, operationID: GitOperationID("op1"),
      paneID: "p1")
    await service.notify(
      notice, action: .push, repositoryID: repository, operationID: GitOperationID("op1"))

    XCTAssertEqual(bell.items.map(\.paneID), ["p1"])
    XCTAssertEqual(bell.items.map(\.place), ["repo"])
    XCTAssertEqual(bell.items.map(\.level), [.finished(.done)])

    service.began(
      "Fetching all remotes…", action: .fetchAll, repositoryID: repository,
      operationID: GitOperationID("op2"), paneID: "p1")
    XCTAssertEqual(Set(bell.items.map(\.noticeID)), ["git-remote-op1", "git-remote-op2"])

    service.began(
      "Pushing main…", action: .push, repositoryID: repository, operationID: GitOperationID("op3"),
      paneID: "p1")
    XCTAssertEqual(Set(bell.items.map(\.noticeID)), ["git-remote-op2", "git-remote-op3"])
  }

  func testTheSameFolderOnAnotherMachineKeepsThisOnesFailure() async throws {
    let bell = BellStore()
    bell.server = { $0 == "book-pane" ? "book" : nil }
    let service = service(bell: bell) { _ in }
    let local = GitRepositoryID(root: "/work/repo")
    let profile = try SSHProfileEditableDraft(displayName: "fixture", address: "host.invalid")
      .makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
    let overSSH = GitRepositoryID(
      root: "/work/repo", endpoint: .ssh(try SSHPaneLaunchIdentity(profile: profile)))
    func push(_ repository: GitRepositoryID, from pane: PaneContentID, _ operation: String) async {
      let id = GitOperationID(operation)
      service.began(
        "Pushing main…", action: .push, repositoryID: repository, operationID: id, paneID: pane)
      await service.notify(
        GitRemoteSyncNotice(title: "Push failed", subtitle: "", body: "", isFailure: true),
        action: .push, repositoryID: repository, operationID: id)
    }

    await push(local, from: "here", "op1")
    await push(overSSH, from: "ssh-pane", "op2")
    await push(local, from: "book-pane", "op3")
    XCTAssertEqual(
      bell.items.map(\.noticeID), ["git-remote-op1", "git-remote-op2", "git-remote-op3"])

    await push(local, from: "book-pane", "op4")
    XCTAssertEqual(
      bell.items.map(\.noticeID), ["git-remote-op1", "git-remote-op2", "git-remote-op4"])
  }

  func testANotificationClickRunsTheRowsActionAndRemovesIt() async throws {
    let bell = BellStore()
    var requests: [UNNotificationRequest] = []
    var opened = 0
    let service = service(bell: bell) { requests.append($0) }
    await service.announce(
      BellNotice(id: "n1", title: "Download failed", open: { opened += 1 }), .failed)

    service.receiveClick(try XCTUnwrap(requests.first).identifier, handled: false)

    XCTAssertEqual(opened, 1)
    XCTAssertTrue(bell.items.isEmpty)
  }
}
