import Foundation
import IbudoBrowserRuntime
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

/// A browser pane's row holds the page it was last pointed at. Each Mac keeps its own page, and
/// tells the server when it loads another.
@MainActor
final class BrowserSharedPageTests: XCTestCase {
  static let shared = "https://shared.example/a"
  static let mine = "https://mine.example/b"

  static func rows(url: String, tabTitle: String = "Tab 1") throws -> SessionRowSnapshot {
    try SessionRestoreFixture.rows(
      tabs: [
        SessionRestoreFixture.tabPayload(
          id: "tab-a", generatedTitle: tabTitle, focusedPaneID: "pane-browser")
      ],
      panes: [
        SessionRestoreFixture.panePayload(
          id: "pane-browser", tabID: "tab-a", kind: .browser, terminalContext: nil,
          browserContext: BrowserPaneContext(currentURL: URL(string: url)))
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: "tab-a", paneIDs: ["pane-browser"], slotIDs: ["slot-browser"])
      ])
  }

  static func commit(_ url: String, on webView: TestBrowserWebView, handle: BrowserRuntimeHandle) {
    webView.metadataHandler?(
      BrowserRuntimeMetadata(
        paneContentID: handle.paneContentID, profileID: .default,
        navigationGeneration: handle.navigationGeneration, url: URL(string: url), title: "Mine",
        isLoading: false, estimatedProgress: 1, canGoBack: false, canGoForward: false,
        committed: true))
  }

  static func setURL(_ url: String) -> RecordingCommandChannel.Sent {
    .init(operation: "browser.set_url", arguments: ["paneID": "pane-browser", "url": url])
  }

  private func makeWriter(_ transport: SessionPersistenceTransport) throws -> ServerSessionPersistence {
    ServerSessionPersistence(
      service: ServerSessionService(
        client: ServerServiceClient(transport: transport), identity: transport.identity,
        supportsLiveLayout: true),
      revision: "first", owner: .local(clientDatabase: try StorageTestFixture.migratedDatabase()))
  }

  private func save(_ rows: SessionRowSnapshot, on writer: ServerSessionPersistence) async throws {
    try await withCheckedThrowingContinuation { continuation in
      writer.enqueue(rows) { continuation.resume(with: $0) }
    }
  }

  private func pageInRow(_ rows: SessionRowSnapshot?) throws -> String? {
    let row = try XCTUnwrap(rows?.paneTabs.first { $0.id == "pane-browser" })
    let payload = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(row.payload.utf8)) as? [String: Any])
    return (payload["browserContext"] as? [String: Any])?["currentURL"] as? String
  }

  func testAWholeSessionReplaceNeverCarriesThisMacsPage() async throws {
    let transport = SessionPersistenceTransport(replies: [.mutation("second")])
    let writer = try makeWriter(transport)
    writer.seedSharedBaseline(try Self.rows(url: Self.shared))

    // This Mac moved to another page: nothing shared changed, so nothing is written.
    try await save(try Self.rows(url: Self.mine), on: writer)
    let untouched = await transport.submissions
    XCTAssertTrue(untouched.isEmpty)

    // A shared edit goes out with the shared page, not this Mac's.
    try await save(try Self.rows(url: Self.mine, tabTitle: "Tab 2"), on: writer)
    let submissions = await transport.submissions
    XCTAssertEqual(submissions.map(\.method), ["replace"])
    XCTAssertEqual(try pageInRow(submissions.first?.snapshot?.storageRows), Self.shared)
  }

  func testClosingAndReopeningRestoresThisMacsOwnPage() throws {
    let root = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    let shared = try Self.rows(url: Self.shared)

    let first = SessionViewStateStore(root: root, serverID: "owner")
    _ = first.load(shared)
    first.capture(try Self.rows(url: Self.mine))

    let reopened = SessionViewStateStore(root: root, serverID: "owner").load(shared)
    XCTAssertEqual(try pageInRow(reopened), Self.mine)
  }

  func testOnePageLoadSendsOneCommandWithTheOwnersURL() async throws {
    let sent = SentURLs()
    let writer = BrowserSharedURLWriter(
      sender: { { _, url in sent.urls.append(url) } },
      ownerURL: { URL(string: $0.absoluteString.replacingOccurrences(of: ":50000", with: ":3000"))! })
    let factory = TestBrowserWebViewFactory()
    let store = BrowserRuntimeStore(
      webViewFactory: factory, urlDidCommit: writer.urlDidCommit)
    let handle = try XCTUnwrap(
      store.prepareHandle(
        BrowserRuntimeRequest(
          paneContentID: "pane-browser",
          context: BrowserPaneContext(currentURL: URL(string: "http://127.0.0.1:50000/start")))
      ).handle)
    let webView = try XCTUnwrap(factory.webViews.first)

    for url in ["http://127.0.0.1:50000/next", "http://127.0.0.1:50000/next", "about:blank"] {
      Self.commit(url, on: webView, handle: handle)
    }
    try await eventually { sent.urls.count == 1 }
    try await Task.sleep(for: .milliseconds(50))

    XCTAssertEqual(sent.urls.map(\.absoluteString), ["http://127.0.0.1:3000/next"])
  }

  func testTheOwnersCommittedPageGoesToTheServer() async throws {
    let transport = SessionPersistenceTransport(replies: [])
    let writer = try makeWriter(transport)
    let channel = RecordingCommandChannel.install(on: writer)
    let factory = TestBrowserWebViewFactory()
    let database = try StorageTestFixture.migratedDatabase()
    let plan = try SessionRestorePlanner(defaultTerminalCWD: "/repo")
      .plan(from: try Self.rows(url: Self.shared), restoreOnStartup: .lastSession)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      localServer: LocalServerService(socketPath: "/nonexistent/browser-url-ibudo-test.sock"),
      filesServices: .localFixture, configuration: nil, database: database, restorePlan: plan,
      serverSessionPersistence: writer,
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingSessionRestoreTerminalAdapter() },
      browserWebViewFactory: factory)
    let handle = try XCTUnwrap(
      runtime.browserRuntimeStore.prepareHandle(
        BrowserRuntimeRequest(
          paneContentID: "pane-browser",
          context: BrowserPaneContext(currentURL: URL(string: Self.shared)))
      ).handle)

    Self.commit(Self.mine, on: try XCTUnwrap(factory.webViews.first), handle: handle)

    try await eventually { channel.sent.count == 1 }
    XCTAssertEqual(channel.sent, [Self.setURL(Self.mine)])
  }
}

@MainActor
private final class SentURLs {
  var urls: [URL] = []
}

@MainActor
extension ForwardedPaneOwnershipTests {
  private func peerBrowser(
    _ stream: ViewerStream, at url: String
  ) throws -> PaneContentID {
    guard
      case .created(let pane) = stream.peer.selectedTabStore.createBrowserPane(
        context: BrowserPaneContext(currentURL: URL(string: url)), in: "tab-a")
    else {
      XCTFail("Could not add a peer browser pane")
      throw CancellationError()
    }
    return pane
  }

  func testAViewersCommittedPageGoesToTheServerAndAPeerNavigatingLeavesItAlone() async throws {
    let stream = try await startViewerStream()
    defer { stream.graph.retire() }
    let channel = RecordingCommandChannel.attach(
      to: try XCTUnwrap(stream.graph.sessionWriter.sessionCommands))
    let pane = try peerBrowser(stream, at: BrowserSharedPageTests.shared)
    try await stream.sendPeerChange()
    let record = try XCTUnwrap(
      stream.tab("tab-a")?.paneContents.first { $0.id == pane })
    let handle = try XCTUnwrap(
      stream.graph.browser.runtimeStore.prepareHandle(
        BrowserRuntimeRequest(paneContentID: pane, context: try XCTUnwrap(record.browserContext))
      ).handle)
    let webView = try XCTUnwrap(handle.webView as? TestBrowserWebView)

    // This Mac loads its own page: the server hears of it.
    BrowserSharedPageTests.commit(BrowserSharedPageTests.mine, on: webView, handle: handle)
    try await eventually { channel.sent.count == 1 }
    XCTAssertEqual(
      channel.sent,
      [.init(operation: "browser.set_url", arguments: ["paneID": pane.rawValue, "url": BrowserSharedPageTests.mine])])
    try await eventually { !stream.graph.sessionPersistenceCoordinator.hasPendingDebouncedWrite }

    // A peer points the pane elsewhere: this Mac's page, title and load stay.
    var peerRecord = try XCTUnwrap(
      stream.peer.selectedTabStore.tabs.first { $0.id == "tab-a" }?.paneContents.first { $0.id == pane })
    peerRecord.browserContext?.currentURL = URL(string: "https://peer.example/c")
    _ = stream.peer.selectedTabStore.replacePaneContent(pane, with: peerRecord, in: "tab-a")
    try await stream.sendPeerChange()

    let kept = try XCTUnwrap(stream.tab("tab-a")?.paneContents.first { $0.id == pane })
    XCTAssertEqual(kept.browserContext?.currentURL?.absoluteString, BrowserSharedPageTests.mine)
    XCTAssertEqual(kept.browserContext?.title, "Mine")
    XCTAssertTrue(kept.effectiveTitle.contains("Mine"), kept.effectiveTitle)
    XCTAssertEqual(webView.loadCount, 1)
    XCTAssertEqual(channel.sent.count, 1)
  }
}
