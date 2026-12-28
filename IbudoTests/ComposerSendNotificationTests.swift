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

  func testAComposerFailureIsPostedWhileAway() async {
    var requests: [UNNotificationRequest] = []
    let service = ImagePasteNotificationService(client: .init(
      authorization: { .authorized }, requestAuthorization: { XCTFail("Already authorized"); return false },
      add: { requests.append($0) }), bell: BellStore())
    await service.notifyComposerFailure(message: "The paste target is not ready.")
    XCTAssertEqual(requests.count, 1)
    XCTAssertEqual(requests.first?.content.title, "Send Composer failed")
    XCTAssertEqual(requests.first?.content.body, "The paste target is not ready.")
    XCTAssertTrue(requests.first?.content.userInfo.isEmpty == true)
  }

  func testOnlyAnUnconfirmedSendKeepsARowWhileInFront() async {
    let bell = BellStore()
    let service = ImagePasteNotificationService(
      client: .init(
        authorization: { .authorized }, requestAuthorization: { true },
        add: { _ in XCTFail("Posted while in front") }),
      bell: bell)
    service.isInFront = { true }

    await service.notifyComposerFailure(message: "The composer draft is empty.")
    XCTAssertTrue(bell.items.isEmpty)
    await service.notifyComposerFailure(
      message: ComposerSendDiagnosticCode.pasteOutcomeUnknownMessage)
    XCTAssertEqual(bell.items.map(\.app), ["Send not confirmed"])
  }
}

@MainActor
final class WorkspaceActionNotificationTests: XCTestCase {
  func testAnUnconfirmedCloseIsNotCalledAFailure() async {
    var titles: [String] = []
    let service = ImagePasteNotificationService(
      client: .init(
        authorization: { .authorized }, requestAuthorization: { true },
        add: { titles.append($0.content.title) }), bell: BellStore())
    await service.notifyCloseFailure(message: ImagePasteNotificationService.closeUnconfirmed)
    await service.notifyCloseFailure(message: "Cannot close the last pane.")
    XCTAssertEqual(titles, ["Close not confirmed", "Could not close"])
  }

  func testAnUnconfirmedActionSaysWhyAndKeepsItsRowWhileInFront() async {
    let bell = BellStore()
    let service = ImagePasteNotificationService(
      client: .init(
        authorization: { .authorized }, requestAuthorization: { true },
        add: { _ in XCTFail("Posted while in front") }),
      bell: bell)
    service.isInFront = { true }

    await service.notifyGestureFailure(title: "Action failed", message: "No.", keepsRow: false)
    XCTAssertEqual(bell.words?.text, "No.")
    XCTAssertTrue(bell.items.isEmpty)

    await service.notifyGestureFailure(
      title: "Action not confirmed", message: "Check first.", keepsRow: true)
    XCTAssertEqual(bell.words?.text, "Check first.")
    XCTAssertEqual(bell.items.map(\.app), ["Action not confirmed"])
    XCTAssertEqual(bell.items.map(\.message), ["Check first."])
  }

  func testARepeatedRefusalWhileAwayReplacesTheEarlierOne() async {
    let bell = BellStore()
    var identifiers: [String] = []
    let service = ImagePasteNotificationService(
      client: .init(
        authorization: { .authorized }, requestAuthorization: { true },
        add: { identifiers.append($0.identifier) }),
      bell: bell)

    for _ in 0..<2 {
      await service.notifyGestureFailure(title: "Action failed", message: "No.", keepsRow: false)
    }

    XCTAssertEqual(identifiers.count, 2)
    XCTAssertEqual(Set(identifiers).count, 1)
    XCTAssertEqual(bell.items.map(\.message), ["No."])
  }
}

@MainActor
final class FileDownloadNotificationTests: XCTestCase {
  private func service(
    bell: BellStore, requests: @escaping (UNNotificationRequest) -> Void
  ) -> ImagePasteNotificationService {
    ImagePasteNotificationService(client: .init(
      authorization: { .authorized }, requestAuthorization: { false },
      add: { requests($0) }), bell: bell)
  }

  func testSavedFilePostsShowInFinderCategoryWithItsPath() async throws {
    var requests: [UNNotificationRequest] = []
    await service(bell: BellStore()) { requests.append($0) }
      .notifyDownload(.saved(path: "/tmp/dl/report.pdf"))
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

  func testASavedFileKeepsARowWhileInFront() async {
    let bell = BellStore()
    let service = service(bell: bell) { _ in XCTFail("Posted while in front") }
    service.isInFront = { true }

    await service.notifyDownload(.saved(path: "/tmp/dl/report.pdf"))

    XCTAssertEqual(bell.items.map(\.app), ["Download complete"])
    XCTAssertEqual(bell.items.map(\.message), ["report.pdf"])
  }
}
