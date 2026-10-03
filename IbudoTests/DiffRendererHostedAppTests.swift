import AppKit
import IbudoCore
import IbudoDiffRuntime
import IbudoWebAssets
import WebKit
import XCTest

@MainActor
final class DiffRendererHostedAppTests: XCTestCase {
  private static var retainedWindows: [NSWindow] = []

  func testFocusAndRefreshPreserveWrappedDiffAndCommentPositions() async throws {
    _ = NSApplication.shared
    let identity = DiffRendererIdentity(
      requestID: "geometry-request", paneID: "geometry-pane",
      documentID: "geometry-document", generation: 1)
    let catalog = try DiffRendererAssetCatalog(bundle: .main)
    let shell = DiffRendererWebView(
      paneID: identity.paneID, rendererIdentity: identity,
      source: DiffRendererSchemeAssetSource(catalog: catalog))
    shell.hostView.frame = NSRect(x: 0, y: 0, width: 1000, height: 900)
    let window = NSWindow(
      contentRect: shell.hostView.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.animationBehavior = .none
    window.isReleasedWhenClosed = false
    window.contentView = shell.hostView
    Self.retainedWindows.append(window)
    window.makeKeyAndOrderFront(nil)
    defer {
      window.orderOut(nil)
      window.contentView = nil
      shell.detach()
    }
    let configuration = Task {
      try await shell.configure(DiffRendererRuntimeConfiguration(
        identity: identity, workerPoolSize: 2, highlightCacheEntries: 32,
        renderPolicy: DiffRendererBridgeBudgets.default.renderPolicy))
    }
    shell.load()
    try await configuration.value
    let file = makeGeometryFile(id: "geometry-file", path: "Sources/App.swift", lane: .unstaged)
    let fileJSON = String(decoding: try JSONEncoder().encode(file), as: UTF8.self)
    let result = try await shell.callAsyncJavaScript(
      """
      let baseline = null;
      const samples = [];
      return await Promise.race([(async () => {
      const bridge = window.ibudoDiffRenderer;
      let seed = 42;
      Math.random = () => ((seed = (Math.imul(seed, 1664525) + 1013904223) >>> 0) / 4294967296);
      const identity = {requestID: 'geometry-request', paneID: 'geometry-pane',
        documentID: 'geometry-document', generation: 1};
      let sequence = 0;
      const send = (operation, payload) => {
        if (!bridge.receive({protocolVersion: 1, ...identity, sequence: sequence++, operation, payload}))
          throw new Error('Rejected ' + operation);
      };
      const frames = async () => {
        for (let frame = 0; frame < 3; frame++)
          await new Promise(resolve => requestAnimationFrame(resolve));
      };
      const file = \(fileJSON);
      file.hunks[0].newRange.count = 120;
      file.hunks[0].header = '@@ -0,0 +1,120 @@';
      file.hunks[0].lines = Array.from({length: 120}, (_, index) => ({
        lineID: 'line-' + index, kind: 'addition', oldLineNumber: null,
        newLineNumber: index + 1, content: 'let value' + index + ' = ' + 'someLongFunction(argument, anotherArgument) '.repeat(5)}));
      const comment = {commentID: 'geometry-comment', fileID: file.fileID, side: 'new',
        startLine: 61, endLine: 61, commentText: 'Saved comment'};
      const pane = {protocolVersion: 1, paneContentID: identity.paneID,
        repositoryID: 'repository', repositoryDisplayLabel: 'ibudo', revision: 1,
        requestID: identity.requestID, documentID: identity.documentID, generation: 1,
        sourceMode: 'working_tree', selectedRelativeFile: file.displayPath,
        phase: 'ready', contentState: 'current',
        summary: {filesChanged: 1, additions: 1, deletions: 0},
        fileRail: {rows: [], isVisible: true, filterText: '', selectedPath: null},
        capabilities: {availableSourceModes: ['working_tree'], canRefresh: true,
          canRetry: false, canToggleFileRail: true},
        pendingOperation: null, failure: null, restoreValues: {}, comments: [comment]};
      const metadata = {documentID: identity.documentID,
        sourceKey: 'geometry', generation: 1, summary: pane.summary,
        options: {renderPolicy: {boundedFallbackBytes: 4096},
          capabilities: {navigation: true, copy: true, fileAction: true,
            discardHunk: true, commentChip: true}, contentState: 'current'},
        fallback: null, changesPane: pane};
      send('beginDocument', {documentMetadata: metadata});
      send('appendItems', {items: [file]});
      send('completeDocument', null);
      const find = selector => {
        const direct = document.querySelector(selector);
        if (direct) return direct;
        for (const host of document.querySelectorAll('diffs-container')) {
          const found = host.shadowRoot?.querySelector(selector);
          if (found) return found;
        }
        return null;
      };
      for (const deadline = performance.now() + 10000; performance.now() < deadline && !find('.diff-file-header');) await frames();
      const header = find('.diff-file-header');
      if (!header) throw new Error('File header did not render');
      for (const header of document.querySelectorAll('.diff-file-header'))
        if (header.getAttribute('aria-expanded') !== 'true') header.click();
      for (const deadline = performance.now() + 10000; performance.now() < deadline && !find('textarea');) await frames();
      const editor = find('textarea');
      if (!editor) throw new Error('Comment did not render');
      const scroller = find('.changes-main');
      scroller.scrollTop += editor.getBoundingClientRect().top - 400;
      await frames();
      const focusGeometry = () => ({
        scroll: scroller.scrollTop,
        editorTop: editor.getBoundingClientRect().top,
        threadHeight: editor.closest('.diff-comment-thread').getBoundingClientRect().height,
        contentHeight: scroller.scrollHeight
      });
      const focusBaseline = focusGeometry();
      const focusSamples = [];
      const sampleFrames = async phase => {
        focusSamples.push({phase, ...focusGeometry()});
        for (let frame = 0; frame < 12; frame++) {
          await new Promise(resolve => requestAnimationFrame(resolve));
          focusSamples.push({phase, ...focusGeometry()});
        }
      };
      for (let cycle = 0; cycle < 3; cycle++) {
        editor.focus();
        if (editor.readOnly) throw new Error('Focus did not start editing');
        await sampleFrames('focus-' + cycle);
        if (cycle < 2) {
          const cancel = [...editor.closest('article').querySelectorAll('button')]
            .find(button => button.textContent === 'Cancel');
          if (!cancel) throw new Error('Cancel did not render');
          cancel.click();
          if (!editor.readOnly) throw new Error('Cancel did not end editing');
          await sampleFrames('cancel-' + cycle);
        }
      }
      for (const sample of focusSamples) {
        for (const key of Object.keys(focusBaseline)) {
          if (Math.abs(sample[key] - focusBaseline[key]) > 0.5)
            throw new Error('Comment focus shifted ' + key + ': ' + JSON.stringify({focusBaseline, focusSamples}));
        }
      }
      editor.value = 'Unsaved edit';
      editor.dispatchEvent(new Event('input', {bubbles: true}));
      await frames();
      const measure = () => {
        const rect = element => element?.getBoundingClientRect().top ?? null;
        const targetHeader = [...document.querySelectorAll('.diff-file-header')]
          .find(header => header.textContent.includes(file.displayPath));
        const targetContainer = targetHeader?.closest('diffs-container');
        return {header: rect(targetHeader),
          row: rect(targetContainer?.shadowRoot?.querySelector('[data-line]')),
          comment: rect(find('textarea')), toolbar: rect(find('.changes-toolbar')),
          host: rect(find('.diff-host')), scroll: find('.changes-main').scrollTop,
          containerHeight: targetContainer?.parentElement?.parentElement?.getBoundingClientRect().height,
          contentHeight: targetContainer?.parentElement?.getBoundingClientRect().height,
          text: find('textarea')?.value, sameEditor: find('textarea') === editor};
      };
      scroller.scrollTop = scroller.scrollHeight;
      await frames();
      baseline = measure();
      if (baseline.scroll <= 0) throw new Error('Fixture must scroll to its bottom');
      const reorder = value => {
        if (Array.isArray(value)) return value.map(reorder);
        if (value && typeof value === 'object') return Object.fromEntries(
          Object.entries(value).reverse().map(([key, child]) => [key, reorder(child)]));
        return value;
      };
      for (let cycle = 0; cycle < 20; cycle++) {
        pane.comments = [reorder(pane.comments[0])];
        send('updateChangesPane', {changesPane: {...pane, phase: 'refreshing', revision: ++pane.revision}});
        await frames();
        samples.push({cycle, phase: 'refreshing', ...measure()});
        send('beginFileUpdate', {fileID: file.fileID});
        send('appendFileUpdate', {fileID: file.fileID, items: [cycle % 2 === 0 ? reorder(file) : structuredClone(file)]});
        send('completeFileUpdate', {fileID: file.fileID});
        await frames();
        samples.push({cycle, phase: 'hydrated', ...measure()});
        send('updateChangesPane', {changesPane: {...pane, phase: 'ready', revision: ++pane.revision}});
        await frames();
        samples.push({cycle, phase: 'ready', ...measure()});
      }
      return JSON.stringify({baseline, samples});
      })().catch(error => JSON.stringify({error: String(error)})),
      new Promise(resolve => setTimeout(() => resolve(JSON.stringify({
        error: 'Geometry timeout'})), 15000))]);
      """)
    let json = try XCTUnwrap(result as? String)
    let data = try XCTUnwrap(json.data(using: .utf8))
    let measurements = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    XCTAssertNil(measurements["error"], json)
    let baseline = try XCTUnwrap(measurements["baseline"] as? [String: Any], json)
    let samples = try XCTUnwrap(measurements["samples"] as? [[String: Any]])
    XCTAssertEqual(samples.count, 60, json)
    for sample in [baseline] + samples {
      let containerHeight = try XCTUnwrap(sample["containerHeight"] as? Double)
      let contentHeight = try XCTUnwrap(sample["contentHeight"] as? Double)
      XCTAssertEqual(containerHeight, contentHeight, accuracy: 0.5, "\(sample)")
      for key in ["header", "row", "comment", "toolbar", "host", "scroll"] {
        let expected = try XCTUnwrap(baseline[key] as? Double, "Missing baseline \(key)")
        let actual = try XCTUnwrap(sample[key] as? Double, "Missing sample \(key)")
        XCTAssertEqual(actual, expected, accuracy: 0.5, "\(key): \(sample)")
      }
      XCTAssertEqual(sample["text"] as? String, "Unsaved edit")
      XCTAssertEqual(sample["sameEditor"] as? Bool, true)
    }
  }

  private func makeGeometryFile(
    id: String,
    path: String,
    lane: DiffLaneIdentity,
    status: DiffFileStatus = .modified
  ) -> DiffFile {
    DiffFile(
      fileID: id, displayPath: path, oldDisplayPath: nil, status: status,
      stats: DiffStats(additions: 1, deletions: 0), language: "swift", isBinary: false,
      isGenerated: false, sizeClass: .renderable, sizeReasons: [],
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

    try await handle.render(
      Self.document(
        generation: 1,
        paths: ["Sources/Alpha.swift", "Sources/Hosted.swift", "Sources/Omega.swift"],
        contentVersion: 1),
      requestID: "hosted-request")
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
    try await waitForFileHeader(
      "Sources/Hosted.swift", expanded: false, in: webView, label: "initial collapsed file")
    try await clickFileHeader("Sources/Hosted.swift", in: webView)
    try await waitForFileHeader(
      "Sources/Hosted.swift", expanded: true, in: webView, label: "expanded file")

    try await handle.render(
      Self.document(
        generation: 1,
        paths: [
          "Sources/Added.swift", "Sources/Alpha.swift", "Sources/Hosted.swift",
          "Sources/Omega.swift",
        ],
        contentVersion: 2,
        metadataOnly: true),
      requestID: "hosted-automatic-request")
    try await waitForFileHeader(
      "Sources/Hosted.swift", expanded: true, in: webView,
      label: "expanded file after automatic refresh")

    try await handle.render(
      Self.document(
        generation: 2,
        paths: [
          "Sources/Added.swift", "Sources/Alpha.swift", "Sources/Hosted.swift",
          "Sources/Omega.swift",
        ],
        contentVersion: 3),
      requestID: "hosted-manual-request")
    try await waitForFileHeader(
      "Sources/Hosted.swift", expanded: true, in: webView,
      label: "expanded file after manual refresh")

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

  private func clickFileHeader(_ path: String, in webView: WKWebView) async throws {
    let encodedPath = try XCTUnwrap(String(data: JSONEncoder().encode(path), encoding: .utf8))
    let clicked =
      try await webView.evaluateJavaScript(
        """
        (() => {
          const findHeader = (root) => {
            const header = Array.from(root.querySelectorAll('button[aria-label]'))
              .find((element) => element.getAttribute('aria-label')?.endsWith(\(encodedPath)));
            if (header) return header;
            for (const element of root.querySelectorAll('*')) {
              if (!element.shadowRoot) continue;
              const nested = findHeader(element.shadowRoot);
              if (nested) return nested;
            }
            return null;
          };
          const header = findHeader(document);
          header?.click();
          return header !== null;
        })()
        """) as? Bool
    XCTAssertEqual(clicked, true)
  }

  private func waitForFileHeader(
    _ path: String,
    expanded: Bool,
    in webView: WKWebView,
    label: String
  ) async throws {
    let encodedPath = try XCTUnwrap(String(data: JSONEncoder().encode(path), encoding: .utf8))
    var consecutiveMatches = 0
    for _ in 0..<250 {
      let state =
        try await webView.evaluateJavaScript(
          """
          (() => {
            const findHeaders = (root) => {
              const headers = Array.from(root.querySelectorAll('button[aria-label]'))
                .filter((element) => element.getAttribute('aria-label')?.endsWith(\(encodedPath)));
              for (const element of root.querySelectorAll('*')) {
                if (!element.shadowRoot) continue;
                headers.push(...findHeaders(element.shadowRoot));
              }
              return headers;
            };
            const headers = findHeaders(document);
            return {
              count: headers.length,
              matches: headers.every(
                (header) => {
                  const container = header.closest('diffs-container');
                  const hasBody = container
                    ? container.getBoundingClientRect().height >
                      header.getBoundingClientRect().height + 1
                    : false;
                  return header.getAttribute('aria-expanded') === '\(expanded)' &&
                    (!\(expanded) || hasBody);
                }
              )
            };
          })()
          """) as? [String: Any]
      if state?["count"] as? Int == 1, state?["matches"] as? Bool == true {
        consecutiveMatches += 1
        if consecutiveMatches == 15 { return }
      } else {
        consecutiveMatches = 0
      }
      try await Task.sleep(for: .milliseconds(20))
    }
    throw HostedDiffTestError.timedOut(label)
  }

  private static func document(
    generation: Int,
    paths: [String],
    contentVersion: Int,
    metadataOnly: Bool = false
  )
    -> DiffDocument
  {
    DiffDocument(
      documentID: "hosted-document",
      sourceKey: "hosted-fixture",
      generation: generation,
      files: paths.map { path in
        let fileID = "unstaged:\(path)"
        return DiffFile(
          fileID: fileID,
          displayPath: path,
          oldDisplayPath: nil,
          status: .modified,
          stats: DiffStats(additions: 1, deletions: 1),
          language: metadataOnly ? nil : "swift",
          isBinary: false,
          isGenerated: false,
          sizeClass: .renderable,
          sizeReasons: [],
          hunks: metadataOnly
            ? nil
            : [
              DiffHunk(
                hunkID: "\(fileID):hunk:0",
                header: "@@ -1 +1 @@",
                oldRange: DiffRange(start: 1, count: 1),
                newRange: DiffRange(start: 1, count: 1),
                lines: [
                  DiffLine(
                    lineID: "\(fileID):hunk:0:line:0", kind: .deletion, oldLineNumber: 1,
                    newLineNumber: nil, content: "let value = \(contentVersion - 1)"),
                  DiffLine(
                    lineID: "\(fileID):hunk:0:line:1", kind: .addition,
                    oldLineNumber: nil,
                    newLineNumber: 1, content: "let value = \(contentVersion)"),
                ]
              )
            ],
          fallback: nil,
          lane: .unstaged,
          loadState: metadataOnly ? .unloaded : nil
        )
      },
      summary: DiffDocumentSummary(
        filesChanged: paths.count, additions: paths.count, deletions: paths.count),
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

private enum HostedDiffTestError: Error {
  case timedOut(String)
}
