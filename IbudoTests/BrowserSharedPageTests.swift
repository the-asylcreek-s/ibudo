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

  func testOverlongLivePageDoesNotTriggerReplaceOrPoisonSharedRow() async throws {
    let transport = SessionPersistenceTransport(replies: [.mutation("second")])
    let writer = try makeWriter(transport)
    writer.seedSharedBaseline(try Self.rows(url: Self.shared))

    let overlong = "https://mine.example/" + String(
      repeating: "a", count: SessionBrowserPaneContextPayloadV1.maximumURLLength)
    let overlongRows = try Self.rows(url: overlong)

    try await save(overlongRows, on: writer)
    let submissions = await transport.submissions
    XCTAssertTrue(submissions.isEmpty)

    let stripped = try SessionViewStateRows.stripped(
      overlongRows, browserURLs: ["pane-browser": Self.shared])
    let decoded = SessionRestoreRowDecoder().decodeRows(stripped)
    let pane = try XCTUnwrap(decoded.panes.first { $0.id == "pane-browser" })
    guard case .browser(.restored(let context)) = pane.context else {
      return XCTFail("Expected restored browser context, got \(pane.context)")
    }
    XCTAssertEqual(context.currentURL?.absoluteString, Self.shared)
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

  func testPeerNavigationDuringPendingDebouncedWriteKeepsThisMacsPageAndPreviewScroll() async throws {
    let viewStateRoot = URL.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: viewStateRoot) }
    let stream = try await startViewerStream(viewStateRoot: viewStateRoot)
    defer { stream.graph.retire() }

    let pane = try peerBrowser(stream, at: BrowserSharedPageTests.shared)
    let preview = try StreamFixtures.preview(stream.peer)
    try await stream.sendPeerChange()

    let savedScroll = FilePreviewScrollPosition(line: 42, column: 3, verticalOffset: 120)
    var previewRecord = try XCTUnwrap(
      stream.tab("tab-a")?.paneContents.first { $0.id == preview })
    previewRecord.filePreviewContext?.scroll = savedScroll
    _ = stream.graph.workspaceStore.selectedTabStore.replacePaneContent(
      preview, with: previewRecord, in: "tab-a")

    let record = try XCTUnwrap(stream.tab("tab-a")?.paneContents.first { $0.id == pane })
    let handle = try XCTUnwrap(
      stream.graph.browser.runtimeStore.prepareHandle(
        BrowserRuntimeRequest(paneContentID: pane, context: try XCTUnwrap(record.browserContext))
      ).handle)
    let webView = try XCTUnwrap(handle.webView as? TestBrowserWebView)

    // This Mac loads its own page, scheduling a debounced write. Do not wait for it to clear.
    BrowserSharedPageTests.commit(BrowserSharedPageTests.mine, on: webView, handle: handle)
    XCTAssertTrue(stream.graph.sessionPersistenceCoordinator.hasPendingDebouncedWrite)

    // A peer points the pane elsewhere while the debounced write is still pending.
    var peerRecord = try XCTUnwrap(
      stream.peer.selectedTabStore.tabs.first { $0.id == "tab-a" }?.paneContents.first { $0.id == pane })
    peerRecord.browserContext?.currentURL = URL(string: "https://peer.example/c")
    _ = stream.peer.selectedTabStore.replacePaneContent(pane, with: peerRecord, in: "tab-a")
    try await stream.sendPeerChange()

    let kept = try XCTUnwrap(stream.tab("tab-a")?.paneContents.first { $0.id == pane })
    XCTAssertEqual(kept.browserContext?.currentURL?.absoluteString, BrowserSharedPageTests.mine)
    XCTAssertEqual(kept.browserContext?.title, "Mine")

    let keptPreview = try XCTUnwrap(stream.tab("tab-a")?.paneContents.first { $0.id == preview })
    XCTAssertEqual(keptPreview.filePreviewContext?.scroll, savedScroll)

    let reloaded = SessionViewStateStore(root: viewStateRoot, serverID: stream.graph.serverID)
      .load(try BrowserSharedPageTests.rows(url: "https://peer.example/c"))
    let state = SessionViewStateRows.extract(reloaded)
    // Also verify the persisted view-state file directly for this pane.
    let key = stream.graph.serverID.utf8.map { String(format: "%02x", $0) }.joined()
    let fileURL = viewStateRoot
      .appendingPathComponent("session-view-state", isDirectory: true)
      .appendingPathComponent("\(key).json", isDirectory: false)
    let persisted = try JSONDecoder().decode(SessionViewState.self, from: Data(contentsOf: fileURL))
    XCTAssertEqual(persisted.browsers[pane.rawValue]?.url.absoluteString, BrowserSharedPageTests.mine)
    _ = state
  }

  func testStartupWithSavedPageDifferentFromSharedSendsNoReplaceAndPreservesSharedURL() async throws {
    let sharedRows = try BrowserSharedPageTests.rows(url: BrowserSharedPageTests.shared)
    let viewStateRoot = URL.temporaryDirectory.appendingPathComponent(
      UUID().uuidString, isDirectory: true)
    addTeardownBlock { try? FileManager.default.removeItem(at: viewStateRoot) }

    // Seed this Mac's saved view state with a different page than the server's shared page.
    let owner = OwnerPaneService(rows: sharedRows, liveLayout: true, advertisesSessionStream: true)
    let seed = SessionViewStateStore(root: viewStateRoot, serverID: owner.identity.serverID)
    _ = seed.load(sharedRows)
    seed.capture(try BrowserSharedPageTests.rows(url: BrowserSharedPageTests.mine))

    // Consequence 1: once observation starts, an unrelated save sends no replace.
    let loaded = try await load(owner)
    let graph = try makeGraph(loaded, viewStateRoot: viewStateRoot)
    defer { graph.retire() }
    let sources = StreamSources()
    graph.observeLayout(
      loaded: loaded.layout, isCurrent: { true }, reload: { XCTFail("\($0)") },
      streamSource: { sources.make() })
    try await eventually { sources.count == 1 }
    sources.continuations[0].yield(
      StreamFixtures.snapshot(
        identity: owner.identity, rows: sharedRows, sequence: 1, revision: "initial"))
    try await eventually { graph.sessionWriter.streamBinding?.applier.mirror.sequence == 1 }

    // Flush a capture where nothing shared changed.
    graph.sessionPersistenceCoordinator.scheduleDebouncedWrite(reason: "unrelated_local")
    graph.sessionPersistenceCoordinator.flush(reason: "unrelated_local_flush")
    try await Task.sleep(for: .milliseconds(50))
    let observedSubmissions = await owner.layout.submissions.filter { $0.method == "replace" }
    XCTAssertTrue(
      observedSubmissions.isEmpty,
      "Expected no replace when nothing shared changed, got \(observedSubmissions.count)")

    // Consequence 2: a replace before observation starts (or without live layout) carries the
    // server's shared URL, never this Mac's overlaid page.
    let noLiveOwner = OwnerPaneService(rows: sharedRows, liveLayout: false)
    let seedNoLive = SessionViewStateStore(
      root: viewStateRoot, serverID: noLiveOwner.identity.serverID)
    _ = seedNoLive.load(sharedRows)
    seedNoLive.capture(try BrowserSharedPageTests.rows(url: BrowserSharedPageTests.mine))

    let noLiveLoaded = try await load(noLiveOwner)
    let noLiveGraph = try makeGraph(noLiveLoaded, viewStateRoot: viewStateRoot)
    defer { noLiveGraph.retire() }

    // Make a shared edit (rename the tab) before any observation.
    _ = noLiveGraph.workspaceStore.selectedTabStore.renameTab("tab-a", title: "Renamed")
    noLiveGraph.sessionPersistenceCoordinator.flush(reason: "shared_edit")
    try await eventually {
      await noLiveOwner.layout.submissions.contains { $0.method == "replace" }
    }
    let replaceSubmission = await noLiveOwner.layout.submissions.first { $0.method == "replace" }
    let paneRow = try XCTUnwrap(
      replaceSubmission?.snapshot?.storageRows.paneTabs.first { $0.id == "pane-browser" })
    let payload = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(paneRow.payload.utf8)) as? [String: Any])
    let sentURL = (payload["browserContext"] as? [String: Any])?["currentURL"] as? String
    XCTAssertEqual(sentURL, BrowserSharedPageTests.shared)
  }
}
