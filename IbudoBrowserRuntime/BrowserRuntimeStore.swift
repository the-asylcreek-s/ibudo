import Foundation
import IbudoCore

public struct BrowserRuntimeRequest: Equatable, Sendable {
  public var paneContentID: PaneContentID
  public var context: BrowserPaneContext

  public init(paneContentID: PaneContentID, context: BrowserPaneContext) {
    self.paneContentID = paneContentID
    self.context = context
  }
}
public enum BrowserRuntimeFailure: String, Equatable, Sendable {
  case profileUnavailable = "profile_unavailable"
}

public struct BrowserRuntimePrepareResult {
  public var handle: BrowserRuntimeHandle?
  public var failure: BrowserRuntimeFailure?

  public init(handle: BrowserRuntimeHandle?, failure: BrowserRuntimeFailure?) {
    self.handle = handle
    self.failure = failure
  }
}

@MainActor
public final class BrowserRuntimeStore {
  private let webViewFactory: any BrowserWebViewFactory
  private let profileDataStoreProvider: BrowserProfileDataStoreProvider
  private let externalNavigationPolicy: BrowserExternalNavigationPolicy
  private let contextDidUpdate: @MainActor (PaneContentID, BrowserPaneContext) -> Void
  private let diagnostics: BrowserRuntimeTraceRecorder?
  private let rewriteLoadURL: (@MainActor (URL, PaneContentID?) -> RelayedURL)?
  private let urlDidCommit: (@MainActor (PaneContentID, PaneContentID?, URL) -> Void)?
  private var handles: [PaneContentID: BrowserRuntimeHandle] = [:]
  private var restoredPaneContentIDs = Set<PaneContentID>()

  public init(
    webViewFactory: any BrowserWebViewFactory = WKBrowserWebViewFactory(),
    profileDataStoreProvider: BrowserProfileDataStoreProvider = BrowserProfileDataStoreProvider(),
    externalNavigationPolicy: BrowserExternalNavigationPolicy = .declining,
    diagnostics: BrowserRuntimeTraceRecorder? = nil,
    rewriteLoadURL: (@MainActor (URL, PaneContentID?) -> RelayedURL)? = nil,
    urlDidCommit: (@MainActor (PaneContentID, PaneContentID?, URL) -> Void)? = nil,
    contextDidUpdate: @escaping @MainActor (PaneContentID, BrowserPaneContext) -> Void = { _, _ in }
  ) {
    self.rewriteLoadURL = rewriteLoadURL
    self.urlDidCommit = urlDidCommit
    self.webViewFactory = webViewFactory
    self.profileDataStoreProvider = profileDataStoreProvider
    self.externalNavigationPolicy = externalNavigationPolicy
    self.diagnostics = diagnostics
    self.contextDidUpdate = contextDidUpdate
  }

  public func handle(for paneContentID: PaneContentID) -> BrowserRuntimeHandle? {
    handles[paneContentID]
  }

  public var activePaneContentIDs: Set<PaneContentID> {
    Set(handles.keys)
  }

  /// The SSH pane, or nil for the server's own Mac, behind each open loopback page.
  public var openLoopbackRoutes: Set<PaneContentID?> {
    Set(handles.values.filter(\.showsLoopbackPage).map(\.sshPaneID))
  }

  public func setTakenPorts(_ ports: Set<UInt16>, sshPaneID: PaneContentID?) {
    for handle in handles.values where handle.showsLoopbackPage && handle.sshPaneID == sshPaneID {
      handle.setTakenPorts(ports)
    }
  }

  public func recordRestoreDeferred(_ request: BrowserRuntimeRequest) {
    restoredPaneContentIDs.insert(request.paneContentID)
    record(.restoreDeferred, request: request)
  }

  public func prepareHandle(_ request: BrowserRuntimeRequest) -> BrowserRuntimePrepareResult {
    guard request.context.currentURL != nil else {
      releaseHandle(for: request.paneContentID)
      return BrowserRuntimePrepareResult(handle: nil, failure: nil)
    }

    if let existing = handles[request.paneContentID],
      existing.profileID == request.context.profileID
    {
      return BrowserRuntimePrepareResult(handle: existing, failure: nil)
    }

    if handles[request.paneContentID] != nil {
      releaseHandle(for: request.paneContentID)
    }

    guard
      case .available(let dataStore) = profileDataStoreProvider.dataStore(
        for: request.context.profileID),
      dataStore.profileID == request.context.profileID
    else {
      record(
        .profileUnavailable, request: request,
        failureCode: BrowserRuntimeFailure.profileUnavailable.rawValue)
      return BrowserRuntimePrepareResult(handle: nil, failure: .profileUnavailable)
    }

    var configuration = BrowserWebViewConfiguration(
      paneContentID: request.paneContentID,
      profileID: request.context.profileID,
      dataStore: dataStore,
      externalNavigationPolicy: externalNavigationPolicy
    )
    if let rewriteLoadURL {
      let sshPaneID = request.context.sshPaneID
      configuration.relayURL = { rewriteLoadURL($0, sshPaneID) }
    }
    let webView = webViewFactory.makeWebView(configuration: configuration)
    let handle = BrowserRuntimeHandle(
      paneContentID: request.paneContentID,
      context: request.context,
      webView: webView,
      contextDidUpdate: contextDidUpdate,
      diagnostics: diagnostics,
      rewriteLoadURL: rewriteLoadURL,
      urlDidCommit: urlDidCommit
    )
    handles[request.paneContentID] = handle
    if restoredPaneContentIDs.remove(request.paneContentID) != nil {
      record(.restoreLoaded, request: request)
    }
    record(.open, request: request)
    handle.loadCurrentURLIfPresent()
    return BrowserRuntimePrepareResult(handle: handle, failure: nil)
  }

  public func releaseHandle(for paneContentID: PaneContentID) {
    guard let handle = handles.removeValue(forKey: paneContentID) else {
      return
    }
    handle.release()
  }

  public func reconcile(livePaneContentIDs: Set<PaneContentID>) {
    for paneContentID in handles.keys where !livePaneContentIDs.contains(paneContentID) {
      releaseHandle(for: paneContentID)
    }
  }

  private func record(
    _ name: BrowserRuntimeDiagnosticEvent.Name,
    request: BrowserRuntimeRequest,
    failureCode: String? = nil
  ) {
    diagnostics?(
      BrowserRuntimeTraceEvent(
        BrowserRuntimeDiagnosticEvent(
          name: name,
          paneContentID: request.paneContentID,
          profileID: request.context.profileID,
          url: request.context.currentURL,
          classification: request.context.currentURL.map(
            BrowserRuntimeURLClassifier.classification(for:)),
          failureCode: failureCode
        )
      )
    )
  }
}
