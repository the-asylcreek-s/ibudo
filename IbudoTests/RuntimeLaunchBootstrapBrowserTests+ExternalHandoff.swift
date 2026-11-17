import Foundation
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import XCTest

@MainActor
extension RuntimeLaunchBootstrapBrowserTests {
  func testTargetedExternalSchemeOpenURLValidatesTargetBeforeHandoff() throws {
    var openedURLs: [URL] = []
    let runtime = try Self.runtime(browserExternalOpenURL: { url in
      openedURLs.append(url)
      return true
    })
    let tabID = runtime.workspaceTabStore.selectedTabID
    let terminal = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.paneContents.first)
    let browser = try prepareBrowserPane(in: runtime)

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

  func testPageContentAppLaunchRequiresConfirmation() throws {
    var confirmed: [String] = []
    var opened: [String] = []
    var answer = false
    let opener = BrowserExternalURLOpener(
      openURL: { opened.append($0.absoluteString); return true },
      confirmAppLaunch: { confirmed.append($0.absoluteString); return answer })
    func request(_ raw: String) throws -> BrowserExternalOpenRequest {
      BrowserExternalOpenRequest(
        url: try XCTUnwrap(URL(string: raw)), source: .browserPane(PaneContentID("pane")),
        disposition: .externalScheme)
    }

    XCTAssertEqual(opener.openFromPageContent(try request("zoommtg://join")), .declined)
    answer = true
    XCTAssertEqual(opener.openFromPageContent(try request("zoommtg://join")), .accepted)
    XCTAssertEqual(opener.openFromPageContent(try request("https://example.com")), .accepted)
    XCTAssertEqual(opener.open(try request("mailto:user@example.com")), .accepted)

    XCTAssertEqual(confirmed, ["zoommtg://join", "zoommtg://join"])
    XCTAssertEqual(opened, ["zoommtg://join", "https://example.com", "mailto:user@example.com"])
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
