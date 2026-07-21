import AppKit
import IbudoCore
import IbudoDiffRuntime
import IbudoWebAssets
import XCTest

@MainActor
final class DiffRendererChangesHostedWebKitTests: XCTestCase {
  func testProductionSessionDeliversCurrentFileActionToNativeConsumer() async throws {
    _ = NSApplication.shared
    let identity = DiffRendererIdentity(
      requestID: "file-action-request", paneID: "file-action-pane",
      documentID: "file-action-document", generation: 1)
    let catalog = try DiffRendererAssetCatalog(bundle: Bundle(for: Self.self))
    let probe = DiffRendererRuntimeTeardownProbe()
    let consumer = ChangesHostedIntentConsumer()
    let session = DiffRendererWebKitRuntimeSession(
      paneID: identity.paneID,
      source: DiffRendererSchemeAssetSource(catalog: catalog),
      intentConsumer: consumer,
      teardownProbe: probe)
    try await session.render(makeDocument(identity: identity), identity: identity)
    let handler = try XCTUnwrap(probe.webView?.rendererEventHandler)

    handler(
      [
        "protocolVersion": 1, "requestID": identity.requestID, "paneID": identity.paneID,
        "documentID": identity.documentID, "generation": identity.generation,
        "eventID": "current-file-action-event", "event": "actionRequested",
        "payload": ["intent": ["type": "invokeFileAction", "actionID": "stage-untracked"]],
      ], true)

    let receivedAction = await consumer.waitForCount(1)
    XCTAssertTrue(receivedAction)
    let records = await consumer.records
    XCTAssertEqual(
      records.map(\.intent),
      [
        .invokeFileAction(DiffFileActionIntent(actionID: try DiffOpaqueActionID("stage-untracked")))
      ])
    await session.release()
  }

  func testPartialLanesUntrackedStageAndReadOnlyHunkNavigation() async throws {
    _ = NSApplication.shared
    let identity = DiffRendererIdentity(
      requestID: "changes-hosted-request", paneID: "changes-hosted-pane",
      documentID: "changes-hosted-document", generation: 1)
    let catalog = try DiffRendererAssetCatalog(bundle: Bundle(for: Self.self))
    let ready = expectation(description: "renderer ready")
    let shell = DiffRendererWebView(
      paneID: identity.paneID,
      rendererIdentity: identity,
      source: DiffRendererSchemeAssetSource(catalog: catalog))
    let consumer = ChangesHostedIntentConsumer()
    let transport = ChangesHostedTransport(webView: shell)
    let bridge = DiffRendererBridge(
      identity: identity,
      transport: transport,
      intentConsumer: consumer)
    shell.rendererEventHandler = { body, isMainFrame in
      Task { @MainActor in
        guard let data = try? JSONSerialization.data(withJSONObject: body),
          case .accepted(let event) = DiffBridgeValidator.decodeRendererEvent(
            data, isMainFrame: isMainFrame, current: await bridge.identity,
            currentFileActionIDs: [try! DiffOpaqueActionID("stage-untracked")])
        else { return }
        if event.event == .ready { ready.fulfill() }
        _ = await bridge.receiveEvent(event, isMainFrame: isMainFrame)
      }
    }
    let bootstrap = Task { try await bridge.bootstrap() }
    shell.load()
    await fulfillment(of: [ready], timeout: 15)
    try await bootstrap.value

    let document = try makeDocument(identity: identity)
    XCTAssertEqual(document.fileRail?.rows.count, 2)
    XCTAssertEqual(
      document.fileRail?.rows.filter { $0.path.rawValue == "Sources/App.swift" }.count, 1)
    XCTAssertEqual(
      document.files.filter { $0.displayPath == "Sources/App.swift" }.map(\.lane),
      [
        .staged, .unstaged,
      ])
    do {
      try await bridge.deliver(document)
    } catch {
      XCTFail(
        "Hosted document delivery failed during \(transport.lastOperation?.rawValue ?? "none"): \(error)"
      )
      return
    }
    let rendered = await waitUntil(shell) {
      """
      document.querySelectorAll('article').length === 3 &&
        document.querySelector('file-tree-container')?.shadowRoot
          ?.querySelector('[data-item-path="Sources/New.swift"]')
          ?.getAttribute('aria-selected') === 'true'
      """
    }
    XCTAssertTrue(rendered)

    let controlState =
      try await shell.evaluateJavaScript(
        """
        (() => ({
          previousHunk: !!document.querySelector('button[aria-label="Previous hunk"]'),
          nextHunk: !!document.querySelector('button[aria-label="Next hunk"]'),
          hunkMutation: [...document.querySelectorAll('button')].some((button) =>
            /stage hunk|unstage hunk/i.test(`${button.textContent} ${button.getAttribute('aria-label') ?? ''}`))
        }))()
        """) as? [String: Any]
    XCTAssertEqual(controlState?["previousHunk"] as? Bool, true)
    XCTAssertEqual(controlState?["nextHunk"] as? Bool, true)
    XCTAssertEqual(controlState?["hunkMutation"] as? Bool, false)

    _ = try await shell.evaluateJavaScript(
      """
      document.querySelector('button[aria-label="Previous hunk"]')?.click();
      document.querySelector('button[aria-label="Next hunk"]')?.click();
      true
      """)
    let receivedNavigation = await consumer.waitForCount(2)
    XCTAssertTrue(receivedNavigation)

    _ = try await shell.evaluateJavaScript(
      actionScript(identity: identity, eventID: "current-stage", generation: 1))
    let receivedStage = await consumer.waitForCount(3)
    XCTAssertTrue(receivedStage)
    _ = try await shell.evaluateJavaScript(
      actionScript(identity: identity, eventID: "stale-stage", generation: 0))
    try await Task.sleep(for: .milliseconds(50))

    let records = await consumer.records
    XCTAssertEqual(records.map(\.identity), [identity, identity, identity])
    XCTAssertEqual(
      records.map(\.intent),
      [
        .navigate(DiffNavigationIntent(target: .previousHunk)),
        .navigate(DiffNavigationIntent(target: .nextHunk)),
        .invokeFileAction(
          DiffFileActionIntent(actionID: try DiffOpaqueActionID("stage-untracked"))),
      ])
    try? await bridge.release()
    shell.detach()
  }

  private func actionScript(
    identity: DiffRendererIdentity,
    eventID: String,
    generation: Int
  ) -> String {
    """
    window.webkit.messageHandlers.ibudoDiffRenderer.postMessage({
      protocolVersion: 1,
      requestID: '\(identity.requestID)', paneID: '\(identity.paneID)',
      documentID: '\(identity.documentID)', generation: \(generation),
      eventID: '\(eventID)', event: 'actionRequested',
      payload: { intent: { type: 'invokeFileAction', actionID: 'stage-untracked' } }
    }); true
    """
  }

  private func waitUntil(
    _ shell: DiffRendererWebView,
    script: () -> String
  ) async -> Bool {
    for _ in 0..<150 {
      if (try? await shell.evaluateJavaScript(script())) as? Bool == true { return true }
      try? await Task.sleep(for: .milliseconds(20))
    }
    return false
  }

  private func makeDocument(identity: DiffRendererIdentity) throws -> DiffDocument {
    let partialPath = try RepositoryRelativePath("Sources/App.swift")
    let untrackedPath = try RepositoryRelativePath("Sources/New.swift")
    let rows = [
      try DiffFileRailRow(
        rowID: "partial-app", path: partialPath, status: .modified, stagedState: .partial,
        additions: 2, deletions: 1, isConflicted: false, isPending: false,
        contentState: .current, stageActionID: nil, unstageActionID: nil),
      try DiffFileRailRow(
        rowID: "untracked-new", path: untrackedPath, status: .added, stagedState: .unstaged,
        additions: 1, deletions: 0, isConflicted: false, isPending: false,
        contentState: .current, stageActionID: DiffOpaqueActionID("stage-untracked"),
        unstageActionID: nil),
    ]
    let files = [
      makeFile(id: "app-staged", path: partialPath.rawValue, lane: .staged),
      makeFile(id: "app-unstaged", path: partialPath.rawValue, lane: .unstaged),
      makeFile(id: "new-unstaged", path: untrackedPath.rawValue, lane: .unstaged, status: .added),
    ]
    return DiffDocument(
      documentID: identity.documentID, sourceKey: "changes-hosted", generation: identity.generation,
      files: files, summary: DiffDocumentSummary(filesChanged: 2, additions: 3, deletions: 1),
      renderPolicy: DiffRendererBridgeBudgets.default.renderPolicy,
      capabilities: DiffRendererCapabilities(navigation: true, fileAction: true),
      fileRail: try DiffFileRailSnapshot(rows: rows, selectedPath: untrackedPath))
  }

  private func makeFile(
    id: String,
    path: String,
    lane: DiffLaneIdentity,
    status: DiffFileStatus = .modified
  ) -> DiffFile {
    DiffFile(
      fileID: id, displayPath: path, oldDisplayPath: nil, status: status,
      stats: DiffStats(additions: 1, deletions: 0), language: "swift", isBinary: false,
      isGenerated: false, sizeClass: .normal, sizeReasons: [],
      hunks: [
        DiffHunk(
          hunkID: "hunk-\(id)", header: "@@ -0,0 +1 @@",
          oldRange: DiffRange(start: 0, count: 0), newRange: DiffRange(start: 1, count: 1),
          lines: [
            DiffLine(
              lineID: "line-\(id)", kind: .addition, oldLineNumber: nil,
              newLineNumber: 1, content: "let \(id.replacingOccurrences(of: "-", with: "_")) = true"
            )
          ])
      ], fallback: nil, lane: lane)
  }
}

private final class ChangesHostedTransport: DiffRendererTransport, @unchecked Sendable {
  private let transport: DiffRendererWebViewTransport
  private let lock = NSLock()
  private var recordedLastOperation: DiffRendererRequestOperation?

  var lastOperation: DiffRendererRequestOperation? { lock.withLock { recordedLastOperation } }

  @MainActor
  init(webView: DiffRendererWebView) {
    transport = DiffRendererWebViewTransport(webView: webView)
  }

  func configure(_ configuration: DiffRendererRuntimeConfiguration) async throws {
    try await transport.configure(configuration)
  }

  func beginSend(
    _ envelope: DiffRendererRequestEnvelope
  ) -> any DiffRendererTransportOperation {
    lock.withLock { recordedLastOperation = envelope.operation }
    return transport.beginSend(envelope)
  }
}

private actor ChangesHostedIntentConsumer: DiffRendererIntentConsuming {
  struct Record: Sendable, Equatable {
    let intent: DiffRendererIntent
    let identity: DiffRendererIdentity
  }

  private(set) var records: [Record] = []

  func consume(_ intent: DiffRendererIntent, identity: DiffRendererIdentity) {
    records.append(Record(intent: intent, identity: identity))
  }

  func waitForCount(_ count: Int) async -> Bool {
    for _ in 0..<150 {
      if records.count >= count { return true }
      await Task.yield()
    }
    return false
  }
}
