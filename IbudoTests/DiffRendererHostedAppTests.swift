import AppKit
import IbudoCore
import IbudoDiffRuntime
import IbudoWebAssets
import WebKit
import XCTest

@MainActor
final class DiffRendererHostedAppTests: XCTestCase {
  private static var retainedWindows: [NSWindow] = []

  func testDebugAppContainsCompleteOfflineRendererCatalog() throws {
    let catalog = try DiffRendererAssetCatalog(bundle: .main)

    XCTAssertEqual(catalog.manifest.protocolVersion, 1)
    XCTAssertFalse(catalog.resources.isEmpty)
    XCTAssertTrue(catalog.resources.contains { $0.path == catalog.manifest.entryHTML })
    XCTAssertTrue(catalog.resources.contains { $0.role == .worker })
    XCTAssertTrue(catalog.resources.contains { $0.role == .license })
    for resource in catalog.resources {
      XCTAssertNoThrow(try catalog.data(for: resource.path))
    }
  }

  func testHostedRuntimeRendersStructuredDocumentOfflineThroughProductionCatalog() async throws {
    _ = NSApplication.shared
    let catalog = try DiffRendererAssetCatalog(bundle: .main)
    let events = HostedDiffDiagnosticRecorder()
    let servedResources = HostedDiffResourceRecorder()
    let diagnostics = DiffRendererDiagnostics { event in
      Task { await events.append(event) }
    }
    let handle = DiffRendererRuntimeHandle(
      paneID: "hosted-pane",
      sessionFactory: DiffRendererWebKitRuntimeSessionFactory(
        source: DiffRendererSchemeAssetSource(catalog: catalog),
        diagnostics: diagnostics,
        resourceHandler: { servedResources.append($0) }
      ),
      diagnostics: diagnostics
    )
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
      styleMask: [.borderless],
      backing: .buffered,
      defer: false
    )
    window.animationBehavior = .none
    window.isReleasedWhenClosed = false
    window.contentView = handle.hostView
    Self.retainedWindows.append(window)
    window.orderFrontRegardless()
    defer {
      window.orderOut(nil)
      window.contentView = nil
    }

    try await handle.render(Self.document(), requestID: "hosted-request")
    for _ in 0..<100 where !(await events.phases()).contains(.completion) { await Task.yield() }

    XCTAssertEqual(handle.state, .ready)
    let phases = await events.phases()
    XCTAssertTrue(phases.contains(.ready))
    XCTAssertTrue(phases.contains(.progress))
    XCTAssertTrue(phases.contains(.completion))
    let webView = try XCTUnwrap(handle.hostView?.descendant(of: WKWebView.self))
    let renderedDeadline = ContinuousClock.now.advanced(by: .seconds(5))
    var renderedFileCount = 0
    while renderedFileCount == 0, ContinuousClock.now < renderedDeadline {
      renderedFileCount =
        try await webView.evaluateJavaScript(
          "document.querySelectorAll('.diff-host diffs-container').length") as? Int ?? 0
      if renderedFileCount == 0 {
        try await Task.sleep(for: .milliseconds(20))
      }
    }
    XCTAssertGreaterThan(renderedFileCount, 0)
    let workerDeadline = ContinuousClock.now.advanced(by: .seconds(5))
    while !catalog.manifest.workers.contains(where: { servedResources.paths.contains($0) }),
      ContinuousClock.now < workerDeadline
    {
      try await Task.sleep(for: .milliseconds(20))
    }
    let servedPaths = servedResources.paths
    XCTAssertTrue(servedPaths.contains(catalog.manifest.entryHTML))
    XCTAssertTrue(
      catalog.resources.filter { $0.role == .chunk }.contains {
        servedPaths.contains($0.path)
      })
    XCTAssertTrue(catalog.manifest.workers.contains { servedPaths.contains($0) })
    let resourceURLs =
      try await webView.evaluateJavaScript(
        "performance.getEntriesByType('resource').map(entry => entry.name)") as? [String] ?? []
    XCTAssertFalse(resourceURLs.contains { $0.hasPrefix("http://") || $0.hasPrefix("https://") })
    XCTAssertTrue(resourceURLs.allSatisfy { $0.hasPrefix("ibudo-diff://") })
    await handle.release()
  }

  func testHostedWebViewEntersExplicitDegradedStateForMissingResource() async throws {
    _ = NSApplication.shared
    let catalog = try DiffRendererAssetCatalog(bundle: .main)
    let ready = expectation(description: "hosted renderer ready")
    let degraded = expectation(description: "missing resource degraded")
    let shell = DiffRendererWebView(
      paneID: "hosted-missing-resource",
      source: DiffRendererSchemeAssetSource(catalog: catalog)
    )
    shell.stateHandler = { state in
      if state == .ready { ready.fulfill() }
      if state == .degraded(.resourceUnavailable) { degraded.fulfill() }
    }
    let configuration = Task {
      try await shell.configure(
        DiffRendererRuntimeConfiguration(
          identity: DiffRendererIdentity(
            requestID: "hosted-missing-request",
            paneID: "hosted-missing-resource",
            documentID: "hosted-missing-document",
            generation: 1
          ),
          workerPoolSize: DiffRendererBridgeBudgets.default.workerPoolSize,
          highlightCacheEntries: DiffRendererBridgeBudgets.default.highlightCacheEntries,
          renderPolicy: DiffRendererBridgeBudgets.default.renderPolicy
        ))
    }
    shell.load()
    await fulfillment(of: [ready], timeout: 15)
    try await configuration.value

    _ = try await shell.evaluateJavaScript(
      """
      const script = document.createElement('script');
      script.src = 'ibudo-diff://bundle/missing-resource.js';
      document.head.append(script);
      true
      """)
    await fulfillment(of: [degraded], timeout: 5)

    XCTAssertEqual(shell.state, .degraded(.resourceUnavailable))
    shell.detach()
  }

  private static func document() -> DiffDocument {
    DiffDocument(
      documentID: "hosted-document",
      sourceKey: "hosted-fixture",
      generation: 1,
      files: [
        DiffFile(
          fileID: "hosted-file",
          displayPath: "Sources/Hosted.swift",
          oldDisplayPath: nil,
          status: .modified,
          stats: DiffStats(additions: 1, deletions: 1),
          language: "swift",
          isBinary: false,
          isGenerated: false,
          sizeClass: .renderable,
          sizeReasons: [],
          hunks: [
            DiffHunk(
              hunkID: "hosted-hunk",
              header: "@@ -1 +1 @@",
              oldRange: DiffRange(start: 1, count: 1),
              newRange: DiffRange(start: 1, count: 1),
              lines: [
                DiffLine(
                  lineID: "hosted-old", kind: .deletion, oldLineNumber: 1,
                  newLineNumber: nil, content: "let value = 1"),
                DiffLine(
                  lineID: "hosted-new", kind: .addition, oldLineNumber: nil,
                  newLineNumber: 1, content: "let value = 2"),
              ]
            )
          ],
          fallback: nil
        )
      ],
      summary: DiffDocumentSummary(filesChanged: 1, additions: 1, deletions: 1),
      renderPolicy: DiffRendererBridgeBudgets.default.renderPolicy,
      capabilities: .disabled
    )
  }
}

extension NSView {
  fileprivate func descendant<View: NSView>(of type: View.Type) -> View? {
    if let view = self as? View { return view }
    return subviews.lazy.compactMap { $0.descendant(of: type) }.first
  }
}

private actor HostedDiffDiagnosticRecorder {
  private var events: [DiffRendererDiagnosticEvent] = []
  func append(_ event: DiffRendererDiagnosticEvent) { events.append(event) }
  func phases() -> [DiffRendererDiagnosticPhase] { events.map(\.phase) }
}

@MainActor
private final class HostedDiffResourceRecorder {
  private(set) var paths: [String] = []
  func append(_ path: String) { paths.append(path) }
}
