import AppKit
import Foundation
import IbudoCore
import WebKit

@MainActor
public final class WKBrowserWebViewFactory: BrowserWebViewFactory {
  public init() {}

  public func makeWebView(configuration: BrowserWebViewConfiguration) -> any BrowserWebView {
    WKBrowserWebView(configuration: configuration)
  }
}

@MainActor
final class WKBrowserWebView: NSObject, BrowserWebView, WKNavigationDelegate, WKUIDelegate {
  var metadataHandler: BrowserRuntimeMetadataHandler?
  var lifecycleHandler: BrowserRuntimeLifecycleHandler?
  var portCallHandler: BrowserPortCallHandler?
  var navigationGeneration = 0
  private let runtimeConfiguration: BrowserWebViewConfiguration
  private let externalNavigationPolicy: BrowserExternalNavigationPolicy
  private let webView: FocusManagedWKWebView
  private var observations: [NSKeyValueObservation] = []
  private let navigationGenerations = NSMapTable<WKNavigation, NSNumber>(
    keyOptions: [.weakMemory, .objectPointerPersonality], valueOptions: .strongMemory)
  private var activeNavigation: WKNavigation?
  private let provisionalNavigations = BrowserProvisionalNavigations()
  private var initialBrowserAction: (url: URL, type: WKNavigationType)?
  private var browserCommandRevision = 0
  private var isConfirmingRedirect = false
  private weak var declinedRedirect: WKNavigation?
  /// Main-frame loads sent on to a relay port since a page last committed.
  private var relayedReloads = 0
  private static let maximumRelayedReloads = 20

  var hostView: NSView {
    webView
  }

  var liveNavigationState: BrowserWebViewNavigationState {
    BrowserWebViewNavigationState(
      currentURL: webView.url,
      canGoBack: webView.canGoBack,
      canGoForward: webView.canGoForward,
      isLoading: webView.isLoading
    )
  }

  init(configuration: BrowserWebViewConfiguration) {
    runtimeConfiguration = configuration
    externalNavigationPolicy = configuration.externalNavigationPolicy
    let webConfiguration = WKWebViewConfiguration()
    webConfiguration.websiteDataStore = configuration.dataStore.websiteDataStore
    webConfiguration.preferences.javaScriptCanOpenWindowsAutomatically = false
    for (source, world) in [
      (BrowserPortCalls.relayScript, BrowserPortCalls.world), (BrowserPortCalls.script, .page),
    ] {
      webConfiguration.userContentController.addUserScript(
        WKUserScript(
          source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: world))
    }
    webView = FocusManagedWKWebView(frame: .zero, configuration: webConfiguration)
    super.init()
    webView.configuration.userContentController.add(
      BrowserPortCalls { [weak self] port in self?.portCallHandler?(port) },
      contentWorld: BrowserPortCalls.world, name: BrowserPortCalls.name)
    webView.navigationDelegate = self
    webView.uiDelegate = self
    observations = [
      webView.observe(\.url, options: [.new]) { [weak self] webView, _ in
        Task { @MainActor in
          self?.publishMetadata(url: webView.url, updatesURL: true, committed: false)
        }
      },
      webView.observe(\.title, options: [.new]) { [weak self] webView, _ in
        Task { @MainActor in
          self?.publishMetadata(title: webView.title, updatesTitle: true, committed: false)
        }
      },
      webView.observe(\.isLoading, options: [.new]) { [weak self] webView, _ in
        Task { @MainActor in
          self?.publishMetadata(isLoading: webView.isLoading, committed: false)
        }
      },
      webView.observe(\.estimatedProgress, options: [.new]) { [weak self] webView, _ in
        Task { @MainActor in
          self?.publishMetadata(estimatedProgress: webView.estimatedProgress, committed: false)
        }
      },
      webView.observe(\.canGoBack, options: [.new]) { [weak self] webView, _ in
        Task { @MainActor in
          self?.publishMetadata(canGoBack: webView.canGoBack, committed: false)
        }
      },
      webView.observe(\.canGoForward, options: [.new]) { [weak self] webView, _ in
        Task { @MainActor in
          self?.publishMetadata(canGoForward: webView.canGoForward, committed: false)
        }
      },
    ]
  }

  func load(_ url: URL) {
    load(URLRequest(url: url))
  }

  private func load(_ request: URLRequest) {
    webView.prepareForImplicitFocusAttempt()
    beginBrowserCommand(url: request.url, type: .other)
    trackNavigation(webView.load(request))
  }

  func focus() -> BrowserWebViewFocusOutcome {
    guard let window = webView.window else {
      return .webViewNotInWindow
    }
    if window.firstResponder === webView {
      return .focused
    }
    guard webView.performAuthorizedFocus(in: window), window.firstResponder === webView else {
      return .focusRejected
    }
    return .focused
  }

  func restoreFocus(to responder: NSResponder) -> BrowserWebViewFocusOutcome {
    guard let window = webView.window else { return .webViewNotInWindow }
    return webView.performAuthorizedFocus(in: window, restoring: responder)
      ? .focused : .focusRejected
  }

  func goBack() {
    beginBrowserCommand(url: webView.backForwardList.backItem?.url, type: .backForward)
    trackNavigation(webView.goBack())
  }

  func goForward() {
    beginBrowserCommand(url: webView.backForwardList.forwardItem?.url, type: .backForward)
    trackNavigation(webView.goForward())
  }

  func reload() {
    beginBrowserCommand(url: webView.backForwardList.currentItem?.url ?? webView.url, type: .reload)
    trackNavigation(webView.reload())
  }

  private func beginBrowserCommand(url: URL?, type: WKNavigationType = .other) {
    browserCommandRevision += 1
    initialBrowserAction = url.map { ($0, type) }
  }

  func setAllowsImplicitFocus(_ allowed: Bool) {
    webView.allowsImplicitFocus = allowed
  }

  func stopLoading() {
    beginBrowserCommand(url: nil)
    webView.stopLoading()
    provisionalNavigations.reset()
  }

  func detachRuntimeObservers() {
    beginBrowserCommand(url: nil)
    observations.forEach { $0.invalidate() }
    observations = []
    activeNavigation = nil
    navigationGenerations.removeAllObjects()
    provisionalNavigations.reset()
    webView.navigationDelegate = nil
    webView.uiDelegate = nil
    metadataHandler = nil
    lifecycleHandler = nil
    portCallHandler = nil
    webView.configuration.userContentController.removeScriptMessageHandler(
      forName: BrowserPortCalls.name, contentWorld: BrowserPortCalls.world)
  }

  func webView(
    _ webView: WKWebView,
    decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
  ) {
    guard !isConfirmingRedirect else {
      decisionHandler(.cancel)
      return
    }

    let request = navigationAction.request
    let targetFrame = navigationAction.targetFrame
    let source = BrowserExternalOpenSource.browserPane(runtimeConfiguration.paneContentID)
    let decision = externalNavigationPolicy.decideNavigation(
      url: request.url,
      opensNewWindow: targetFrame == nil,
      isMainFrame: targetFrame?.isMainFrame ?? true,
      isUserActivated: navigationAction.navigationType == .linkActivated,
      source: source
    )

    guard decision == .allow else {
      decisionHandler(.cancel)
      return
    }
    guard let url = request.url, targetFrame?.isMainFrame == true,
      targetFrame?.webView === webView
    else {
      decisionHandler(.allow)
      return
    }

    let navigation = mainFrameNavigation(for: navigationAction)
    let previousURL = provisionalNavigations.previousURL(for: navigation)
    let isProvisional = previousURL != nil || provisionalNavigations.contains(navigation)
    let isInitialBrowserNavigation = consumeInitialBrowserAction(
      url: url, type: navigationAction.navigationType, navigation: navigation)
    let sourceFrame = navigationAction.sourceFrame
    let isContentRuleRedirect =
      if #available(macOS 26.0, *) { navigationAction.isContentRuleListRedirect } else { false }
    let isDirectLink =
      navigationAction.navigationType == .linkActivated && !isProvisional && !isContentRuleRedirect

    if isDirectLink, let replacement = BrowserLinkNavigation.replacementRequest(
      for: request,
      navigationType: navigationAction.navigationType,
      sourceURL: sourceFrame.request.url,
      sourceIsMainFrame: sourceFrame.isMainFrame && sourceFrame.webView === webView,
      targetIsMainFrame: true,
      shouldPerformDownload: navigationAction.shouldPerformDownload
    ) {
      decisionHandler(.cancel)
      load(replacement)
      return
    }

    let isInitialHistory = navigationAction.navigationType == .backForward && !isProvisional
    if BrowserRedirectConfirmation.isRequired(
      destination: url,
      previousURL: previousURL,
      sourceHost: targetFrame?.request.url?.host ?? sourceFrame.request.url?.host,
      isInitialBrowserNavigation: (isInitialBrowserNavigation || isInitialHistory) && !isContentRuleRedirect,
      isDirectLink: isDirectLink
    ) {
      let revision = browserCommandRevision
      let generation = navigationGeneration
      isConfirmingRedirect = true
      let confirmed = externalNavigationPolicy.confirmInPlaceRedirect(url, source: source)
      isConfirmingRedirect = false
      guard confirmed, revision == browserCommandRevision, generation == navigationGeneration else {
        if !confirmed, revision == browserCommandRevision, generation == navigationGeneration {
          declinedRedirect = navigation ?? (isProvisional ? activeNavigation : nil)
        }
        decisionHandler(.cancel)
        return
      }
    }

    switch runtimeConfiguration.relayURL(url) {
    case .relayed(let localURL) where !Self.isSameAddress(url, localURL):
      decisionHandler(.cancel)
      // A body cannot be reliably sent a second time.
      guard ["GET", "HEAD"].contains(request.httpMethod ?? "GET") else {
        return publishRelayFailure()
      }
      // Each load restarts WebKit's own redirect limit, so a server that keeps redirecting to the
      // port it knows would loop.
      relayedReloads += 1
      guard relayedReloads <= Self.maximumRelayedReloads else {
        return publishRelayFailure(.tooManyRedirects)
      }
      var relayedRequest = request
      relayedRequest.url = localURL
      load(relayedRequest)
    case .failed:
      publishRelayFailure()
      decisionHandler(.cancel)
    case .sshPaneClosed:
      publishRelayFailure(.sshPaneClosed)
      decisionHandler(.cancel)
    case .notNeeded, .relayed:
      provisionalNavigations.recordAllowedURL(url, for: navigation, isInitial: isInitialBrowserNavigation || isInitialHistory)
      // Resolve WebKit's pending action in place so WebKit retains the original request.
      decisionHandler(.allow)
    }
  }

  /// Ports compare with the scheme's default, so a ":80" the relay writes out is no new address.
  private static func isSameAddress(_ url: URL, _ localURL: URL) -> Bool {
    url.host == localURL.host && RelayTarget(url: url)?.port == RelayTarget(url: localURL)?.port
  }

  private func publishRelayFailure(_ error: BrowserPaneError = .relayUnavailable) {
    relayedReloads = 0
    // Dropping the navigation keeps WebKit's "policy interrupted" from clearing the error.
    activeNavigation = nil
    publishMetadata(
      isLoading: false, committed: false, updatesError: true, error: error)
  }

  private func consumeInitialBrowserAction(
    url: URL, type: WKNavigationType, navigation: WKNavigation?
  ) -> Bool {
    // On macOS 26, match the requested URL and action type once before provisional start.
    guard let initialBrowserAction,
      Self.webKitSpelling(initialBrowserAction.url) == Self.webKitSpelling(url),
      initialBrowserAction.type == type,
      navigation == nil || navigation === activeNavigation
    else { return false }
    self.initialBrowserAction = nil
    return true
  }

  /// WebKit reports a web address back with a lowercase scheme and host, no default port and at
  /// least "/" as its path.
  private static func webKitSpelling(_ url: URL) -> URL? {
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: true),
      let scheme = components.scheme?.lowercased(), ["http", "https"].contains(scheme)
    else { return url }
    components.scheme = scheme
    components.encodedHost = components.encodedHost?.lowercased()
    if components.port == (scheme == "https" ? 443 : 80) { components.port = nil }
    if components.percentEncodedPath.isEmpty { components.percentEncodedPath = "/" }
    return components.url
  }

  private func mainFrameNavigation(for action: WKNavigationAction) -> WKNavigation? {
    if #available(macOS 27.0, *) {
      return action.mainFrameNavigation
    }
    return nil
  }

  func webView(
    _ webView: WKWebView,
    didStartProvisionalNavigation navigation: WKNavigation!
  ) {
    guard let navigation else { return }
    if navigationGenerations.object(forKey: navigation) == nil {
      trackNavigation(navigation)
    }
    let generation = currentGeneration(for: navigation)
    provisionalNavigations.start(
      navigation, isCurrent: generation != nil, initialURL: webView.url)
    if generation != nil { initialBrowserAction = nil }
    guard let generation else { return }
    publishLifecycle(generation: generation, url: webView.url, phase: .loadStarted)
  }

  func webView(
    _ webView: WKWebView,
    didCommit navigation: WKNavigation!
  ) {
    relayedReloads = 0
    provisionalNavigations.end(navigation)
    guard let generation = currentGeneration(for: navigation) else { return }
    publishMetadata(generation: generation, url: webView.url, updatesURL: true, committed: true)
  }

  func webView(
    _ webView: WKWebView,
    didFinish navigation: WKNavigation!
  ) {
    provisionalNavigations.end(navigation)
    guard let generation = currentGeneration(for: navigation) else { return }
    publishLifecycle(generation: generation, url: webView.url, phase: .loadFinished)
    publishMetadata(
      generation: generation,
      url: webView.url,
      isLoading: false,
      estimatedProgress: 1,
      updatesURL: true,
      committed: false,
      updatesError: true
    )
  }

  func webView(
    _ webView: WKWebView,
    didFail navigation: WKNavigation!,
    withError error: any Error
  ) {
    publishFailure(error, navigation: navigation, url: webView.url)
  }

  func webView(
    _ webView: WKWebView,
    didFailProvisionalNavigation navigation: WKNavigation!,
    withError error: any Error
  ) {
    publishFailure(error, navigation: navigation, url: webView.url)
  }

  private func trackNavigation(_ navigation: WKNavigation?) {
    activeNavigation = navigation
    if let navigation {
      navigationGenerations.setObject(NSNumber(value: navigationGeneration), forKey: navigation)
    }
  }

  private func currentGeneration(for navigation: WKNavigation?) -> Int? {
    guard let navigation, navigation === activeNavigation,
      let generation = navigationGenerations.object(forKey: navigation)?.intValue,
      generation == navigationGeneration
    else {
      return nil
    }
    return generation
  }

  private func publishFailure(_ error: any Error, navigation: WKNavigation?, url: URL?) {
    provisionalNavigations.end(navigation)
    guard let generation = currentGeneration(for: navigation) else { return }
    let underlyingError = error as NSError
    if let navigation, navigation === declinedRedirect {
      declinedRedirect = nil
      // WebKit reports a declined provisional redirect as a policy interruption.
      if underlyingError.domain == "WebKitErrorDomain", underlyingError.code == 102 {
        publishMetadata(generation: generation, url: url, isLoading: false,
          updatesURL: true, committed: false, updatesError: true)
        return
      }
    }
    guard underlyingError.domain != NSURLErrorDomain || underlyingError.code != NSURLErrorCancelled
    else {
      return
    }
    let paneError = BrowserPaneError(code: "load_failed", message: error.localizedDescription)
    publishLifecycle(generation: generation, url: url, phase: .loadFailed(paneError))
    publishMetadata(
      generation: generation,
      url: url,
      isLoading: false,
      updatesURL: true,
      committed: false,
      updatesError: true,
      error: paneError
    )
  }

  func webViewWebContentProcessDidTerminate(_: WKWebView) {
    beginBrowserCommand(url: nil)
    provisionalNavigations.reset()
  }

  func webView(
    _ webView: WKWebView,
    createWebViewWith _: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction,
    windowFeatures _: WKWindowFeatures
  ) -> WKWebView? {
    guard !isConfirmingRedirect else { return nil }
    _ = externalNavigationPolicy.decideNavigation(
      url: navigationAction.request.url,
      opensNewWindow: true,
      isMainFrame: true,
      isUserActivated: navigationAction.navigationType == .linkActivated,
      source: .browserPane(runtimeConfiguration.paneContentID)
    )
    return nil
  }

  func webView(
    _: WKWebView,
    runOpenPanelWith _: WKOpenPanelParameters,
    initiatedByFrame _: WKFrameInfo,
    completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void
  ) {
    _ = BrowserPermissionPolicy.decision(for: .filePicker)
    completionHandler(nil)
  }

  @available(macOS 12.0, *)
  func webView(
    _: WKWebView,
    requestMediaCapturePermissionFor _: WKSecurityOrigin,
    initiatedByFrame _: WKFrameInfo,
    type _: WKMediaCaptureType,
    decisionHandler: @escaping @MainActor @Sendable (WKPermissionDecision) -> Void
  ) {
    _ = BrowserPermissionPolicy.decision(for: .other("mediaCapture"))
    decisionHandler(.deny)
  }

  private func publishMetadata(
    generation: Int? = nil,
    url: URL? = nil,
    title: String? = nil,
    isLoading: Bool? = nil,
    estimatedProgress: Double? = nil,
    canGoBack: Bool? = nil,
    canGoForward: Bool? = nil,
    updatesURL: Bool = false,
    updatesTitle: Bool = false,
    committed: Bool,
    updatesError: Bool = false,
    error: BrowserPaneError? = nil
  ) {
    metadataHandler?(
      BrowserRuntimeMetadata(
        paneContentID: runtimeConfiguration.paneContentID,
        profileID: runtimeConfiguration.profileID,
        navigationGeneration: generation ?? navigationGeneration,
        url: url,
        title: title,
        isLoading: isLoading ?? webView.isLoading,
        estimatedProgress: estimatedProgress ?? webView.estimatedProgress,
        canGoBack: canGoBack ?? webView.canGoBack,
        canGoForward: canGoForward ?? webView.canGoForward,
        committed: committed,
        updatesURL: updatesURL,
        updatesTitle: updatesTitle,
        updatesError: updatesError,
        error: error
      )
    )
  }

  private func publishLifecycle(
    generation: Int,
    url: URL?,
    phase: BrowserRuntimeLifecyclePhase
  ) {
    lifecycleHandler?(
      BrowserRuntimeLifecycleEvent(
        paneContentID: runtimeConfiguration.paneContentID,
        profileID: runtimeConfiguration.profileID,
        navigationGeneration: generation,
        url: url,
        phase: phase
      )
    )
  }
}

/// Reports the ports a page on `localhost` calls on `localhost`, once per port and document. It
/// watches the calls and changes none of them. Calls made by workers are not seen.
private final class BrowserPortCalls: NSObject, WKScriptMessageHandler {
  static let name = "ports"
  /// The handler stays out of the page's own world: it would add `window.webkit` there, which pages
  /// take for a sign that a native app wraps them.
  static let world = WKContentWorld.world(name: "ibudo-ports")
  static let relayScript = """
    addEventListener('ibudo-port', e => webkit.messageHandlers.\(name).postMessage(e.detail));
    """
  static let script = """
    (() => {
      const loopback = /^(localhost|127\\.0\\.0\\.1|\\[::1\\])$/;
      if (!loopback.test(location.hostname)) return;
      const seen = new Set();
      const post = detail => dispatchEvent(new CustomEvent('ibudo-port', { detail }));
      const defaults = { 'http:': 80, 'ws:': 80, 'https:': 443, 'wss:': 443 };
      const note = a => { try {
        const u = new URL(a instanceof Request ? a.url : a, document.baseURI);
        const fallback = defaults[u.protocol];
        if (!fallback || !loopback.test(u.hostname)) return;
        const port = Number(u.port || fallback);
        if (seen.has(port)) return;
        seen.add(port); post(port); } catch {} };
      // A page restored by Back keeps `seen`, but its calls were forgotten when it committed.
      addEventListener('pageshow', e => e.persisted && seen.forEach(p => post(p)));
      const wrap = (o, k, i) => { const f = o[k];
        o[k] = function () { note(arguments[i]); return f.apply(this, arguments); }; };
      wrap(window, 'fetch', 0); wrap(XMLHttpRequest.prototype, 'open', 1);
      for (const k of ['WebSocket', 'EventSource']) {
        window[k] = new Proxy(window[k], {
          construct(t, a, n) { note(a[0]); return Reflect.construct(t, a, n); } });
        window[k].prototype.constructor = window[k];
      }
      new PerformanceObserver(l => l.getEntries().forEach(e => note(e.name)))
        .observe({ type: 'resource', buffered: true });
    })()
    """

  private let report: @MainActor (UInt16) -> Void

  init(report: @escaping @MainActor (UInt16) -> Void) {
    self.report = report
  }

  func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage) {
    // The page can post anything.
    guard let port = (message.body as? Double).flatMap(UInt16.init(exactly:)) else { return }
    report(port)
  }
}

@MainActor
final class FocusManagedWKWebView: WKWebView {
  var allowsImplicitFocus = false {
    didSet {
      if !allowsImplicitFocus {
        captureProtectedResponder()
      }
    }
  }
  private var isAuthorizedFocus = false
  private weak var protectedResponder: NSView?

  override func becomeFirstResponder() -> Bool {
    guard allowsImplicitFocus || isAuthorizedFocus else {
      guard let window, let protectedResponder, protectedResponder.window === window else {
        return false
      }
      return window.makeFirstResponder(protectedResponder)
    }
    return super.becomeFirstResponder()
  }

  func prepareForImplicitFocusAttempt() {
    guard !allowsImplicitFocus else {
      return
    }
    captureProtectedResponder()
  }

  func performAuthorizedFocus(in window: NSWindow, restoring responder: NSResponder? = nil) -> Bool
  {
    let target = responder ?? self
    guard let view = target as? NSView, view.window === window,
      view === self || view.isDescendant(of: self)
    else { return false }
    isAuthorizedFocus = true
    defer { isAuthorizedFocus = false }
    guard window.makeFirstResponder(target) else { return false }
    let restored =
      window.firstResponder === target
      || (target as? NSControl)?.currentEditor() === window.firstResponder
        && window.firstResponder != nil
    if restored { allowsImplicitFocus = true }
    return restored
  }

  private func captureProtectedResponder() {
    guard let window, let firstResponder = window.firstResponder as? NSView,
      firstResponder !== self, firstResponder.window === window
    else {
      return
    }
    protectedResponder = firstResponder
  }
}
