import AppKit
import IbudoCore
import IbudoDiffRuntime
import IbudoWebAssets
import WebKit
import XCTest

@MainActor
final class DiffRendererTreesWebKitTests: XCTestCase {
  func testBoundedContentProcessRecoveryKeepsOneCurrentWebViewAndMessageChannel() async throws {
    _ = NSApplication.shared
    let catalog = try DiffRendererAssetCatalog(bundle: Bundle(for: Self.self))
    let probe = DiffRendererRuntimeTeardownProbe()
    let handle = DiffRendererRuntimeHandle(
      paneID: "trees-recovery-pane",
      sessionFactory: DiffRendererWebKitRuntimeSessionFactory(
        source: DiffRendererSchemeAssetSource(catalog: catalog),
        teardownProbe: probe
      )
    )
    try await handle.render(Self.recoveryDocument, requestID: "trees-recovery-request")
    let stableHost = try XCTUnwrap(handle.hostView)
    let first = try XCTUnwrap(probe.webView)
    XCTAssertEqual(probe.webViewObservationCount, 1)

    first.contentProcessTerminationHandler?()
    for _ in 0..<500 where probe.webViewObservationCount < 2 || handle.state != .ready {
      try await Task.sleep(for: .milliseconds(20))
    }

    let second = try XCTUnwrap(probe.webView)
    XCTAssertFalse(first === second)
    XCTAssertTrue(handle.hostView === stableHost)
    XCTAssertEqual(stableHost.subviews.count, 1)
    XCTAssertTrue(stableHost.subviews.first === second.hostView)
    XCTAssertEqual(probe.webViewObservationCount, 2)
    for _ in 0..<100 where probe.webLifecycleSnapshot?.treeCleanupCount != 1 {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertEqual(probe.webLifecycleSnapshot?.treeCleanupCount, 1)
    XCTAssertEqual(probe.webLifecycleSnapshot?.workerPoolReleaseCount, 1)
    XCTAssertTrue(probe.webViewTeardownState?.messageHandlerDetached == true)

    second.contentProcessTerminationHandler?()
    for _ in 0..<100 where handle.state != .degraded(.boundedRecoveryExhausted) {
      try await Task.sleep(for: .milliseconds(20))
    }
    XCTAssertEqual(handle.state, .degraded(.boundedRecoveryExhausted))
    XCTAssertEqual(probe.webViewObservationCount, 2)
    await handle.release()
  }

  func testVanillaTreesRailCoordinatesWithPierreAcrossUpdatesAndCleansUpOnce() async throws {
    _ = NSApplication.shared
    let catalog = try DiffRendererAssetCatalog(bundle: Bundle(for: Self.self))
    let ready = expectation(description: "renderer ready")
    let shell = DiffRendererWebView(
      paneID: "trees-pane",
      source: DiffRendererSchemeAssetSource(catalog: catalog)
    )
    shell.stateHandler = { if $0 == .ready { ready.fulfill() } }
    let configuration = Task {
      try await shell.configure(
        DiffRendererRuntimeConfiguration(
          identity: DiffRendererIdentity(
            requestID: "trees-request-1", paneID: "trees-pane",
            documentID: "trees-document-1", generation: 1),
          workerPoolSize: DiffRendererBridgeBudgets.default.workerPoolSize,
          highlightCacheEntries: DiffRendererBridgeBudgets.default.highlightCacheEntries,
          renderPolicy: DiffRendererBridgeBudgets.default.renderPolicy
        ))
    }
    shell.load()
    await fulfillment(of: [ready], timeout: 15)
    try await configuration.value
    let webView = try XCTUnwrap(shell.hostView as? WKWebView)
    let userContentController = shell.configuration.userContentController
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
      styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = webView
    window.makeKeyAndOrderFront(nil)
    defer { window.close() }
    XCTAssertEqual(shell.focus(), .focused)

    _ = try await shell.evaluateJavaScript(Self.firstDocumentScript)
    let mounted = await waitUntil(shell) {
      """
      (() => {
        const state = window.ibudoDiffRenderer.lifecycleSnapshot();
        return state.treeMountCount === 1 && state.pierreMountCount === 1;
      })()
      """
    }
    XCTAssertTrue(mounted)

    let mountedState =
      try await shell.evaluateJavaScript(
        """
        (() => {
          const tree = document.querySelector('file-tree-container');
          return {
            hasDocumentedStyles:
              getComputedStyle(tree?.parentElement).getPropertyValue('--trees-fg-override').trim().length > 0,
            treeCount: document.querySelectorAll('file-tree-container').length
          };
        })()
        """
      ) as? [String: Any]
    XCTAssertEqual(mountedState?["treeCount"] as? Int, 1)
    XCTAssertEqual(mountedState?["hasDocumentedStyles"] as? Bool, true)

    _ = try await shell.evaluateJavaScript(
      """
      window.ibudoDiffRenderer.receive({
        protocolVersion: 1, requestID: 'trees-request-1', paneID: 'trees-pane',
        documentID: 'trees-document-1', generation: 1, sequence: 3,
        operation: 'restoreHints', payload: { restoreHints: {
          focusedTarget: { fileID: 'app-staged-file', hunkID: null, lineID: null }, selection: null
        }}
      })
      """
    )
    let restored = await waitUntil(shell) {
      """
      (() => {
        const state = window.ibudoDiffRenderer.lifecycleSnapshot();
        const selected = document.querySelector('file-tree-container')?.shadowRoot
          ?.querySelector('[data-item-path="Sources/New.swift"]')?.getAttribute('aria-selected');
        return state.treeFocusCount >= 1 && state.pierreFocusCount >= 1 && selected === 'true';
      })()
      """
    }
    XCTAssertTrue(restored)

    _ = try await shell.evaluateJavaScript(Self.secondDocumentScript)
    let preserved = await waitUntil(shell) {
      """
      (() => {
        const state = window.ibudoDiffRenderer.lifecycleSnapshot();
        return state.treeMountCount === 1 && state.pierreMountCount === 1 &&
          state.treeCleanupCount === 0 && state.workerPoolReleaseCount === 0;
      })()
      """
    }
    XCTAssertTrue(preserved)
    XCTAssertTrue(shell.hostView === webView)
    XCTAssertTrue(shell.configuration.userContentController === userContentController)

    _ = try await shell.evaluateJavaScript(
      """
      window.ibudoDiffRenderer.receive({
        protocolVersion: 1, requestID: 'trees-request-2', paneID: 'trees-pane',
        documentID: 'trees-document-2', generation: 2, sequence: 3,
        operation: 'release', payload: null
      })
      """
    )
    let released = await waitUntil(shell) {
      """
      (() => {
        const state = window.ibudoDiffRenderer.lifecycleSnapshot();
        return state.treeCleanupCount === 1 && state.workerPoolReleaseCount === 1;
      })()
      """
    }
    XCTAssertTrue(released)
    let lifecycle = try await shell.webLifecycleSnapshot()
    XCTAssertEqual(lifecycle.treeMountCount, 1)
    XCTAssertEqual(lifecycle.pierreMountCount, 1)
    XCTAssertEqual(lifecycle.treeCleanupCount, 1)
    XCTAssertEqual(lifecycle.workerPoolReleaseCount, 1)
    shell.detach()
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

  private static let firstDocumentScript = """
    (() => {
      const bridge = window.ibudoDiffRenderer;
      const capabilities = { navigation: true, copy: true, fileAction: true, discardHunk: false, commentChip: false };
      const budget = { normalSourceBytes: 10000, normalFileCount: 10, normalLineCount: 1000, normalMaximumLineBytes: 1000, highlightSourceBytes: 10000, hardSourceBytes: 20000, hardFileCount: 20, hardLineCount: 2000, hardMaximumLineBytes: 2000 };
      const base = { protocolVersion: 1, requestID: 'trees-request-1', paneID: 'trees-pane', documentID: 'trees-document-1', generation: 1 };
      bridge.receive({ ...base, sequence: 0, operation: 'beginDocument', payload: { documentMetadata: {
        documentID: base.documentID, sourceKey: 'trees-source', generation: 1,
        summary: { filesChanged: 2, additions: 4, deletions: 2 },
        options: { renderPolicy: { budget, boundedFallbackBytes: 1024 }, capabilities, contentState: 'current' },
        fallback: null, fileRail: { selectedPath: 'Sources/New.swift', rows: [
          { rowID: 'partial-app', path: 'Sources/App.swift', status: 'modified', stagedState: 'partial', additions: 3, deletions: 2, isConflicted: false, isPending: false, contentState: 'current', stageActionID: 'stage-app', unstageActionID: 'unstage-app' },
          { rowID: 'untracked-new', path: 'Sources/New.swift', status: 'added', stagedState: 'unstaged', additions: 1, deletions: 0, isConflicted: false, isPending: false, contentState: 'current', stageActionID: 'stage-new', unstageActionID: null }
        ]}
      }}});
      bridge.receive({ ...base, sequence: 1, operation: 'appendItems', payload: { items: [{
        fileID: 'app-staged-file', displayPath: 'Sources/App.swift', oldDisplayPath: null, status: 'modified',
        stats: { additions: 1, deletions: 0 }, language: 'swift', isBinary: false, isGenerated: false,
        sizeClass: 'normal', sizeReasons: [], fallback: null, lane: 'staged', hunks: [{
          hunkID: 'app-staged-hunk', header: '@@ -0,0 +1 @@', oldRange: { start: 0, count: 0 },
          newRange: { start: 1, count: 1 }, lines: [{ lineID: 'app-staged-line', kind: 'addition', oldLineNumber: null, newLineNumber: 1, content: 'let app = true' }]
        }]
      }, {
        fileID: 'app-unstaged-file', displayPath: 'Sources/App.swift', oldDisplayPath: null, status: 'modified',
        stats: { additions: 1, deletions: 1 }, language: 'swift', isBinary: false, isGenerated: false,
        sizeClass: 'normal', sizeReasons: [], fallback: null, lane: 'unstaged', hunks: [{
          hunkID: 'app-unstaged-hunk', header: '@@ -1 +1 @@', oldRange: { start: 1, count: 1 },
          newRange: { start: 1, count: 1 }, lines: [{ lineID: 'app-unstaged-line', kind: 'addition', oldLineNumber: null, newLineNumber: 1, content: 'let app = false' }]
        }]
      }, {
        fileID: 'new-file', displayPath: 'Sources/New.swift', oldDisplayPath: null, status: 'added',
        stats: { additions: 1, deletions: 0 }, language: 'swift', isBinary: false, isGenerated: false,
        sizeClass: 'normal', sizeReasons: [], fallback: null, lane: 'unstaged', hunks: [{
          hunkID: 'new-hunk', header: '@@ -0,0 +1 @@', oldRange: { start: 0, count: 0 },
          newRange: { start: 1, count: 1 }, lines: [{ lineID: 'new-line', kind: 'addition', oldLineNumber: null, newLineNumber: 1, content: 'let newFile = true' }]
        }]
      }]}});
      bridge.receive({ ...base, sequence: 2, operation: 'completeDocument', payload: null });
      return true;
    })()
    """

  private static let secondDocumentScript = """
    (() => {
    const bridge = window.ibudoDiffRenderer;
    const base = {
      protocolVersion: 1, requestID: 'trees-request-2', paneID: 'trees-pane',
      documentID: 'trees-document-2', generation: 2
    };
    bridge.receive({ ...base, sequence: 0, operation: 'beginDocument', payload: { documentMetadata: {
        documentID: 'trees-document-2', sourceKey: 'trees-source', generation: 2,
        summary: { filesChanged: 1, additions: 0, deletions: 0 },
        options: {
          renderPolicy: { budget: { normalSourceBytes: 10000, normalFileCount: 10, normalLineCount: 1000, normalMaximumLineBytes: 1000, highlightSourceBytes: 10000, hardSourceBytes: 20000, hardFileCount: 20, hardLineCount: 2000, hardMaximumLineBytes: 2000 }, boundedFallbackBytes: 1024 },
          capabilities: { navigation: true, copy: true, fileAction: false, discardHunk: false, commentChip: false }, contentState: 'current'
        }, fallback: null, fileRail: { rows: [{
          rowID: 'next', path: 'Sources/Next.swift', status: 'added', stagedState: 'unstaged', additions: 0, deletions: 0, isConflicted: false, isPending: false, contentState: 'current', stageActionID: null, unstageActionID: null
        }]}
      }}
    });
    bridge.receive({ ...base, sequence: 1, operation: 'appendItems', payload: { items: [{
      fileID: 'next-file', displayPath: 'Sources/Next.swift', oldDisplayPath: null, status: 'added',
      stats: { additions: 1, deletions: 0 }, language: 'swift', isBinary: false, isGenerated: false,
      sizeClass: 'normal', sizeReasons: [], fallback: null, hunks: [{
        hunkID: 'next-hunk', header: '@@ -0,0 +1 @@', oldRange: { start: 0, count: 0 },
        newRange: { start: 1, count: 1 }, lines: [{ lineID: 'next-line', kind: 'addition', oldLineNumber: null, newLineNumber: 1, content: 'let next = true' }]
      }]
    }]}});
    bridge.receive({ ...base, sequence: 2, operation: 'completeDocument', payload: null });
    return true;
    })()
    """

  private static let recoveryDocument = DiffDocument(
    documentID: "trees-recovery-document",
    sourceKey: "trees-recovery-source",
    generation: 1,
    files: [
      DiffFile(
        fileID: "recovery-file",
        displayPath: "Sources/Recovery.swift",
        oldDisplayPath: nil,
        status: .modified,
        stats: DiffStats(additions: 1, deletions: 0),
        language: "swift",
        isBinary: false,
        isGenerated: false,
        sizeClass: .normal,
        sizeReasons: [],
        hunks: [
          DiffHunk(
            hunkID: "recovery-hunk",
            header: "@@ -0,0 +1 @@",
            oldRange: DiffRange(start: 0, count: 0),
            newRange: DiffRange(start: 1, count: 1),
            lines: [
              DiffLine(
                lineID: "recovery-line", kind: .addition, oldLineNumber: nil,
                newLineNumber: 1, content: "let recovery = true")
            ]
          )
        ],
        fallback: nil
      )
    ],
    summary: DiffDocumentSummary(filesChanged: 1, additions: 1, deletions: 0),
    renderPolicy: DiffRendererBridgeBudgets.default.renderPolicy,
    capabilities: .disabled,
    fileRail: try! DiffFileRailSnapshot(
      rows: [
        try! DiffFileRailRow(
          rowID: "recovery-row",
          path: RepositoryRelativePath("Sources/Recovery.swift"),
          status: .modified,
          stagedState: .unstaged,
          additions: 1,
          deletions: 0,
          isConflicted: false,
          isPending: false,
          contentState: .current,
          stageActionID: nil,
          unstageActionID: nil)
      ])
  )
}
