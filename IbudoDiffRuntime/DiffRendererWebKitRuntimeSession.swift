import AppKit
import Foundation
import IbudoCore
import IbudoWebAssets

@MainActor
public final class DiffRendererRuntimeTeardownProbe {
  public private(set) weak var webView: DiffRendererWebView?
  public private(set) weak var hostView: NSView?
  public private(set) var bridgeReleased = false
  public private(set) var eventTasksDrained = false
  public private(set) var webLifecycleSnapshot: DiffRendererWebLifecycleSnapshot?
  public private(set) var webViewTeardownState: DiffRendererWebViewTeardownState?
  public private(set) var rendererEventsAccepted = 0
  public private(set) var webViewObservationCount = 0

  public init() {}

  fileprivate func observe(webView: DiffRendererWebView) {
    webViewObservationCount += 1
    self.webView = webView
    hostView = webView.hostView
  }

  fileprivate func record(
    bridgeReleased: Bool,
    eventTasksDrained: Bool,
    webLifecycleSnapshot: DiffRendererWebLifecycleSnapshot?,
    webViewTeardownState: DiffRendererWebViewTeardownState
  ) {
    self.bridgeReleased = bridgeReleased
    self.eventTasksDrained = eventTasksDrained
    self.webLifecycleSnapshot = webLifecycleSnapshot
    self.webViewTeardownState = webViewTeardownState
  }

  fileprivate func recordRendererEvent() {
    rendererEventsAccepted += 1
  }
}

@MainActor
public final class DiffRendererWebKitRuntimeSession: DiffRendererRuntimeSession {
  public var contentProcessTerminationHandler: (@MainActor () -> Void)? {
    didSet { webView?.contentProcessTerminationHandler = contentProcessTerminationHandler }
  }
  public var hostView: NSView { webView?.hostView ?? detachedHostView }

  private let paneID: String
  private let source: DiffRendererSchemeAssetSource
  private let budgets: DiffRendererBridgeBudgets
  private let intentConsumer: any DiffRendererIntentConsuming
  private let diagnostics: DiffRendererDiagnostics
  private let webViewFactory: any DiffRendererWebViewFactory
  private let teardownProbe: DiffRendererRuntimeTeardownProbe?
  private let teardownSnapshotProvider:
    (@MainActor () async throws -> DiffRendererWebLifecycleSnapshot?)?
  private let eventTaskBarrier: (@MainActor () async -> Void)?
  private let resourceHandler: (@MainActor @Sendable (String) -> Void)?
  private let detachedHostView = NSView()
  private static let maximumEventTasks = 64
  private var webView: DiffRendererWebView?
  private var bridge: DiffRendererBridge?
  private var identity: DiffRendererIdentity?
  private var isVisible = true
  private var isReleased = false
  private var eventTasks: [UUID: DiffRendererTrackedEventTask] = [:]
  private var releaseTask: Task<Void, Never>?
  private var rendererFailureHandler: (@MainActor (DiffRendererIdentity) -> Void)?

  public init(
    paneID: String,
    source: DiffRendererSchemeAssetSource,
    budgets: DiffRendererBridgeBudgets = .default,
    intentConsumer: any DiffRendererIntentConsuming = DisabledDiffRendererIntentConsumer(),
    diagnostics: DiffRendererDiagnostics = DiffRendererDiagnostics(),
    webViewFactory: any DiffRendererWebViewFactory = WKDiffRendererWebViewFactory(),
    teardownProbe: DiffRendererRuntimeTeardownProbe? = nil,
    teardownSnapshotProvider:
      (@MainActor () async throws -> DiffRendererWebLifecycleSnapshot?)? = nil,
    eventTaskBarrier: (@MainActor () async -> Void)? = nil,
    resourceHandler: (@MainActor @Sendable (String) -> Void)? = nil
  ) {
    self.paneID = paneID
    self.source = source
    self.budgets = budgets
    self.intentConsumer = intentConsumer
    self.diagnostics = diagnostics
    self.webViewFactory = webViewFactory
    self.teardownProbe = teardownProbe
    self.teardownSnapshotProvider = teardownSnapshotProvider
    self.eventTaskBarrier = eventTaskBarrier
    self.resourceHandler = resourceHandler
  }

  public func render(_ document: DiffDocument, identity newIdentity: DiffRendererIdentity)
    async throws
  {
    let needsBootstrap = bridge == nil
    if needsBootstrap { prepareRenderer(identity: newIdentity) }
    guard let bridge else { throw DiffRendererBridgeError.superseded }
    if needsBootstrap { try await bridge.bootstrap() }
    if identity != newIdentity {
      try await bridge.supersede(with: newIdentity)
      identity = newIdentity
    }
    try await bridge.deliver(document)
  }

  public func restore(_ hints: DiffRestoreHints) async throws {
    try await bridge?.restore(hints)
  }

  public func updateChangesPane(_ document: DiffDocument) async throws {
    try await bridge?.updateChangesPane(document)
  }

  public func replaceFile(_ file: DiffFile, in document: DiffDocument) async throws {
    try await bridge?.replaceFile(file, in: document)
  }

  public func activateFile(_ fileID: String) async throws {
    try await bridge?.activateFile(fileID)
  }

  public func restoreHints() async -> DiffRestoreHints? {
    await bridge?.restoreHints
  }

  public func setRendererFailureHandler(
    _ handler: (@MainActor (DiffRendererIdentity) -> Void)?
  ) {
    rendererFailureHandler = handler
  }

  public func setVisible(_ isVisible: Bool) {
    self.isVisible = isVisible
    webView?.setVisible(isVisible)
  }

  public func focus() -> DiffRendererFocusOutcome {
    webView?.focus() ?? .notAttached
  }

  public func release() async {
    if let releaseTask {
      await releaseTask.value
      return
    }
    guard !isReleased else { return }
    isReleased = true
    guard let webView else { return }
    webView.rendererEventHandler = nil
    let trackedEventTasks = Array(eventTasks.values)
    eventTasks.removeAll()
    trackedEventTasks.forEach { $0.task.cancel() }
    let releaseSignal = await bridge?.beginRelease()
    self.bridge = nil
    identity = nil
    var bridgeReleased = false
    if let releaseSignal {
      let deadline = ContinuousClock.now.advanced(by: .milliseconds(200))
      while !releaseSignal.isComplete, ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(5))
      }
      if releaseSignal.isComplete {
        do {
          try await releaseSignal.value()
          bridgeReleased = true
        } catch {}
      }
    }
    let snapshotOperation = DiffRendererSnapshotOperation()
    let snapshotTask: Task<Void, Never>?
    if let teardownSnapshotProvider {
      snapshotTask = Task { @MainActor in
        snapshotOperation.complete(try? await teardownSnapshotProvider())
      }
    } else {
      snapshotTask = nil
      webView.requestWebLifecycleSnapshot { snapshot in
        snapshotOperation.complete(snapshot)
      }
    }
    webView.detach()
    webView.hostView.removeFromSuperview()
    let teardownState = webView.teardownState
    self.webView = nil
    let releaseTask = Task { @MainActor [weak self] in
      let deadline = ContinuousClock.now.advanced(by: .milliseconds(500))
      while !snapshotOperation.isComplete
        || trackedEventTasks.contains(where: { !$0.completion.isComplete }),
        ContinuousClock.now < deadline
      {
        try? await Task.sleep(for: .milliseconds(5))
      }
      if !snapshotOperation.isComplete { snapshotTask?.cancel() }
      self?.teardownProbe?.record(
        bridgeReleased: bridgeReleased,
        eventTasksDrained: trackedEventTasks.allSatisfy { $0.completion.isComplete },
        webLifecycleSnapshot: snapshotOperation.snapshot,
        webViewTeardownState: teardownState
      )
    }
    self.releaseTask = releaseTask
    await releaseTask.value
  }

  private func prepareRenderer(identity: DiffRendererIdentity) {
    let webView = DiffRendererWebView(
      paneID: paneID,
      rendererIdentity: identity,
      source: source,
      factory: webViewFactory,
      diagnostics: diagnostics,
      resourceHandler: resourceHandler
    )
    let bridge = DiffRendererBridge(
      identity: identity,
      transport: DiffRendererWebViewTransport(webView: webView),
      budgets: budgets,
      intentConsumer: intentConsumer
    )
    webView.contentProcessTerminationHandler = contentProcessTerminationHandler
    webView.rendererEventHandler = { [weak self] body, isMainFrame in
      self?.enqueueRendererEvent(body, isMainFrame: isMainFrame, bridge: bridge)
    }
    self.webView = webView
    self.bridge = bridge
    self.identity = identity
    teardownProbe?.observe(webView: webView)
    webView.setVisible(isVisible)
    webView.load()
  }

  private func enqueueRendererEvent(
    _ body: Any,
    isMainFrame: Bool,
    bridge: DiffRendererBridge
  ) {
    guard !isReleased, eventTasks.count < Self.maximumEventTasks else { return }
    let taskID = UUID()
    let completion = DiffRendererEventTaskCompletion()
    let diagnostics = diagnostics
    let buildIdentity = source.buildIdentity
    let barrier = eventTaskBarrier
    let task = Task { @MainActor [weak self] in
      defer {
        completion.complete()
        self?.eventTasks.removeValue(forKey: taskID)
      }
      await barrier?()
      guard !Task.isCancelled, self?.isReleased == false else { return }
      let currentIdentity = await bridge.identity
      guard let data = try? JSONSerialization.data(withJSONObject: body) else {
        Self.recordRejection(
          .malformedEvent, identity: currentIdentity, diagnostics: diagnostics,
          buildIdentity: buildIdentity)
        return
      }
      let outcome = await bridge.decodeRendererEvent(data, isMainFrame: isMainFrame)
      guard case .accepted(let event) = outcome else {
        if case .rejected(let rejection) = outcome {
          Self.recordRejection(
            rejection, identity: currentIdentity, diagnostics: diagnostics,
            buildIdentity: buildIdentity)
        }
        return
      }
      let receiveOutcome = await bridge.receiveEvent(event, isMainFrame: isMainFrame)
      guard receiveOutcome == .accepted else {
        if case .rejected(let rejection) = receiveOutcome {
          Self.recordRejection(
            rejection, identity: currentIdentity, diagnostics: diagnostics,
            buildIdentity: buildIdentity)
        }
        return
      }
      guard !Task.isCancelled, self?.isReleased == false else { return }
      self?.teardownProbe?.recordRendererEvent()
      if event.event == .renderFailed,
        event.payload?.failure?.code != .workerFailed
      {
        self?.rendererFailureHandler?(
          DiffRendererIdentity(
            requestID: event.requestID,
            paneID: event.paneID,
            documentID: event.documentID,
            generation: event.generation))
      }
      Self.record(event: event, diagnostics: diagnostics, buildIdentity: buildIdentity)
    }
    eventTasks[taskID] = DiffRendererTrackedEventTask(task: task, completion: completion)
  }

  private static func record(
    event: DiffRendererEventEnvelope,
    diagnostics: DiffRendererDiagnostics,
    buildIdentity: String
  ) {
    let phase: DiffRendererDiagnosticPhase
    switch event.event {
    case .ready: phase = .ready
    case .renderProgress: phase = .progress
    case .renderCompleted: phase = .completion
    case .renderFailed: phase = .failure
    default: return
    }
    diagnostics.record(
      DiffRendererDiagnosticEvent(
        trustedEventID: "diff_renderer_\(event.event.rawValue)",
        trustedPaneID: event.paneID,
        phase: phase,
        durationMilliseconds: 0,
        protocolVersion: event.protocolVersion.rawValue,
        trustedBuildIdentity: buildIdentity,
        trustedRequestID: event.requestID,
        trustedDocumentID: event.documentID,
        generation: event.generation,
        failureCode: event.payload?.failure?.code.rawValue ?? event.payload?.degradedCode?.rawValue
      )
    )
  }

  private static func recordRejection(
    _ rejection: DiffBridgeRejection,
    identity: DiffRendererIdentity,
    diagnostics: DiffRendererDiagnostics,
    buildIdentity: String
  ) {
    diagnostics.record(
      DiffRendererEventRejectionDiagnostics.event(
        rejection: rejection,
        identity: identity,
        buildIdentity: buildIdentity))
  }
}

private struct DiffRendererTrackedEventTask {
  let task: Task<Void, Never>
  let completion: DiffRendererEventTaskCompletion
}

@MainActor
private final class DiffRendererEventTaskCompletion {
  private(set) var isComplete = false

  func complete() {
    isComplete = true
  }
}

@MainActor
private final class DiffRendererSnapshotOperation {
  private(set) var isComplete = false
  private(set) var snapshot: DiffRendererWebLifecycleSnapshot?

  func complete(_ snapshot: DiffRendererWebLifecycleSnapshot?) {
    guard !isComplete else { return }
    self.snapshot = snapshot
    isComplete = true
  }
}

@MainActor
public struct DiffRendererWebKitRuntimeSessionFactory: DiffRendererRuntimeSessionCreating {
  private let source: DiffRendererSchemeAssetSource
  private let budgets: DiffRendererBridgeBudgets
  private let intentConsumer: any DiffRendererIntentConsuming
  private let diagnostics: DiffRendererDiagnostics
  private let webViewFactory: any DiffRendererWebViewFactory
  private let teardownProbe: DiffRendererRuntimeTeardownProbe?
  private let resourceHandler: (@MainActor @Sendable (String) -> Void)?

  public init(
    source: DiffRendererSchemeAssetSource,
    budgets: DiffRendererBridgeBudgets = .default,
    intentConsumer: any DiffRendererIntentConsuming = DisabledDiffRendererIntentConsumer(),
    diagnostics: DiffRendererDiagnostics = DiffRendererDiagnostics(),
    webViewFactory: any DiffRendererWebViewFactory = WKDiffRendererWebViewFactory(),
    teardownProbe: DiffRendererRuntimeTeardownProbe? = nil,
    resourceHandler: (@MainActor @Sendable (String) -> Void)? = nil
  ) {
    self.source = source
    self.budgets = budgets
    self.intentConsumer = intentConsumer
    self.diagnostics = diagnostics
    self.webViewFactory = webViewFactory
    self.teardownProbe = teardownProbe
    self.resourceHandler = resourceHandler
  }

  public func makeSession(paneID: String) -> any DiffRendererRuntimeSession {
    DiffRendererWebKitRuntimeSession(
      paneID: paneID,
      source: source,
      budgets: budgets,
      intentConsumer: intentConsumer,
      diagnostics: diagnostics,
      webViewFactory: webViewFactory,
      teardownProbe: teardownProbe,
      resourceHandler: resourceHandler
    )
  }
}
