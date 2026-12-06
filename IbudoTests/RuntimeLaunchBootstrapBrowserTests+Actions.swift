import Foundation
import IbudoAppShell
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import SwiftUI
import XCTest

@MainActor
extension RuntimeLaunchBootstrapBrowserTests {
  func testBrowserCopyURLUsesExactFreshURLAndReportsPasteboardRefusal() throws {
    let copied = LockedStrings()
    let runtime = try Self.runtime(pasteboardCopyResult: { value in
      copied.append(value)
      return copied.values.count == 1
    })
    let pane = try prepareBrowserPane(in: runtime)
    let request = explicitRequest(
      "browser.copy_url", tabID: runtime.workspaceTabStore.selectedTabID, paneID: pane.id)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(request, context: runtime.currentActionContext()),
      .succeeded(ActionDispatchReceipt(actionID: "browser.copy_url")))
    XCTAssertFailureDiagnostic(
      runtime.actionDispatcher.dispatch(request, context: runtime.currentActionContext()),
      "browser_pasteboard_write_failed")
    XCTAssertEqual(copied.values, ["https://example.com", "https://example.com"])
  }

  func testBrowserOpenExternallyUsesFreshHTTPURLAndDeclineShowsBoundedError() throws {
    let opened = LockedURLs()
    let scheduler = CountingBrowserSessionPersistenceScheduler()
    let factory = TestBrowserWebViewFactory()
    let runtime = try Self.runtime(
      browserWebViewFactory: factory,
      browserExternalOpenURL: { url in
        opened.append(url)
        return false
      },
      sessionPersistenceScheduler: scheduler)
    let pane = try prepareBrowserPane(in: runtime)
    let persistenceBaseline = scheduler.scheduleCount

    XCTAssertFailureDiagnostic(
      runtime.actionDispatcher.dispatch(
        explicitRequest(
          "browser.open_externally",
          tabID: runtime.workspaceTabStore.selectedTabID,
          paneID: pane.id),
        context: runtime.currentActionContext()
      ),
      "browser_external_open_failed")
    XCTAssertEqual(opened.values.map(\.absoluteString), ["https://example.com"])
    XCTAssertEqual(
      runtime.browserPanes().first?.browserContext?.lastError?.code,
      "browser_external_open_failed")
    XCTAssertEqual(scheduler.scheduleCount, persistenceBaseline)

    let webView = try XCTUnwrap(factory.webViews.first)
    webView.metadataHandler?(
      BrowserRuntimeMetadata(
        paneContentID: pane.id,
        profileID: .default,
        navigationGeneration: webView.navigationGeneration,
        url: URL(string: "https://example.com/metadata"),
        title: "Metadata",
        isLoading: false,
        estimatedProgress: 1,
        canGoBack: true,
        canGoForward: false,
        committed: false))
    XCTAssertEqual(
      runtime.browserPanes().first?.browserContext?.lastError?.code,
      "browser_external_open_failed")
  }

  func testBrowserOpenExternallyAcceptsExactHTTPURLWithoutPersistence() throws {
    let opened = LockedURLs()
    let scheduler = CountingBrowserSessionPersistenceScheduler()
    let runtime = try Self.runtime(
      browserExternalOpenURL: { url in
        opened.append(url)
        return true
      },
      sessionPersistenceScheduler: scheduler)
    let pane = try prepareBrowserPane(in: runtime)
    let owner = try XCTUnwrap(runtime.workspaceStore.workspace(containingPaneContentID: pane.id))
    var updated = pane
    updated.browserContext = BrowserPaneContext(
      currentURL: try XCTUnwrap(URL(string: "http://example.com/exact?query=value#fragment")))
    _ = owner.tabStore.replacePaneContent(
      pane.id, with: updated, in: runtime.workspaceTabStore.selectedTabID)
    let persistenceBaseline = scheduler.scheduleCount

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        explicitRequest(
          "browser.open_externally",
          tabID: runtime.workspaceTabStore.selectedTabID,
          paneID: pane.id),
        context: runtime.currentActionContext()),
      .succeeded(ActionDispatchReceipt(actionID: "browser.open_externally")))
    XCTAssertEqual(
      opened.values.map(\.absoluteString),
      ["http://example.com/exact?query=value#fragment"])
    XCTAssertEqual(scheduler.scheduleCount, persistenceBaseline)
  }

  func testBrowserOpenExternallyRejectsUnsupportedCurrentURLBeforeOpener() throws {
    let opened = LockedURLs()
    let runtime = try Self.runtime(browserExternalOpenURL: { url in
      opened.append(url)
      return true
    })
    let pane = try prepareBrowserPane(in: runtime)
    let owner = try XCTUnwrap(runtime.workspaceStore.workspace(containingPaneContentID: pane.id))
    var updated = pane
    updated.browserContext = BrowserPaneContext(currentURL: URL(string: "file:///tmp/private"))
    _ = owner.tabStore.replacePaneContent(
      pane.id, with: updated, in: runtime.workspaceTabStore.selectedTabID)

    XCTAssertUnavailableDiagnostic(
      runtime.actionDispatcher.dispatch(
        explicitRequest(
          "browser.open_externally",
          tabID: runtime.workspaceTabStore.selectedTabID,
          paneID: pane.id),
        context: runtime.currentActionContext()
      ),
      "browser_current_url_unsupported")
    XCTAssertTrue(opened.values.isEmpty)
  }

  func testBrowserFocusWebViewRequiresIntendedWindowAndPreservesTerminalTarget() throws {
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
      styleMask: .titled,
      backing: .buffered,
      defer: false)
    let factory = TestBrowserWebViewFactory()
    let scheduler = CountingBrowserSessionPersistenceScheduler()
    let runtime = try Self.runtime(
      browserWebViewFactory: factory,
      sessionPersistenceScheduler: scheduler)
    let pane = try prepareBrowserPane(in: runtime)
    runtime.reconcileBrowserRuntimes()
    _ = runtime.browserRuntimeStore.prepareHandle(
      BrowserRuntimeRequest(
        paneContentID: pane.id,
        context: try XCTUnwrap(pane.browserContext)))
    let webView = try XCTUnwrap(factory.webViews.last)
    let terminalTarget = runtime.currentActionContext().lastTerminalLikePane
    window.contentView?.addSubview(webView.hostView)
    let hostWindowResponder = NSTextField(string: "host-window-responder")
    window.contentView?.addSubview(hostWindowResponder)
    XCTAssertTrue(window.makeFirstResponder(hostWindowResponder))
    let wrongWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
      styleMask: .titled,
      backing: .buffered,
      defer: false)
    let wrongWindowResponder = NSTextField(string: "wrong-window-responder")
    wrongWindow.contentView?.addSubview(wrongWindowResponder)
    XCTAssertTrue(wrongWindow.makeFirstResponder(wrongWindowResponder))
    let hostResponderBeforeDispatch = window.firstResponder
    let wrongResponderBeforeDispatch = wrongWindow.firstResponder
    let terminal = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first(where: { $0.kind.isTerminalLike }))
    let tabID = runtime.workspaceTabStore.selectedTabID
    _ = runtime.focusPaneKeyboardOwner(
      terminal.id,
      tabID: tabID,
      context: runtime.currentActionContext(
        focusedWindowID: String(wrongWindow.windowNumber)),
      reason: .paneFocusAction)
    let request = explicitRequest(
      "browser.focus_webview",
      tabID: runtime.workspaceTabStore.selectedTabID,
      paneID: pane.id)
    let persistenceBaseline = scheduler.scheduleCount

    XCTAssertEqual(
      runtime.actionDispatcher.availability(
        request,
        context: runtime.currentActionContext(
          focusedWindowID: String(wrongWindow.windowNumber))),
      .unavailable(
        ActionUnavailable(
          reason: "Browser action is unavailable.",
          diagnosticCode: "browser_webview_focus_rejected")))
    XCTAssertUnavailableDiagnostic(
      runtime.actionDispatcher.dispatch(
        request,
        context: runtime.currentActionContext(
          focusedWindowID: String(wrongWindow.windowNumber))),
      "browser_webview_focus_rejected")
    XCTAssertTrue(window.firstResponder === hostResponderBeforeDispatch)
    XCTAssertTrue(wrongWindow.firstResponder === wrongResponderBeforeDispatch)
    XCTAssertEqual(runtime.currentActionContext().keyboardOwnerPane?.id, terminal.id)

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        request,
        context: runtime.currentActionContext(
          focusedWindowID: String(window.windowNumber))),
      .succeeded(ActionDispatchReceipt(actionID: "browser.focus_webview")))
    XCTAssertTrue(window.firstResponder === webView.hostView)
    XCTAssertEqual(runtime.currentActionContext().lastTerminalLikePane, terminalTarget)
    XCTAssertEqual(scheduler.scheduleCount, persistenceBaseline)

    let rejectingWindow = RejectingBrowserWebViewWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 200),
      styleMask: .titled,
      backing: .buffered,
      defer: false)
    rejectingWindow.contentView?.addSubview(webView.hostView)
    XCTAssertFailureDiagnostic(
      runtime.actionDispatcher.dispatch(
        request,
        context: runtime.currentActionContext(
          focusedWindowID: String(rejectingWindow.windowNumber))),
      "browser_webview_focus_rejected")
    XCTAssertNil(runtime.currentActionContext().keyboardOwnerPane)
    XCTAssertFalse(rejectingWindow.firstResponder === webView.hostView)
  }

  func testBrowserFocusAddressBarDispatchesToExactEndpointAndRepeatsSelection() throws {
    let registry = BrowserAddressFieldFocusRegistry()
    let scheduler = CountingBrowserSessionPersistenceScheduler()
    let runtime = try Self.runtime(
      browserAddressFocusRegistry: registry,
      sessionPersistenceScheduler: scheduler)
    let pane = try prepareBrowserPane(in: runtime)
    let terminal = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.paneContents.first(where: { $0.kind.isTerminalLike }))
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 100),
      styleMask: .titled,
      backing: .buffered,
      defer: false)
    let exactField = NSTextField(string: "https://example.com/exact")
    let otherField = NSTextField(string: "https://other.example")
    window.contentView?.addSubview(exactField)
    window.contentView?.addSubview(otherField)
    _ = registry.register(exactField, for: pane.id)
    _ = registry.register(otherField, for: "other-pane")
    let tabID = runtime.workspaceTabStore.selectedTabID
    let focusContext = runtime.currentActionContext(focusedWindowID: String(window.windowNumber))
    XCTAssertEqual(
      runtime.focusPaneKeyboardOwner(
        terminal.id, tabID: tabID, context: focusContext, reason: .paneFocusAction),
      .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))
    XCTAssertEqual(runtime.currentActionContext().keyboardOwnerPane?.id, terminal.id)
    let request = explicitRequest("browser.focus_address_bar", tabID: tabID, paneID: pane.id)
    let persistenceBaseline = scheduler.scheduleCount

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(request, context: focusContext),
      .succeeded(ActionDispatchReceipt(actionID: "browser.focus_address_bar")))
    XCTAssertEqual(runtime.currentActionContext().keyboardOwnerPane?.id, pane.id)
    XCTAssertTrue(exactField.currentEditor() === window.firstResponder)
    XCTAssertFalse(otherField.currentEditor() === window.firstResponder)
    XCTAssertEqual(
      exactField.currentEditor()?.selectedRange.length, exactField.stringValue.utf16.count)

    exactField.currentEditor()?.selectedRange = NSRange(location: 3, length: 2)
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(request, context: focusContext),
      .succeeded(ActionDispatchReceipt(actionID: "browser.focus_address_bar")))
    XCTAssertEqual(
      exactField.currentEditor()?.selectedRange.length, exactField.stringValue.utf16.count)
    XCTAssertEqual(scheduler.scheduleCount, persistenceBaseline)
  }

  func testBrowserFocusAddressBarReportsMissingAndStaleEndpointsWithoutPersistence() throws {
    let registry = BrowserAddressFieldFocusRegistry()
    let scheduler = CountingBrowserSessionPersistenceScheduler()
    let runtime = try Self.runtime(
      browserAddressFocusRegistry: registry,
      sessionPersistenceScheduler: scheduler)
    let pane = try prepareBrowserPane(in: runtime)
    let tabID = runtime.workspaceTabStore.selectedTabID
    let request = explicitRequest("browser.focus_address_bar", tabID: tabID, paneID: pane.id)
    let persistenceBaseline = scheduler.scheduleCount

    XCTAssertUnavailableDiagnostic(
      runtime.actionDispatcher.dispatch(request, context: runtime.currentActionContext()),
      "browser_address_focus_missing")

    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 100),
      styleMask: .titled,
      backing: .buffered,
      defer: false)
    let oldField = NSTextField(string: "old")
    let replacement = NSTextField(string: "replacement")
    window.contentView?.addSubview(oldField)
    let oldGeneration = registry.register(oldField, for: pane.id)
    window.contentView?.addSubview(replacement)
    _ = registry.register(replacement, for: pane.id)
    XCTAssertEqual(
      runtime.actionDispatcher.availability(
        request,
        context: runtime.currentActionContext(
          focusedWindowID: String(window.windowNumber))),
      .available)
    registry.unregister(paneID: pane.id, generation: oldGeneration)
    replacement.removeFromSuperview()
    XCTAssertUnavailableDiagnostic(
      runtime.actionDispatcher.dispatch(
        request,
        context: runtime.currentActionContext(focusedWindowID: String(window.windowNumber))),
      "browser_address_focus_stale")

    window.contentView?.addSubview(replacement)
    let wrongWindow = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 100),
      styleMask: .titled,
      backing: .buffered,
      defer: false)
    let endpointResponder = NSTextField(string: "endpoint-responder")
    let wrongResponder = NSTextField(string: "wrong-responder")
    window.contentView?.addSubview(endpointResponder)
    wrongWindow.contentView?.addSubview(wrongResponder)
    XCTAssertTrue(window.makeFirstResponder(endpointResponder))
    XCTAssertTrue(wrongWindow.makeFirstResponder(wrongResponder))
    let endpointResponderBeforeDispatch = window.firstResponder
    let wrongResponderBeforeDispatch = wrongWindow.firstResponder
    let keyboardOwnerBeforeDispatch = runtime.currentActionContext().keyboardOwnerPane?.id
    XCTAssertUnavailableDiagnostic(
      runtime.actionDispatcher.dispatch(
        request,
        context: runtime.currentActionContext(
          focusedWindowID: String(wrongWindow.windowNumber))),
      "browser_address_focus_stale")
    XCTAssertTrue(window.firstResponder === endpointResponderBeforeDispatch)
    XCTAssertTrue(wrongWindow.firstResponder === wrongResponderBeforeDispatch)
    XCTAssertEqual(
      runtime.currentActionContext().keyboardOwnerPane?.id, keyboardOwnerBeforeDispatch)
    replacement.removeFromSuperview()
    XCTAssertEqual(scheduler.scheduleCount, persistenceBaseline)
  }

  func testBrowserFocusAddressBarReportsResponderRejectionWithoutPersistence() throws {
    let registry = BrowserAddressFieldFocusRegistry()
    let scheduler = CountingBrowserSessionPersistenceScheduler()
    let runtime = try Self.runtime(
      browserAddressFocusRegistry: registry,
      sessionPersistenceScheduler: scheduler)
    let pane = try prepareBrowserPane(in: runtime)
    let window = RejectingBrowserWebViewWindow(
      contentRect: NSRect(x: 0, y: 0, width: 300, height: 100),
      styleMask: .titled,
      backing: .buffered,
      defer: false)
    let field = NSTextField(string: "https://example.com")
    window.contentView?.addSubview(field)
    _ = registry.register(field, for: pane.id)
    let persistenceBaseline = scheduler.scheduleCount

    XCTAssertFailureDiagnostic(
      runtime.actionDispatcher.dispatch(
        explicitRequest(
          "browser.focus_address_bar",
          tabID: runtime.workspaceTabStore.selectedTabID,
          paneID: pane.id),
        context: runtime.currentActionContext(
          focusedWindowID: String(window.windowNumber))),
      "browser_address_focus_rejected")
    XCTAssertEqual(scheduler.scheduleCount, persistenceBaseline)
  }

  func testBrowserCopyAndExternalEffectsDoNotScheduleSessionWrite() throws {
    let scheduler = CountingBrowserSessionPersistenceScheduler()
    let runtime = try Self.runtime(
      browserExternalOpenURL: { _ in true },
      sessionPersistenceScheduler: scheduler)
    let pane = try prepareBrowserPane(in: runtime)
    let baseline = scheduler.scheduleCount

    _ = runtime.actionDispatcher.dispatch(
      explicitRequest(
        "browser.copy_url", tabID: runtime.workspaceTabStore.selectedTabID, paneID: pane.id),
      context: runtime.currentActionContext())
    _ = runtime.actionDispatcher.dispatch(
      explicitRequest(
        "browser.open_externally",
        tabID: runtime.workspaceTabStore.selectedTabID,
        paneID: pane.id),
      context: runtime.currentActionContext())

    XCTAssertEqual(scheduler.scheduleCount, baseline)
  }

  func testBrowserExternalRequestConstructorsPreserveAuthoritativeSources() throws {
    let runtime = try Self.runtime()
    let pane = try prepareBrowserPane(in: runtime)
    let owner = try XCTUnwrap(runtime.workspaceStore.workspace(containingPaneContentID: pane.id))
    var httpPane = pane
    httpPane.browserContext = BrowserPaneContext(
      currentURL: try XCTUnwrap(URL(string: "http://example.com/exact")))
    _ = owner.tabStore.replacePaneContent(
      pane.id, with: httpPane, in: runtime.workspaceTabStore.selectedTabID)
    var requests: [BrowserExternalOpenRequest] = []
    let paneActions = BrowserPaneRuntimeActions(
      workspaceStore: runtime.workspaceStore,
      runtimeStore: runtime.browserRuntimeStore,
      copyToPasteboard: { _ in true },
      externalOpener: { request in
        requests.append(request)
        return .accepted
      },
      surfaceForTab: { _ in nil },
      focusPane: { _, _, _ in .succeeded(ActionDispatchReceipt(actionID: "pane.focus")) },
      webViewMatchesWindow: { _, _ in true },
      addressFocusRegistry: BrowserAddressFieldFocusRegistry())

    XCTAssertEqual(
      paneActions.perform(
        BrowserPaneActionRequest(
          actionID: "browser.open_externally",
          workspaceTabID: runtime.workspaceTabStore.selectedTabID,
          paneID: pane.id),
        context: runtime.currentActionContext()),
      .succeeded)

    let openURLActions = BrowserOpenURLRuntimeActions(
      workspaceStore: runtime.workspaceStore,
      surfaceForTab: { _ in nil },
      runtimeStore: runtime.browserRuntimeStore,
      externalOpener: { request in
        requests.append(request)
        return .accepted
      },
      searchEngine: .default,
      focusPane: { _, _, _ in },
      scheduleReconcile: {},
      paneOpener: { nil })
    _ = openURLActions.openURL(
      BrowserOpenURLActionRequest(
        actionID: "browser.open_url",
        rawURL: "mailto:targeted@example.com",
        workspaceTabID: runtime.workspaceTabStore.selectedTabID,
        paneID: pane.id),
      context: runtime.currentActionContext())
    _ = openURLActions.openURL(
      BrowserOpenURLActionRequest(
        actionID: "browser.open_url", rawURL: "mailto:user@example.com"),
      context: runtime.currentActionContext())
    XCTAssertEqual(requests[0].source, .browserPane(pane.id))
    XCTAssertEqual(requests[0].disposition, .systemBrowser)
    XCTAssertEqual(requests[0].url.absoluteString, "http://example.com/exact")
    XCTAssertEqual(requests[1].source, .browserPane(pane.id))
    XCTAssertEqual(requests[1].disposition, .externalScheme)
    XCTAssertEqual(requests[2].source, .action("browser.open_url"))
    XCTAssertEqual(requests[2].disposition, .externalScheme)
  }

  func testBrowserExternalHandoffsAreRecordedExactlyOnceAtTypedOpenerBoundary() throws {
    let lines = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let outcomes = LockedExternalOpenOutcomes([true, false, false, true, true])
    let factory = TestBrowserWebViewFactory()
    let runtime = try Self.runtime(
      browserWebViewFactory: factory,
      browserExternalOpenURL: { _ in outcomes.next() },
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue))
    let pane = try prepareBrowserPane(in: runtime)
    let policy = BrowserExternalNavigationPolicy(
      externalOpener: runtime.browserExternalURLOpener.open)

    XCTAssertEqual(
      policy.decideNewWindow(
        url: try XCTUnwrap(URL(string: "https://new.example/path?secret=one#fragment")),
        source: .browserPane(pane.id)),
      .externalHandoffAccepted)
    XCTAssertEqual(
      policy.decideExternalScheme(
        url: try XCTUnwrap(URL(string: "mailto:policy@example.com")),
        source: .browserPane(pane.id)),
      .externalHandoffDeclined)
    XCTAssertFailureDiagnostic(
      runtime.actionDispatcher.dispatch(
        ActionRequest(id: "browser.open_url", payload: ["url": .string("mailto:user@example.com")]),
        context: runtime.currentActionContext()),
      "browser_external_open_failed")
    let owner = try XCTUnwrap(runtime.workspaceStore.workspace(containingPaneContentID: pane.id))
    var updated = pane
    updated.browserContext = BrowserPaneContext(
      currentURL: try XCTUnwrap(URL(string: "http://system.example/path?secret=two#fragment")))
    _ = owner.tabStore.replacePaneContent(
      pane.id, with: updated, in: runtime.workspaceTabStore.selectedTabID)
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(
        explicitRequest(
          "browser.open_externally",
          tabID: runtime.workspaceTabStore.selectedTabID,
          paneID: pane.id),
        context: runtime.currentActionContext()),
      .succeeded(ActionDispatchReceipt(actionID: "browser.open_externally")))

    let handoffs = try RuntimeLaunchBootstrapTests.parseTraceObjects(
      from: lines.lines, named: "browser.external_handoff")
    XCTAssertEqual(handoffs.count, 4)
    XCTAssertEqual(
      handoffs.compactMap {
        ($0["attributes"] as? [String: Any])?["browser.external.result"] as? String
      },
      ["accepted", "declined", "declined", "accepted"])
    XCTAssertEqual(
      handoffs.compactMap {
        ($0["attributes"] as? [String: Any])?["browser.external.disposition"] as? String
      },
      ["new_window", "external_scheme", "external_scheme", "system_browser"])
    XCTAssertEqual(
      handoffs.compactMap {
        ($0["attributes"] as? [String: Any])?["browser.external.source"] as? String
      },
      ["browser_pane", "browser_pane", "action:browser.open_url", "browser_pane"])
    XCTAssertFalse(lines.lines.contains { $0.contains("secret=") || $0.contains("#fragment") })
  }

  func testBrowserPaneAvailabilityOffMainReturnsBoundedUnavailable() throws {
    let runtime = try Self.runtime()
    let pane = try prepareBrowserPane(in: runtime)
    let dispatcher = runtime.actionDispatcher
    let request = explicitRequest(
      "browser.focus_address_bar",
      tabID: runtime.workspaceTabStore.selectedTabID,
      paneID: pane.id)
    let context = runtime.currentActionContext()

    let result = LockedActionAvailability()
    let completed = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      result.set(dispatcher.availability(request, context: context))
      completed.signal()
    }
    XCTAssertEqual(completed.wait(timeout: .now() + 2), .success)

    XCTAssertEqual(
      result.value,
      .unavailable(
        ActionUnavailable(
          reason: "Browser action availability requires the main thread.",
          diagnosticCode: "browser_off_main_thread")))
  }

  func testBrowserPaneActionsResolveExplicitAndCapturedLiveTargets() throws {
    let factory = TestBrowserWebViewFactory()
    let runtime = try Self.runtime(browserWebViewFactory: factory)
    let pane = try prepareBrowserPane(in: runtime)
    let webView = try XCTUnwrap(factory.webViews.first)
    webView.liveNavigationState.canGoBack = true
    webView.liveNavigationState.canGoForward = true

    let explicit = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "browser.back",
        payload: [
          "workspace_tab_id": .string(runtime.workspaceTabStore.selectedTabID.rawValue),
          "pane_id": .string(pane.id.rawValue),
        ]
      ),
      context: runtime.currentActionContext()
    )
    var capturedContext = runtime.currentActionContext()
    capturedContext.keyboardOwnerPane = PaneActionContext(
      id: pane.id, index: 0, kind: .browser, title: pane.effectiveTitle)
    let captured = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "browser.forward"),
      context: capturedContext
    )

    XCTAssertEqual(explicit, .succeeded(ActionDispatchReceipt(actionID: "browser.back")))
    XCTAssertEqual(captured, .succeeded(ActionDispatchReceipt(actionID: "browser.forward")))
    XCTAssertEqual(webView.backCount, 1)
    XCTAssertEqual(webView.forwardCount, 1)
  }

  /// The palette opened from the address bar has no keyboard owner pane but still acts on the
  /// selected browser pane.
  func testBrowserPaneActionFallsBackToSelectedBrowserPane() throws {
    let factory = TestBrowserWebViewFactory()
    let runtime = try Self.runtime(browserWebViewFactory: factory)
    _ = try prepareBrowserPane(in: runtime)
    let webView = try XCTUnwrap(factory.webViews.first)
    webView.liveNavigationState.canGoBack = true
    var context = runtime.currentActionContext()
    context.keyboardOwnerPane = nil
    XCTAssertEqual(context.selectedOrCurrentPane?.kind, .browser)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "browser.back"),
      context: context
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "browser.back")))
    XCTAssertEqual(webView.backCount, 1)
  }

  func testBrowserPaneActionRejectsTerminalKeyboardOwnerWithBrowserPaneSelected() throws {
    let runtime = try Self.runtime()
    let terminal = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.paneContents.first)
    _ = try prepareBrowserPane(in: runtime)
    var context = runtime.currentActionContext()
    context.keyboardOwnerPane = PaneActionContext(
      id: terminal.id, index: 0, kind: .terminal, title: "Shell")

    XCTAssertUnavailableDiagnostic(
      runtime.actionDispatcher.dispatch(ActionRequest(id: "browser.back"), context: context),
      "browser_target_not_browser")
  }

  func testBrowserPaneActionsRejectStaleWrongKindAndTabMismatch() throws {
    let runtime = try Self.runtime()
    let terminal = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.paneContents.first)
    let tabID = runtime.workspaceTabStore.selectedTabID
    let context = runtime.currentActionContext()

    XCTAssertUnavailableDiagnostic(
      runtime.actionDispatcher.dispatch(
        explicitRequest("browser.back", tabID: tabID, paneID: "missing-pane"),
        context: context
      ),
      "browser_target_missing"
    )
    XCTAssertUnavailableDiagnostic(
      runtime.actionDispatcher.dispatch(
        explicitRequest("browser.back", tabID: tabID, paneID: terminal.id),
        context: context
      ),
      "browser_target_not_browser"
    )

    let pane = try prepareBrowserPane(in: runtime)
    XCTAssertUnavailableDiagnostic(
      runtime.actionDispatcher.dispatch(
        explicitRequest("browser.back", tabID: "other-tab", paneID: pane.id),
        context: runtime.currentActionContext()
      ),
      "browser_target_tab_mismatch"
    )
  }

  func testBrowserPaneActionRejectsClosedExplicitTargetWithoutRetargeting() throws {
    let factory = TestBrowserWebViewFactory()
    let runtime = try Self.runtime(browserWebViewFactory: factory)
    let pane = try prepareBrowserPane(in: runtime)
    let webView = try XCTUnwrap(factory.webViews.first)
    webView.liveNavigationState.canGoBack = true
    let request = explicitRequest(
      "browser.back",
      tabID: runtime.workspaceTabStore.selectedTabID,
      paneID: pane.id
    )
    let context = runtime.currentActionContext()

    _ = runtime.workspaceTabStore.closePaneContent(
      pane.id,
      in: runtime.workspaceTabStore.selectedTabID
    )

    XCTAssertTrue(runtime.browserRuntimeStore.activePaneContentIDs.contains(pane.id))
    XCTAssertUnavailableDiagnostic(
      runtime.actionDispatcher.dispatch(request, context: context),
      "browser_target_missing"
    )
    XCTAssertEqual(webView.backCount, 0)
  }

  func testBrowserPaneActionRejectsTargetMovedToAnotherTabAfterCapture() throws {
    let factory = TestBrowserWebViewFactory()
    let runtime = try Self.runtime(browserWebViewFactory: factory)
    let sourceTabID = runtime.workspaceTabStore.selectedTabID
    let browser = try prepareBrowserPane(in: runtime)
    let webView = try XCTUnwrap(factory.webViews.first)
    webView.liveNavigationState.canGoBack = true
    let request = explicitRequest("browser.back", tabID: sourceTabID, paneID: browser.id)
    let capturedContext = runtime.currentActionContext()
    XCTAssertEqual(
      runtime.actionDispatcher.availability(request, context: capturedContext),
      .available
    )
    let sourceTab = try XCTUnwrap(
      runtime.workspaceTabStore.tabs.first(where: { $0.id == sourceTabID })
    )
    let sourceTerminal = try XCTUnwrap(
      sourceTab.paneContents.first(where: { $0.kind.isTerminalLike })
    )
    let sourceSlot = try XCTUnwrap(
      sourceTab.layoutState.slotRecords.first(where: {
        $0.contentIDs.contains(sourceTerminal.id)
      })
    )

    guard case .created(let destinationTabID) = runtime.workspaceTabStore.createTab() else {
      return XCTFail("Expected destination workspace tab")
    }
    let destinationTab = try XCTUnwrap(
      runtime.workspaceTabStore.tabs.first(where: { $0.id == destinationTabID })
    )
    let destinationTerminal = try XCTUnwrap(destinationTab.paneContents.first)
    var destinationSnapshot = destinationTab.layoutState
    let destinationSlotID = try XCTUnwrap(destinationSnapshot.slotRecords.first?.id)
    destinationSnapshot.slotRecords[0].contentIDs = [destinationTerminal.id, browser.id]
    destinationSnapshot.slotRecords[0].selectedContentID = browser.id
    destinationSnapshot.selectedSlotID = destinationSlotID

    XCTAssertEqual(
      runtime.workspaceTabStore.applyBonsplitLayoutSnapshot(
        .initial(
          slotID: sourceSlot.id,
          paneContentID: sourceTerminal.id,
          now: Date(timeIntervalSince1970: 1)
        ),
        to: sourceTabID
      ),
      .applied(sourceTabID)
    )
    XCTAssertEqual(
      runtime.workspaceTabStore.applyBonsplitLayoutSnapshot(
        destinationSnapshot,
        to: destinationTabID,
        appendingPaneContent: browser
      ),
      .applied(destinationTabID)
    )
    XCTAssertEqual(
      runtime.workspaceStore.workspace(containingPaneContentID: browser.id)?.workspaceTabID,
      destinationTabID
    )

    XCTAssertUnavailableDiagnostic(
      runtime.actionDispatcher.dispatch(request, context: capturedContext),
      "browser_target_tab_mismatch"
    )
    XCTAssertEqual(webView.backCount, 0)
    XCTAssertEqual(
      runtime.workspaceStore.workspace(containingPaneContentID: browser.id)?.workspaceTabID,
      destinationTabID
    )
  }

  func testBrowserPaneActionMissingHandleDoesNotPrepareRuntime() async throws {
    let runtime = try Self.runtime()
    _ = try await runtime.dispatchBrowserOpen(
      ActionRequest(id: "browser.open_url"),
      context: runtime.currentActionContext()
    )
    let pane = try XCTUnwrap(runtime.browserPanes().first)

    let result = runtime.actionDispatcher.dispatch(
      explicitRequest(
        "browser.reload",
        tabID: runtime.workspaceTabStore.selectedTabID,
        paneID: pane.id
      ),
      context: runtime.currentActionContext()
    )

    XCTAssertUnavailableDiagnostic(result, "missing_browser_runtime")
    XCTAssertTrue(runtime.browserRuntimeStore.activePaneContentIDs.isEmpty)
  }

  func testBrowserPaneActionRechecksCapabilityAtDispatch() throws {
    let factory = TestBrowserWebViewFactory()
    let runtime = try Self.runtime(browserWebViewFactory: factory)
    let pane = try prepareBrowserPane(in: runtime)
    let webView = try XCTUnwrap(factory.webViews.first)
    let context = runtime.currentActionContext()
    webView.liveNavigationState.canGoBack = true
    webView.resetNavigationStateReads()
    webView.navigationStateRead = { readCount in
      if readCount == 2 {
        webView.setCanGoBack(false)
      }
    }
    XCTAssertUnavailableDiagnostic(
      runtime.actionDispatcher.dispatch(
        explicitRequest(
          "browser.back",
          tabID: runtime.workspaceTabStore.selectedTabID,
          paneID: pane.id
        ),
        context: context
      ),
      "browser_back_unavailable"
    )
    XCTAssertEqual(webView.backCount, 0)

    webView.liveNavigationState.canGoForward = true
    webView.resetNavigationStateReads()
    webView.navigationStateRead = { readCount in
      if readCount == 2 {
        webView.setCanGoForward(false)
      }
    }
    XCTAssertUnavailableDiagnostic(
      runtime.actionDispatcher.dispatch(
        explicitRequest(
          "browser.forward",
          tabID: runtime.workspaceTabStore.selectedTabID,
          paneID: pane.id
        ),
        context: context
      ),
      "browser_forward_unavailable"
    )
    XCTAssertEqual(webView.forwardCount, 0)
  }

  func testBrowserReloadUsesLivePageOrRetriesAttemptedAddress() throws {
    let factory = TestBrowserWebViewFactory()
    let runtime = try Self.runtime(browserWebViewFactory: factory)
    let pane = try prepareBrowserPane(in: runtime)
    let webView = try XCTUnwrap(factory.webViews.first)
    let request = explicitRequest(
      "browser.reload",
      tabID: runtime.workspaceTabStore.selectedTabID,
      paneID: pane.id
    )

    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(request, context: runtime.currentActionContext()),
      .succeeded(ActionDispatchReceipt(actionID: "browser.reload"))
    )
    XCTAssertEqual(webView.reloadCount, 1)

    let loadCountBeforeRetry = webView.loadCount
    webView.liveNavigationState.currentURL = URL(string: "about:blank")
    XCTAssertEqual(
      runtime.actionDispatcher.dispatch(request, context: runtime.currentActionContext()),
      .succeeded(ActionDispatchReceipt(actionID: "browser.reload"))
    )
    XCTAssertEqual(webView.reloadCount, 1)
    XCTAssertEqual(webView.loadCount, loadCountBeforeRetry + 1)
    XCTAssertEqual(webView.liveNavigationState.currentURL, URL(string: "https://example.com"))
  }

  func testBrowserMetadataCapabilityChangesRefreshViewMenuAvailability() throws {
    let factory = TestBrowserWebViewFactory()
    let runtime = try Self.runtime(browserWebViewFactory: factory)
    let pane = try prepareBrowserPane(in: runtime)
    let webView = try XCTUnwrap(factory.webViews.first)
    var refreshCount = 0
    runtime.bonsplitWorkspaceTabSurfaceRegistry.bindRefreshViewMenuAvailabilityCallback {
      refreshCount += 1
    }

    func emit(
      url: String = "https://example.com", loading: Bool = false, back: Bool = false,
      forward: Bool = false
    ) {
      webView.metadataHandler?(
        BrowserRuntimeMetadata(
          paneContentID: pane.id,
          profileID: .default,
          navigationGeneration: webView.navigationGeneration,
          url: URL(string: url),
          title: nil,
          isLoading: loading,
          estimatedProgress: 0.5,
          canGoBack: back,
          canGoForward: forward,
          committed: false
        )
      )
    }

    emit(back: true)
    XCTAssertEqual(refreshCount, 1)
    emit(back: true, forward: true)
    XCTAssertEqual(refreshCount, 2)
    emit(url: "https://example.com/next", back: true, forward: true)
    XCTAssertEqual(refreshCount, 3)
    emit(url: "https://example.com/next", loading: true, back: true, forward: true)
    XCTAssertEqual(refreshCount, 4)
    emit(url: "https://example.com/next", loading: true, back: true, forward: true)
    XCTAssertEqual(refreshCount, 4)
  }

  /// A focused browser pane with a rendered handle, as the server's row would add it.
  func prepareBrowserPane(in runtime: IbudoRuntime) throws -> PaneContentRecord {
    let tabID = runtime.workspaceTabStore.selectedTabID
    guard
      case .created(let created) = runtime.workspaceTabStore.createBrowserPane(
        context: BrowserPaneContext(currentURL: URL(string: "https://example.com")), in: tabID)
    else { throw CancellationError() }
    _ = runtime.focusPaneKeyboardOwner(
      created, tabID: tabID, context: runtime.currentActionContext(), reason: .paneFocusAction)
    let pane = try XCTUnwrap(runtime.browserPanes().first)
    _ = runtime.browserPaneContentRenderer()(
      PaneContentRenderRequest(
        paneContentID: pane.id,
        displayIndex: pane.displayIndex,
        title: pane.effectiveTitle,
        kind: pane.kind,
        paneContent: pane,
        isKeyboardFocused: true
      )
    )
    return pane
  }

  func explicitRequest(
    _ actionID: ActionID,
    tabID: WorkspaceTabID,
    paneID: PaneContentID
  ) -> ActionRequest {
    ActionRequest(
      id: actionID,
      payload: [
        "workspace_tab_id": .string(tabID.rawValue),
        "pane_id": .string(paneID.rawValue),
      ]
    )
  }
}

private final class LockedStrings: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [String] = []
  var values: [String] { lock.withLock { storage } }
  func append(_ value: String) { lock.withLock { storage.append(value) } }
}

final class BrowserAddressTextState {
  var value: String

  init(_ value: String) {
    self.value = value
  }
}

private final class LockedURLs: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [URL] = []
  var values: [URL] { lock.withLock { storage } }
  func append(_ value: URL) { lock.withLock { storage.append(value) } }
}

private final class LockedExternalOpenOutcomes: @unchecked Sendable {
  private let lock = NSLock()
  private var outcomes: [Bool]

  init(_ outcomes: [Bool]) {
    self.outcomes = outcomes
  }

  func next() -> Bool {
    lock.withLock { outcomes.removeFirst() }
  }
}

private final class LockedActionAvailability: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: ActionAvailability?

  var value: ActionAvailability? { lock.withLock { storage } }

  func set(_ value: ActionAvailability) {
    lock.withLock { storage = value }
  }
}

@MainActor
private final class CountingBrowserSessionPersistenceScheduler: SessionPersistenceScheduling {
  private(set) var scheduleCount = 0

  func schedule(
    after _: TimeInterval,
    _ operation: @escaping @MainActor () -> Void
  ) -> SessionPersistenceScheduledWork {
    scheduleCount += 1
    return CountingBrowserSessionPersistenceWork()
  }
}

@MainActor
private final class CountingBrowserSessionPersistenceWork: SessionPersistenceScheduledWork {
  func cancel() {}
}

private func XCTAssertUnavailableDiagnostic(
  _ result: ActionDispatchResult,
  _ diagnosticCode: String,
  file: StaticString = #filePath,
  line: UInt = #line
) {
  guard case .unavailable(let unavailable) = result else {
    XCTFail("Expected unavailable result, got \(result)", file: file, line: line)
    return
  }
  XCTAssertEqual(unavailable.diagnosticCode, diagnosticCode, file: file, line: line)
}
