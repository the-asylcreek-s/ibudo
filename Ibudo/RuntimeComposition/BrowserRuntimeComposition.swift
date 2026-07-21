import AppKit
import IbudoBrowserRuntime
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime

@MainActor
final class PendingBrowserWebViewFocusRequests {
  private var paneIDs = Set<PaneContentID>()

  func contains(_ paneID: PaneContentID) -> Bool {
    paneIDs.contains(paneID)
  }

  func insert(_ paneID: PaneContentID) {
    paneIDs.insert(paneID)
  }

  func remove(_ paneID: PaneContentID) {
    paneIDs.remove(paneID)
  }
}

@MainActor
protocol BrowserFocusRetryScheduling {
  func schedule(_ action: @escaping @MainActor () -> Void)
}

@MainActor
struct BrowserFocusDispatchRetryScheduler: BrowserFocusRetryScheduling {
  func schedule(_ action: @escaping @MainActor () -> Void) {
    DispatchQueue.main.async {
      MainActor.assumeIsolated {
        action()
      }
    }
  }
}

@MainActor
func browserRuntimeFocusWouldStealBrowserAddressTextInput() -> Bool {
  if let event = NSApplication.shared.currentEvent, browserFocusMouseDownEvent(event),
    isBrowserAddressTextInput(browserFocusEventHitView(event))
  {
    return true
  }
  if let responder = NSApplication.shared.currentEvent?.window?.firstResponder,
    isBrowserAddressTextInput(responder)
  {
    return true
  }
  return isBrowserAddressTextInput(NSApp.keyWindow?.firstResponder)
}

@MainActor
private func browserFocusEventHitView(_ event: NSEvent) -> NSView? {
  guard let window = event.window, let contentView = window.contentView else {
    return nil
  }
  let point = contentView.convert(event.locationInWindow, from: nil)
  return contentView.hitTest(point)
}

private func browserFocusMouseDownEvent(_ event: NSEvent) -> Bool {
  switch event.type {
  case .leftMouseDown, .rightMouseDown, .otherMouseDown:
    return true
  default:
    return false
  }
}

@MainActor
private func isBrowserAddressTextInput(_ responder: NSResponder?) -> Bool {
  guard let responder else {
    return false
  }
  if responder is BrowserAddressTextInputResponder {
    return true
  }
  if let responderView = responder as? NSView {
    var ancestor = responderView.superview
    while let view = ancestor {
      if view is BrowserAddressTextInputResponder {
        return true
      }
      ancestor = view.superview
    }
  }
  guard
    let fieldEditor = responder as? NSTextView,
    fieldEditor.isFieldEditor
  else {
    return false
  }
  return fieldEditor.delegate is BrowserAddressTextInputResponder
}

private struct BrowserRuntimeFocusContext {
  let pendingWebViewFocusRequests: PendingBrowserWebViewFocusRequests
  let runtimeTraceRecorder: RuntimeTraceRecorder
}

@MainActor
struct BrowserRuntimeAssembly {
  let externalURLOpener: BrowserExternalURLOpener
  let runtimeStore: BrowserRuntimeStore
  let searchEngine: BrowserSearchEngine
  let pendingWebViewFocusRequests: PendingBrowserWebViewFocusRequests
  let addressFocusRegistry: BrowserAddressFieldFocusRegistry
  let pasteboardCopyResult: @Sendable (String) -> Bool
  private let runtimeFocusSuppressionOverride: (@MainActor () -> Bool)?
  private let focusRetryScheduler: any BrowserFocusRetryScheduling
  private let runtimeTraceRecorder: RuntimeTraceRecorder

  private var focusContext: BrowserRuntimeFocusContext {
    BrowserRuntimeFocusContext(
      pendingWebViewFocusRequests: pendingWebViewFocusRequests,
      runtimeTraceRecorder: runtimeTraceRecorder
    )
  }

  init(
    externalURLOpener: BrowserExternalURLOpener,
    runtimeStore: BrowserRuntimeStore,
    searchEngine: BrowserSearchEngine,
    pendingWebViewFocusRequests: PendingBrowserWebViewFocusRequests,
    addressFocusRegistry: BrowserAddressFieldFocusRegistry,
    pasteboardCopyResult: @escaping @Sendable (String) -> Bool,
    runtimeFocusSuppressionOverride: (@MainActor () -> Bool)?,
    focusRetryScheduler: any BrowserFocusRetryScheduling,
    runtimeTraceRecorder: RuntimeTraceRecorder
  ) {
    self.externalURLOpener = externalURLOpener
    self.runtimeStore = runtimeStore
    self.searchEngine = searchEngine
    self.pendingWebViewFocusRequests = pendingWebViewFocusRequests
    self.addressFocusRegistry = addressFocusRegistry
    self.pasteboardCopyResult = pasteboardCopyResult
    self.runtimeFocusSuppressionOverride = runtimeFocusSuppressionOverride
    self.focusRetryScheduler = focusRetryScheduler
    self.runtimeTraceRecorder = runtimeTraceRecorder
  }

  func focusRuntimeIfNeeded(
    paneID: PaneContentID,
    tabID: WorkspaceTabID,
    store: WorkspaceTabStore,
    paneKeyboardFocusState: PaneKeyboardFocusState
  ) {
    guard
      store.tabs
        .first(where: { $0.id == tabID })?
        .paneContents
        .first(where: { $0.id == paneID })?
        .kind == .browser
    else {
      return
    }
    guard !focusWouldStealAddressTextInput() else {
      Self.recordFocusTrace(
        paneID: paneID,
        tabID: tabID,
        phase: "suppressed",
        diagnosticCode: "browser_address_text_input_focused",
        context: focusContext
      )
      return
    }
    guard let handle = runtimeStore.handle(for: paneID) else {
      Self.recordFocusTrace(
        paneID: paneID,
        tabID: tabID,
        phase: "missing_handle",
        diagnosticCode: "browser_runtime_handle_missing",
        context: focusContext
      )
      return
    }
    _ = Self.applyFocus(
      paneID: paneID,
      tabID: tabID,
      handle: handle,
      phase: "immediate",
      context: focusContext
    )
    reassertFocus(
      paneID: paneID,
      tabID: tabID,
      paneKeyboardFocusState: paneKeyboardFocusState
    )
  }

  func recordRestoreDeferred(in workspaces: [RestoredWorkspaceRecord]) {
    for request in restoredRuntimeRequests(in: workspaces) {
      runtimeStore.recordRestoreDeferred(request)
    }
  }

  private func focusWouldStealAddressTextInput() -> Bool {
    if let runtimeFocusSuppressionOverride {
      return runtimeFocusSuppressionOverride()
    }
    return browserRuntimeFocusWouldStealBrowserAddressTextInput()
  }

  private static func applyFocus(
    paneID: PaneContentID,
    tabID: WorkspaceTabID,
    handle: BrowserRuntimeHandle,
    phase: String,
    context: BrowserRuntimeFocusContext
  ) -> BrowserWebViewFocusOutcome {
    let outcome = handle.webView.focus()
    switch outcome {
    case .focused:
      context.pendingWebViewFocusRequests.remove(paneID)
    case .webViewNotInWindow, .focusRejected:
      context.pendingWebViewFocusRequests.insert(paneID)
    }
    recordFocusTrace(
      paneID: paneID,
      tabID: tabID,
      phase: phase,
      outcome: outcome,
      diagnosticCode: outcome == .focused ? nil : outcome.rawValue,
      handle: handle,
      context: context
    )
    return outcome
  }

  private func reassertFocus(
    paneID: PaneContentID,
    tabID: WorkspaceTabID,
    paneKeyboardFocusState: PaneKeyboardFocusState
  ) {
    let runtimeStore = runtimeStore
    let focusContext = focusContext
    focusRetryScheduler.schedule {
      guard
        paneKeyboardFocusState.paneID(in: tabID) == paneID,
        !browserRuntimeFocusWouldStealBrowserAddressTextInput(),
        let handle = runtimeStore.handle(for: paneID)
      else {
        return
      }
      _ = Self.applyFocus(
        paneID: paneID,
        tabID: tabID,
        handle: handle,
        phase: "deferred_reassertion",
        context: focusContext
      )
    }
  }

  private static func recordFocusTrace(
    paneID: PaneContentID,
    tabID: WorkspaceTabID,
    phase: String,
    outcome: BrowserWebViewFocusOutcome? = nil,
    diagnosticCode: String? = nil,
    handle: BrowserRuntimeHandle? = nil,
    context: BrowserRuntimeFocusContext
  ) {
    let window = handle?.webView.hostView.window
    let firstResponder = window?.firstResponder
    let span = context.runtimeTraceRecorder.startSpan(
      name: "browser.focus",
      category: .diagnostics,
      attributes: [
        "browser.focus.phase": .string(phase),
        "browser.focus.outcome": outcome.map { .string($0.rawValue) } ?? .null,
        "browser.focus.pending": .bool(context.pendingWebViewFocusRequests.contains(paneID)),
        "diagnostic.code": diagnosticCode.map(RuntimeTraceAttributeValue.string) ?? .null,
        "pane.id": .string(paneID.rawValue),
        "workspace_tab.id": .string(tabID.rawValue),
        "window.id": window.map { .string("window-\($0.windowNumber)") } ?? .null,
        "appkit.first_responder.class": firstResponder.map {
          .string(String(describing: type(of: $0)))
        } ?? .null,
      ]
    )
    span.finish(status: diagnosticCode == nil ? .succeeded : .failed)
  }

  private func restoredRuntimeRequests(
    in workspaces: [RestoredWorkspaceRecord]
  ) -> [BrowserRuntimeRequest] {
    workspaces.flatMap(\.tabs).flatMap(\.paneContents).compactMap { pane in
      guard pane.kind == .browser else {
        return nil
      }
      return BrowserRuntimeRequest(
        paneContentID: pane.id,
        context: pane.browserContext ?? BrowserPaneContext()
      )
    }
  }
}

@MainActor
enum BrowserRuntimeComposition {
  static func makeAssembly(
    inputs: RuntimeLaunchInputs.Browser,
    foundation: RuntimeLaunchFoundationAssembly
  ) -> BrowserRuntimeAssembly {
    let diagnostics = BrowserRuntimeDiagnostics(traceRecorder: foundation.traceRecorder)
    let externalURLOpener = BrowserExternalURLOpener(
      openURL: inputs.externalOpenURL,
      record: diagnostics.recordExternalHandoff)
    let runtimeStore = BrowserRuntimeStore(
      webViewFactory: inputs.webViewFactory,
      profileDataStoreProvider: inputs.profileDataStoreProvider,
      externalNavigationPolicy: BrowserExternalNavigationPolicy(
        externalOpener: externalURLOpener.open
      ),
      diagnostics: { event in
        recordRuntimeTraceEvent(event, runtimeTraceRecorder: foundation.traceRecorder)
      },
      contextDidUpdate: { paneID, browserContext in
        updateContext(
          paneID: paneID,
          browserContext: browserContext,
          foundation: foundation
        )
      }
    )
    return BrowserRuntimeAssembly(
      externalURLOpener: externalURLOpener,
      runtimeStore: runtimeStore,
      searchEngine: inputs.searchEngine,
      pendingWebViewFocusRequests: PendingBrowserWebViewFocusRequests(),
      addressFocusRegistry: inputs.addressFocusRegistry,
      pasteboardCopyResult: inputs.pasteboardCopyResult,
      runtimeFocusSuppressionOverride: inputs.runtimeFocusSuppressionOverride,
      focusRetryScheduler: inputs.focusRetryScheduler,
      runtimeTraceRecorder: foundation.traceRecorder
    )
  }

  private static func updateContext(
    paneID: PaneContentID,
    browserContext: BrowserPaneContext,
    foundation: RuntimeLaunchFoundationAssembly
  ) {
    guard
      let owner = foundation.workspaceStore().workspace(containingPaneContentID: paneID),
      let tabID = owner.workspaceTabID,
      let tab = owner.tabStore.tabs.first(where: { $0.id == tabID }),
      let pane = tab.paneContents.first(where: { $0.id == paneID }),
      pane.kind == .browser
    else {
      return
    }
    let refreshesViewMenu =
      pane.browserContext?.canGoBack != browserContext.canGoBack
      || pane.browserContext?.canGoForward != browserContext.canGoForward
      || pane.browserContext?.currentURL != browserContext.currentURL
      || pane.browserContext?.isLoading != browserContext.isLoading
    var updatedPane = pane
    updatedPane.browserContext = browserContext
    guard
      case .replaced = owner.tabStore.replacePaneContent(paneID, with: updatedPane, in: tabID)
    else {
      return
    }
    foundation.surfaceRegistry.surface(for: tabID)?.updatePaneContent(updatedPane)
    if refreshesViewMenu {
      foundation.surfaceRegistry.refreshViewMenuAvailability()
    }
    foundation.persistenceSchedulingReference.coordinator?.scheduleDebouncedWrite(
      reason: "browser.metadata"
    )
  }

  private static func recordRuntimeTraceEvent(
    _ event: BrowserRuntimeTraceEvent,
    runtimeTraceRecorder: RuntimeTraceRecorder
  ) {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "browser.pane_content_id": .string(event.paneContentID.rawValue),
      "browser.profile_id": .string(event.profileID.rawValue),
    ]
    if let scheme = event.scheme {
      attributes["browser.url.scheme"] = .string(scheme)
    }
    if let host = event.host {
      attributes["browser.url.host"] = .string(host)
    }
    if let classification = event.classification {
      attributes["browser.url.classification"] = .string(classification.rawValue)
    }
    if let failureCode = event.failureCode {
      attributes["browser.failure_code"] = .string(failureCode)
    }
    runtimeTraceRecorder.startSpan(
      name: event.name.rawValue,
      category: .paneLifecycle,
      attributes: attributes
    ).finish(status: .succeeded)
  }
}
