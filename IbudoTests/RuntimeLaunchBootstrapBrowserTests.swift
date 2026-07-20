import AppKit
import Foundation
import IbudoAppShell
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

@MainActor
final class RuntimeLaunchBootstrapBrowserTests: XCTestCase {
  func testBrowserOpenURLCreatesFocusedBrowserPane() throws {
    let runtime = try Self.runtime()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "browser.open_url", payload: ["url": .string("example.com")]),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "browser.open_url")))
    let browserPane = try XCTUnwrap(runtime.browserPanes().first)
    XCTAssertEqual(browserPane.browserContext?.currentURL?.absoluteString, "https://example.com")
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, browserPane.id)
  }

  func testBrowserOpenURLWithoutURLCreatesFocusedEmptyPaneWithoutRuntimeHandle() throws {
    let runtime = try Self.runtime()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "browser.open_url"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "browser.open_url")))
    let browserPane = try XCTUnwrap(runtime.browserPanes().first)
    XCTAssertNil(browserPane.browserContext?.currentURL)
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, browserPane.id)

    _ = runtime.browserPaneContentRenderer()(
      PaneContentRenderRequest(
        paneContentID: browserPane.id,
        displayIndex: browserPane.displayIndex,
        title: browserPane.effectiveTitle,
        kind: browserPane.kind,
        paneContent: browserPane,
        isKeyboardFocused: true
      )
    )

    XCTAssertFalse(runtime.browserRuntimeStore.activePaneContentIDs.contains(browserPane.id))
  }

  func testBrowserOpenURLRejectsBlankExplicitURLWithoutCreatingEmptyPane() throws {
    let runtime = try Self.runtime()

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "browser.open_url", payload: ["url": .string(" ")]),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertFailureDiagnostic(result, "invalid_browser_open_url_payload")
    XCTAssertTrue(runtime.browserPanes().isEmpty)
  }

  func testBrowserOpenURLTargetsExistingBrowserPaneWithoutCreatingDuplicate() throws {
    let runtime = try Self.runtime()
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "browser.open_url", payload: ["url": .string("example.com")]),
      context: runtime.currentActionContext()
    )
    let browserPane = try XCTUnwrap(runtime.browserPanes().first)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "browser.open_url",
        payload: [
          "url": .string("example.org/docs"),
          "pane_id": .string(browserPane.id.rawValue),
        ]
      ),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "browser.open_url")))
    let browserPanes = runtime.browserPanes()
    XCTAssertEqual(browserPanes.count, 1)
    XCTAssertEqual(
      browserPanes.first?.browserContext?.currentURL?.absoluteString,
      "https://example.org/docs"
    )
  }

  func testPaneFocusRestoresBrowserWebViewFirstResponder() throws {
    let factory = TestBrowserWebViewFactory()
    let runtime = try Self.runtime(browserWebViewFactory: factory)
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "browser.open_url", payload: ["url": .string("example.com")]),
      context: runtime.currentActionContext()
    )
    let browserPane = try XCTUnwrap(runtime.browserPanes().first)
    _ = runtime.browserPaneContentRenderer()(
      PaneContentRenderRequest(
        paneContentID: browserPane.id,
        displayIndex: browserPane.displayIndex,
        title: browserPane.effectiveTitle,
        kind: browserPane.kind,
        paneContent: browserPane,
        isKeyboardFocused: true
      )
    )
    let webView = try XCTUnwrap(factory.webViews.first)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.focus",
        payload: [
          "workspace_tab_id": .string(runtime.workspaceTabStore.selectedTabID.rawValue),
          "pane_id": .string(browserPane.id.rawValue),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))
    XCTAssertEqual(webView.focusRequestCount, 1)
  }

  func testPaneFocusDefersBrowserWebViewFocusUntilHostAttaches() throws {
    let factory = TestBrowserWebViewFactory()
    let runtime = try Self.runtime(browserWebViewFactory: factory)
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "browser.open_url", payload: ["url": .string("example.com")]),
      context: runtime.currentActionContext()
    )
    let browserPane = try XCTUnwrap(runtime.browserPanes().first)
    _ = runtime.browserPaneContentRenderer()(
      PaneContentRenderRequest(
        paneContentID: browserPane.id,
        displayIndex: browserPane.displayIndex,
        title: browserPane.effectiveTitle,
        kind: browserPane.kind,
        paneContent: browserPane,
        isKeyboardFocused: true
      )
    )
    let webView = try XCTUnwrap(factory.webViews.first)
    webView.focusOutcome = .webViewNotInWindow

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.focus",
        payload: [
          "workspace_tab_id": .string(runtime.workspaceTabStore.selectedTabID.rawValue),
          "pane_id": .string(browserPane.id.rawValue),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))
    XCTAssertEqual(webView.focusRequestCount, 1)
    XCTAssertTrue(runtime.hasPendingBrowserWebViewFocus(for: browserPane.id))

    XCTAssertEqual(
      runtime.attemptPendingBrowserWebViewFocus(for: browserPane.id),
      .webViewNotInWindow
    )
    XCTAssertTrue(runtime.hasPendingBrowserWebViewFocus(for: browserPane.id))

    webView.focusOutcome = .focused

    XCTAssertEqual(runtime.attemptPendingBrowserWebViewFocus(for: browserPane.id), .focused)
    XCTAssertFalse(runtime.hasPendingBrowserWebViewFocus(for: browserPane.id))
    XCTAssertEqual(webView.focusRequestCount, 3)
  }

  func testPaneFocusFocusesAttachedBrowserWebViewImmediately() throws {
    let factory = TestBrowserWebViewFactory()
    let scheduler = ManualBrowserFocusRetryScheduler()
    let runtime = try Self.runtime(
      browserWebViewFactory: factory,
      browserFocusRetryScheduler: scheduler
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "browser.open_url", payload: ["url": .string("example.com")]),
      context: runtime.currentActionContext()
    )
    let browserPane = try XCTUnwrap(runtime.browserPanes().first)
    _ = runtime.browserPaneContentRenderer()(
      PaneContentRenderRequest(
        paneContentID: browserPane.id,
        displayIndex: browserPane.displayIndex,
        title: browserPane.effectiveTitle,
        kind: browserPane.kind,
        paneContent: browserPane,
        isKeyboardFocused: true
      )
    )
    let webView = try XCTUnwrap(factory.webViews.first)
    webView.focusOutcome = .focused

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.focus",
        payload: [
          "workspace_tab_id": .string(runtime.workspaceTabStore.selectedTabID.rawValue),
          "pane_id": .string(browserPane.id.rawValue),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))
    XCTAssertEqual(webView.focusRequestCount, 1)
    XCTAssertFalse(runtime.hasPendingBrowserWebViewFocus(for: browserPane.id))

    XCTAssertEqual(scheduler.scheduledCount, 1)
    scheduler.advance()

    XCTAssertEqual(webView.focusRequestCount, 2)
    XCTAssertEqual(scheduler.scheduledCount, 0)
    XCTAssertFalse(runtime.hasPendingBrowserWebViewFocus(for: browserPane.id))
  }

  func testPaneFocusDoesNotStealFocusFromBrowserOwnedTextInput() throws {
    let factory = TestBrowserWebViewFactory()
    let runtime = try Self.runtime(
      browserWebViewFactory: factory,
      browserRuntimeFocusSuppressionOverride: { true }
    )
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "browser.open_url", payload: ["url": .string("example.com")]),
      context: runtime.currentActionContext()
    )
    let browserPane = try XCTUnwrap(runtime.browserPanes().first)
    _ = runtime.browserPaneContentRenderer()(
      PaneContentRenderRequest(
        paneContentID: browserPane.id,
        displayIndex: browserPane.displayIndex,
        title: browserPane.effectiveTitle,
        kind: browserPane.kind,
        paneContent: browserPane,
        isKeyboardFocused: true
      )
    )
    let webView = try XCTUnwrap(factory.webViews.first)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.focus",
        payload: [
          "workspace_tab_id": .string(runtime.workspaceTabStore.selectedTabID.rawValue),
          "pane_id": .string(browserPane.id.rawValue),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))
    XCTAssertEqual(webView.focusRequestCount, 0)
    XCTAssertFalse(runtime.hasPendingBrowserWebViewFocus(for: browserPane.id))
  }

  func testBrowserOpenURLSearchesOrdinaryTextAndRejectsNonBrowserTarget() throws {
    let runtime = try Self.runtime()
    let terminalPane = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.paneContents.first)

    let searchResult = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "browser.open_url", payload: ["url": .string("search terms")]),
      context: runtime.currentActionContext()
    )
    let nonBrowserTargetResult = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "browser.open_url",
        payload: [
          "url": .string("example.com"),
          "pane_id": .string(terminalPane.id.rawValue),
        ]
      ),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(searchResult, .succeeded(ActionDispatchReceipt(actionID: "browser.open_url")))
    XCTAssertEqual(
      runtime.browserPanes().first?.browserContext?.currentURL?.absoluteString,
      "https://duckduckgo.com/?q=search%20terms"
    )
    XCTAssertFailureDiagnostic(nonBrowserTargetResult, "browser_target_not_browser")
    XCTAssertEqual(runtime.browserPanes().count, 1)
  }

  func testBrowserOpenURLUsesConfiguredGoogleSearchEngine() throws {
    let runtime = try Self.runtime(configuration: Self.configuration(searchEngine: .google))

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "browser.open_url", payload: ["url": .string("search terms")]),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "browser.open_url")))
    XCTAssertEqual(
      runtime.browserPanes().first?.browserContext?.currentURL?.absoluteString,
      "https://www.google.com/search?q=search%20terms"
    )
  }

  func testClosingBrowserPaneReleasesPreparedRuntimeHandle() throws {
    let runtime = try Self.runtime()
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "browser.open_url", payload: ["url": .string("about:blank")]),
      context: runtime.currentActionContext()
    )
    let browserPane = try XCTUnwrap(runtime.browserPanes().first)

    _ = runtime.browserPaneContentRenderer()(
      PaneContentRenderRequest(
        paneContentID: browserPane.id,
        displayIndex: browserPane.displayIndex,
        title: browserPane.effectiveTitle,
        kind: browserPane.kind,
        paneContent: browserPane,
        isKeyboardFocused: true
      )
    )

    XCTAssertTrue(runtime.browserRuntimeStore.activePaneContentIDs.contains(browserPane.id))

    let closeResult = runtime.workspaceTabStore.closePaneContent(
      browserPane.id,
      in: runtime.workspaceTabStore.selectedTabID
    )
    runtime.reconcileBrowserRuntimes()

    XCTAssertEqual(
      closeResult,
      .closed(closedPaneContentID: browserPane.id, selectedPaneContentID: "pane-1")
    )
    XCTAssertFalse(runtime.browserRuntimeStore.activePaneContentIDs.contains(browserPane.id))
  }

  func testRestoredBrowserPaneEmitsDeferredDiagnosticWithoutPreparingRuntimeHandle() throws {
    let lines = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let runtime = try Self.restoredBrowserRuntime(
      currentURL: "https://user:pass@example.com/docs?token=secret#fragment",
      selectedBrowser: false,
      lines: lines
    )

    XCTAssertTrue(runtime.browserRuntimeStore.activePaneContentIDs.isEmpty)
    let attributes = try Self.traceAttributes(
      named: "browser.restore_deferred",
      in: lines.lines
    )
    XCTAssertEqual(attributes["browser.pane_content_id"] as? String, "pane-browser")
    XCTAssertEqual(attributes["browser.profile_id"] as? String, "default")
    XCTAssertEqual(attributes["browser.url.scheme"] as? String, "https")
    XCTAssertEqual(attributes["browser.url.host"] as? String, "example.com")
    XCTAssertEqual(attributes["browser.url.classification"] as? String, "remote_web")
    XCTAssertFalse(lines.lines.contains { $0.contains("user:pass") })
    XCTAssertFalse(lines.lines.contains { $0.contains("token=secret") })
    XCTAssertFalse(lines.lines.contains { $0.contains("fragment") })
    XCTAssertFalse(lines.lines.contains { $0.contains(#""name":"browser.restore_loaded""#) })
  }

  func testRestoredBrowserPaneEmitsLoadedDiagnosticWhenRuntimeFirstPrepared() throws {
    let lines = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let runtime = try Self.restoredBrowserRuntime(
      currentURL: "https://user:pass@example.com/docs?token=secret#fragment",
      selectedBrowser: true,
      lines: lines
    )
    let browserPane = try XCTUnwrap(runtime.browserPanes().first)

    _ = runtime.browserPaneContentRenderer()(
      PaneContentRenderRequest(
        paneContentID: browserPane.id,
        displayIndex: browserPane.displayIndex,
        title: browserPane.effectiveTitle,
        kind: browserPane.kind,
        paneContent: browserPane,
        isKeyboardFocused: true
      )
    )

    XCTAssertTrue(runtime.browserRuntimeStore.activePaneContentIDs.contains(browserPane.id))
    let attributes = try Self.traceAttributes(
      named: "browser.restore_loaded",
      in: lines.lines
    )
    XCTAssertEqual(attributes["browser.pane_content_id"] as? String, "pane-browser")
    XCTAssertEqual(attributes["browser.profile_id"] as? String, "default")
    XCTAssertEqual(attributes["browser.url.scheme"] as? String, "https")
    XCTAssertEqual(attributes["browser.url.host"] as? String, "example.com")
    XCTAssertEqual(attributes["browser.url.classification"] as? String, "remote_web")
    XCTAssertFalse(lines.lines.contains { $0.contains("user:pass") })
    XCTAssertFalse(lines.lines.contains { $0.contains("token=secret") })
    XCTAssertFalse(lines.lines.contains { $0.contains("fragment") })
  }

  private static func runtime(
    configuration: ConfigurationBootstrapResult? = nil,
    browserWebViewFactory: TestBrowserWebViewFactory = TestBrowserWebViewFactory(),
    browserRuntimeFocusSuppressionOverride: (@MainActor () -> Bool)? = nil,
    browserFocusRetryScheduler: any BrowserFocusRetryScheduling =
      BrowserFocusDispatchRetryScheduler()
  ) throws -> IbudoRuntime {
    try RuntimeLaunchBootstrap.runtime(
      configuration: configuration,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      browserWebViewFactory: browserWebViewFactory,
      browserRuntimeFocusSuppressionOverride: browserRuntimeFocusSuppressionOverride,
      browserFocusRetryScheduler: browserFocusRetryScheduler
    )
  }

  private static func configuration(
    searchEngine: BrowserSearchEngine
  ) -> ConfigurationBootstrapResult {
    var config = IbudoConfig.defaults
    config.browser.defaultSearchEngine = searchEngine
    let root = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)

    return ConfigurationBootstrapResult(
      config: config,
      keymap: .defaults,
      paths: ConfigurationPaths(
        configURL: root.appendingPathComponent("config.toml"),
        keymapURL: root.appendingPathComponent("keymap.jsonc")
      ),
      createdFiles: [],
      configState: .loaded,
      keymapState: .defaulted,
      diagnostics: []
    )
  }

  private static func restoredBrowserRuntime(
    currentURL: String,
    selectedBrowser: Bool,
    lines: RuntimeLaunchBootstrapTests.InMemoryTraceLineSink
  ) throws -> IbudoRuntime {
    let rows = try restoredBrowserRows(currentURL: currentURL, selectedBrowser: selectedBrowser)
    let plan = try SessionRestorePlanner(defaultTerminalCWD: "/Users/example").plan(
      from: rows,
      restoreOnStartup: .lastSession
    )
    return try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      copyToPasteboard: { _ in },
      restorePlan: plan,
      browserWebViewFactory: TestBrowserWebViewFactory()
    )
  }

  private static func restoredBrowserRows(
    currentURL: String,
    selectedBrowser: Bool
  ) throws -> SessionRowSnapshot {
    let tabID = WorkspaceTabID("tab-browser")
    let terminalPaneID = PaneContentID("pane-terminal")
    let browserPaneID = PaneContentID("pane-browser")
    let selectedPaneID = selectedBrowser ? browserPaneID : terminalPaneID

    return try SessionRestoreFixture.rows(
      selectedTabID: tabID,
      tabs: [
        SessionRestoreFixture.tabPayload(
          id: tabID,
          generatedTitle: "Browser Restore",
          focusedPaneID: selectedPaneID,
          lastFocusedTerminalLikePaneID: terminalPaneID,
          focusHistory: [selectedPaneID, terminalPaneID]
        )
      ],
      panes: [
        SessionRestoreFixture.panePayload(id: terminalPaneID, tabID: tabID),
        restoredBrowserPanePayload(id: browserPaneID, tabID: tabID, currentURL: currentURL),
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabID,
          paneIDs: [terminalPaneID, browserPaneID],
          slotIDs: ["slot-terminal", "slot-browser"]
        )
      ]
    )
  }

  private static func restoredBrowserPanePayload(
    id: PaneContentID,
    tabID: WorkspaceTabID,
    currentURL: String
  ) throws -> SessionPanePayloadV1 {
    SessionPanePayloadV1(
      workspaceTabID: tabID.rawValue,
      paneContentID: id.rawValue,
      kind: PaneKind.browser.rawValue,
      generatedTitle: "Browser 1",
      lastProgramTitle: nil,
      terminalContext: nil,
      sanitizedEnvironmentOverrides: [:],
      browserContext: SessionBrowserPaneContextPayloadV1(
        currentURL: try XCTUnwrap(URL(string: currentURL)),
        profileID: BrowserProfileID.default.rawValue,
        title: "Example Docs",
        lastCommittedURL: try XCTUnwrap(URL(string: "https://example.com/home"))
      ),
      filePreviewContext: nil,
      changesContext: nil,
      capturedPanelContext: nil,
      createdAt: SessionRestoreFixture.now,
      updatedAt: SessionRestoreFixture.now
    )
  }

  private static func traceAttributes(
    named name: String,
    in lines: [String]
  ) throws -> [String: Any] {
    let object = try RuntimeLaunchBootstrapTests.parseTraceObject(from: lines, named: name)
    return try XCTUnwrap(object["attributes"] as? [String: Any])
  }
}

@MainActor
private final class ManualBrowserFocusRetryScheduler: BrowserFocusRetryScheduling {
  private var actions: [@MainActor () -> Void] = []

  var scheduledCount: Int {
    actions.count
  }

  func schedule(_ action: @escaping @MainActor () -> Void) {
    actions.append(action)
  }

  func advance() {
    actions.removeFirst()()
  }
}

private func XCTAssertFailureDiagnostic(
  _ result: ActionDispatchResult,
  _ diagnosticCode: String,
  file: StaticString = #filePath,
  line: UInt = #line
) {
  guard case .failed(let failure) = result else {
    XCTFail("Expected failed result, got \(result)", file: file, line: line)
    return
  }
  XCTAssertEqual(failure.diagnostic.diagnosticCode, diagnosticCode, file: file, line: line)
}

extension IbudoRuntime {
  fileprivate func browserPanes() -> [PaneContentRecord] {
    workspaceTabStore.selectedTab?.paneContents.filter { $0.kind == .browser } ?? []
  }
}

@MainActor
private final class TestBrowserWebViewFactory: BrowserWebViewFactory {
  private(set) var webViews: [TestBrowserWebView] = []

  func makeWebView(configuration _: BrowserWebViewConfiguration) -> any BrowserWebView {
    let webView = TestBrowserWebView()
    webViews.append(webView)
    return webView
  }
}

@MainActor
private final class TestBrowserWebView: BrowserWebView {
  let testHostView = NSView()
  var metadataHandler: BrowserRuntimeMetadataHandler?
  var lifecycleHandler: BrowserRuntimeLifecycleHandler?
  var navigationGeneration = 0
  private(set) var focusRequestCount = 0
  var focusOutcome = BrowserWebViewFocusOutcome.focused

  var hostView: NSView {
    testHostView
  }

  func load(_: URL) {}
  func focus() -> BrowserWebViewFocusOutcome {
    focusRequestCount += 1
    return focusOutcome
  }
  func stopLoading() {}
  func detachRuntimeObservers() {
    metadataHandler = nil
    lifecycleHandler = nil
  }
}
