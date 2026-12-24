import IbudoCommands
import IbudoCore
import UserNotifications
import XCTest

@testable import IbudoAppShell

@MainActor
final class ComposerSendNotificationTests: XCTestCase {
  func testHiddenFailuresNotifyWithoutExposingDraftOrRawDiagnosticText() {
    var state = ComposerActionState(
      workspaceTabID: "tab", draft: ComposerDraft(bodyText: "private draft"),
      presentation: ComposerPresentationState(),
      targetAvailability: .unavailable(.noTerminalLikeTarget))
    let result = ActionDispatchResult.unavailable(ActionUnavailable(
      reason: "private path or draft", diagnosticCode: "no_terminal_like_target"))
    var messages: [String] = []
    ComposerActionHandlers.reportHiddenSendFailure(result, state: state) { messages.append($0) }
    XCTAssertEqual(messages, [
      "Focus an available terminal or SSH pane, then try again. Your draft has been kept."
    ])
    state.presentation.isVisible = true
    ComposerActionHandlers.reportHiddenSendFailure(result, state: state) { messages.append($0) }
    ComposerActionHandlers.reportHiddenSendFailure(
      .succeeded(ActionDispatchReceipt(actionID: "composer.send")), state: nil) { messages.append($0) }
    XCTAssertEqual(messages.count, 1)
  }

  func testNotificationUsesComposerCategoryAndDoesNotFallBackOnSuccess() async {
    var requests: [UNNotificationRequest] = []
    let service = ImagePasteNotificationService(client: .init(
      authorization: { .authorized }, requestAuthorization: { XCTFail("Already authorized"); return false },
      add: { requests.append($0) }))
    await service.notifyComposerFailure(message: "The paste target is not ready.") { _ in
      XCTFail("Successful notification must not also show an alert")
    }
    XCTAssertEqual(requests.count, 1)
    XCTAssertEqual(requests.first?.content.title, "Send Composer failed")
    XCTAssertEqual(requests.first?.content.body, "The paste target is not ready.")
    XCTAssertEqual(requests.first?.content.categoryIdentifier, "composer-send-failure")
    XCTAssertTrue(requests.first?.content.userInfo.isEmpty == true)
  }

  func testDeniedPermissionAndNotificationFailureUseVisibleFallback() async {
    enum Failure: Error { case delivery }
    for status: UNAuthorizationStatus in [.denied, .authorized] {
      var messages: [String] = []
      let service = ImagePasteNotificationService(client: .init(
        authorization: { status }, requestAuthorization: { false },
        add: { _ in
          XCTAssertEqual(status, .authorized)
          throw Failure.delivery
        }))
      await service.notifyComposerFailure(message: "Your draft has been kept.") { messages.append($0) }
      XCTAssertEqual(messages, ["Your draft has been kept."])
    }
  }
}

@MainActor
final class WorkspaceActionNotificationTests: XCTestCase {
  func testAnUnconfirmedCloseIsNotCalledAFailure() async {
    var titles: [String] = []
    let service = ImagePasteNotificationService(
      client: .init(
        authorization: { .authorized }, requestAuthorization: { true },
        add: { titles.append($0.content.title) }, canPresentBanner: { true }))
    await service.notifyCloseFailure(message: ImagePasteNotificationService.closeUnconfirmed)
    await service.notifyCloseFailure(message: "Cannot close the last pane.")
    XCTAssertEqual(titles, ["Close not confirmed", "Could not close"])
  }

  func testFailureIsSuppressedWhenWorkspaceChangesDuringSettingsRead() async {
    for bannersEnabled in [false, true] {
      var isShowing = true
      let service = ImagePasteNotificationService(client: .init(
        authorization: { .authorized },
        requestAuthorization: { XCTFail("Workspace failures do not request permission"); return false },
        add: { _ in XCTFail("Posted a banner for a hidden workspace") },
        canPresentBanner: {
          await Task.yield()
          isShowing = false
          return bannersEnabled
        }))

      await service.notifyCloseFailure(message: "The close could not be confirmed.",
        isStillShown: { isShowing },
        fallback: { _ in XCTFail("Showed an alert for a hidden workspace") })
      XCTAssertFalse(isShowing)
    }
  }
}

@MainActor
final class FileDownloadNotificationTests: XCTestCase {
  private func service(
    status: UNAuthorizationStatus, banners: Bool = true, requests: @escaping (UNNotificationRequest) -> Void
  ) -> ImagePasteNotificationService {
    ImagePasteNotificationService(client: .init(
      authorization: { status }, requestAuthorization: { false },
      add: { requests($0) }, canPresentBanner: { banners }))
  }

  func testSavedFilePostsShowInFinderCategoryWithItsPath() async throws {
    var requests: [UNNotificationRequest] = []
    await service(status: .authorized) { requests.append($0) }
      .notifyDownload(.saved(path: "/tmp/dl/report.pdf")) { _ in XCTFail("No alert expected") }
    let content = try XCTUnwrap(requests.first?.content)
    XCTAssertEqual(content.categoryIdentifier, "file-download")
    XCTAssertEqual(content.body, "report.pdf")
    let categories = ImagePasteNotificationService.fileDownloadNotificationCategories
    XCTAssertEqual(categories.first?.actions.map(\.identifier), ["file-download-show-in-finder"])
    XCTAssertEqual(
      ImagePasteNotificationService.downloadRevealURL(
        actionIdentifier: "file-download-show-in-finder", content: content),
      URL(fileURLWithPath: "/tmp/dl/report.pdf"))
    XCTAssertNil(
      ImagePasteNotificationService.downloadRevealURL(actionIdentifier: "other", content: content))
  }

  func testDisabledNotificationsAndFailuresReachTheAlertFallback() async {
    var outcomes: [FileDownloadOutcome] = []
    let failed = FileDownloadOutcome.failed(name: "a.bin", message: "The connection ended.")
    // Denied permission and disabled banners both end in the alert; so does a failure.
    for (status, banners, outcome) in [
      (UNAuthorizationStatus.denied, true, FileDownloadOutcome.saved(path: "/tmp/a.bin")),
      (.authorized, false, failed),
    ] {
      await service(status: status, banners: banners) { _ in XCTFail("Posted a banner") }
        .notifyDownload(outcome) { outcomes.append($0) }
    }
    XCTAssertEqual(outcomes, [.saved(path: "/tmp/a.bin"), failed])
  }
}
