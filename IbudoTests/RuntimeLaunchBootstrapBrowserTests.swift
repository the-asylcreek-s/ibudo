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
  func testBrowserOpenURLCreatesFocusedBrowserPane() async throws {
    let runtime = try Self.runtime()

    let result = try await runtime.dispatchBrowserOpen(
      ActionRequest(id: "browser.open_url", payload: ["url": .string("example.com")]),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "browser.open_url")))
    let browserPane = try XCTUnwrap(runtime.browserPanes().first)
    XCTAssertEqual(browserPane.browserContext?.currentURL?.absoluteString, "https://example.com")
    XCTAssertEqual(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID, browserPane.id)
  }

  func testBrowserOpenURLWithoutURLCreatesFocusedEmptyPaneWithoutRuntimeHandle() async throws {
    let runtime = try Self.runtime()

    let result = try await runtime.dispatchBrowserOpen(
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

  func testBrowserOpenURLRejectsBlankExplicitURLWithoutCreatingEmptyPane() async throws {
    let runtime = try Self.runtime()

    let result = try await runtime.dispatchBrowserOpen(
      ActionRequest(id: "browser.open_url", payload: ["url": .string(" ")]),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertFailureDiagnostic(result, "invalid_browser_open_url_payload")
    XCTAssertTrue(runtime.browserPanes().isEmpty)
  }

  func testBrowserOpenURLTargetsExistingBrowserPaneWithoutCreatingDuplicate() async throws {
    let runtime = try Self.runtime()
    _ = try await runtime.dispatchBrowserOpen(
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

  func testPaneFocusRestoresBrowserWebViewFirstResponder() async throws {
    let factory = TestBrowserWebViewFactory()
    let runtime = try Self.runtime(browserWebViewFactory: factory)
    _ = try await runtime.dispatchBrowserOpen(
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
    let window = NSWindow()
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = webView.hostView

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.focus",
        payload: [
          "workspace_tab_id": .string(runtime.workspaceTabStore.selectedTabID.rawValue),
          "pane_id": .string(browserPane.id.rawValue),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: String(window.windowNumber))
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))
    XCTAssertEqual(webView.focusRequestCount, 1)
    XCTAssertTrue(window.firstResponder === webView.hostView)
  }

  func testPaneFocusDefersBrowserWebViewFocusUntilHostAttaches() async throws {
    let factory = TestBrowserWebViewFactory()
    let runtime = try Self.runtime(browserWebViewFactory: factory)
    _ = try await runtime.dispatchBrowserOpen(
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
    let window = NSWindow()
    window.isReleasedWhenClosed = false
    defer { window.close() }
    webView.focusOutcome = .webViewNotInWindow

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.focus",
        payload: [
          "workspace_tab_id": .string(runtime.workspaceTabStore.selectedTabID.rawValue),
          "pane_id": .string(browserPane.id.rawValue),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: String(window.windowNumber))
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))
    XCTAssertEqual(webView.focusRequestCount, 0)
    XCTAssertTrue(runtime.hasPendingBrowserWebViewFocus(for: browserPane.id))

    XCTAssertEqual(
      runtime.attemptPendingBrowserWebViewFocus(for: browserPane.id),
      nil
    )
    XCTAssertTrue(runtime.hasPendingBrowserWebViewFocus(for: browserPane.id))

    window.contentView = webView.hostView
    webView.focusOutcome = .focused

    XCTAssertEqual(runtime.attemptPendingBrowserWebViewFocus(for: browserPane.id), .focused)
    XCTAssertFalse(runtime.hasPendingBrowserWebViewFocus(for: browserPane.id))
    XCTAssertEqual(webView.focusRequestCount, 1)
  }

  func testPaneFocusFocusesAttachedBrowserWebViewImmediately() async throws {
    let factory = TestBrowserWebViewFactory()
    let scheduler = ManualBrowserFocusRetryScheduler()
    let runtime = try Self.runtime(
      browserWebViewFactory: factory,
      browserFocusRetryScheduler: scheduler
    )
    _ = try await runtime.dispatchBrowserOpen(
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
    let window = NSWindow()
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView = webView.hostView
    webView.focusOutcome = .focused

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.focus",
        payload: [
          "workspace_tab_id": .string(runtime.workspaceTabStore.selectedTabID.rawValue),
          "pane_id": .string(browserPane.id.rawValue),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: String(window.windowNumber))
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

  func testPaneFocusDoesNotStealFocusFromBrowserOwnedTextInput() async throws {
    let factory = TestBrowserWebViewFactory()
    let runtime = try Self.runtime(
      browserWebViewFactory: factory,
      browserRuntimeFocusSuppressionOverride: { true }
    )
    _ = try await runtime.dispatchBrowserOpen(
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

  func testPendingBrowserFocusRejectsCancelledAndWrongWindowRequests() {
    let requests = PendingBrowserWebViewFocusRequests()
    let intended = NSWindow()
    let other = NSWindow()
    intended.isReleasedWhenClosed = false
    other.isReleasedWhenClosed = false
    defer {
      intended.close()
      other.close()
    }
    let revision = requests.begin("browser-a", windowID: String(intended.windowNumber)) { true }
    requests.insert("browser-a")
    XCTAssertFalse(requests.isCurrent("browser-a", revision: revision, window: other))
    XCTAssertTrue(requests.isCurrent("browser-a", revision: revision, window: intended))
    requests.cancelAll()
    XCTAssertFalse(requests.contains("browser-a"))
    XCTAssertFalse(requests.isCurrent("browser-a", revision: revision, window: intended))
    _ = requests.begin("browser-a", windowID: String(intended.windowNumber)) { true }
    XCTAssertFalse(requests.isCurrent("browser-a", revision: revision, window: intended))
  }

  func testNewBrowserFocusIntentPermanentlySupersedesOtherPaneRequest() {
    let requests = PendingBrowserWebViewFocusRequests()
    let window = NSWindow()
    var firstPaneIsEligible = true
    let firstRevision = requests.begin("browser-a", windowID: String(window.windowNumber)) {
      firstPaneIsEligible
    }
    requests.insert("browser-a")
    firstPaneIsEligible = false
    _ = requests.begin("browser-b", windowID: String(window.windowNumber)) { true }
    firstPaneIsEligible = true
    XCTAssertFalse(requests.isCurrent("browser-a", revision: firstRevision, window: window))
    XCTAssertFalse(requests.contains("browser-a"))
  }

  func testBrowserAddressProtectionOnlyMatchesTargetPane() throws {
    let window = NSWindow()
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let field = BrowserAddressTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
    field.registeredPaneID = "browser-b"
    window.contentView = field
    XCTAssertTrue(window.makeFirstResponder(field))
    let editor = try XCTUnwrap(field.currentEditor())
    XCTAssertTrue(isBrowserAddressTextInput(editor, paneID: "browser-b"))
    XCTAssertFalse(isBrowserAddressTextInput(editor, paneID: "browser-a"))
  }

  func testDeferredBrowserFocusPreservesTheAddressEditorInANonKeyWindow() async throws {
    let scheduler = ManualBrowserFocusRetryScheduler()
    let factory = TestBrowserWebViewFactory()
    let runtime = try Self.runtime(
      browserWebViewFactory: factory, browserFocusRetryScheduler: scheduler)
    _ = try await runtime.dispatchBrowserOpen(
      ActionRequest(id: "browser.open_url"), context: runtime.currentActionContext())
    let pane = try XCTUnwrap(runtime.browserPanes().first)
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "browser.open_url", payload: [
        "pane_id": .string(pane.id.rawValue), "url": .string("example.com"),
      ]), context: runtime.currentActionContext())
    let webView = try XCTUnwrap(factory.webViews.first)
    guard scheduler.scheduledCount > 0 else { return XCTFail("Expected deferred browser focus") }

    let window = NSWindow()
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let content = NSView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
    let field = BrowserAddressTextField(frame: NSRect(x: 0, y: 0, width: 200, height: 24))
    field.registeredPaneID = pane.id
    content.addSubview(field)
    content.addSubview(webView.hostView)
    window.contentView = content
    XCTAssertFalse(window.isKeyWindow)
    XCTAssertTrue(window.makeFirstResponder(field))
    let editor = try XCTUnwrap(field.currentEditor())

    scheduler.advance()

    XCTAssertTrue(window.firstResponder === editor)
  }

  func testBrowserOpenURLSearchesOrdinaryTextAndRejectsNonBrowserTarget() async throws {
    let runtime = try Self.runtime()
    let terminalPane = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.paneContents.first)

    let searchResult = try await runtime.dispatchBrowserOpen(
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
    guard case .unavailable(let unavailable) = nonBrowserTargetResult else {
      return XCTFail("Expected unavailable result, got \(nonBrowserTargetResult)")
    }
    XCTAssertEqual(unavailable.diagnosticCode, "browser_target_not_browser")
    XCTAssertEqual(runtime.browserPanes().count, 1)
  }

  func testBrowserOpenURLUsesConfiguredGoogleSearchEngine() async throws {
    let runtime = try Self.runtime(configuration: Self.configuration(searchEngine: .google))

    let result = try await runtime.dispatchBrowserOpen(
      ActionRequest(id: "browser.open_url", payload: ["url": .string("search terms")]),
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "browser.open_url")))
    XCTAssertEqual(
      runtime.browserPanes().first?.browserContext?.currentURL?.absoluteString,
      "https://www.google.com/search?q=search%20terms"
    )
  }

  func testClosingBrowserPaneReleasesPreparedRuntimeHandle() async throws {
    let runtime = try Self.runtime()
    _ = try await runtime.dispatchBrowserOpen(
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

  static func runtime(
    configuration: ConfigurationBootstrapResult? = nil,
    browserWebViewFactory: TestBrowserWebViewFactory = TestBrowserWebViewFactory(),
    browserProfileDataStoreProvider: BrowserProfileDataStoreProvider =
      BrowserProfileDataStoreProvider(),
    browserAddressFocusRegistry: BrowserAddressFieldFocusRegistry =
      BrowserAddressFieldFocusRegistry(),
    browserRuntimeFocusSuppressionOverride: (@MainActor () -> Bool)? = nil,
    browserFocusRetryScheduler: any BrowserFocusRetryScheduling =
      BrowserFocusDispatchRetryScheduler(),
    pasteboardCopyResult: @escaping @Sendable (String) -> Bool = { _ in true },
    browserExternalOpenURL: @escaping @MainActor (URL) -> Bool = { _ in true },
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    sessionPersistenceScheduler: SessionPersistenceScheduling =
      SessionPersistenceDispatchScheduler()
  ) throws -> IbudoRuntime {
    try RuntimeLaunchBootstrap.runtime(
      configuration: configuration,
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: runtimeTraceRecorder ?? RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in },
      pasteboardCopyResult: pasteboardCopyResult,
      sessionPersistenceScheduler: sessionPersistenceScheduler,
      browserWebViewFactory: browserWebViewFactory,
      browserProfileDataStoreProvider: browserProfileDataStoreProvider,
      browserAddressFocusRegistry: browserAddressFocusRegistry,
      browserExternalOpenURL: browserExternalOpenURL,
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
        profileID: BrowserProfileID.default.rawValue
      ),
      filePreviewContext: nil,
      diffContext: nil,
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

func XCTAssertFailureDiagnostic(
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
  func browserPanes() -> [PaneContentRecord] {
    workspaceTabStore.selectedTab?.paneContents.filter { $0.kind == .browser } ?? []
  }
}

@MainActor
final class TestBrowserWebViewFactory: BrowserWebViewFactory {
  private(set) var webViews: [TestBrowserWebView] = []
  private(set) var configurations: [BrowserWebViewConfiguration] = []

  func makeWebView(configuration: BrowserWebViewConfiguration) -> any BrowserWebView {
    let webView = TestBrowserWebView()
    configurations.append(configuration)
    webViews.append(webView)
    return webView
  }
}

@MainActor
final class TestBrowserWebView: BrowserWebView {
  let testHostView = TestBrowserFocusableHostView()
  var metadataHandler: BrowserRuntimeMetadataHandler?
  var lifecycleHandler: BrowserRuntimeLifecycleHandler?
  var navigationGeneration = 0
  private var navigationState = BrowserWebViewNavigationState()
  private(set) var navigationStateReadCount = 0
  var navigationStateRead: ((Int) -> Void)?
  private(set) var focusRequestCount = 0
  private(set) var backCount = 0
  private(set) var forwardCount = 0
  private(set) var reloadCount = 0
  private(set) var loadCount = 0
  var focusOutcome = BrowserWebViewFocusOutcome.focused

  var liveNavigationState: BrowserWebViewNavigationState {
    get {
      navigationStateReadCount += 1
      navigationStateRead?(navigationStateReadCount)
      return navigationState
    }
    set { navigationState = newValue }
  }

  var hostView: NSView {
    testHostView
  }

  func load(_ url: URL) {
    loadCount += 1
    liveNavigationState.currentURL = url
  }
  func focus() -> BrowserWebViewFocusOutcome {
    focusRequestCount += 1
    guard focusOutcome == .focused, let window = testHostView.window else {
      return focusOutcome
    }
    guard window.makeFirstResponder(testHostView), window.firstResponder === testHostView else {
      return .focusRejected
    }
    return .focused
  }
  func goBack() { backCount += 1 }
  func goForward() { forwardCount += 1 }
  func reload() { reloadCount += 1 }
  func setCanGoBack(_ canGoBack: Bool) { navigationState.canGoBack = canGoBack }
  func setCanGoForward(_ canGoForward: Bool) { navigationState.canGoForward = canGoForward }
  func resetNavigationStateReads() { navigationStateReadCount = 0 }
  func stopLoading() {}
  func detachRuntimeObservers() {
    metadataHandler = nil
    lifecycleHandler = nil
  }
}

final class TestBrowserFocusableHostView: NSView {
  override var acceptsFirstResponder: Bool { true }
}

final class RejectingBrowserWebViewWindow: NSWindow {
  override func makeFirstResponder(_ responder: NSResponder?) -> Bool {
    false
  }
}
