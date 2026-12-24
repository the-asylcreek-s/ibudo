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
    status: UNAuthorizationStatus = .authorized, canPresentBanner: Bool = true,
    alerts: @escaping @MainActor (String, String) -> Void = { _, _ in }, requests: @escaping @MainActor (UNNotificationRequest) -> Void
  ) -> ImagePasteNotificationService {
    ImagePasteNotificationService(
      client: .init(
        authorization: { status }, requestAuthorization: { false }, add: { requests($0) },
        canPresentBanner: { canPresentBanner }),
      presentAlert: alerts)
  }

  func testBannerIsKeyedByOperationAndGroupedByRepository() async throws {
    var requests: [UNNotificationRequest] = []
    let service = service { requests.append($0) }

    await service.notify(notice, repositoryID: GitRepositoryID(root: "/repo"), operationID: GitOperationID("op1"))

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

  func testAFailureAlertsOnlyWhenBannersAreOff() async {
    let failure = GitRemoteSyncNotice(
      title: "Push failed", subtitle: "Remote operation was rejected.", body: "Pull first.",
      isFailure: true)
    for (status, banners, expected) in [
      (UNAuthorizationStatus.denied, true, 1), (.authorized, false, 1), (.authorized, true, 0),
    ] {
      var alerts: [String] = []
      let service = service(
        status: status, canPresentBanner: banners, alerts: { alerts.append("\($0): \($1)") }) { _ in }
      await service.notify(
        failure, repositoryID: GitRepositoryID(root: "/repo"), operationID: GitOperationID("op1"))
      XCTAssertEqual(
        alerts,
        Array(repeating: "Push failed: Remote operation was rejected.\nPull first.", count: expected))
    }
  }

  func testASuccessWithoutPermissionStaysSilent() async {
    var requests: [UNNotificationRequest] = []
    var alerts = 0
    let service = service(status: .denied, alerts: { _, _ in alerts += 1 }) { requests.append($0) }

    await service.notify(notice, repositoryID: GitRepositoryID(root: "/repo"), operationID: GitOperationID("op1"))

    XCTAssertTrue(requests.isEmpty)
    XCTAssertEqual(alerts, 0)
  }
}
