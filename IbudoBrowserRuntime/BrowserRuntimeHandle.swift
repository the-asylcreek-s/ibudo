import AppKit
import Foundation
import IbudoCore
import WebKit

public typealias BrowserRuntimeMetadataHandler = @MainActor (BrowserRuntimeMetadata) -> Void
public typealias BrowserRuntimeLifecycleHandler = @MainActor (BrowserRuntimeLifecycleEvent) -> Void

public enum BrowserRuntimeLifecyclePhase: Equatable, Sendable {
  case loadStarted
  case loadFinished
  case loadFailed(BrowserPaneError)
}

public struct BrowserRuntimeLifecycleEvent: Equatable, Sendable {
  public var paneContentID: PaneContentID
  public var profileID: BrowserProfileID
  public var navigationGeneration: Int
  public var url: URL?
  public var phase: BrowserRuntimeLifecyclePhase

  public init(
    paneContentID: PaneContentID,
    profileID: BrowserProfileID,
    navigationGeneration: Int,
    url: URL?,
    phase: BrowserRuntimeLifecyclePhase
  ) {
    self.paneContentID = paneContentID
    self.profileID = profileID
    self.navigationGeneration = navigationGeneration
    self.url = url
    self.phase = phase
  }
}

public struct BrowserRuntimeMetadata: Equatable, Sendable {
  public var paneContentID: PaneContentID
  public var profileID: BrowserProfileID
  public var navigationGeneration: Int
  public var url: URL?
  public var title: String?
  public var isLoading: Bool
  public var estimatedProgress: Double
  public var canGoBack: Bool
  public var canGoForward: Bool
  public var committed: Bool
  public var updatesURL: Bool
  public var updatesTitle: Bool
  public var updatesError: Bool
  public var error: BrowserPaneError?

  public init(
    paneContentID: PaneContentID,
    profileID: BrowserProfileID,
    navigationGeneration: Int,
    url: URL?,
    title: String?,
    isLoading: Bool,
    estimatedProgress: Double,
    canGoBack: Bool,
    canGoForward: Bool,
    committed: Bool,
    updatesURL: Bool = true,
    updatesTitle: Bool = true,
    updatesError: Bool = false,
    error: BrowserPaneError? = nil
  ) {
    self.paneContentID = paneContentID
    self.profileID = profileID
    self.navigationGeneration = navigationGeneration
    self.url = url
    self.title = title
    self.isLoading = isLoading
    self.estimatedProgress = estimatedProgress
    self.canGoBack = canGoBack
    self.canGoForward = canGoForward
    self.committed = committed
    self.updatesURL = updatesURL
    self.updatesTitle = updatesTitle
    self.updatesError = updatesError
    self.error = error
  }
}

public struct BrowserWebViewConfiguration: Sendable {
  public var paneContentID: PaneContentID
  public var profileID: BrowserProfileID
  let dataStore: BrowserProfileDataStore
  let externalNavigationPolicy: BrowserExternalNavigationPolicy

  public var dataStoreProfileID: BrowserProfileID { dataStore.profileID }

  public init(
    paneContentID: PaneContentID,
    profileID: BrowserProfileID,
    dataStore: BrowserProfileDataStore,
    externalNavigationPolicy: BrowserExternalNavigationPolicy
  ) {
    self.paneContentID = paneContentID
    self.profileID = profileID
    self.dataStore = dataStore
    self.externalNavigationPolicy = externalNavigationPolicy
  }
}

public enum BrowserWebViewFocusOutcome: String, Equatable, Sendable {
  case focused
  case webViewNotInWindow = "web_view_not_in_window"
  case focusRejected = "focus_rejected"
}

public struct BrowserWebViewNavigationState: Equatable, Sendable {
  public var currentURL: URL?
  public var canGoBack: Bool
  public var canGoForward: Bool
  public var isLoading: Bool

  public init(
    currentURL: URL? = nil,
    canGoBack: Bool = false,
    canGoForward: Bool = false,
    isLoading: Bool = false
  ) {
    self.currentURL = currentURL
    self.canGoBack = canGoBack
    self.canGoForward = canGoForward
    self.isLoading = isLoading
  }
}

@MainActor
public protocol BrowserWebView: AnyObject {
  var hostView: NSView { get }
  var metadataHandler: BrowserRuntimeMetadataHandler? { get set }
  var lifecycleHandler: BrowserRuntimeLifecycleHandler? { get set }
  var navigationGeneration: Int { get set }
  var liveNavigationState: BrowserWebViewNavigationState { get }
  func load(_ url: URL)
  func focus() -> BrowserWebViewFocusOutcome
  func restoreFocus(to responder: NSResponder) -> BrowserWebViewFocusOutcome
  func goBack()
  func goForward()
  func reload()
  func setAllowsImplicitFocus(_ allowed: Bool)
  func stopLoading()
  func detachRuntimeObservers()
}

extension BrowserWebView {
  public func restoreFocus(to responder: NSResponder) -> BrowserWebViewFocusOutcome {
    guard responder === hostView else { return .focusRejected }
    return focus()
  }

  public func setAllowsImplicitFocus(_: Bool) {}
}

@MainActor
public protocol BrowserWebViewFactory {
  func makeWebView(configuration: BrowserWebViewConfiguration) -> any BrowserWebView
}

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
    webView = FocusManagedWKWebView(frame: .zero, configuration: webConfiguration)
    super.init()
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

    provisionalNavigations.recordAllowedURL(url, for: navigation, isInitial: isInitialBrowserNavigation || isInitialHistory)
    // Resolve WebKit's pending action in place so WebKit retains the original request.
    decisionHandler(.allow)
  }

  private func consumeInitialBrowserAction(
    url: URL, type: WKNavigationType, navigation: WKNavigation?
  ) -> Bool {
    // On macOS 26, match the requested URL and action type once before provisional start.
    guard let initialBrowserAction, initialBrowserAction.url == url,
      initialBrowserAction.type == type,
      navigation == nil || navigation === activeNavigation
    else { return false }
    self.initialBrowserAction = nil
    return true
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

public struct BrowserRuntimeNavigationSnapshot: Equatable, Sendable {
  public let navigationGeneration: Int
  public let currentURL: URL?

  public init(navigationGeneration: Int, currentURL: URL?) {
    self.navigationGeneration = navigationGeneration
    self.currentURL = currentURL
  }
}

@MainActor
public final class BrowserRuntimeHandle {
  public let paneContentID: PaneContentID
  public let profileID: BrowserProfileID
  public private(set) var navigationGeneration: Int
  public let webView: any BrowserWebView
  private var context: BrowserPaneContext
  private let contextDidUpdate: @MainActor (PaneContentID, BrowserPaneContext) -> Void
  private let diagnostics: BrowserRuntimeTraceRecorder?
  private let rewriteLoadURL: (@MainActor (URL, PaneContentID?) -> URL)?
  private let urlDidCommit: (@MainActor (PaneContentID, PaneContentID?, URL) -> Void)?
  /// The page last reported through `urlDidCommit`; the page the handle loads counts as reported.
  private var lastReportedURL: URL?

  /// For a handle made to load a page the server has not heard of: its first commit is reported.
  public func forgetReportedURL() { lastReportedURL = nil }

  init(
    paneContentID: PaneContentID,
    context: BrowserPaneContext,
    navigationGeneration: Int = 0,
    webView: any BrowserWebView,
    contextDidUpdate: @escaping @MainActor (PaneContentID, BrowserPaneContext) -> Void,
    diagnostics: BrowserRuntimeTraceRecorder?,
    rewriteLoadURL: (@MainActor (URL, PaneContentID?) -> URL)? = nil,
    urlDidCommit: (@MainActor (PaneContentID, PaneContentID?, URL) -> Void)? = nil
  ) {
    self.rewriteLoadURL = rewriteLoadURL
    self.urlDidCommit = urlDidCommit
    lastReportedURL = context.currentURL
    self.paneContentID = paneContentID
    profileID = context.profileID
    self.context = context
    self.navigationGeneration = navigationGeneration
    self.webView = webView
    self.contextDidUpdate = contextDidUpdate
    self.diagnostics = diagnostics
    self.webView.metadataHandler = { [weak self] metadata in
      self?.receiveMetadata(metadata)
    }
    self.webView.lifecycleHandler = { [weak self] event in
      self?.receiveLifecycle(event)
    }
  }

  public func loadCurrentURLIfPresent() {
    guard let url = context.currentURL else {
      return
    }
    navigate(to: url)
  }

  public var canGoBack: Bool {
    webView.liveNavigationState.canGoBack
  }

  public var canGoForward: Bool {
    webView.liveNavigationState.canGoForward
  }

  public var canReload: Bool {
    reloadTarget != nil
  }

  private enum ReloadTarget {
    case livePage
    case attemptedURL(URL)
  }

  private var reloadTarget: ReloadTarget? {
    if let liveURL = webView.liveNavigationState.currentURL, Self.isEmbeddedLoad(liveURL) {
      return .livePage
    }
    // A failed first load leaves WebKit without a page; retry the address the user entered.
    if let attemptedURL = context.currentURL, Self.isEmbeddedLoad(attemptedURL) {
      return .attemptedURL(attemptedURL)
    }
    return nil
  }

  private static func isEmbeddedLoad(_ url: URL) -> Bool {
    guard
      case .embeddedLoad = BrowserURLPolicy.resolve(
        url.absoluteString,
        isEmptyNewPane: url.absoluteString == "about:blank"
      )
    else {
      return false
    }
    return true
  }

  public var navigationSnapshot: BrowserRuntimeNavigationSnapshot {
    BrowserRuntimeNavigationSnapshot(
      navigationGeneration: navigationGeneration,
      currentURL: context.currentURL)
  }

  @discardableResult
  public func goBack() -> Bool {
    guard webView.liveNavigationState.canGoBack else {
      return false
    }
    navigationGeneration += 1
    webView.navigationGeneration = navigationGeneration
    webView.goBack()
    return true
  }

  @discardableResult
  public func goForward() -> Bool {
    guard webView.liveNavigationState.canGoForward else {
      return false
    }
    navigationGeneration += 1
    webView.navigationGeneration = navigationGeneration
    webView.goForward()
    return true
  }

  @discardableResult
  public func reload() -> Bool {
    switch reloadTarget {
    case nil:
      return false
    case .livePage:
      navigationGeneration += 1
      webView.navigationGeneration = navigationGeneration
      webView.reload()
    case .attemptedURL(let url):
      navigate(to: url)
    }
    return true
  }

  public func navigate(to url: URL) {
    let resolvedURL = BrowserURLPolicy.resolve(
      url.absoluteString,
      isEmptyNewPane: url.absoluteString == "about:blank"
    )

    guard case .embeddedLoad(let loadURL, let classification) = resolvedURL else {
      if case .emptyNewPane = resolvedURL {
        navigationGeneration += 1
        webView.navigationGeneration = navigationGeneration
        context = BrowserPaneContext(
          currentURL: url, profileID: profileID, sshPaneID: context.sshPaneID)
        contextDidUpdate(paneContentID, context)
        record(.navigate, url: url, classification: .emptyNewPane)
        return
      }
      record(
        .urlDenied, url: url, classification: BrowserRuntimeURLClassifier.classification(for: url))
      return
    }

    navigationGeneration += 1
    webView.navigationGeneration = navigationGeneration
    context.currentURL = loadURL
    context.lastError = nil
    record(.navigate, url: loadURL, classification: classification)
    let targetURL = rewriteLoadURL?(loadURL, context.sshPaneID) ?? loadURL
    if lastReportedURL == loadURL || lastReportedURL == url {
      lastReportedURL = targetURL
    }
    webView.load(targetURL)
  }

  public func synchronizeTransientError(_ error: BrowserPaneError) {
    context.lastError = error
  }

  public func receiveMetadata(_ metadata: BrowserRuntimeMetadata) {
    guard metadata.paneContentID == paneContentID,
      metadata.profileID == profileID,
      metadata.navigationGeneration == navigationGeneration
    else {
      return
    }

    // WebKit reports no URL after a first load fails; keep the attempted address visible.
    let currentURL = metadata.updatesURL ? (metadata.url ?? context.currentURL) : context.currentURL
    let title = metadata.updatesTitle ? metadata.title : context.title
    let lastCommittedURL = metadata.committed ? currentURL : context.lastCommittedURL
    let lastError = metadata.updatesError ? metadata.error : context.lastError
    context = BrowserPaneContext(
      currentURL: currentURL,
      profileID: profileID,
      sshPaneID: context.sshPaneID,
      title: title,
      lastCommittedURL: lastCommittedURL,
      isLoading: metadata.isLoading,
      estimatedProgress: metadata.estimatedProgress,
      canGoBack: metadata.canGoBack,
      canGoForward: metadata.canGoForward,
      lastError: lastError
    )
    if metadata.committed {
      record(
        .loadCommitted,
        url: currentURL,
        classification: currentURL.map(BrowserRuntimeURLClassifier.classification(for:))
      )
      if let currentURL, currentURL != lastReportedURL {
        lastReportedURL = currentURL
        urlDidCommit?(paneContentID, context.sshPaneID, currentURL)
      }
    }
    contextDidUpdate(paneContentID, context)
    record(
      .metadataUpdated,
      url: currentURL,
      classification: currentURL.map(BrowserRuntimeURLClassifier.classification(for:))
    )
  }

  public func receiveLifecycle(_ event: BrowserRuntimeLifecycleEvent) {
    guard event.paneContentID == paneContentID,
      event.profileID == profileID,
      event.navigationGeneration == navigationGeneration
    else {
      return
    }

    switch event.phase {
    case .loadStarted:
      record(
        .loadStarted,
        url: event.url ?? context.currentURL,
        classification: (event.url ?? context.currentURL).map(
          BrowserRuntimeURLClassifier.classification(for:))
      )
    case .loadFinished:
      record(
        .loadFinished,
        url: event.url ?? context.currentURL,
        classification: (event.url ?? context.currentURL).map(
          BrowserRuntimeURLClassifier.classification(for:))
      )
    case .loadFailed(let error):
      context.lastError = error
      record(
        .loadFailed,
        url: event.url ?? context.currentURL,
        classification: (event.url ?? context.currentURL).map(
          BrowserRuntimeURLClassifier.classification(for:))
      )
    }
  }

  public func release() {
    webView.stopLoading()
    webView.detachRuntimeObservers()
    record(
      .runtimeReleased,
      url: context.currentURL,
      classification: context.currentURL.map(BrowserRuntimeURLClassifier.classification(for:))
    )
  }

  private func record(
    _ name: BrowserRuntimeDiagnosticEvent.Name,
    url: URL?,
    classification: BrowserURLClassification?
  ) {
    diagnostics?(
      BrowserRuntimeTraceEvent(
        BrowserRuntimeDiagnosticEvent(
          name: name,
          paneContentID: paneContentID,
          profileID: profileID,
          url: url,
          classification: classification
        )
      )
    )
  }

}
