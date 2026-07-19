import AppKit
import CryptoKit
import Foundation
import IbudoCore
import IbudoDiffRuntime
import IbudoWebAssets
import WebKit
import XCTest

@MainActor
final class DiffRendererBundleWebKitTests: XCTestCase {
  func testLoadsProductionEntryGraphAndExplicitModuleWorkerThroughCustomScheme() async throws {
    _ = NSApplication.shared
    let catalog = try productionCatalog()
    var servedPaths: [String] = []
    var state: DiffRendererWebViewState = .idle
    var states: [DiffRendererWebViewState] = []
    let ready = expectation(description: "renderer shell ready")
    let latencyProbe = MainActorLatencyProbe(intervalMilliseconds: 10)
    let shell = DiffRendererWebView(
      paneID: "component-pane",
      source: DiffRendererSchemeAssetSource(catalog: catalog),
      resourceHandler: { servedPaths.append($0) }
    )
    shell.stateHandler = {
      state = $0
      states.append($0)
      if $0 == .ready { ready.fulfill() }
    }

    latencyProbe.start()
    let configuration = Task {
      try await shell.configure(runtimeConfiguration(paneID: "component-pane"))
    }
    shell.load()
    await fulfillment(of: [ready], timeout: 15)
    try await configuration.value
    let graphLoadMaximumDelay = latencyProbe.maximumDelayMilliseconds
    latencyProbe.reset()

    let title = try await shell.evaluateJavaScript("document.title") as? String
    let mainLabel =
      try await shell.evaluateJavaScript(
        "document.querySelector('main')?.getAttribute('aria-label')"
      ) as? String
    let workerPath = try XCTUnwrap(catalog.manifest.workers.first)
    let workerChunk = try XCTUnwrap(
      catalog.resources.first {
        $0.path.contains("/workers/chunks/") && $0.role == .chunk
      }?.path)
    let productionGraphData = try catalog.data(for: "metadata/ibudo-production-graph.json")
    let productionGraph = try JSONDecoder().decode(ProductionGraph.self, from: productionGraphData)
    let pierreEntry = try XCTUnwrap(
      productionGraph.nodes.first { $0.entry && $0.packages.contains("@pierre/diffs") }?.file
    )
    let workerResult =
      try await shell.callAsyncJavaScript(
        """
        return await new Promise((resolve, reject) => {
          const worker = new Worker(new URL('./\(workerPath)', document.baseURI), { type: 'module' });
          const initializeID = 'shell-proof-initialize';
          const fileID = 'shell-proof-file';
          const theme = {
            name: 'ibudo-shell-proof',
            type: 'dark',
            colors: {
              'editor.background': '#1d2021',
              'editor.foreground': '#ebdbb2'
            },
            tokenColors: [{ settings: { foreground: '#ebdbb2' } }]
          };
          const fail = (reason) => {
            clearTimeout(timeout);
            worker.terminate();
            reject(new Error(reason));
          };
          const exactKeys = (value, expected) =>
            value && typeof value === 'object' &&
            Object.keys(value).sort().join(',') === [...expected].sort().join(',');
          const timeout = setTimeout(() => fail('worker timeout'), 5000);
          worker.addEventListener('error', () => fail('worker error'));
          worker.addEventListener('messageerror', () => fail('worker message error'));
          worker.addEventListener('message', ({ data }) => {
            if (data?.type === 'error') return fail('worker response error');
            if (data?.id === initializeID) {
              if (!exactKeys(data, ['type', 'requestType', 'id', 'sentAt']) ||
                  data.type !== 'success' || data.requestType !== 'initialize' ||
                  !Number.isFinite(data.sentAt)) return fail('malformed initialize response');
              worker.postMessage({
                type: 'file',
                id: fileID,
                file: { name: 'shell-proof.txt', contents: 'Ibudo shell worker proof', lang: 'text' }
              });
              return;
            }
            if (data?.id !== fileID ||
                !exactKeys(data, ['type', 'requestType', 'id', 'result', 'options', 'sentAt']) ||
                data.type !== 'success' || data.requestType !== 'file' ||
                !Number.isFinite(data.sentAt) ||
                !exactKeys(data.result, ['code', 'themeStyles', 'baseThemeType']) ||
                !Array.isArray(data.result.code) || data.result.code.length === 0 ||
                typeof data.result.themeStyles !== 'string' || data.result.baseThemeType !== 'dark' ||
                data.options?.theme !== 'ibudo-shell-proof' ||
                data.options?.useTokenTransformer !== false ||
                data.options?.tokenizeMaxLineLength !== 1000) {
              return fail('malformed file response');
            }
            clearTimeout(timeout);
            worker.terminate();
            resolve({
              initializeRequestType: 'initialize',
              fileRequestType: data.requestType,
              highlightedNodeCount: data.result.code.length,
              baseThemeType: data.result.baseThemeType
            });
          });
          worker.postMessage({
            type: 'initialize',
            id: initializeID,
            renderOptions: {
              theme: 'ibudo-shell-proof',
              useTokenTransformer: false,
              tokenizeMaxLineLength: 1000,
              lineDiffType: 'word-alt',
              maxLineDiffLength: 1000
            },
            preferredHighlighter: 'shiki-wasm',
            resolvedThemes: [theme],
            resolvedLanguages: [],
          });
        });
        """
      ) as? [String: Any]
    let workerMaximumDelay = latencyProbe.stop()

    XCTAssertEqual(state, .ready)
    XCTAssertTrue(states.contains(.loaded))
    XCTAssertEqual(title, "Ibudo Diff Renderer")
    XCTAssertEqual(mainLabel, "Diff renderer")
    XCTAssertEqual(workerResult?["initializeRequestType"] as? String, "initialize")
    XCTAssertEqual(workerResult?["fileRequestType"] as? String, "file")
    XCTAssertGreaterThan(workerResult?["highlightedNodeCount"] as? Int ?? 0, 0)
    XCTAssertEqual(workerResult?["baseThemeType"] as? String, "dark")
    XCTAssertLessThan(graphLoadMaximumDelay, 250)
    XCTAssertLessThan(workerMaximumDelay, 250)
    print(
      "Diff renderer main-thread callback delay: graph=\(graphLoadMaximumDelay)ms worker=\(workerMaximumDelay)ms"
    )
    XCTAssertTrue(servedPaths.contains(catalog.manifest.entryHTML))
    XCTAssertTrue(
      catalog.resources.filter { $0.role == .style }.contains { servedPaths.contains($0.path) })
    XCTAssertTrue(
      catalog.resources.filter { $0.role == .chunk }.contains { servedPaths.contains($0.path) })
    XCTAssertTrue(servedPaths.contains(pierreEntry))
    XCTAssertTrue(servedPaths.contains(workerPath))
    XCTAssertTrue(servedPaths.contains(workerChunk))
    XCTAssertFalse(shell.configuration.websiteDataStore.isPersistent)
    #if DEBUG
      XCTAssertTrue(shell.hostView.cast(WKWebView.self)?.isInspectable == true)
    #else
      XCTAssertTrue(shell.hostView.cast(WKWebView.self)?.isInspectable == false)
    #endif
    shell.detach()
  }

  func testManifestGraphHasVerifiedMIMEHashesAndBoundedBodies() throws {
    let catalog = try productionCatalog()
    let resolver = DiffRendererSchemeRequestResolver(
      source: DiffRendererSchemeAssetSource(catalog: catalog))

    for resource in catalog.resources {
      let url = try XCTUnwrap(URL(string: "ibudo-diff://bundle/\(resource.path)"))
      let response = try resolver.resolve(URLRequest(url: url)).get()
      XCTAssertEqual(response.mimeType, resource.mime)
      XCTAssertEqual(
        SHA256.hash(data: response.body).map { String(format: "%02x", $0) }.joined(),
        resource.sha256
      )
      XCTAssertLessThanOrEqual(response.body.count, resolver.maximumBodyBytes)
    }
  }

  func testDeniesExternalNavigationWindowsFetchAndDynamicSubresources() async throws {
    _ = NSApplication.shared
    let catalog = try productionCatalog()
    var externalLinks: [DiffRendererExternalLink] = []
    let ready = expectation(description: "renderer ready")
    let shell = DiffRendererWebView(
      paneID: "policy-pane",
      source: DiffRendererSchemeAssetSource(catalog: catalog),
      externalLinkHandler: { externalLinks.append($0) }
    )
    shell.stateHandler = { if $0 == .ready { ready.fulfill() } }
    let configuration = Task {
      try await shell.configure(runtimeConfiguration(paneID: "policy-pane"))
    }
    shell.load()
    await fulfillment(of: [ready], timeout: 15)
    try await configuration.value

    let outcomes =
      try await shell.callAsyncJavaScript(
        """
        return await Promise.all([
          fetch('https://example.com/fetch').then(() => 'loaded', () => 'blocked'),
          new Promise((resolve) => {
            const script = document.createElement('script');
            script.src = 'https://example.com/script.js';
            script.onload = () => resolve('loaded'); script.onerror = () => resolve('blocked');
            document.head.append(script);
          }),
          new Promise((resolve) => {
            const style = document.createElement('link');
            style.rel = 'stylesheet'; style.href = 'https://example.com/style.css';
            style.onload = () => resolve('loaded'); style.onerror = () => resolve('blocked');
            document.head.append(style);
          }),
          new Promise((resolve) => {
            const image = new Image(); image.onload = () => resolve('loaded');
            image.onerror = () => resolve('blocked'); image.src = 'https://example.com/image.png';
          }),
          new Promise((resolve) => {
            try {
              const worker = new Worker('https://example.com/worker.js', { type: 'module' });
              worker.onerror = () => { worker.terminate(); resolve('blocked'); };
              setTimeout(() => { worker.terminate(); resolve('blocked'); }, 300);
            } catch { resolve('blocked'); }
          }),
          new Promise((resolve) => {
            const script = document.createElement('script');
            script.src = 'data:text/javascript,window.__ibudoDataScriptExecuted=true';
            script.onload = () => resolve(window.__ibudoDataScriptExecuted ? 'executed' : 'blocked');
            script.onerror = () => resolve('blocked'); document.head.append(script);
          }),
          new Promise((resolve) => {
            const script = document.createElement('script');
            const url = URL.createObjectURL(new Blob(['window.__ibudoBlobScriptExecuted=true'], {type:'text/javascript'}));
            script.src = url;
            script.onload = () => { URL.revokeObjectURL(url); resolve(window.__ibudoBlobScriptExecuted ? 'executed' : 'blocked'); };
            script.onerror = () => { URL.revokeObjectURL(url); resolve('blocked'); }; document.head.append(script);
          }),
          new Promise((resolve) => {
            try {
              const worker = new Worker('data:text/javascript,postMessage("executed")');
              worker.onmessage = () => { worker.terminate(); resolve('executed'); };
              worker.onerror = () => { worker.terminate(); resolve('blocked'); };
              setTimeout(() => { worker.terminate(); resolve('blocked'); }, 300);
            } catch { resolve('blocked'); }
          }),
          new Promise((resolve) => {
            const url = URL.createObjectURL(new Blob(['postMessage("executed")'], {type:'text/javascript'}));
            try {
              const worker = new Worker(url);
              worker.onmessage = () => { worker.terminate(); URL.revokeObjectURL(url); resolve('executed'); };
              worker.onerror = () => { worker.terminate(); URL.revokeObjectURL(url); resolve('blocked'); };
              setTimeout(() => { worker.terminate(); URL.revokeObjectURL(url); resolve('blocked'); }, 300);
            } catch { URL.revokeObjectURL(url); resolve('blocked'); }
          })
        ]);
        """
      ) as? [String]
    _ = try await shell.evaluateJavaScript(
      "(() => { window.open('https://example.com/window', '_blank'); return true; })()"
    )
    _ = try await shell.evaluateJavaScript("location.href = 'https://example.com/navigation'")
    try await Task.sleep(for: .milliseconds(250))
    let currentLocation = try await shell.evaluateJavaScript("location.href") as? String
    let externalTimingCount =
      try await shell.evaluateJavaScript(
        "performance.getEntriesByType('resource').filter((entry) => entry.name.startsWith('http')).length"
      ) as? Int

    XCTAssertEqual(outcomes, Array(repeating: "blocked", count: 9))
    XCTAssertEqual(currentLocation, "ibudo-diff://bundle/\(catalog.manifest.entryHTML)")
    XCTAssertEqual(externalTimingCount, 0)
    XCTAssertEqual(externalLinks.count, 1)
    shell.detach()
  }

  func testRejectsSubframeMessagesAndDegradesWhenEntryResourceIsMissing() async throws {
    _ = NSApplication.shared
    let malformedHTML = Data(
      """
      <!doctype html><html><body><script>
      if (!sessionStorage.getItem('sentMalformed')) {
        sessionStorage.setItem('sentMalformed', 'true');
        setTimeout(() => {
          window.webkit.messageHandlers.ibudoDiffRenderer.postMessage({
            kind: 'shellReady', protocolVersion: true, buildIdentity: 'boolproof', shell: 'ready'
          });
        }, 20);
      }
      </script></body></html>
      """.utf8
    )
    let malformedHash = SHA256.hash(data: malformedHTML).map { String(format: "%02x", $0) }.joined()
    let malformedSource = DiffRendererSchemeAssetSource(
      entryPath: "index.html",
      protocolVersion: 7,
      buildIdentity: "boolproof",
      resources: [
        DiffRendererSchemeResource(
          path: "index.html",
          sha256: malformedHash,
          mimeType: "text/html"
        )
      ],
      load: { _ in malformedHTML }
    )
    let malformedEvents = LockedDiagnosticEvents()
    let malformedDegraded = expectation(description: "malformed shell degrades")
    let retryLoaded = expectation(description: "retry shell loads")
    let validReady = expectation(description: "valid shell becomes ready")
    let malformedShell = DiffRendererWebView(
      paneID: "malformed-pane",
      source: malformedSource,
      diagnostics: DiffRendererDiagnostics(recorder: { malformedEvents.append($0) }),
      readinessTimeout: .milliseconds(80)
    )
    var malformedLoadCount = 0
    malformedShell.stateHandler = {
      if $0 == .degraded(.shellReadyMalformed) { malformedDegraded.fulfill() }
      if $0 == .loaded {
        malformedLoadCount += 1
        if malformedLoadCount == 2 { retryLoaded.fulfill() }
      }
      if $0 == .ready { validReady.fulfill() }
    }
    malformedShell.load()
    await fulfillment(of: [malformedDegraded], timeout: 10)
    XCTAssertEqual(malformedShell.state, .degraded(.shellReadyMalformed))
    XCTAssertTrue(
      malformedEvents.snapshot.contains {
        $0.phase == .bridge && $0.failureCode == "shell_ready_malformed"
      }
    )
    malformedShell.retry()
    await fulfillment(of: [retryLoaded], timeout: 10)
    _ = try await malformedShell.evaluateJavaScript(
      """
      (() => {
        window.webkit.messageHandlers.ibudoDiffRenderer.postMessage({
          kind: 'shellReady', protocolVersion: 7, buildIdentity: 'boolproof', shell: 'ready'
        });
        return true;
      })()
      """
    )
    await fulfillment(of: [validReady], timeout: 10)
    try await Task.sleep(for: .milliseconds(140))
    XCTAssertEqual(malformedShell.state, .ready)
    malformedShell.detach()

    let incompatibleHTML = Data(
      """
      <!doctype html><script>
      window.webkit.messageHandlers.ibudoDiffRenderer.postMessage({
        kind:'shellReady',protocolVersion:99,buildIdentity:'incompatible',shell:'ready'
      });
      </script>
      """.utf8
    )
    let incompatibleHash = SHA256.hash(data: incompatibleHTML).map {
      String(format: "%02x", $0)
    }.joined()
    let incompatibleSource = DiffRendererSchemeAssetSource(
      entryPath: "index.html",
      protocolVersion: 9,
      buildIdentity: "incompatible",
      resources: [
        DiffRendererSchemeResource(
          path: "index.html",
          sha256: incompatibleHash,
          mimeType: "text/html"
        )
      ],
      load: { _ in incompatibleHTML }
    )
    let incompatibleDegraded = expectation(description: "incompatible shell degrades")
    let incompatibleShell = DiffRendererWebView(
      paneID: "incompatible-pane",
      source: incompatibleSource,
      readinessTimeout: .seconds(1)
    )
    incompatibleShell.stateHandler = {
      if $0 == .degraded(.shellReadyIncompatible) { incompatibleDegraded.fulfill() }
    }
    incompatibleShell.load()
    await fulfillment(of: [incompatibleDegraded], timeout: 10)
    XCTAssertEqual(incompatibleShell.state, .degraded(.shellReadyIncompatible))
    incompatibleShell.detach()

    let missingHTML = Data("<!doctype html><html><body>Missing handshake</body></html>".utf8)
    let missingHash = SHA256.hash(data: missingHTML).map { String(format: "%02x", $0) }.joined()
    let missingLoaded = expectation(description: "missing ready shell loads")
    let missingRetryLoaded = expectation(description: "retried missing shell loads")
    let missingTimedOut = expectation(description: "missing ready shell times out")
    let missingReady = expectation(description: "retried missing shell becomes ready")
    let missingSource = DiffRendererSchemeAssetSource(
      entryPath: "index.html",
      protocolVersion: 8,
      buildIdentity: "timeoutproof",
      resources: [
        DiffRendererSchemeResource(
          path: "index.html",
          sha256: missingHash,
          mimeType: "text/html"
        )
      ],
      load: { _ in missingHTML }
    )
    let timeoutShell = DiffRendererWebView(
      paneID: "timeout-pane",
      source: missingSource,
      readinessTimeout: .milliseconds(80)
    )
    var missingLoadCount = 0
    timeoutShell.stateHandler = {
      if $0 == .loaded {
        missingLoadCount += 1
        if missingLoadCount == 1 { missingLoaded.fulfill() }
        if missingLoadCount == 2 { missingRetryLoaded.fulfill() }
      }
      if $0 == .degraded(.shellReadinessTimeout) { missingTimedOut.fulfill() }
      if $0 == .ready { missingReady.fulfill() }
    }
    let timeoutConfiguration = Task {
      try await timeoutShell.configure(runtimeConfiguration(paneID: "timeout-pane"))
    }
    timeoutShell.load()
    await fulfillment(of: [missingLoaded, missingTimedOut], timeout: 10)
    do {
      try await timeoutConfiguration.value
      XCTFail("Configuration unexpectedly survived shell readiness timeout")
    } catch {
      XCTAssertEqual(error as? DiffRendererWebViewFailureCode, .shellReadinessTimeout)
    }
    XCTAssertTrue(timeoutShell.state.retryAvailable)
    timeoutShell.retry()
    await fulfillment(of: [missingRetryLoaded], timeout: 10)
    _ = try await timeoutShell.evaluateJavaScript(
      "window.webkit.messageHandlers.ibudoDiffRenderer.postMessage({kind:'shellReady',protocolVersion:8,buildIdentity:'timeoutproof',shell:'ready'}); true"
    )
    await fulfillment(of: [missingReady], timeout: 10)
    try await Task.sleep(for: .milliseconds(140))
    XCTAssertEqual(timeoutShell.state, .ready)
    timeoutShell.detach()

    let detachedLoaded = expectation(description: "detached shell loads")
    let detachedShell = DiffRendererWebView(
      paneID: "detached-timeout-pane",
      source: missingSource,
      readinessTimeout: .milliseconds(50)
    )
    detachedShell.stateHandler = { if $0 == .loaded { detachedLoaded.fulfill() } }
    let detachedConfiguration = Task {
      try await detachedShell.configure(runtimeConfiguration(paneID: "detached-timeout-pane"))
    }
    detachedShell.load()
    await fulfillment(of: [detachedLoaded], timeout: 10)
    detachedShell.detach()
    do {
      try await detachedConfiguration.value
      XCTFail("Detached configuration unexpectedly completed")
    } catch {
      XCTAssertEqual(error as? DiffRendererBridgeError, .superseded)
    }
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(detachedShell.state, .loaded)

    let catalog = try productionCatalog()
    var shellReadyMessages = 0
    let ready = expectation(description: "renderer ready")
    let shell = DiffRendererWebView(
      paneID: "message-pane",
      source: DiffRendererSchemeAssetSource(catalog: catalog)
    )
    shell.shellReadyHandler = { _ in shellReadyMessages += 1 }
    shell.stateHandler = { if $0 == .ready { ready.fulfill() } }
    let configuration = Task {
      try await shell.configure(runtimeConfiguration(paneID: "message-pane"))
    }
    shell.load()
    await fulfillment(of: [ready], timeout: 15)
    try await configuration.value
    _ = try await shell.evaluateJavaScript(
      """
      (() => {
        window.webkit.messageHandlers.ibudoDiffRenderer.postMessage({kind:'main'});
        return true;
      })()
      """
    )
    _ = try await shell.evaluateJavaScript(
      """
      (() => {
        window.webkit.messageHandlers.ibudoDiffRenderer.postMessage({
          kind: 'shellReady', protocolVersion: 999, buildIdentity: 'wrong', shell: 'ready'
        });
        window.webkit.messageHandlers.ibudoDiffRenderer.postMessage({
          kind: 'shellReady', protocolVersion: 1, buildIdentity: 'wrong', shell: 'ready', extra: true
        });
        return true;
      })()
      """
    )
    _ = try await shell.evaluateJavaScript(
      """
      (() => {
        const frame = document.createElement('iframe');
        document.body.append(frame);
        frame.contentWindow.webkit.messageHandlers.ibudoDiffRenderer.postMessage({kind:'subframe'});
        return true;
      })()
      """
    )
    try await Task.sleep(for: .milliseconds(100))
    XCTAssertEqual(shellReadyMessages, 1)
    shell.detach()

    let missingState = expectation(description: "missing resource degraded")
    let source = DiffRendererSchemeAssetSource(
      entryPath: "missing.html",
      protocolVersion: 1,
      buildIdentity: "missing",
      resources: [
        DiffRendererSchemeResource(
          path: "missing.html",
          sha256: String(repeating: "0", count: 64),
          mimeType: "text/html"
        )
      ],
      load: { _ in throw DiffRendererSchemeFailure.resourceUnavailable }
    )
    let missingShell = DiffRendererWebView(paneID: "missing-pane", source: source)
    missingShell.stateHandler = {
      if $0 == .degraded(.resourceUnavailable) { missingState.fulfill() }
    }
    missingShell.load()
    await fulfillment(of: [missingState], timeout: 10)
    XCTAssertTrue(missingShell.state.retryAvailable)
    missingShell.retry()
    missingShell.detach()
  }

  private func productionCatalog() throws -> DiffRendererAssetCatalog {
    try DiffRendererAssetCatalog(bundle: Bundle(for: Self.self))
  }

  private func runtimeConfiguration(paneID: String) -> DiffRendererRuntimeConfiguration {
    DiffRendererRuntimeConfiguration(
      identity: DiffRendererIdentity(
        requestID: "\(paneID)-request",
        paneID: paneID,
        documentID: "\(paneID)-document",
        generation: 1
      ),
      workerPoolSize: DiffRendererBridgeBudgets.default.workerPoolSize,
      highlightCacheEntries: DiffRendererBridgeBudgets.default.highlightCacheEntries,
      renderPolicy: DiffRendererBridgeBudgets.default.renderPolicy
    )
  }
}

private final class LockedDiagnosticEvents: @unchecked Sendable {
  private let lock = NSLock()
  private var events: [DiffRendererDiagnosticEvent] = []

  var snapshot: [DiffRendererDiagnosticEvent] {
    lock.withLock { events }
  }

  func append(_ event: DiffRendererDiagnosticEvent) {
    lock.withLock { events.append(event) }
  }
}

private struct ProductionGraph: Decodable {
  let nodes: [ProductionGraphNode]
}

private struct ProductionGraphNode: Decodable {
  let file: String
  let entry: Bool
  let packages: [String]
}

@MainActor
private final class MainActorLatencyProbe {
  private let intervalMilliseconds: Double
  private var isRunning = false
  private var samples: [Double] = []

  init(intervalMilliseconds: Double) {
    self.intervalMilliseconds = intervalMilliseconds
  }

  var maximumDelayMilliseconds: Double {
    samples.max() ?? 0
  }

  func start() {
    isRunning = true
    scheduleSample()
  }

  func reset() {
    samples.removeAll(keepingCapacity: true)
  }

  func stop() -> Double {
    isRunning = false
    return maximumDelayMilliseconds
  }

  private func scheduleSample() {
    let scheduledAt = ContinuousClock.now.advanced(by: .milliseconds(intervalMilliseconds))
    DispatchQueue.main.asyncAfter(deadline: .now() + intervalMilliseconds / 1_000) { [weak self] in
      guard let self, self.isRunning else { return }
      let duration = scheduledAt.duration(to: .now)
      let components = duration.components
      let milliseconds =
        Double(components.seconds) * 1_000 + Double(components.attoseconds) / 1_000_000_000_000_000
      self.samples.append(max(0, milliseconds))
      self.scheduleSample()
    }
  }
}

extension NSView {
  fileprivate func cast<T>(_ type: T.Type) -> T? { self as? T }
}
