import AppKit
import IbudoAppShell
import IbudoBrowserRuntime
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime

@MainActor
final class PendingBrowserWebViewFocusRequests {
  struct Request {
    let revision: Int
    let windowID: String?
    let isEligible: @MainActor () -> Bool
  }
  private var revision = 0
  private var requests: [PaneContentID: Request] = [:]
  private var paneIDs = Set<PaneContentID>()
  var focusRealized: (@MainActor (PaneContentID, String) -> Void)?

  func contains(_ paneID: PaneContentID) -> Bool { paneIDs.contains(paneID) }
  func insert(_ paneID: PaneContentID) { paneIDs.insert(paneID) }
  func remove(_ paneID: PaneContentID) { paneIDs.remove(paneID) }
  func cancelAll() {
    revision += 1
    requests.removeAll()
    paneIDs.removeAll()
  }
  func begin(
    _ paneID: PaneContentID, windowID: String?, isEligible: @escaping @MainActor () -> Bool
  ) -> Int {
    revision += 1
    requests.removeAll()
    paneIDs.removeAll()
    requests[paneID] = Request(revision: revision, windowID: windowID, isEligible: isEligible)
    return revision
  }
  func isCurrent(_ paneID: PaneContentID, revision: Int? = nil, window: NSWindow?) -> Bool {
    guard let request = requests[paneID], request.isEligible(),
      revision == nil || request.revision == revision
    else { return false }
    guard let window else { return request.windowID == nil }
    return request.windowID == nil || request.windowID == String(window.windowNumber)
  }
  func didRealize(_ paneID: PaneContentID, window: NSWindow?) {
    remove(paneID)
    if let window { focusRealized?(paneID, String(window.windowNumber)) }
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
func browserRuntimeFocusWouldStealBrowserAddressTextInput(
  paneID: PaneContentID? = nil, in window: NSWindow? = nil
) -> Bool {
  if isBrowserAddressTextInput(window?.firstResponder, paneID: paneID) {
    return true
  }
  if let event = NSApplication.shared.currentEvent, browserFocusMouseDownEvent(event),
    isBrowserAddressTextInput(browserFocusEventHitView(event), paneID: paneID)
  {
    return true
  }
  if let responder = NSApplication.shared.currentEvent?.window?.firstResponder,
    isBrowserAddressTextInput(responder, paneID: paneID)
  {
    return true
  }
  return isBrowserAddressTextInput(NSApp.keyWindow?.firstResponder, paneID: paneID)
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
func isBrowserAddressTextInput(_ responder: NSResponder?, paneID: PaneContentID? = nil) -> Bool {
  if let paneID {
    if let field = responder as? BrowserAddressTextField { return field.registeredPaneID == paneID }
    if let editor = responder as? NSTextView, editor.isFieldEditor {
      return editor.window?.contentView.map {
        containsAddressEditor($0, editor: editor, paneID: paneID)
      } == true
    }
    if let view = responder as? NSView {
      return isBrowserAddressTextInput(view.superview, paneID: paneID)
    }
    return false
  }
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

@MainActor
private func containsAddressEditor(_ view: NSView, editor: NSTextView, paneID: PaneContentID)
  -> Bool
{
  if let field = view as? BrowserAddressTextField,
    field.registeredPaneID == paneID, field.currentEditor() === editor
  {
    return true
  }
  return view.subviews.contains { containsAddressEditor($0, editor: editor, paneID: paneID) }
}

private struct BrowserRuntimeFocusContext {
  let pendingWebViewFocusRequests: PendingBrowserWebViewFocusRequests
  let runtimeTraceRecorder: RuntimeTraceRecorder
}

@MainActor
struct BrowserRuntimeAssembly {
  let externalURLOpener: BrowserExternalURLOpener
  let runtimeStore: BrowserRuntimeStore
  let searchEngine: @MainActor () -> BrowserSearchEngine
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
    searchEngine: @escaping @MainActor () -> BrowserSearchEngine,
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
    intendedWindowID: String? = nil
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
    let handle = runtimeStore.handle(for: paneID)
    guard !focusWouldStealAddressTextInput(paneID: paneID, in: handle?.webView.hostView.window)
    else {
      Self.recordFocusTrace(
        paneID: paneID,
        tabID: tabID,
        phase: "suppressed",
        diagnosticCode: "browser_address_text_input_focused",
        context: focusContext
      )
      return
    }
    guard let handle else {
      _ = addressFocusRegistry.focus(paneID: paneID, intendedWindowID: intendedWindowID)
      Self.recordFocusTrace(
        paneID: paneID,
        tabID: tabID,
        phase: "missing_handle",
        diagnosticCode: "browser_runtime_handle_missing",
        context: focusContext
      )
      return
    }
    let revision = pendingWebViewFocusRequests.begin(paneID, windowID: intendedWindowID) {
      store.selectedTabID == tabID
        && store.tabs.first(where: { $0.id == tabID })?.focusState.selectedPaneContentID == paneID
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
      revision: revision
    )
  }

  func recordRestoreDeferred(in workspaces: [RestoredWorkspaceRecord]) {
    for request in restoredRuntimeRequests(in: workspaces) {
      runtimeStore.recordRestoreDeferred(request)
    }
  }

  private func focusWouldStealAddressTextInput(paneID: PaneContentID, in window: NSWindow?) -> Bool {
    if let runtimeFocusSuppressionOverride {
      return runtimeFocusSuppressionOverride()
    }
    return browserRuntimeFocusWouldStealBrowserAddressTextInput(paneID: paneID, in: window)
  }

  private static func applyFocus(
    paneID: PaneContentID,
    tabID: WorkspaceTabID,
    handle: BrowserRuntimeHandle,
    phase: String,
    context: BrowserRuntimeFocusContext
  ) -> BrowserWebViewFocusOutcome {
    guard
      context.pendingWebViewFocusRequests.isCurrent(paneID, window: handle.webView.hostView.window)
    else {
      context.pendingWebViewFocusRequests.insert(paneID)
      return .webViewNotInWindow
    }
    let outcome = handle.webView.focus()
    switch outcome {
    case .focused:
      context.pendingWebViewFocusRequests.didRealize(paneID, window: handle.webView.hostView.window)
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
    revision: Int
  ) {
    let runtimeStore = runtimeStore
    let focusContext = focusContext
    focusRetryScheduler.schedule {
      guard
        let handle = runtimeStore.handle(for: paneID),
        !browserRuntimeFocusWouldStealBrowserAddressTextInput(
          paneID: paneID, in: handle.webView.hostView.window),
        focusContext.pendingWebViewFocusRequests.isCurrent(
          paneID, revision: revision, window: handle.webView.hostView.window)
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
    let runtimeReference = foundation.runtimeReference
    let sharedURL = BrowserSharedURLWriter(
      sender: {
        BrowserSharedURLWriter.sender(for: runtimeReference.runtime?.browserSessionCommands)
      },
      ownerURL: { url, sshPaneID in
        runtimeReference.runtime?.ownerURL(url, sshPaneID: sshPaneID) ?? url
      },
      isPaneOpen: {
        foundation.workspaceStore().workspace(containingPaneContentID: $0) != nil
      })
    return makeAssembly(
      inputs: inputs, trace: foundation.traceRecorder,
      rewriteLoadURL: { url, sshPaneID in
        runtimeReference.runtime?.relayedURL(url, sshPaneID: sshPaneID)
          ?? (sshPaneID != nil && BrowserURLPolicy.isLoopbackWebURL(url) ? .failed : .notNeeded)
      },
      paneSSHPaneID: { sshPaneID(of: $0, in: foundation.workspaceStore()) },
      urlDidCommit: sharedURL.urlDidCommit
    ) { paneID, context in
      let sharedContext = runtimeReference.runtime?.ownerContext(context) ?? context
      updateContext(
        paneID: paneID, browserContext: sharedContext, workspaceStore: foundation.workspaceStore(),
        surfaceRegistry: foundation.surfaceRegistry,
        persistence: foundation.persistenceSchedulingReference.coordinator)
    }
  }

  static func makeAssembly(
    inputs: RuntimeLaunchInputs.Browser, trace: RuntimeTraceRecorder,
    rewriteLoadURL: (@MainActor (URL, PaneContentID?) -> RelayedURL)? = nil,
    paneSSHPaneID: @escaping @MainActor (PaneContentID) -> PaneContentID? = { _ in nil },
    urlDidCommit: (@MainActor (PaneContentID, PaneContentID?, URL) -> Void)? = nil,
    contextDidUpdate: @escaping @MainActor (PaneContentID, BrowserPaneContext) -> Void
  ) -> BrowserRuntimeAssembly {
    let diagnostics = BrowserRuntimeDiagnostics(traceRecorder: trace)
    let externalURLOpener = BrowserExternalURLOpener(
      openURL: inputs.externalOpenURL,
      localURL: { url, source in
        guard case .browserPane(let paneID) = source, let rewriteLoadURL else { return .notNeeded }
        // The store, not a web view: a pane not yet shown has none.
        return rewriteLoadURL(url, paneSSHPaneID(paneID))
      },
      record: diagnostics.recordExternalHandoff)
    let runtimeStore = BrowserRuntimeStore(
      webViewFactory: inputs.webViewFactory,
      profileDataStoreProvider: inputs.profileDataStoreProvider,
      externalNavigationPolicy: BrowserExternalNavigationPolicy(
        externalOpener: externalURLOpener.openFromPageContent,
        confirmInPlaceRedirect: externalURLOpener.confirmInPlaceRedirect
      ),
      diagnostics: { event in recordRuntimeTraceEvent(event, runtimeTraceRecorder: trace) },
      rewriteLoadURL: rewriteLoadURL,
      urlDidCommit: urlDidCommit,
      contextDidUpdate: contextDidUpdate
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
      runtimeTraceRecorder: trace
    )
  }

  static func sshPaneID(
    of paneID: PaneContentID, in workspaceStore: WorkspaceStore
  ) -> PaneContentID? {
    workspaceStore.workspace(containingPaneContentID: paneID)?.tabStore.tabs.lazy
      .flatMap(\.paneContents).first { $0.id == paneID }?.browserContext?.sshPaneID
  }

  static func updateContext(
    paneID: PaneContentID, browserContext: BrowserPaneContext, workspaceStore: WorkspaceStore,
    surfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry,
    persistence: SessionPersistenceCoordinator?
  ) {
    guard
      let owner = workspaceStore.workspace(containingPaneContentID: paneID),
      let tabID = owner.workspaceTabID,
      let tab = owner.tabStore.tabs.first(where: { $0.id == tabID }),
      let pane = tab.paneContents.first(where: { $0.id == paneID }),
      pane.kind == .browser
    else {
      return
    }
    // The shared URL is written from the commit itself; this saves this Mac's own page.
    let urlChanged = pane.browserContext?.currentURL != browserContext.currentURL
    let refreshesViewMenu =
      pane.browserContext?.canGoBack != browserContext.canGoBack
      || pane.browserContext?.canGoForward != browserContext.canGoForward
      || urlChanged
      || pane.browserContext?.isLoading != browserContext.isLoading
    var updatedPane = pane
    updatedPane.browserContext = browserContext
    guard
      case .replaced = owner.tabStore.replacePaneContent(paneID, with: updatedPane, in: tabID)
    else {
      return
    }
    surfaceRegistry.surface(for: tabID)?.updatePaneContent(updatedPane)
    if refreshesViewMenu {
      surfaceRegistry.refreshViewMenuAvailability()
    }
    if urlChanged {
      persistence?.markViewStateDirty()
    }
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
