import IbudoCore
import UserNotifications
import XCTest

@testable import IbudoAppShell

@MainActor
final class PaneStatusNotificationTests: XCTestCase {
  private func service(
    status: UNAuthorizationStatus = .authorized, requests: @escaping @MainActor (UNNotificationRequest) -> Void
  ) -> ImagePasteNotificationService {
    ImagePasteNotificationService(
      client: .init(
        authorization: { status }, requestAuthorization: { false }, add: { requests($0) }))
  }

  func testBannerIsKeyedByPaneAndCarriesItsContent() async throws {
    var requests: [UNNotificationRequest] = []
    let service = service { requests.append($0) }

    await service.notifyPaneStatus(
      title: "claude needs permission", subtitle: "api › server", body: "Run it?", paneID: "p1",
      sound: false, isStillWanted: { true })
    await service.notifyPaneStatus(
      title: "claude finished", subtitle: "api › server", body: "Done", paneID: "p1", sound: true,
      isStillWanted: { true })

    XCTAssertEqual(requests.map(\.identifier), ["pane-status-p1", "pane-status-p1"])
    let first = try XCTUnwrap(requests.first?.content)
    XCTAssertEqual(first.title, "claude needs permission")
    XCTAssertEqual(first.subtitle, "api › server")
    XCTAssertEqual(first.body, "Run it?")
    XCTAssertEqual(first.categoryIdentifier, "pane-status")
    XCTAssertEqual(first.userInfo["pane_status_pane_id"] as? String, "p1")
    XCTAssertNil(first.sound)
    XCTAssertNotNil(requests.last?.content.sound)
    XCTAssertNil(requests.first?.trigger)
  }

  func testASoundOnlyNotificationIsPresentedWithoutABanner() async {
    var requests: [UNNotificationRequest] = []
    let service = service { requests.append($0) }
    for soundOnly in [true, false] {
      await service.notifyPaneStatus(
        title: "t", subtitle: "s", body: "b", paneID: "p1", sound: true, soundOnly: soundOnly,
        isStillWanted: { true })
    }
    XCTAssertEqual(
      requests.map { ImagePasteNotificationService.paneStatusPresentation($0.content) },
      [[.sound], [.banner, .list, .sound]])
  }

  func testNothingIsPostedWithoutPermission() async {
    var requests: [UNNotificationRequest] = []
    let service = service(status: .denied) { requests.append($0) }
    await service.notifyPaneStatus(
      title: "t", subtitle: "s", body: "b", paneID: "p1", sound: false, isStillWanted: { true })
    XCTAssertTrue(requests.isEmpty)
  }

  func testABannerWithdrawnWhileWaitingForPermissionIsNotPosted() async {
    var requests: [UNNotificationRequest] = []
    let service = service { requests.append($0) }
    await service.notifyPaneStatus(
      title: "t", subtitle: "s", body: "b", paneID: "p1", sound: false, isStillWanted: { false })
    XCTAssertTrue(requests.isEmpty)
  }

  func testClickIsBufferedUntilAHandlerBindsThenDeliveredDirectly() async throws {
    var requests: [UNNotificationRequest] = []
    let service = service { requests.append($0) }
    await service.notifyPaneStatus(
      title: "t", subtitle: "s", body: "b", paneID: "p1", sound: false, isStillWanted: { true })
    let response = try XCTUnwrap(
      ImagePasteNotificationService.paneStatusResponse(try XCTUnwrap(requests.first).content))
    XCTAssertEqual(response.paneID, "p1")

    service.receivePaneStatus(response)
    var received: [PaneStatusNotificationResponse] = []
    service.bindPaneStatusResponseHandler { received.append($0) }
    XCTAssertEqual(received, [response])

    service.receivePaneStatus(response)
    XCTAssertEqual(received.count, 2)
  }

  func testOtherNotificationsAreNotPaneStatusResponses() {
    let content = UNMutableNotificationContent()
    content.userInfo = ["pane_status_pane_id": "p1"]
    XCTAssertNil(ImagePasteNotificationService.paneStatusResponse(content))
    content.categoryIdentifier = "pane-status"
    content.userInfo = [:]
    XCTAssertNil(ImagePasteNotificationService.paneStatusResponse(content))
  }
}
