import AppKit
import Foundation
import IbudoCore
import IbudoDiffRuntime
import IbudoWebAssets
import XCTest

@MainActor
final class DiffRendererBridgeWebKitTests: XCTestCase {
  func testFileRailDegradationEmitsBoundedNativeTrace() async throws {
    _ = NSApplication.shared
    let identity = DiffRendererIdentity(
      requestID: "rail-request", paneID: "rail-pane",
      documentID: "rail-document", generation: 1)
    let catalog = try DiffRendererAssetCatalog(bundle: Bundle(for: Self.self))
    let probe = DiffRendererRuntimeTeardownProbe()
    let recorder = LockedDiagnosticEvents()
    let factory = CapturingWebKitRuntimeSessionFactory(
      source: DiffRendererSchemeAssetSource(catalog: catalog),
      probe: probe,
      diagnostics: DiffRendererDiagnostics(recorder: recorder.record)
    )
    let handle = DiffRendererRuntimeHandle(paneID: identity.paneID, sessionFactory: factory)
    try await handle.render(
      document(identity: identity, fileCount: 1), requestID: identity.requestID)
    let handler = try XCTUnwrap(probe.webView?.rendererEventHandler)

    handler(
      [
        "protocolVersion": 1,
        "requestID": identity.requestID,
        "paneID": identity.paneID,
        "documentID": identity.documentID,
        "generation": identity.generation,
        "eventID": "rail-degraded",
        "event": "renderProgress",
        "payload": [
          "progress": ["phase": "degraded", "completedItems": 0, "totalItems": NSNull()],
          "degradedCode": "fileRailUnavailable",
        ],
      ],
      true
    )
    for _ in 0..<100 where recorder.events.last?.failureCode != "fileRailUnavailable" {
      await Task.yield()
    }

    let event = try XCTUnwrap(recorder.events.last)
    XCTAssertEqual(event.phase, .progress)
    XCTAssertEqual(event.failureCode, "fileRailUnavailable")
    XCTAssertEqual(event.requestID, identity.requestID)
    XCTAssertEqual(event.documentID, identity.documentID)
    XCTAssertFalse(String(describing: event).contains("Sources/App.swift"))
    await handle.release()
  }

  func testWorkerFailureKeepsCurrentAndSuccessorGenerationsReady() async throws {
    _ = NSApplication.shared
    let first = DiffRendererIdentity(
      requestID: "failure-request-1", paneID: "failure-pane",
      documentID: "failure-document-1", generation: 1)
    let catalog = try DiffRendererAssetCatalog(bundle: Bundle(for: Self.self))
    let probe = DiffRendererRuntimeTeardownProbe()
    let factory = CapturingWebKitRuntimeSessionFactory(
      source: DiffRendererSchemeAssetSource(catalog: catalog), probe: probe)
    let handle = DiffRendererRuntimeHandle(paneID: first.paneID, sessionFactory: factory)
    try await handle.render(document(identity: first, fileCount: 1), requestID: first.requestID)
    let handler = try XCTUnwrap(probe.webView?.rendererEventHandler)

    handler(renderFailedEvent(identity: first, eventID: "failure-current"), true)
    for _ in 0..<20 { await Task.yield() }
    XCTAssertEqual(handle.state, .ready)

    handler(
      renderFailedEvent(
        identity: first, eventID: "fatal-current",
        code: DiffRendererFailureCode.renderFailed.rawValue),
      true)
    for _ in 0..<100 where handle.state != .degraded(.rendererFailed) { await Task.yield() }
    XCTAssertEqual(handle.state, .degraded(.rendererFailed))

    let second = DiffRendererIdentity(
      requestID: "failure-request-2", paneID: first.paneID,
      documentID: "failure-document-2", generation: 2)
    try await handle.render(document(identity: second, fileCount: 1), requestID: second.requestID)
    handler(
      renderFailedEvent(
        identity: first, eventID: "fatal-stale", code: DiffRendererFailureCode.renderFailed.rawValue
      ),
      true)
    for _ in 0..<20 { await Task.yield() }
    XCTAssertEqual(handle.state, .ready)
    await handle.release()
  }

  func testReleaseMakesRendererTerminalAndDropsNativeOwners() async throws {
    _ = NSApplication.shared
    let identity = DiffRendererIdentity(
      requestID: "release-request",
      paneID: "release-pane",
      documentID: "release-document",
      generation: 1
    )
    let catalog = try DiffRendererAssetCatalog(bundle: Bundle(for: Self.self))
    let probe = DiffRendererRuntimeTeardownProbe()
    let eventBarrier = CancellableEventTaskBarrier()
    var factory: CapturingWebKitRuntimeSessionFactory? = CapturingWebKitRuntimeSessionFactory(
      source: DiffRendererSchemeAssetSource(catalog: catalog),
      probe: probe,
      eventTaskBarrier: { await eventBarrier.waitIfArmed() }
    )
    var handle: DiffRendererRuntimeHandle? = DiffRendererRuntimeHandle(
      paneID: identity.paneID,
      sessionFactory: try XCTUnwrap(factory)
    )
    weak var weakHandle: DiffRendererRuntimeHandle?
    weakHandle = handle
    try await handle?.render(
      document(identity: identity, fileCount: 1), requestID: identity.requestID)
    weak var weakSession: DiffRendererWebKitRuntimeSession?
    weakSession = factory?.session
    weak var weakHostView: NSView?
    weakHostView = handle?.hostView
    var shell = probe.webView
    let lateEventHandler = shell?.rendererEventHandler
    eventBarrier.arm()
    lateEventHandler?(rendererEvent(identity: identity, eventID: "in-flight"), true)
    await eventBarrier.waitUntilSuspended()
    let acceptedBeforeRelease = probe.rendererEventsAccepted

    do {
      let releaseHandle = try XCTUnwrap(handle)
      async let firstRelease: Void = releaseHandle.release()
      async let secondRelease: Void = releaseHandle.release()
      await firstRelease
      await secondRelease
    }
    let lateRequest = DiffRendererRequestEnvelope(
      protocolVersion: .current,
      requestID: identity.requestID,
      paneID: identity.paneID,
      documentID: identity.documentID,
      generation: identity.generation,
      sequence: 99,
      operation: .completeDocument
    )
    do {
      _ = try await shell?.dispatch(lateRequest)
      XCTFail("Detached renderer accepted a late request")
    } catch {
      XCTAssertEqual(error as? DiffRendererBridgeError, .superseded)
    }
    XCTAssertTrue(probe.bridgeReleased)
    XCTAssertTrue(probe.eventTasksDrained)
    XCTAssertGreaterThanOrEqual(probe.webLifecycleSnapshot?.workerPoolReleaseCount ?? 0, 1)
    XCTAssertEqual(probe.rendererEventsAccepted, acceptedBeforeRelease)
    XCTAssertTrue(probe.webViewTeardownState?.isDetached == true)
    XCTAssertTrue(probe.webViewTeardownState?.navigationDelegateDetached == true)
    XCTAssertTrue(probe.webViewTeardownState?.uiDelegateDetached == true)
    XCTAssertTrue(probe.webViewTeardownState?.messageHandlerDetached == true)
    lateEventHandler?(rendererEvent(identity: identity, eventID: "late"), true)
    for _ in 0..<10 { await Task.yield() }
    XCTAssertEqual(probe.rendererEventsAccepted, acceptedBeforeRelease)

    shell = nil
    factory?.session = nil
    factory = nil
    handle = nil
    for _ in 0..<10 { await Task.yield() }

    XCTAssertNil(weakHandle)
    XCTAssertNil(weakSession)
    XCTAssertNil(probe.webView)
    XCTAssertNil(weakHostView)
  }

  func testReleaseDetachesWithinBoundWhenInjectedSnapshotStalls() async throws {
    _ = NSApplication.shared
    let identity = DiffRendererIdentity(
      requestID: "stuck-snapshot-request",
      paneID: "stuck-snapshot-pane",
      documentID: "stuck-snapshot-document",
      generation: 1
    )
    let catalog = try DiffRendererAssetCatalog(bundle: Bundle(for: Self.self))
    let probe = DiffRendererRuntimeTeardownProbe()
    let suspension = SnapshotSuspension()
    var factory: CapturingWebKitRuntimeSessionFactory? = CapturingWebKitRuntimeSessionFactory(
      source: DiffRendererSchemeAssetSource(catalog: catalog),
      probe: probe,
      snapshotProvider: {
        await suspension.suspend()
        return nil
      }
    )
    var handle: DiffRendererRuntimeHandle? = DiffRendererRuntimeHandle(
      paneID: identity.paneID,
      sessionFactory: try XCTUnwrap(factory)
    )
    try await handle?.render(
      document(identity: identity, fileCount: 1), requestID: identity.requestID)
    weak var weakHandle = handle
    weak var weakSession = factory?.session
    weak var weakWrapper = probe.webView
    weak var weakHost = handle?.hostView

    let release = Task { await handle?.release() }
    await suspension.waitUntilSuspended()
    await release.value

    XCTAssertEqual(handle?.state, .released)
    XCTAssertTrue(probe.webViewTeardownState?.isDetached == true)
    XCTAssertNil(handle?.hostView)
    let recordedSnapshot = probe.webLifecycleSnapshot
    factory?.session = nil
    factory = nil
    handle = nil
    for _ in 0..<10 { await Task.yield() }
    XCTAssertNil(weakHandle)
    XCTAssertNil(weakSession)
    XCTAssertNil(weakWrapper)
    XCTAssertNil(weakHost)
    suspension.resume()
    for _ in 0..<10 { await Task.yield() }
    XCTAssertEqual(probe.webLifecycleSnapshot, recordedSnapshot)
  }

  func testReleaseDetachesWithinBoundWhenEventTaskStalls() async throws {
    _ = NSApplication.shared
    let identity = DiffRendererIdentity(
      requestID: "stuck-event-request",
      paneID: "stuck-event-pane",
      documentID: "stuck-event-document",
      generation: 1
    )
    let catalog = try DiffRendererAssetCatalog(bundle: Bundle(for: Self.self))
    let probe = DiffRendererRuntimeTeardownProbe()
    let barrier = StuckEventTaskBarrier()
    var factory: CapturingWebKitRuntimeSessionFactory? = CapturingWebKitRuntimeSessionFactory(
      source: DiffRendererSchemeAssetSource(catalog: catalog),
      probe: probe,
      eventTaskBarrier: { await barrier.waitIfArmed() }
    )
    var handle: DiffRendererRuntimeHandle? = DiffRendererRuntimeHandle(
      paneID: identity.paneID,
      sessionFactory: try XCTUnwrap(factory)
    )
    try await handle?.render(
      document(identity: identity, fileCount: 1), requestID: identity.requestID)
    weak var weakHandle = handle
    weak var weakSession = factory?.session
    weak var weakWrapper = probe.webView
    weak var weakHost = handle?.hostView
    let lateEventHandler = probe.webView?.rendererEventHandler
    barrier.arm()
    lateEventHandler?(rendererEvent(identity: identity, eventID: "stuck"), true)
    await barrier.waitUntilSuspended()
    let acceptedBeforeRelease = probe.rendererEventsAccepted

    await handle?.release()

    XCTAssertEqual(handle?.state, .released)
    XCTAssertFalse(probe.eventTasksDrained)
    XCTAssertTrue(probe.webViewTeardownState?.isDetached == true)
    XCTAssertNil(handle?.hostView)
    XCTAssertEqual(probe.rendererEventsAccepted, acceptedBeforeRelease)
    let recordedSnapshot = probe.webLifecycleSnapshot
    factory?.session = nil
    factory = nil
    handle = nil
    for _ in 0..<10 { await Task.yield() }
    XCTAssertNil(weakHandle)
    XCTAssertNil(weakSession)
    XCTAssertNil(weakWrapper)
    XCTAssertNil(weakHost)
    barrier.resume()
    for _ in 0..<10 { await Task.yield() }
    XCTAssertEqual(probe.webLifecycleSnapshot, recordedSnapshot)
    XCTAssertEqual(probe.rendererEventsAccepted, acceptedBeforeRelease)
  }

  func testNormalAndFragmentedFileDocumentsCompleteInAcknowledgedBatches() async throws {
    _ = NSApplication.shared
    let identity = DiffRendererIdentity(
      requestID: "component-request",
      paneID: "component-pane",
      documentID: "component-document",
      generation: 1
    )
    let catalog = try DiffRendererAssetCatalog(bundle: Bundle(for: Self.self))
    let identityReady = expectation(description: "identity ready")
    let shell = DiffRendererWebView(
      paneID: identity.paneID,
      rendererIdentity: identity,
      source: DiffRendererSchemeAssetSource(catalog: catalog)
    )
    let transport = MeasuringWebViewTransport(webView: shell)
    let consumer = WebKitIntentConsumer()
    let events = WebKitEventRecorder()
    let bridge = DiffRendererBridge(
      identity: identity,
      transport: transport,
      budgets: DiffRendererBridgeBudgets(encodedBatchBytes: 16_384),
      intentConsumer: consumer
    )
    shell.rendererEventHandler = { body, isMainFrame in
      Task { @MainActor in
        guard let data = try? JSONSerialization.data(withJSONObject: body) else { return }
        let currentIdentity = await bridge.identity
        let outcome = DiffBridgeValidator.decodeRendererEvent(
          data,
          isMainFrame: isMainFrame,
          current: currentIdentity
        )
        events.record(outcome)
        guard case .accepted(let event) = outcome else { return }
        if event.event == .ready, event.requestID == identity.requestID {
          identityReady.fulfill()
        }
        _ = await bridge.receiveEvent(event, isMainFrame: isMainFrame)
      }
    }
    let bootstrap = Task { try await bridge.bootstrap() }
    shell.load()
    await fulfillment(of: [identityReady], timeout: 15)
    try await bootstrap.value

    try await bridge.deliver(document(identity: identity, fileCount: 1))
    let completedInitialRender = await events.waitForRenderCompletion(identity)
    XCTAssertTrue(completedInitialRender)
    XCTAssertEqual(events.renderCompletionCount(for: identity), 1)
    XCTAssertEqual(transport.operations, [.beginDocument, .appendItems, .completeDocument])
    let normalHeadingCount = try await headingCount(in: shell)
    XCTAssertEqual(normalHeadingCount, 1)
    try await exerciseInteractions(
      identity: identity,
      fileIndex: 0,
      shell: shell,
      bridge: bridge,
      consumer: consumer,
      events: events
    )

    let nextIdentity = DiffRendererIdentity(
      requestID: "fragmented-request",
      paneID: identity.paneID,
      documentID: "fragmented-document",
      generation: 2
    )
    transport.suspendNextAppendAcknowledgement()
    let oldDelivery = Task {
      try await bridge.deliver(document(identity: identity, fileCount: 129))
    }
    await transport.waitUntilAppendAcknowledgementSuspends()
    let supersession = Task { try await bridge.supersede(with: nextIdentity) }
    while await bridge.identity != nextIdentity { await Task.yield() }
    _ = try await shell.evaluateJavaScript(
      """
      window.webkit.messageHandlers.ibudoDiffRenderer.postMessage({
        protocolVersion: 1,
        requestID: '\(identity.requestID)',
        paneID: '\(identity.paneID)',
        documentID: '\(identity.documentID)',
        generation: \(identity.generation),
        eventID: 'late-old-render-completed',
        event: 'renderCompleted'
      }); true
      """
    )
    try await Task.sleep(for: .milliseconds(20))
    XCTAssertTrue(events.rejections.contains(.staleRequest))
    transport.resumeAppendAcknowledgement()
    do {
      try await oldDelivery.value
      XCTFail("Superseded delivery unexpectedly completed")
    } catch {
      XCTAssertEqual(error as? DiffRendererBridgeError, .superseded)
    }
    try await supersession.value
    let lifecycleBeforeFragmentedDelivery =
      try await shell.evaluateJavaScript(
        "window.ibudoDiffRenderer?.lifecycleSnapshot()") as? [String: Any]
    XCTAssertEqual(events.renderCompletionCount(for: nextIdentity), 0)
    try await bridge.deliver(fragmentedDocument(identity: nextIdentity))
    let completedFragmentedRender = await events.waitForRenderCompletion(nextIdentity)
    XCTAssertTrue(completedFragmentedRender)
    XCTAssertEqual(events.renderCompletionCount(for: nextIdentity), 1)

    XCTAssertEqual(
      Array(transport.operations.suffix(4)),
      [
        .beginDocument, .appendItems, .appendItems, .completeDocument,
      ])
    let fragmentedHeadingCount = try await headingCount(in: shell)
    XCTAssertEqual(fragmentedHeadingCount, 1)
    let lifecycle =
      try await shell.evaluateJavaScript(
        "window.ibudoDiffRenderer?.lifecycleSnapshot()") as? [String: Any]
    let incrementalUpdates =
      (lifecycle?["incrementalUpdateCount"] as? Int ?? -1)
      - (lifecycleBeforeFragmentedDelivery?["incrementalUpdateCount"] as? Int ?? -1)
    let workerPoolReleases =
      (lifecycle?["workerPoolReleaseCount"] as? Int ?? -1)
      - (lifecycleBeforeFragmentedDelivery?["workerPoolReleaseCount"] as? Int ?? -1)
    XCTAssertEqual(incrementalUpdates, 1)
    XCTAssertEqual(workerPoolReleases, 0)
    _ = try await shell.evaluateJavaScript(
      """
      (() => {
      const input = document.querySelector('#diff-find');
      input.value = 'structured-payload-marker';
      input.dispatchEvent(new Event('input', { bubbles: true }));
      document.querySelector('section[aria-label="Highlighted diff interactions"] button')?.click();
      })()
      """
    )
    for _ in 0..<100 where await bridge.focusedTarget?.lineID != "line-2-39" {
      try await Task.sleep(for: .milliseconds(20))
    }
    let focusedLineID = await bridge.focusedTarget?.lineID
    XCTAssertEqual(focusedLineID, "line-2-39")
    let injected = try await shell.evaluateJavaScript("window.__ibudoInjected === true") as? Bool
    XCTAssertEqual(injected, false)
    XCTAssertGreaterThan(transport.mainActorSentinelCount, 0)
    XCTAssertLessThan(transport.maximumDispatchMilliseconds, 250)
    XCTAssertTrue(transport.sentinelRanBetweenAppendBatches)
    XCTAssertTrue(events.progressPhases.contains(.receiving))
    XCTAssertTrue(events.progressPhases.contains(.rendering))
    XCTAssertTrue(events.progressPhases.contains(.ready))
    print(
      "Diff bridge batches=\(transport.operations.count) sentinel=\(transport.mainActorSentinelCount) max=\(transport.maximumDispatchMilliseconds)ms"
    )
    shell.detach()
  }

  private func headingCount(in shell: DiffRendererWebView) async throws -> Int {
    try await shell.evaluateJavaScript("document.querySelectorAll('article').length") as? Int ?? -1
  }

  private func exerciseInteractions(
    identity: DiffRendererIdentity,
    fileIndex: Int,
    shell: DiffRendererWebView,
    bridge: DiffRendererBridge,
    consumer: WebKitIntentConsumer,
    events: WebKitEventRecorder
  ) async throws {
    let fileID = "file-\(identity.generation)-\(fileIndex)"
    let lineID = "line-\(identity.generation)-\(fileIndex)"
    let selectionStart = DiffLineAnchor(fileID: fileID, lineID: lineID, side: .new, offset: 0)
    let selectionEnd = DiffLineAnchor(fileID: fileID, lineID: lineID, side: .new, offset: 6)
    let hints = DiffRestoreHints(
      focusedTarget: DiffFocusedTargetAnchor(fileID: fileID, hunkID: nil, lineID: lineID),
      selection: DiffSelectionAnchor(start: selectionStart, end: selectionEnd)
    )
    try await bridge.restore(hints)
    try await Task.sleep(for: .milliseconds(50))
    let restoredHints = await bridge.restoreHints
    let restoredTarget = await bridge.focusedTarget
    let restoredSelection = await bridge.selection
    XCTAssertEqual(restoredHints?.focusedTarget, restoredTarget)
    XCTAssertEqual(restoredHints?.selection, restoredSelection)
    XCTAssertEqual(restoredTarget, hints.focusedTarget)
    XCTAssertEqual(restoredSelection?.start.fileID, fileID)
    XCTAssertEqual(restoredSelection?.start.lineID, lineID)
    XCTAssertEqual(restoredSelection?.end.fileID, fileID)
    XCTAssertEqual(restoredSelection?.end.lineID, lineID)

    let priorIntentCount = await consumer.intents.count
    _ = try await shell.evaluateJavaScript(
      "[...document.querySelectorAll('button')].find((button) => button.textContent?.includes('Copy selection'))?.click()"
    )
    try await Task.sleep(for: .milliseconds(50))
    let currentIntentCount = await consumer.intents.count
    XCTAssertEqual(currentIntentCount, priorIntentCount + 1)

    let query = "needle-\(fileIndex)"
    let focusedTargetChanges = events.focusedTargetChangeCount
    _ = try await shell.evaluateJavaScript(
      """
      (() => {
      const input = document.querySelector('#diff-find');
      input.value = '\(query)';
      input.dispatchEvent(new Event('input', { bubbles: true }));
      document.querySelector('section[aria-label="Highlighted diff interactions"] button')?.click();
      })()
      """
    )
    for _ in 0..<100 {
      if events.focusedTargetChangeCount > focusedTargetChanges { break }
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertGreaterThan(events.focusedTargetChangeCount, focusedTargetChanges)

    if fileIndex > 0 {
      _ = try await shell.evaluateJavaScript(
        """
        (() => {
        const input = document.querySelector('#diff-find');
        input.value = 'needle-';
        input.dispatchEvent(new Event('input', { bubbles: true }));
        document.querySelector('section[aria-label="Highlighted diff interactions"] button')?.click();
        input.dispatchEvent(new KeyboardEvent('keydown', { key: 'Enter', bubbles: true }));
        })()
        """
      )
      try await Task.sleep(for: .milliseconds(50))
      let keyboardFocusedTarget = await bridge.focusedTarget
      XCTAssertEqual(keyboardFocusedTarget?.fileID, "file-\(identity.generation)-1")
      XCTAssertEqual(keyboardFocusedTarget?.lineID, "line-\(identity.generation)-1")
    }
  }

  private func document(identity: DiffRendererIdentity, fileCount: Int) -> DiffDocument {
    let files = (0..<fileCount).map { index in
      DiffFile(
        fileID: "file-\(identity.generation)-\(index)",
        displayPath: "Sources/File\(index).swift",
        oldDisplayPath: nil,
        status: .modified,
        stats: DiffStats(additions: 1, deletions: 0),
        language: "swift",
        isBinary: false,
        isGenerated: false,
        sizeClass: fileCount > 100 ? .large : .normal,
        sizeReasons: fileCount > 100 ? [.fileCount] : [],
        hunks: [
          DiffHunk(
            hunkID: "hunk-\(identity.generation)-\(index)",
            header: "@@ -1 +1 @@",
            oldRange: DiffRange(start: 1, count: 1),
            newRange: DiffRange(start: 1, count: 1),
            lines: [
              DiffLine(
                lineID: "line-\(identity.generation)-\(index)",
                kind: .addition,
                oldLineNumber: nil,
                newLineNumber: 1,
                content: "needle-\(index)"
              )
            ]
          )
        ],
        fallback: nil
      )
    }
    return DiffDocument(
      documentID: identity.documentID,
      sourceKey: "component-fixture",
      generation: identity.generation,
      files: files,
      summary: DiffDocumentSummary(filesChanged: fileCount, additions: fileCount, deletions: 0),
      renderPolicy: DiffRendererBridgeBudgets.default.renderPolicy,
      capabilities: DiffRendererCapabilities(copy: true)
    )
  }

  private func fragmentedDocument(identity: DiffRendererIdentity) -> DiffDocument {
    let lineCount = 40
    let lines = (0..<lineCount).map { index in
      DiffLine(
        lineID: "line-\(identity.generation)-\(index)",
        kind: .addition,
        oldLineNumber: nil,
        newLineNumber: index + 1,
        content: index == lineCount - 1
          ? "structured-payload-marker </script><script>window.__ibudoInjected=true</script> ${globalThis}"
          : "needle-\(index)-" + String(repeating: "x", count: 400)
      )
    }
    let file = DiffFile(
      fileID: "file-\(identity.generation)-0",
      displayPath: "Sources/Fragmented.swift",
      oldDisplayPath: nil,
      status: .modified,
      stats: DiffStats(additions: lineCount, deletions: 0),
      language: "swift",
      isBinary: false,
      isGenerated: false,
      sizeClass: .normal,
      sizeReasons: [],
      hunks: [
        DiffHunk(
          hunkID: "hunk-\(identity.generation)-0",
          header: "@@ -0,0 +1,\(lineCount) @@",
          oldRange: DiffRange(start: 0, count: 0),
          newRange: DiffRange(start: 1, count: lineCount),
          lines: lines
        )
      ],
      fallback: nil
    )
    return DiffDocument(
      documentID: identity.documentID,
      sourceKey: "fragmented-component-fixture",
      generation: identity.generation,
      files: [file],
      summary: DiffDocumentSummary(filesChanged: 1, additions: lineCount, deletions: 0),
      renderPolicy: DiffRendererBridgeBudgets.default.renderPolicy,
      capabilities: DiffRendererCapabilities(copy: true)
    )
  }

  private func rendererEvent(
    identity: DiffRendererIdentity,
    eventID: String
  ) -> [String: Any] {
    [
      "protocolVersion": 1,
      "requestID": identity.requestID,
      "paneID": identity.paneID,
      "documentID": identity.documentID,
      "generation": identity.generation,
      "eventID": eventID,
      "event": "renderCompleted",
    ]
  }

  private func renderFailedEvent(
    identity: DiffRendererIdentity,
    eventID: String,
    code: String = DiffRendererFailureCode.workerFailed.rawValue
  ) -> [String: Any] {
    [
      "protocolVersion": 1,
      "requestID": identity.requestID,
      "paneID": identity.paneID,
      "documentID": identity.documentID,
      "generation": identity.generation,
      "eventID": eventID,
      "event": "renderFailed",
      "payload": ["failure": ["code": code, "message": "renderer failed"]],
    ]
  }

}

@MainActor
private final class CapturingWebKitRuntimeSessionFactory: DiffRendererRuntimeSessionCreating {
  let source: DiffRendererSchemeAssetSource
  let probe: DiffRendererRuntimeTeardownProbe
  var session: DiffRendererWebKitRuntimeSession?
  let snapshotProvider: (@MainActor () async throws -> DiffRendererWebLifecycleSnapshot?)?
  let eventTaskBarrier: (@MainActor () async -> Void)?
  let diagnostics: DiffRendererDiagnostics

  init(
    source: DiffRendererSchemeAssetSource,
    probe: DiffRendererRuntimeTeardownProbe,
    snapshotProvider:
      (@MainActor () async throws -> DiffRendererWebLifecycleSnapshot?)? = nil,
    eventTaskBarrier: (@MainActor () async -> Void)? = nil,
    diagnostics: DiffRendererDiagnostics = DiffRendererDiagnostics()
  ) {
    self.source = source
    self.probe = probe
    self.snapshotProvider = snapshotProvider
    self.eventTaskBarrier = eventTaskBarrier
    self.diagnostics = diagnostics
  }

  func makeSession(paneID: String) -> any DiffRendererRuntimeSession {
    let session = DiffRendererWebKitRuntimeSession(
      paneID: paneID,
      source: source,
      diagnostics: diagnostics,
      teardownProbe: probe,
      teardownSnapshotProvider: snapshotProvider,
      eventTaskBarrier: eventTaskBarrier
    )
    self.session = session
    return session
  }
}

private final class LockedDiagnosticEvents: @unchecked Sendable {
  private let lock = NSLock()
  private var stored: [DiffRendererDiagnosticEvent] = []

  var events: [DiffRendererDiagnosticEvent] {
    lock.withLock { stored }
  }

  func record(_ event: DiffRendererDiagnosticEvent) {
    lock.withLock { stored.append(event) }
  }
}

@MainActor
private final class SnapshotSuspension {
  private var continuation: CheckedContinuation<Void, Never>?
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func suspend() async {
    let waiters = waiters
    self.waiters.removeAll()
    await withCheckedContinuation { continuation in
      self.continuation = continuation
      waiters.forEach { $0.resume() }
    }
  }

  func waitUntilSuspended() async {
    if continuation != nil { return }
    await withCheckedContinuation { waiters.append($0) }
  }

  func resume() {
    continuation?.resume()
    continuation = nil
  }
}

@MainActor
private final class CancellableEventTaskBarrier {
  private var isArmed = false
  private var continuation: CheckedContinuation<Void, Never>?
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func arm() {
    isArmed = true
  }

  func waitIfArmed() async {
    guard isArmed else { return }
    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        if Task.isCancelled {
          continuation.resume()
        } else {
          self.continuation = continuation
          let waiters = waiters
          self.waiters.removeAll()
          waiters.forEach { $0.resume() }
        }
      }
    } onCancel: {
      Task { @MainActor [weak self] in self?.resume() }
    }
  }

  func waitUntilSuspended() async {
    if continuation != nil { return }
    await withCheckedContinuation { waiters.append($0) }
  }

  func resume() {
    continuation?.resume()
    continuation = nil
  }
}

@MainActor
private final class StuckEventTaskBarrier {
  private var isArmed = false
  private var continuation: CheckedContinuation<Void, Never>?
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func arm() {
    isArmed = true
  }

  func waitIfArmed() async {
    guard isArmed else { return }
    let waiters = waiters
    self.waiters.removeAll()
    await withCheckedContinuation { continuation in
      self.continuation = continuation
      waiters.forEach { $0.resume() }
    }
  }

  func waitUntilSuspended() async {
    if continuation != nil { return }
    await withCheckedContinuation { waiters.append($0) }
  }

  func resume() {
    continuation?.resume()
    continuation = nil
  }
}

private actor WebKitIntentConsumer: DiffRendererIntentConsuming {
  private(set) var intents: [DiffRendererIntent] = []

  func consume(_ intent: DiffRendererIntent, identity _: DiffRendererIdentity) async {
    intents.append(intent)
  }
}

@MainActor
private final class WebKitEventRecorder {
  private(set) var rejections: [DiffBridgeRejection] = []
  private(set) var progressPhases: [DiffRenderProgressPhase] = []
  private(set) var focusedTargetChangeCount = 0
  private var renderCompletions: [DiffRendererIdentity] = []

  func record(_ outcome: DiffRendererEventDecodingOutcome) {
    switch outcome {
    case .accepted(let event):
      if let phase = event.payload?.progress?.phase { progressPhases.append(phase) }
      if event.event == .focusedTargetChanged { focusedTargetChangeCount += 1 }
      if event.event == .renderCompleted {
        renderCompletions.append(
          DiffRendererIdentity(
            requestID: event.requestID,
            paneID: event.paneID,
            documentID: event.documentID,
            generation: event.generation
          ))
      }
    case .rejected(let rejection):
      rejections.append(rejection)
    }
  }

  func renderCompletionCount(for identity: DiffRendererIdentity) -> Int {
    renderCompletions.count { $0 == identity }
  }

  func waitForRenderCompletion(_ identity: DiffRendererIdentity) async -> Bool {
    for _ in 0..<100 {
      if renderCompletionCount(for: identity) > 0 { return true }
      try? await Task.sleep(for: .milliseconds(20))
    }
    return false
  }
}

private final class MeasuringWebViewTransport: DiffRendererTransport, @unchecked Sendable {
  private let transport: DiffRendererWebViewTransport
  private let lock = NSLock()
  private var recordedOperations: [DiffRendererRequestOperation] = []
  private var recordedMainActorSentinelCount = 0
  private var recordedMaximumDispatchMilliseconds = 0
  private var recordedTimeline: [String] = []
  private var shouldSuspendNextAppendAcknowledgement = false
  private var suspendedAppendOperation: MeasuringTransportOperation?

  var operations: [DiffRendererRequestOperation] {
    lock.withLock { recordedOperations }
  }

  var mainActorSentinelCount: Int {
    lock.withLock { recordedMainActorSentinelCount }
  }

  var maximumDispatchMilliseconds: Int {
    lock.withLock { recordedMaximumDispatchMilliseconds }
  }

  var sentinelRanBetweenAppendBatches: Bool {
    let timeline = lock.withLock { recordedTimeline }
    let sends = timeline.indices.filter { timeline[$0].hasPrefix("send-") }
    return zip(sends, sends.dropFirst()).contains { first, second in
      timeline[first].hasPrefix("send-appendItems")
        && timeline[second].hasPrefix("send-appendItems")
        && timeline[first..<second].contains { $0.hasPrefix("sentinel-") }
    }
  }

  @MainActor
  init(webView: DiffRendererWebView) {
    transport = DiffRendererWebViewTransport(webView: webView)
  }

  func configure(_ configuration: DiffRendererRuntimeConfiguration) async throws {
    try await transport.configure(configuration)
  }

  func suspendNextAppendAcknowledgement() {
    lock.withLock { shouldSuspendNextAppendAcknowledgement = true }
  }

  func waitUntilAppendAcknowledgementSuspends() async {
    while lock.withLock({ suspendedAppendOperation == nil }) { await Task.yield() }
  }

  func resumeAppendAcknowledgement() {
    let operation = lock.withLock {
      let operation = suspendedAppendOperation
      suspendedAppendOperation = nil
      return operation
    }
    operation?.resume()
  }

  func beginSend(
    _ envelope: DiffRendererRequestEnvelope
  ) -> any DiffRendererTransportOperation {
    lock.withLock {
      recordedOperations.append(envelope.operation)
      recordedTimeline.append("send-\(envelope.operation.rawValue)-\(envelope.sequence)")
    }
    let start = ContinuousClock.now
    Task { @MainActor [weak self] in
      self?.recordSentinel(sequence: envelope.sequence)
    }
    return MeasuringTransportOperation(
      inner: transport.beginSend(envelope),
      envelope: envelope,
      start: start,
      owner: self
    )
  }

  private func recordSentinel(sequence: Int) {
    lock.withLock {
      recordedMainActorSentinelCount += 1
      recordedTimeline.append("sentinel-\(sequence)")
    }
  }

  fileprivate func recordAcknowledgement(
    for operation: MeasuringTransportOperation,
    envelope: DiffRendererRequestEnvelope,
    start: ContinuousClock.Instant
  ) -> Bool {
    let elapsed = start.duration(to: .now).components
    let milliseconds = elapsed.seconds * 1_000 + elapsed.attoseconds / 1_000_000_000_000_000
    return lock.withLock {
      recordedTimeline.append("ack-\(envelope.sequence)")
      recordedMaximumDispatchMilliseconds = max(
        recordedMaximumDispatchMilliseconds, Int(milliseconds))
      guard envelope.operation == .appendItems, shouldSuspendNextAppendAcknowledgement else {
        return false
      }
      shouldSuspendNextAppendAcknowledgement = false
      suspendedAppendOperation = operation
      return true
    }
  }

  fileprivate func cancelSuspension(for operation: MeasuringTransportOperation) {
    lock.withLock {
      if suspendedAppendOperation === operation { suspendedAppendOperation = nil }
    }
  }
}

private final class MeasuringTransportOperation: DiffRendererTransportOperation, @unchecked Sendable
{
  private let inner: any DiffRendererTransportOperation
  private let envelope: DiffRendererRequestEnvelope
  private let start: ContinuousClock.Instant
  private weak var owner: MeasuringWebViewTransport?
  private let suspension = DiffRendererTransportOperationTicket()
  private let lock = NSLock()
  private var isSuspended = false

  init(
    inner: any DiffRendererTransportOperation,
    envelope: DiffRendererRequestEnvelope,
    start: ContinuousClock.Instant,
    owner: MeasuringWebViewTransport
  ) {
    self.inner = inner
    self.envelope = envelope
    self.start = start
    self.owner = owner
  }

  var isComplete: Bool {
    lock.withLock { isSuspended } ? suspension.isComplete : inner.isComplete
  }

  func value() async throws -> DiffRendererAcknowledgement {
    let acknowledgement = try await inner.value()
    guard let owner,
      owner.recordAcknowledgement(for: self, envelope: envelope, start: start)
    else { return acknowledgement }
    lock.withLock { isSuspended = true }
    return try await suspension.value()
  }

  func cancel() {
    inner.cancel()
    suspension.cancel()
    owner?.cancelSuspension(for: self)
  }

  func resume() {
    suspension.succeed(
      DiffRendererAcknowledgement(
        protocolVersion: envelope.protocolVersion,
        requestID: envelope.requestID,
        paneID: envelope.paneID,
        documentID: envelope.documentID,
        generation: envelope.generation,
        sequence: envelope.sequence
      ))
  }
}
