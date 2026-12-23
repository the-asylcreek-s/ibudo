import AppKit
import Foundation
import IbudoCore

public typealias BrowserRuntimeMetadataHandler = @MainActor (BrowserRuntimeMetadata) -> Void
public typealias BrowserRuntimeLifecycleHandler = @MainActor (BrowserRuntimeLifecycleEvent) -> Void
/// A port on `localhost` that the page called.
public typealias BrowserPortCallHandler = @MainActor (UInt16) -> Void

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

extension BrowserPaneError {
  static let relayUnavailable = BrowserPaneError(
    code: "relay_unavailable", message: "This page's port could not be reached from this Mac.")
  static let sshPaneClosed = BrowserPaneError(
    code: "ssh_pane_closed",
    message: "Not connected: this page's SSH pane is closed. "
      + "For a port on another host, open a new browser pane.")
  static let tooManyRedirects = BrowserPaneError(
    code: "too_many_redirects", message: "This page redirected too many times.")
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
  /// What a main-frame navigation needs before it may load.
  var relayURL: @MainActor (URL) -> RelayedURL = { _ in .notNeeded }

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
  var portCallHandler: BrowserPortCallHandler? { get set }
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
  private let rewriteLoadURL: (@MainActor (URL, PaneContentID?) -> RelayedURL)?
  private let urlDidCommit: (@MainActor (PaneContentID, PaneContentID?, URL) -> Void)?
  /// The page last reported through `urlDidCommit`; the page the handle loads counts as reported.
  private var lastReportedURL: URL?
  /// Ports on `localhost` that the document on screen called.
  private var calledPorts: Set<UInt16> = []
  /// Ports of the page's host that this Mac cannot forward.
  private var takenPorts: Set<UInt16> = []

  /// For a handle made to load a page the server has not heard of: its first commit is reported.
  public func forgetReportedURL() { lastReportedURL = nil }

  init(
    paneContentID: PaneContentID,
    context: BrowserPaneContext,
    navigationGeneration: Int = 0,
    webView: any BrowserWebView,
    contextDidUpdate: @escaping @MainActor (PaneContentID, BrowserPaneContext) -> Void,
    diagnostics: BrowserRuntimeTraceRecorder?,
    rewriteLoadURL: (@MainActor (URL, PaneContentID?) -> RelayedURL)? = nil,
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
    self.webView.portCallHandler = { [weak self] port in
      self?.calledPorts.insert(port)
      self?.publishPortNotice()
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

  public var lastError: BrowserPaneError? {
    context.lastError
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
          currentURL: url, profileID: profileID, sshPaneID: context.sshPaneID,
          sshLaunchIdentity: context.sshLaunchIdentity)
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
    let targetURL: URL
    let relayed = rewriteLoadURL?(loadURL, context.sshPaneID) ?? .notNeeded
    switch relayed {
    case .notNeeded: targetURL = loadURL
    case .relayed(let localURL): targetURL = localURL
    case .failed, .sshPaneClosed:
      webView.stopLoading()
      context.lastError = relayed == .sshPaneClosed ? .sshPaneClosed : .relayUnavailable
      contextDidUpdate(paneContentID, context)
      return
    }
    if lastReportedURL == loadURL || lastReportedURL == url {
      lastReportedURL = targetURL
    }
    webView.load(targetURL)
  }

  var sshPaneID: PaneContentID? { context.sshPaneID }

  /// The committed page stays on screen while another loads, and when that turns into a download.
  var showsLoopbackPage: Bool {
    [context.currentURL, context.lastCommittedURL].contains {
      $0.map(BrowserURLPolicy.isLoopbackWebURL) == true
    }
  }

  func setTakenPorts(_ ports: Set<UInt16>) {
    takenPorts = ports
    publishPortNotice()
  }

  private func publishPortNotice() {
    let notice = portNotice
    guard context.portNotice != notice else { return }
    context.portNotice = notice
    contextDidUpdate(paneContentID, context)
  }

  private var portNotice: String? {
    let ports = calledPorts.intersection(takenPorts).sorted()
    guard showsLoopbackPage, !ports.isEmpty else { return nil }
    let list = ports.map(String.init).joined(separator: ", ")
    let (subject, object) =
      ports.count == 1 ? ("Port \(list) is", "it") : ("Ports \(list) are", "them")
    return
      "\(subject) in use on this Mac, so this page's calls to \(object) don't reach its own host."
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
      sshLaunchIdentity: context.sshLaunchIdentity,
      title: title,
      lastCommittedURL: lastCommittedURL,
      isLoading: metadata.isLoading,
      estimatedProgress: metadata.estimatedProgress,
      canGoBack: metadata.canGoBack,
      canGoForward: metadata.canGoForward,
      lastError: lastError
    )
    // A commit is a new document. It has made no calls yet.
    if metadata.committed { calledPorts = [] }
    context.portNotice = portNotice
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
