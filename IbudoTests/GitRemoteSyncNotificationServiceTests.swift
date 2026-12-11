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
    status: UNAuthorizationStatus = .authorized, requests: @escaping @MainActor (UNNotificationRequest) -> Void
  ) -> ImagePasteNotificationService {
    ImagePasteNotificationService(
      client: .init(
        authorization: { status }, requestAuthorization: { false }, add: { requests($0) }))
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

  func testNothingIsPostedWithoutPermission() async {
    var requests: [UNNotificationRequest] = []
    let service = service(status: .denied) { requests.append($0) }

    await service.notify(notice, repositoryID: GitRepositoryID(root: "/repo"), operationID: GitOperationID("op1"))

    XCTAssertTrue(requests.isEmpty)
  }
}
