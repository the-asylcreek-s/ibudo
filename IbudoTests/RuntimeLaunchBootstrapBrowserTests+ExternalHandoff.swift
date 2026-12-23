import Foundation
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import XCTest

@MainActor
extension RuntimeLaunchBootstrapBrowserTests {
  func testTargetedExternalSchemeOpenURLValidatesTargetBeforeHandoff() async throws {
    var openedURLs: [URL] = []
    let runtime = try Self.runtime(browserExternalOpenURL: { url in
      openedURLs.append(url)
      return true
    })
    let tabID = runtime.workspaceTabStore.selectedTabID
    let terminal = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.paneContents.first)
    let browser = try await prepareBrowserPane(in: runtime)

    XCTAssertUnavailableDiagnostic(
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "browser.open_url",
          payload: [
            "url": .string("mailto:missing@example.com"),
            "workspace_tab_id": .string(tabID.rawValue),
            "pane_id": .string("missing-pane"),
          ]),
        context: runtime.currentActionContext()),
      "browser_target_missing")
    XCTAssertUnavailableDiagnostic(
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "browser.open_url",
          payload: [
            "url": .string("mailto:terminal@example.com"),
            "workspace_tab_id": .string(tabID.rawValue),
            "pane_id": .string(terminal.id.rawValue),
          ]),
        context: runtime.currentActionContext()),
      "browser_target_not_browser")
    XCTAssertUnavailableDiagnostic(
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "browser.open_url",
          payload: [
            "url": .string("mailto:moved@example.com"),
            "workspace_tab_id": .string("other-tab"),
            "pane_id": .string(browser.id.rawValue),
          ]),
        context: runtime.currentActionContext()),
      "browser_target_tab_mismatch")
    XCTAssertTrue(openedURLs.isEmpty)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        ActionRequest(
          id: "browser.open_url",
          payload: [
            "url": .string("mailto:valid@example.com"),
            "workspace_tab_id": .string(tabID.rawValue),
            "pane_id": .string(browser.id.rawValue),
          ]),
        context: runtime.currentActionContext()),
      .succeeded(ActionDispatchReceipt(actionID: "browser.open_url")))
    XCTAssertEqual(openedURLs.map(\.absoluteString), ["mailto:valid@example.com"])
  }

  func testExternalOpenUsesTheRelayedURLAndDeclinesOneThatCannotBeRelayed() throws {
    var opened: [String] = []
    var recorded: [(String, BrowserExternalOpenResult)] = []
    var relayed: RelayedURL = .failed
    let opener = BrowserExternalURLOpener(
      openURL: {
        opened.append($0.absoluteString)
        return true
      },
      localURL: { _, _ in relayed },
      record: { recorded.append(($0.url.absoluteString, $1)) })
    let request = BrowserExternalOpenRequest(
      url: try XCTUnwrap(URL(string: "http://localhost:3000/")),
      source: .browserPane(PaneContentID("pane")), disposition: .newWindow)

    XCTAssertEqual(opener.openFromPageContent(request), .declined)
    XCTAssertEqual(opened, [])
    relayed = .relayed(try XCTUnwrap(URL(string: "http://localhost:50000/")))
    XCTAssertEqual(opener.openFromPageContent(request), .accepted)

    XCTAssertEqual(opened, ["http://localhost:50000/"])
    XCTAssertEqual(recorded.map(\.0), ["http://localhost:3000/", "http://localhost:3000/"])
    XCTAssertEqual(recorded.map(\.1), [.declined, .accepted])
  }

  func testPageContentAppLaunchRequiresConfirmation() throws {
    var confirmed: [String] = []
    var opened: [String] = []
    var answer = false
    var clock = Date(timeIntervalSince1970: 0)
    let opener = BrowserExternalURLOpener(
      openURL: { opened.append($0.absoluteString); return true },
      confirmAppLaunch: { confirmed.append($0.absoluteString); return answer },
      now: { clock })
    func request(_ raw: String) throws -> BrowserExternalOpenRequest {
      BrowserExternalOpenRequest(
        url: try XCTUnwrap(URL(string: raw)), source: .browserPane(PaneContentID("pane")),
        disposition: .externalScheme)
    }

    XCTAssertEqual(opener.openFromPageContent(try request("zoommtg://join")), .declined)
    answer = true
    clock += BrowserExternalURLOpener.silenceAfterCancel
    XCTAssertEqual(opener.openFromPageContent(try request("zoommtg://join")), .accepted)
    XCTAssertEqual(opener.openFromPageContent(try request("https://example.com")), .accepted)
    XCTAssertEqual(opener.open(try request("mailto:user@example.com")), .accepted)

    XCTAssertEqual(confirmed, ["zoommtg://join", "zoommtg://join"])
    XCTAssertEqual(opened, ["zoommtg://join", "https://example.com", "mailto:user@example.com"])
  }

  func testPageContentAppLaunchDropsRequestsWhilePaneConfirmationIsPending() throws {
    let request = BrowserExternalOpenRequest(
      url: try XCTUnwrap(URL(string: "zoommtg://join")),
      source: .browserPane(PaneContentID("pane")),
      disposition: .externalScheme)
    var duringConfirmation: (@MainActor () -> Void)?
    var confirmationCount = 0
    var openCount = 0
    let opener = BrowserExternalURLOpener(
      openURL: { _ in openCount += 1; return true },
      confirmAppLaunch: { _ in
        confirmationCount += 1
        let callback = duringConfirmation
        duringConfirmation = nil
        callback?()
        return true
      })
    let otherPane = BrowserExternalOpenRequest(
      url: request.url, source: .browserPane(PaneContentID("other-pane")),
      disposition: .externalScheme)
    duringConfirmation = {
      XCTAssertEqual(opener.openFromPageContent(request), .declined)
      XCTAssertEqual(opener.openFromPageContent(otherPane), .declined)
      XCTAssertEqual(openCount, 0)
    }

    XCTAssertEqual(opener.openFromPageContent(request), .accepted)
    XCTAssertEqual(opener.openFromPageContent(request), .accepted)
    XCTAssertEqual(confirmationCount, 2)
    XCTAssertEqual(openCount, 2)
  }

  func testPageContentAppLaunchStaysSilentWhileACancelledPageRetries() throws {
    func request(_ pane: String) throws -> BrowserExternalOpenRequest {
      BrowserExternalOpenRequest(
        url: try XCTUnwrap(URL(string: "zoommtg://join")), source: .browserPane(PaneContentID(pane)),
        disposition: .externalScheme)
    }
    var clock = Date(timeIntervalSince1970: 0)
    var confirmationCount = 0
    let opener = BrowserExternalURLOpener(
      openURL: { _ in true },
      confirmAppLaunch: { _ in confirmationCount += 1; return false },
      now: { clock })
    let window = BrowserExternalURLOpener.silenceAfterCancel

    XCTAssertEqual(opener.openFromPageContent(try request("pane")), .declined)
    for _ in 0..<3 {
      clock += window - 1
      XCTAssertEqual(opener.openFromPageContent(try request("pane")), .declined)
    }
    XCTAssertEqual(confirmationCount, 1, "retries inside the window must not prompt")

    XCTAssertEqual(opener.openFromPageContent(try request("other-pane")), .declined)
    XCTAssertEqual(confirmationCount, 2, "other panes still prompt")

    clock += window
    XCTAssertEqual(opener.openFromPageContent(try request("pane")), .declined)
    XCTAssertEqual(confirmationCount, 3, "the pane prompts again once it stops retrying")
  }
}

private func XCTAssertUnavailableDiagnostic(
  _ result: ActionDispatchResult,
  _ diagnosticCode: String,
  file: StaticString = #filePath,
  line: UInt = #line
) {
  guard case .unavailable(let unavailable) = result else {
    XCTFail("Expected unavailable result, got \(result)", file: file, line: line)
    return
  }
  XCTAssertEqual(unavailable.diagnosticCode, diagnosticCode, file: file, line: line)
}
