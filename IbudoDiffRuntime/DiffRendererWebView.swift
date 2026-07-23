import AppKit
import CoreFoundation
import Foundation
import IbudoCore
import WebKit

public enum DiffRendererNavigationDecision: Equatable, Sendable {
  case allow
  case deny
  case externalReported
}

public struct DiffRendererExternalLink: Equatable, Sendable {
  public let url: URL
  public let opensNewWindow: Bool

  public init(url: URL, opensNewWindow: Bool) {
    self.url = url
    self.opensNewWindow = opensNewWindow
  }
}

@MainActor
public struct DiffRendererNavigationPolicy {
  public let entryURL: URL
  private let externalLinkHandler: @MainActor (DiffRendererExternalLink) -> Void

  public init(
    entryURL: URL,
    externalLinkHandler: @escaping @MainActor (DiffRendererExternalLink) -> Void = { _ in }
  ) {
    self.entryURL = entryURL
    self.externalLinkHandler = externalLinkHandler
  }

  public func decide(
    url: URL?,
    isMainFrame: Bool,
    opensNewWindow: Bool
  ) -> DiffRendererNavigationDecision {
    guard let url else { return .deny }
    let scheme = url.scheme?.lowercased()
    let approvedExternalSchemes: Set<String> = ["http", "https"]
    guard isMainFrame else { return .deny }
    if opensNewWindow {
      if let scheme, approvedExternalSchemes.contains(scheme) {
        externalLinkHandler(DiffRendererExternalLink(url: url, opensNewWindow: true))
        return .externalReported
      }
      return .deny
    }
    guard url != entryURL else { return .allow }
    if let scheme, approvedExternalSchemes.contains(scheme) {
      externalLinkHandler(DiffRendererExternalLink(url: url, opensNewWindow: false))
      return .externalReported
    }
    return .deny
  }
}

public struct DiffRendererMessagePolicy: Equatable, Sendable {
  public let installedHandlerName: String

  public init(installedHandlerName: String) {
    self.installedHandlerName = installedHandlerName
  }

  public func accepts(handlerName: String, isMainFrame: Bool) -> Bool {
    isMainFrame && handlerName == installedHandlerName
  }
}

public struct DiffRendererShellReadyMessage: Equatable, Sendable {
  public let protocolVersion: Int
  public let buildIdentity: String

  public init(protocolVersion: Int, buildIdentity: String) {
    self.protocolVersion = protocolVersion
    self.buildIdentity = buildIdentity
  }
}

public enum DiffRendererShellReadyFailure: Error, Equatable, Sendable {
  case malformed
  case unknownMessage
  case incompatibleProtocol
  case incompatibleBuild

  var diagnosticCode: String {
    switch self {
    case .malformed: "shell_ready_malformed"
    case .unknownMessage: "shell_ready_unknown_message"
    case .incompatibleProtocol: "shell_ready_incompatible_protocol"
    case .incompatibleBuild: "shell_ready_incompatible_build"
    }
  }
}

public struct DiffRendererShellReadyPolicy: Sendable {
  public let protocolVersion: Int
  public let buildIdentity: String

  public init(protocolVersion: Int, buildIdentity: String) {
    self.protocolVersion = protocolVersion
    self.buildIdentity = buildIdentity
  }

  public func validate(
    _ body: Any
  ) -> Result<DiffRendererShellReadyMessage, DiffRendererShellReadyFailure> {
    guard let payload = body as? [String: Any] else { return .failure(.malformed) }
    guard Set(payload.keys) == ["kind", "protocolVersion", "buildIdentity", "shell"] else {
      return .failure(.malformed)
    }
    guard let kind = payload["kind"] as? String, kind == "shellReady" else {
      return .failure(.unknownMessage)
    }
    guard let shell = payload["shell"] as? String, shell == "ready",
      let receivedProtocol = integralProtocolVersion(payload["protocolVersion"]),
      let receivedBuild = payload["buildIdentity"] as? String
    else { return .failure(.malformed) }
    guard receivedProtocol == protocolVersion else { return .failure(.incompatibleProtocol) }
    guard receivedBuild == buildIdentity else { return .failure(.incompatibleBuild) }
    return .success(
      DiffRendererShellReadyMessage(
        protocolVersion: receivedProtocol,
        buildIdentity: receivedBuild
      )
    )
  }

  private func integralProtocolVersion(_ value: Any?) -> Int? {
    guard let number = value as? NSNumber,
      CFGetTypeID(number) != CFBooleanGetTypeID()
    else { return nil }
    let numericValue = number.doubleValue
    guard numericValue.isFinite, numericValue.rounded(.towardZero) == numericValue else {
      return nil
    }
    return Int(exactly: numericValue)
  }
}

public struct DiffRendererWebViewSecurityPolicy: Equatable, Sendable {
  public let isDebugBuild: Bool

  public init(isDebugBuild: Bool) {
    self.isDebugBuild = isDebugBuild
  }

  public var usesPersistentWebsiteData: Bool { false }
  public var javaScriptCanOpenWindows: Bool { false }
  public var isInspectable: Bool { isDebugBuild }
  public var allowedSubresourceOrigin: String { "ibudo-diff://bundle/" }

  var contentRuleJSON: String {
    """
    [
      {"trigger":{"url-filter":".*","resource-type":["document","image","style-sheet","script","font","media","svg-document","raw","popup"]},"action":{"type":"block"}},
      {"trigger":{"url-filter":"^ibudo-diff://bundle/","if-top-url":["^ibudo-diff://bundle/"]},"action":{"type":"ignore-previous-rules"}}
    ]
    """
  }
}

public enum DiffRendererWebViewFailureCode: String, Error, Equatable, Sendable {
  case contentPolicyUnavailable = "content_policy_unavailable"
  case resourceUnavailable = "resource_unavailable"
  case loadFailed = "load_failed"
  case shellReadinessTimeout = "shell_readiness_timeout"
  case shellReadyMalformed = "shell_ready_malformed"
  case shellReadyIncompatible = "shell_ready_incompatible"
}

public enum DiffRendererWebViewState: Equatable, Sendable {
  case idle
  case loading
  case loaded
  case ready
  case degraded(DiffRendererWebViewFailureCode)

  public var retryAvailable: Bool {
    if case .degraded = self { return true }
    return false
  }

  public var failureCode: DiffRendererWebViewFailureCode? {
    guard case .degraded(let value) = self else { return nil }
    return value
  }
}

public struct DiffRendererWebViewTeardownState: Equatable, Sendable {
  public let isDetached: Bool
  public let navigationDelegateDetached: Bool
  public let uiDelegateDetached: Bool
  public let messageHandlerDetached: Bool
}

public struct DiffRendererWebLifecycleSnapshot: Decodable, Equatable, Sendable {
  private enum CodingKeys: String, CodingKey {
    case workerPoolReleaseCount
    case treeCleanupCount
    case treeMountCount
    case pierreMountCount
    case treeFocusCount
    case pierreFocusCount
    case emittedEventCount
  }

  public let workerPoolReleaseCount: Int
  public let treeCleanupCount: Int
  public let treeMountCount: Int
  public let pierreMountCount: Int
  public let treeFocusCount: Int
  public let pierreFocusCount: Int
  public let emittedEventCount: Int

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    workerPoolReleaseCount = min(
      64,
      max(0, try values.decode(Int.self, forKey: .workerPoolReleaseCount))
    )
    treeCleanupCount = Self.boundedCount(values, key: .treeCleanupCount)
    treeMountCount = Self.boundedCount(values, key: .treeMountCount)
    pierreMountCount = Self.boundedCount(values, key: .pierreMountCount)
    treeFocusCount = Self.boundedCount(values, key: .treeFocusCount)
    pierreFocusCount = Self.boundedCount(values, key: .pierreFocusCount)
    emittedEventCount = min(
      1_000_000,
      max(0, try values.decode(Int.self, forKey: .emittedEventCount))
    )
  }

  private static func boundedCount(
    _ values: KeyedDecodingContainer<CodingKeys>,
    key: CodingKeys
  ) -> Int {
    min(64, max(0, (try? values.decode(Int.self, forKey: key)) ?? 0))
  }
}

@MainActor
public protocol DiffRendererWebViewFactory {
  func makeWebView(frame: CGRect, configuration: WKWebViewConfiguration) -> WKWebView
}

@MainActor
public struct WKDiffRendererWebViewFactory: DiffRendererWebViewFactory {
  public init() {}

  public func makeWebView(frame: CGRect, configuration: WKWebViewConfiguration) -> WKWebView {
    WKWebView(frame: frame, configuration: configuration)
  }
}

@MainActor
public final class DiffRendererWebView: NSObject {
  public static let bridgeHandlerName = "ibudoDiffRenderer"
  public typealias StateHandler = @MainActor (DiffRendererWebViewState) -> Void
  public typealias ShellReadyHandler = @MainActor (DiffRendererShellReadyMessage) -> Void
  public typealias RendererEventHandler = @MainActor (Any, Bool) -> Void

  public private(set) var state: DiffRendererWebViewState = .idle {
    didSet {
      stateHandler?(state)
      resolveConfigurationWaiters()
    }
  }
  public var stateHandler: StateHandler?
  public var shellReadyHandler: ShellReadyHandler?
  public var rendererEventHandler: RendererEventHandler?
  public var contentProcessTerminationHandler: (@MainActor () -> Void)?
  public var hostView: NSView { webView }
  public var configuration: WKWebViewConfiguration { webView.configuration }
  public var teardownState: DiffRendererWebViewTeardownState {
    DiffRendererWebViewTeardownState(
      isDetached: isDetached,
      navigationDelegateDetached: webView.navigationDelegate == nil,
      uiDelegateDetached: webView.uiDelegate == nil,
      messageHandlerDetached: !isMessageHandlerInstalled
    )
  }

  private let source: DiffRendererSchemeAssetSource
  private let resolver: DiffRendererSchemeRequestResolver
  private let securityPolicy: DiffRendererWebViewSecurityPolicy
  private let navigationPolicy: DiffRendererNavigationPolicy
  private let diagnostics: DiffRendererDiagnostics
  private let paneID: String
  private let failureProxy: DiffRendererSchemeFailureProxy
  private let schemeHandler: DiffRendererSchemeHandler
  private let messagePolicy = DiffRendererMessagePolicy(installedHandlerName: bridgeHandlerName)
  private let shellReadyPolicy: DiffRendererShellReadyPolicy
  private let webView: WKWebView
  private var navigationProxy: DiffRendererNavigationDelegateProxy?
  private var uiProxy: DiffRendererUIDelegateProxy?
  private var messageProxy: DiffRendererMessageHandlerProxy?
  private var isDetached = false
  private var isMessageHandlerInstalled = true
  private var hasInstalledContentPolicy = false
  private var navigationLoaded = false
  private var shellReadyReceived = false
  private var runtimeConfiguration: DiffRendererRuntimeConfiguration?
  private var configurationTask: Task<Void, Never>?
  private var configurationWaiters: [
    (id: UUID, continuation: CheckedContinuation<Void, any Error>)
  ] = []
  private let readinessTimeout: Duration
  private var readinessTask: Task<Void, Never>?
  private var loadAttempt = 0
  private var loadStartedAt = ContinuousClock.now

  public init(
    paneID: String,
    rendererIdentity _: DiffRendererIdentity? = nil,
    source: DiffRendererSchemeAssetSource,
    factory: any DiffRendererWebViewFactory = WKDiffRendererWebViewFactory(),
    securityPolicy: DiffRendererWebViewSecurityPolicy = .currentBuild,
    externalLinkHandler: @escaping @MainActor (DiffRendererExternalLink) -> Void = { _ in },
    diagnostics: DiffRendererDiagnostics = DiffRendererDiagnostics(),
    resourceHandler: (@MainActor @Sendable (String) -> Void)? = nil,
    readinessTimeout: Duration = .seconds(10)
  ) {
    self.paneID = paneID
    self.source = source
    self.securityPolicy = securityPolicy
    self.diagnostics = diagnostics
    self.readinessTimeout = readinessTimeout
    resolver = DiffRendererSchemeRequestResolver(source: source)
    shellReadyPolicy = DiffRendererShellReadyPolicy(
      protocolVersion: source.protocolVersion,
      buildIdentity: source.buildIdentity
    )
    navigationPolicy = DiffRendererNavigationPolicy(
      entryURL: resolver.entryURL,
      externalLinkHandler: externalLinkHandler
    )
    let failureProxy = DiffRendererSchemeFailureProxy()
    self.failureProxy = failureProxy
    schemeHandler = DiffRendererSchemeHandler(
      resolver: resolver,
      failureHandler: { [weak failureProxy] _ in failureProxy?.didFail() },
      resourceHandler: resourceHandler
    )
    let webConfiguration = WKWebViewConfiguration()
    webConfiguration.websiteDataStore = .nonPersistent()
    webConfiguration.preferences.javaScriptCanOpenWindowsAutomatically = false
    webConfiguration.setURLSchemeHandler(
      schemeHandler, forURLScheme: DiffRendererSchemeRequestResolver.scheme)
    webView = factory.makeWebView(frame: .zero, configuration: webConfiguration)
    super.init()
    failureProxy.owner = self
    let navigationProxy = DiffRendererNavigationDelegateProxy(owner: self)
    let uiProxy = DiffRendererUIDelegateProxy(owner: self)
    let messageProxy = DiffRendererMessageHandlerProxy(owner: self)
    self.navigationProxy = navigationProxy
    self.uiProxy = uiProxy
    self.messageProxy = messageProxy
    webView.navigationDelegate = navigationProxy
    webView.uiDelegate = uiProxy
    webView.configuration.userContentController.add(messageProxy, name: Self.bridgeHandlerName)
    webView.isInspectable = securityPolicy.isInspectable
  }

  public func load() {
    guard !isDetached else { return }
    loadAttempt += 1
    let attempt = loadAttempt
    readinessTask?.cancel()
    readinessTask = nil
    state = .loading
    navigationLoaded = false
    shellReadyReceived = false
    loadStartedAt = .now
    if hasInstalledContentPolicy {
      webView.load(URLRequest(url: resolver.entryURL))
      return
    }
    guard let store = WKContentRuleListStore.default() else {
      degrade(.contentPolicyUnavailable)
      return
    }
    store.compileContentRuleList(
      forIdentifier: "ibudo.diff.renderer.subresource-allowlist.v2",
      encodedContentRuleList: securityPolicy.contentRuleJSON
    ) { [weak self] ruleList, error in
      Task { @MainActor in
        guard let self, !self.isDetached, self.loadAttempt == attempt else { return }
        guard error == nil, let ruleList else {
          self.degrade(.contentPolicyUnavailable)
          return
        }
        self.webView.configuration.userContentController.add(ruleList)
        self.hasInstalledContentPolicy = true
        self.webView.load(URLRequest(url: self.resolver.entryURL))
      }
    }
  }

  public func retry() {
    guard state.retryAvailable else { return }
    webView.stopLoading()
    load()
  }

  public func setVisible(_ isVisible: Bool) {
    webView.isHidden = !isVisible
    webView.setAccessibilityElement(isVisible)
  }

  public func focus() -> DiffRendererFocusOutcome {
    guard let window = webView.window else { return .notAttached }
    if isFocused(in: window) { return .focused }
    guard window.makeFirstResponder(webView), isFocused(in: window) else { return .rejected }
    return .focused
  }

  private func isFocused(in window: NSWindow) -> Bool {
    guard let responder = window.firstResponder else { return false }
    if responder === webView { return true }
    guard let responderView = responder as? NSView else { return false }
    return responderView === webView || responderView.isDescendant(of: webView)
  }

  public func evaluateJavaScript(_ script: String) async throws -> sending Any? {
    try await webView.evaluateJavaScript(script)
  }

  public func callAsyncJavaScript(_ body: String) async throws -> sending Any? {
    try await webView.callAsyncJavaScript(
      body,
      arguments: [:],
      in: nil,
      contentWorld: .page
    )
  }

  public func webLifecycleSnapshot() async throws -> DiffRendererWebLifecycleSnapshot {
    let value = try await webView.callAsyncJavaScript(
      "await Promise.resolve(); await Promise.resolve(); return window.ibudoDiffRenderer?.lifecycleSnapshot();",
      arguments: [:],
      in: nil,
      contentWorld: .page
    )
    let data = try JSONSerialization.data(withJSONObject: value as Any)
    return try JSONDecoder().decode(DiffRendererWebLifecycleSnapshot.self, from: data)
  }

  public func requestWebLifecycleSnapshot(
    completion: @escaping @MainActor @Sendable (DiffRendererWebLifecycleSnapshot?) -> Void
  ) {
    guard !isDetached else {
      completion(nil)
      return
    }
    webView.callAsyncJavaScript(
      "await Promise.resolve(); await Promise.resolve(); return window.ibudoDiffRenderer?.lifecycleSnapshot();",
      arguments: [:],
      in: nil,
      in: .page
    ) { result in
      let snapshot = try? result.flatMap { value in
        Result {
          let data = try JSONSerialization.data(withJSONObject: value as Any)
          return try JSONDecoder().decode(DiffRendererWebLifecycleSnapshot.self, from: data)
        }
      }.get()
      completion(snapshot)
    }
  }

  public func dispatch(_ envelope: DiffRendererRequestEnvelope) async throws -> sending Any? {
    guard !isDetached else { throw DiffRendererBridgeError.superseded }
    return try await webView.callAsyncJavaScript(
      "return await window.ibudoDiffRenderer?.dispatch(request);",
      arguments: ["request": try structuredArgument(for: envelope)],
      in: nil,
      contentWorld: .page
    )
  }

  fileprivate func dispatch(
    _ envelope: DiffRendererRequestEnvelope,
    completion: @escaping @MainActor @Sendable (Result<DiffRendererAcknowledgement, any Error>) -> Void
  ) {
    guard !isDetached else {
      completion(.failure(DiffRendererBridgeError.superseded))
      return
    }
    do {
      webView.callAsyncJavaScript(
        "return await window.ibudoDiffRenderer?.dispatch(request);",
        arguments: ["request": try structuredArgument(for: envelope)],
        in: nil,
        in: .page
      ) { result in
        completion(result.flatMap { value in
          Result {
            let data = try JSONSerialization.data(
              withJSONObject: value as Any, options: .fragmentsAllowed)
            return try JSONDecoder().decode(DiffRendererAcknowledgement.self, from: data)
          }
        })
      }
    } catch {
      completion(.failure(error))
    }
  }

  private func structuredArgument(for envelope: DiffRendererRequestEnvelope) throws -> Any {
    let data = try JSONEncoder().encode(envelope)
    return try JSONSerialization.jsonObject(with: data)
  }

  public func configure(_ configuration: DiffRendererRuntimeConfiguration) async throws {
    guard !isDetached else { throw DiffRendererBridgeError.superseded }
    runtimeConfiguration = configuration
    if state == .ready {
      do {
        try await sendConfiguration(configuration)
      } catch {
        degrade(.loadFailed)
        throw DiffRendererWebViewFailureCode.loadFailed
      }
      return
    }
    if navigationLoaded { beginConfiguration(configuration) }
    try await waitUntilConfigured()
  }

  public func detach() {
    guard !isDetached else { return }
    isDetached = true
    loadAttempt += 1
    readinessTask?.cancel()
    readinessTask = nil
    configurationTask?.cancel()
    configurationTask = nil
    failConfigurationWaiters(with: DiffRendererBridgeError.superseded)
    webView.stopLoading()
    webView.navigationDelegate = nil
    webView.uiDelegate = nil
    webView.configuration.userContentController.removeScriptMessageHandler(
      forName: Self.bridgeHandlerName
    )
    isMessageHandlerInstalled = false
    webView.configuration.userContentController.removeAllContentRuleLists()
    navigationProxy = nil
    uiProxy = nil
    messageProxy = nil
    stateHandler = nil
    shellReadyHandler = nil
    rendererEventHandler = nil
    contentProcessTerminationHandler = nil
  }

  fileprivate func decide(
    url: URL?,
    isMainFrame: Bool,
    opensNewWindow: Bool
  ) -> DiffRendererNavigationDecision {
    let decision = navigationPolicy.decide(
      url: url,
      isMainFrame: isMainFrame,
      opensNewWindow: opensNewWindow
    )
    if decision == .deny,
      let scheme = url?.scheme?.lowercased(),
      scheme != DiffRendererSchemeRequestResolver.scheme
    {
      record(phase: .policy, failureCode: "navigation_denied")
    }
    return decision
  }

  fileprivate func didFinishNavigation() {
    guard state == .loading else { return }
    navigationLoaded = true
    state = .loaded
    startReadinessDeadline(for: loadAttempt)
    publishReadyIfComplete()
    record(phase: .load)
    guard let runtimeConfiguration else { return }
    beginConfiguration(runtimeConfiguration)
  }

  fileprivate func didFailNavigation() {
    guard state != .degraded(.resourceUnavailable) else { return }
    degrade(.loadFailed)
  }

  fileprivate func contentProcessDidTerminate() {
    contentProcessTerminationHandler?()
  }

  fileprivate func receive(_ message: WKScriptMessage) {
    guard message.name == messagePolicy.installedHandlerName else { return }
    let isMainFrame = message.frameInfo.isMainFrame
    guard let body = message.body as? [String: Any], body["kind"] != nil else {
      rendererEventHandler?(message.body, isMainFrame)
      return
    }
    guard messagePolicy.accepts(handlerName: message.name, isMainFrame: isMainFrame) else { return }
    guard !shellReadyReceived, state == .loading || state == .loaded else { return }
    let validation = shellReadyPolicy.validate(message.body)
    guard case .success(let value) = validation else {
      if case .failure(let failure) = validation {
        record(phase: .bridge, failureCode: failure.diagnosticCode)
        switch failure {
        case .malformed, .unknownMessage:
          degrade(.shellReadyMalformed)
        case .incompatibleProtocol, .incompatibleBuild:
          degrade(.shellReadyIncompatible)
        }
      }
      return
    }
    shellReadyReceived = true
    shellReadyHandler?(value)
    publishReadyIfComplete()
  }

  fileprivate func degrade(_ failure: DiffRendererWebViewFailureCode) {
    guard !isDetached else { return }
    readinessTask?.cancel()
    readinessTask = nil
    configurationTask?.cancel()
    configurationTask = nil
    state = .degraded(failure)
    record(phase: .load, failureCode: failure.rawValue)
  }

  private func record(phase: DiffRendererDiagnosticPhase, failureCode: String? = nil) {
    let duration = loadStartedAt.duration(to: .now)
    let durationMilliseconds =
      duration.components.seconds * 1_000 + duration.components.attoseconds / 1_000_000_000_000_000
    diagnostics.record(
      DiffRendererDiagnosticEvent(
        trustedEventID: UUID().uuidString,
        trustedPaneID: paneID,
        phase: phase,
        durationMilliseconds: Int(durationMilliseconds),
        protocolVersion: source.protocolVersion,
        trustedBuildIdentity: source.buildIdentity,
        failureCode: failureCode
      )
    )
  }

  private func publishReadyIfComplete() {
    guard navigationLoaded, shellReadyReceived else { return }
    readinessTask?.cancel()
    readinessTask = nil
    state = .ready
  }

  private func waitUntilConfigured() async throws {
    if state == .ready { return }
    if let failure = state.failureCode { throw failure }
    guard configurationWaiters.count < 64 else {
      throw DiffRendererBridgeError.resourceLimitExceeded
    }
    let id = UUID()
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, any Error>) in
        if Task.isCancelled {
          continuation.resume(throwing: CancellationError())
        } else {
          configurationWaiters.append((id, continuation))
        }
      }
    } onCancel: {
      Task { @MainActor [weak self] in self?.cancelConfigurationWaiter(id) }
    }
  }

  private func cancelConfigurationWaiter(_ id: UUID) {
    guard let index = configurationWaiters.firstIndex(where: { $0.id == id }) else { return }
    configurationWaiters.remove(at: index).continuation.resume(throwing: CancellationError())
  }

  private func resolveConfigurationWaiters() {
    if state == .ready {
      let waiters = configurationWaiters
      configurationWaiters.removeAll()
      waiters.forEach { $0.continuation.resume() }
    } else if let failure = state.failureCode {
      failConfigurationWaiters(with: failure)
    }
  }

  private func failConfigurationWaiters(with error: any Error) {
    let waiters = configurationWaiters
    configurationWaiters.removeAll()
    waiters.forEach { $0.continuation.resume(throwing: error) }
  }

  private func startReadinessDeadline(for attempt: Int) {
    guard !shellReadyReceived else { return }
    readinessTask?.cancel()
    readinessTask = Task { [weak self, readinessTimeout] in
      do {
        try await Task.sleep(for: readinessTimeout)
      } catch {
        return
      }
      guard let self, !self.isDetached, self.loadAttempt == attempt, self.state == .loaded else {
        return
      }
      self.degrade(.shellReadinessTimeout)
    }
  }

  private func beginConfiguration(_ configuration: DiffRendererRuntimeConfiguration) {
    configurationTask?.cancel()
    configurationTask = Task { @MainActor [weak self] in
      do {
        try await self?.sendConfiguration(configuration)
      } catch is CancellationError {
      } catch {
        self?.degrade(.loadFailed)
      }
    }
  }

  private func sendConfiguration(
    _ runtimeConfiguration: DiffRendererRuntimeConfiguration
  ) async throws {
    let runtimeData = try JSONEncoder().encode(runtimeConfiguration)
    let runtime = try JSONSerialization.jsonObject(with: runtimeData)
    let configuration: [String: Any] = [
      "protocolVersion": source.protocolVersion,
      "buildIdentity": source.buildIdentity,
      "runtime": runtime,
    ]
    _ = try await webView.callAsyncJavaScript(
      """
      for (let attempt = 0; attempt < 200; attempt += 1) {
        if (window.ibudoDiffRenderer?.configure) {
          return window.ibudoDiffRenderer.configure(configuration);
        }
        await new Promise((resolve) => setTimeout(resolve, 10));
      }
      throw new Error('Diff renderer bridge unavailable');
      """,
      arguments: ["configuration": configuration],
      in: nil,
      contentWorld: .page
    )
  }
}

public final class DiffRendererWebViewTransport: DiffRendererTransport, @unchecked Sendable {
  private weak var webView: DiffRendererWebView?

  public init(webView: DiffRendererWebView) {
    self.webView = webView
  }

  public func beginSend(
    _ envelope: DiffRendererRequestEnvelope
  ) -> any DiffRendererTransportOperation {
    let operation = DiffRendererTransportOperationTicket()
    let attachment = Task { @MainActor [weak webView] in
      guard !operation.isComplete else { return }
      guard let webView else {
        operation.fail(DiffRendererBridgeError.superseded)
        return
      }
      webView.dispatch(envelope) { result in
        switch result {
        case .success(let acknowledgement): operation.succeed(acknowledgement)
        case .failure(let error): operation.fail(error)
        }
      }
    }
    operation.attachCancellation { attachment.cancel() }
    return operation
  }

  public func configure(_ configuration: DiffRendererRuntimeConfiguration) async throws {
    guard let webView = await MainActor.run(body: { webView }) else {
      throw DiffRendererBridgeError.superseded
    }
    try await webView.configure(configuration)
  }
}

@MainActor
private final class DiffRendererSchemeFailureProxy {
  weak var owner: DiffRendererWebView?

  func didFail() {
    owner?.degrade(.resourceUnavailable)
  }
}

extension DiffRendererWebViewSecurityPolicy {
  public static var currentBuild: Self {
    #if DEBUG
      Self(isDebugBuild: true)
    #else
      Self(isDebugBuild: false)
    #endif
  }
}

@MainActor
private final class DiffRendererNavigationDelegateProxy: NSObject, WKNavigationDelegate {
  weak var owner: DiffRendererWebView?

  init(owner: DiffRendererWebView) {
    self.owner = owner
  }

  func webView(
    _: WKWebView,
    decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
  ) {
    let decision =
      owner?.decide(
        url: navigationAction.request.url,
        isMainFrame: navigationAction.targetFrame?.isMainFrame ?? true,
        opensNewWindow: navigationAction.targetFrame == nil
      ) ?? .deny
    decisionHandler(decision == .allow ? .allow : .cancel)
  }

  func webView(_: WKWebView, didFinish _: WKNavigation!) {
    owner?.didFinishNavigation()
  }

  func webView(_: WKWebView, didFail _: WKNavigation!, withError _: Error) {
    owner?.didFailNavigation()
  }

  func webView(_: WKWebView, didFailProvisionalNavigation _: WKNavigation!, withError _: Error) {
    owner?.didFailNavigation()
  }

  func webViewWebContentProcessDidTerminate(_: WKWebView) {
    owner?.contentProcessDidTerminate()
  }
}

@MainActor
private final class DiffRendererUIDelegateProxy: NSObject, WKUIDelegate {
  weak var owner: DiffRendererWebView?

  init(owner: DiffRendererWebView) {
    self.owner = owner
  }

  func webView(
    _: WKWebView,
    createWebViewWith _: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction,
    windowFeatures _: WKWindowFeatures
  ) -> WKWebView? {
    _ = owner?.decide(
      url: navigationAction.request.url,
      isMainFrame: true,
      opensNewWindow: true
    )
    return nil
  }
}

@MainActor
private final class DiffRendererMessageHandlerProxy: NSObject, WKScriptMessageHandler {
  weak var owner: DiffRendererWebView?

  init(owner: DiffRendererWebView) {
    self.owner = owner
  }

  func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage) {
    owner?.receive(message)
  }
}
