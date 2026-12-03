import AppKit
import Foundation
import IbudoCore

public enum DiffRendererRuntimeFailure: String, Equatable, Sendable {
  case boundedRecoveryExhausted = "bounded_recovery_exhausted"
  case documentUnavailable = "document_unavailable"
  case rendererFailed = "renderer_failed"
}

public enum DiffRendererRuntimeHandleState: Equatable, Sendable {
  case idle
  case ready
  case hidden
  case recovering
  case degraded(DiffRendererRuntimeFailure)
  case released
}

public enum DiffRendererFocusOutcome: Equatable, Sendable {
  case focused
  case notAttached
  case rejected
}

public enum DiffRendererRestoreIntent: Sendable {
  case preserveSession
  case native(DiffRestoreHints?)
}

@MainActor
public protocol DiffRendererRuntimeSession: AnyObject {
  var hostView: NSView { get }
  var contentProcessTerminationHandler: (@MainActor () -> Void)? { get set }
  func setRendererFailureHandler(_ handler: (@MainActor (DiffRendererIdentity) -> Void)?)
  func render(_ document: DiffDocument, identity: DiffRendererIdentity) async throws
  func updateDiffPane(_ document: DiffDocument) async throws
  func replaceFile(_ file: DiffFile, in document: DiffDocument) async throws
  func activateFile(_ fileID: String) async throws
  func restore(_ hints: DiffRestoreHints) async throws
  func restoreHints() async -> DiffRestoreHints?
  func setVisible(_ isVisible: Bool)
  func focus() -> DiffRendererFocusOutcome
  func ownsCommentEditorKeyEquivalent(_ event: NSEvent) -> Bool
  func release() async
}

extension DiffRendererRuntimeSession {
  public func setRendererFailureHandler(_: (@MainActor (DiffRendererIdentity) -> Void)?) {}
  public func restore(_: DiffRestoreHints) async throws {}
  public func updateDiffPane(_: DiffDocument) async throws {}
  public func replaceFile(_: DiffFile, in _: DiffDocument) async throws {}
  public func activateFile(_: String) async throws {}
  public func restoreHints() async -> DiffRestoreHints? { nil }
  public func ownsCommentEditorKeyEquivalent(_: NSEvent) -> Bool { false }
}

@MainActor
public protocol DiffRendererRuntimeSessionCreating {
  func makeSession(paneID: String) -> any DiffRendererRuntimeSession
}

@MainActor
public final class DiffRendererRuntimeHandle {
  public let paneID: String
  public private(set) var state: DiffRendererRuntimeHandleState = .idle {
    didSet { stateObserver?(state) }
  }
  public private(set) var hasPendingFocus = false
  public var hostView: NSView? { state == .released ? nil : hostContainer }

  private let sessionFactory: any DiffRendererRuntimeSessionCreating
  private let documentProvider: (any DiffDocumentProviding)?
  private var paneFocusClaim: @MainActor () -> Bool
  private var focusRealizedHandler: (@MainActor (String, String) -> Void)?
  private var pendingFocusWindowID: String?
  private var hasRealizedFocus = false
  private var realizedFocusWindowID: String?
  private let diagnostics: DiffRendererDiagnostics
  private let hostContainer = DiffRendererRuntimeHostView()
  private var session: (any DiffRendererRuntimeSession)?
  private var currentDocument: DiffDocument?
  private var currentIdentity: DiffRendererIdentity?
  private var currentRestoreHints: DiffRestoreHints?
  private var isVisible = true
  private var operationEpoch = UUID()
  private var recoveryGeneration: Int?
  private var recoveryTerminationCount = 0
  private static let maximumLifecycleTasks = 8
  private var lifecycleTasks: [UUID: Task<Void, Never>] = [:]
  private var deliveryTasks: [UUID: Task<Void, Error>] = [:]
  private var providerOperation: OwnedProviderOperation?
  private var terminatedSessionReleaseTasks: [UUID: Task<Void, Never>] = [:]
  private var releaseDrainTask: Task<Void, Never>?
  private var stateObserverID: UUID?
  private var stateObserver: ((DiffRendererRuntimeHandleState) -> Void)?

  public init(
    paneID: String,
    sessionFactory: any DiffRendererRuntimeSessionCreating,
    documentProvider: (any DiffDocumentProviding)? = nil,
    paneFocusClaim: @escaping @MainActor () -> Bool = { false },
    diagnostics: DiffRendererDiagnostics = DiffRendererDiagnostics()
  ) {
    self.paneID = paneID
    self.sessionFactory = sessionFactory
    self.documentProvider = documentProvider
    self.paneFocusClaim = paneFocusClaim
    self.diagnostics = diagnostics
    updateHostVisibility()
  }

  public func setPaneFocusClaim(_ claim: @escaping @MainActor () -> Bool) {
    paneFocusClaim = claim
  }

  public func ownsCommentEditorKeyEquivalent(_ event: NSEvent) -> Bool {
    guard isVisible, state != .released else { return false }
    return session?.ownsCommentEditorKeyEquivalent(event) ?? false
  }

  public func setFocusRealizedHandler(
    _ handler: (@MainActor (String, String) -> Void)?
  ) {
    focusRealizedHandler = handler
  }

  public func observeState(
    _ observer: @escaping (DiffRendererRuntimeHandleState) -> Void
  ) -> DiffRendererRuntimeStateObservation {
    let id = UUID()
    stateObserverID = id
    stateObserver = observer
    observer(state)
    return DiffRendererRuntimeStateObservation { [weak self] in
      guard self?.stateObserverID == id else { return }
      self?.stateObserverID = nil
      self?.stateObserver = nil
    }
  }

  public func render(
    _ document: DiffDocument,
    requestID: String,
    restoreIntent: DiffRendererRestoreIntent = .preserveSession
  ) async throws {
    guard state != .released else { throw DiffRendererBridgeError.superseded }
    let identity = DiffRendererIdentity(
      requestID: requestID,
      paneID: paneID,
      documentID: document.documentID,
      generation: document.generation
    )
    let epoch = beginOperation(identity: identity)
    currentDocument = document
    currentIdentity = identity
    do {
      await drainTerminatedSessionReleases()
      try validate(epoch: epoch, identity: identity)
      let rawHints: DiffRestoreHints?
      if case .native(let nativeHints) = restoreIntent {
        rawHints = nativeHints
      } else if let snapshotSession = session {
        let snapshotSessionID = ObjectIdentifier(snapshotSession)
        rawHints = await snapshotSession.restoreHints()
        guard
          ownsRestoreSnapshot(
            epoch: epoch,
            identity: identity,
            document: document,
            session: snapshotSession,
            sessionID: snapshotSessionID
          )
        else {
          throw DiffRendererBridgeError.superseded
        }
      } else {
        rawHints = nil
      }
      let hints = rawHints.flatMap { DiffRestoreHintValidator.validated($0, in: document) }
      currentRestoreHints = hints
      try validate(epoch: epoch, identity: identity)
      let session = try prepareSession(epoch: epoch, identity: identity)
      try await deliver(
        document, identity: identity, session: session, hints: hints, epoch: epoch)
      state = isVisible ? .ready : .hidden
      record("diff_renderer_completion", phase: .completion)
      retryPendingFocus()
    } catch {
      if await completedThroughRecovery(error, epoch: epoch, identity: identity) { return }
      if isCurrent(epoch: epoch, identity: identity), !isCancellation(error) {
        state = .degraded(.rendererFailed)
        record(
          "diff_renderer_failure", phase: .failure,
          failureCode: DiffRendererRuntimeFailure.rendererFailed.rawValue)
      }
      throw error
    }
  }

  public func updateDiffPane(_ document: DiffDocument) async throws {
    guard state != .released, let identity = currentIdentity, let session,
      identity.documentID == document.documentID,
      identity.generation == document.generation
    else { throw DiffRendererBridgeError.superseded }
    currentDocument = document
    try await session.updateDiffPane(document)
  }

  public func replaceFile(_ file: DiffFile, in document: DiffDocument) async throws {
    guard state != .released, let identity = currentIdentity, let session,
      identity.documentID == document.documentID,
      identity.generation == document.generation
    else { throw DiffRendererBridgeError.superseded }
    currentDocument = document
    try await session.replaceFile(file, in: document)
  }

  public func activateFile(_ fileID: String) async throws {
    guard state != .released, let session else { throw DiffRendererBridgeError.superseded }
    try await session.activateFile(fileID)
  }

  public func restore(_ hints: DiffRestoreHints) async throws {
    guard state != .released, let session else { throw DiffRendererBridgeError.superseded }
    currentRestoreHints = hints
    try await session.restore(hints)
  }

  public func render(
    request: DiffDocumentRequest,
    persistedRestoreState: DiffPaneRendererRestoreState
  ) async throws {
    guard state != .released, request.paneID == paneID else {
      throw DiffRendererBridgeError.superseded
    }
    let identity = DiffRendererIdentity(
      requestID: request.requestID,
      paneID: request.paneID,
      documentID: request.documentID,
      generation: request.generation
    )
    let epoch = beginOperation(identity: identity)
    currentDocument = nil
    currentIdentity = identity
    do {
      await drainTerminatedSessionReleases()
      try validate(epoch: epoch, identity: identity)
      guard let documentProvider else {
        throw DiffRendererBridgeError.unavailableDocument
      }
      let result = try await requestDocument(
        from: documentProvider,
        request: request,
        epoch: epoch,
        identity: identity
      )
      guard result.request == request, result.failure == nil, let document = result.document else {
        throw DiffRendererBridgeError.unavailableDocument
      }
      guard document.documentID == request.documentID,
        document.generation == request.generation
      else {
        throw DiffRendererBridgeError.superseded
      }
      currentDocument = document
      let hints = DiffRestoreHintValidator.hints(from: persistedRestoreState, in: document)
      currentRestoreHints = hints
      let session = try prepareSession(epoch: epoch, identity: identity)
      try await deliver(
        document, identity: identity, session: session, hints: hints, epoch: epoch)
      state = isVisible ? .ready : .hidden
      record("diff_renderer_completion", phase: .completion)
      retryPendingFocus()
    } catch {
      if await completedThroughRecovery(error, epoch: epoch, identity: identity) { return }
      if isCurrent(epoch: epoch, identity: identity), !isCancellation(error) {
        state = .degraded(.rendererFailed)
        record(
          "diff_renderer_failure", phase: .failure,
          failureCode: DiffRendererRuntimeFailure.rendererFailed.rawValue)
      }
      throw error
    }
  }

  public func restoreHints() async -> DiffRestoreHints? {
    await session?.restoreHints()
  }

  public func validatedRestoreHints() async -> DiffRestoreHints? {
    guard let document = currentDocument, let identity = currentIdentity,
      let snapshotSession = session
    else { return nil }
    let epoch = operationEpoch
    let snapshotSessionID = ObjectIdentifier(snapshotSession)
    let hints = await snapshotSession.restoreHints()
    guard
      ownsRestoreSnapshot(
        epoch: epoch,
        identity: identity,
        document: document,
        session: snapshotSession,
        sessionID: snapshotSessionID
      )
    else { return nil }
    guard let hints else { return nil }
    let validated = DiffRestoreHintValidator.validated(hints, in: document)
    currentRestoreHints = validated
    return validated
  }

  public func setVisible(_ visible: Bool) {
    guard state != .released else { return }
    let becameVisible = visible && !isVisible
    isVisible = visible
    session?.setVisible(visible)
    updateHostVisibility()
    if visible {
      if state == .hidden { state = .ready }
    } else if session != nil, state == .ready {
      state = .hidden
    }
    if becameVisible {
      // The pane renderer calls this from a SwiftUI body. Realizing focus writes observable
      // pane-focus state, which must not happen during a graph update.
      Task { @MainActor [weak self] in self?.retryPendingFocus() }
    } else if !visible {
      cancelPendingFocus()
    }
  }

  @discardableResult
  public func requestFocus() -> Bool {
    guard paneFocusClaim() else {
      cancelPendingFocus()
      return false
    }
    return realizeFocus()
  }

  @discardableResult
  public func realizeFocus(intendedWindowID: String? = nil) -> Bool {
    guard state != .released else {
      cancelPendingFocus()
      return false
    }
    let focusWindowID = intendedWindowID ?? pendingFocusWindowID
    guard isVisible else {
      hasPendingFocus = true
      pendingFocusWindowID = focusWindowID
      return false
    }
    if isFocusRealized(intendedWindowID: focusWindowID) {
      return true
    }
    guard let session else {
      hasPendingFocus = true
      pendingFocusWindowID = focusWindowID
      return false
    }
    if let windowID = windowID(for: session),
      !matches(windowID: windowID, intendedWindowID: focusWindowID)
    {
      cancelPendingFocus()
      return false
    }
    pendingFocusWindowID = focusWindowID
    switch session.focus() {
    case .focused:
      break
    case .notAttached:
      hasPendingFocus = true
      return false
    case .rejected:
      hasPendingFocus = true
      return false
    }
    let realizedWindowID = windowID(for: session) ?? focusWindowID
    guard
      realizedWindowID.map({ matches(windowID: $0, intendedWindowID: focusWindowID) }) ?? true
    else {
      cancelPendingFocus()
      return false
    }
    hasPendingFocus = false
    pendingFocusWindowID = nil
    hasRealizedFocus = true
    realizedFocusWindowID = realizedWindowID
    if let realizedWindowID {
      focusRealizedHandler?(paneID, realizedWindowID)
    }
    return true
  }

  @discardableResult
  public func reverifyFocus(intendedWindowID: String? = nil) -> Bool {
    let focusWindowID = intendedWindowID ?? pendingFocusWindowID ?? realizedFocusWindowID
    hasPendingFocus = true
    pendingFocusWindowID = focusWindowID
    hasRealizedFocus = false
    realizedFocusWindowID = nil
    return realizeFocus(intendedWindowID: focusWindowID)
  }

  public func isFocusRealized(intendedWindowID: String? = nil) -> Bool {
    guard state != .released, isVisible, hasRealizedFocus else { return false }
    guard let realizedFocusWindowID else { return intendedWindowID == nil }
    return matches(windowID: realizedFocusWindowID, intendedWindowID: intendedWindowID)
  }

  public func cancelPendingFocus() {
    hasPendingFocus = false
    pendingFocusWindowID = nil
    hasRealizedFocus = false
    realizedFocusWindowID = nil
  }

  public func attachmentDidChange() {
    if hasRealizedFocus {
      hasPendingFocus = true
      pendingFocusWindowID = realizedFocusWindowID
      hasRealizedFocus = false
      realizedFocusWindowID = nil
    }
    retryPendingFocus()
  }

  public func retry() async throws {
    guard state != .released, let identity = currentIdentity else {
      throw DiffRendererBridgeError.unavailableDocument
    }
    let epoch = beginOperation(identity: identity)
    await drainTerminatedSessionReleases()
    try validate(epoch: epoch, identity: identity)
    let request = DiffDocumentRequest(
      requestID: identity.requestID,
      paneID: identity.paneID,
      documentID: identity.documentID,
      generation: identity.generation
    )
    guard let provider = documentProvider else {
      throw DiffRendererBridgeError.unavailableDocument
    }
    let result = try await requestDocument(
      from: provider,
      request: request,
      epoch: epoch,
      identity: identity
    )
    try validate(epoch: epoch, identity: identity)
    guard result.request == request, result.failure == nil, let document = result.document else {
      state = .degraded(.documentUnavailable)
      throw DiffRendererBridgeError.unavailableDocument
    }
    guard document.documentID == identity.documentID, document.generation == identity.generation
    else {
      throw DiffRendererBridgeError.superseded
    }
    if let oldSession = session {
      try await retireSession(oldSession, epoch: epoch, identity: identity)
    }
    currentDocument = document
    let newSession = try prepareSession(epoch: epoch, identity: identity)
    let hints = currentRestoreHints.flatMap {
      DiffRestoreHintValidator.validated($0, in: document)
    }
    try await deliver(
      document, identity: identity, session: newSession, hints: hints, epoch: epoch)
    state = isVisible ? .ready : .hidden
    record("diff_renderer_retry", phase: .retry)
    retryPendingFocus()
  }

  public func release() async {
    await finishRelease(phase: .release)
  }

  public func cancelDocumentRequest() {
    providerOperation?.operation.cancel()
    providerOperation = nil
  }

  func releaseAfterReconciliation() async {
    await finishRelease(phase: .reconciliation)
  }

  private func finishRelease(phase: DiffRendererDiagnosticPhase) async {
    if let releaseDrainTask {
      await releaseDrainTask.value
      return
    }
    guard state != .released else { return }
    cancelDocumentRequest()
    let tasks = Array(lifecycleTasks.values)
    tasks.forEach { $0.cancel() }
    let deliveries = Array(deliveryTasks.values)
    deliveries.forEach { $0.cancel() }
    operationEpoch = UUID()
    record("diff_renderer_release", phase: phase)
    state = .released
    stateObserverID = nil
    stateObserver = nil
    let oldSession = session
    let terminatedReleases = Array(terminatedSessionReleaseTasks.values)
    session = nil
    hostContainer.install(nil)
    oldSession?.contentProcessTerminationHandler = nil
    let drain = Task { @MainActor in
      await Self.release(oldSession, boundedBy: .milliseconds(750))
      for release in terminatedReleases {
        await release.value
      }
    }
    releaseDrainTask = drain
    await drain.value
    lifecycleTasks.removeAll()
    deliveryTasks.removeAll()
    terminatedSessionReleaseTasks.removeAll()
    currentDocument = nil
    currentIdentity = nil
    currentRestoreHints = nil
    cancelPendingFocus()
  }

  private func prepareSession(
    epoch: UUID,
    identity: DiffRendererIdentity
  ) throws -> any DiffRendererRuntimeSession {
    try validate(epoch: epoch, identity: identity)
    if let session { return session }
    let created = sessionFactory.makeSession(paneID: paneID)
    let sessionID = ObjectIdentifier(created)
    created.contentProcessTerminationHandler = { [weak self] in
      self?.contentProcessTerminated(sessionID: sessionID)
    }
    created.setRendererFailureHandler { [weak self] identity in
      self?.rendererFailed(sessionID: sessionID, identity: identity)
    }
    created.setVisible(isVisible)
    session = created
    hostContainer.install(created.hostView)
    record("diff_renderer_open", phase: .open)
    return created
  }

  private func updateHostVisibility() {
    hostContainer.isHidden = !isVisible
    hostContainer.setAccessibilityHidden(!isVisible)
  }

  private func contentProcessTerminated(sessionID: ObjectIdentifier) {
    guard state != .released, let identity = currentIdentity, let document = currentDocument,
      let terminatedSession = session, ObjectIdentifier(terminatedSession) == sessionID
    else { return }
    invalidateFocusForSessionReplacement()
    session = nil
    terminatedSession.contentProcessTerminationHandler = nil
    let releaseTaskID = scheduleRelease(of: terminatedSession)
    recoveryTerminationCount += 1
    guard recoveryTerminationCount == 1 else {
      exhaustRecovery(identity: identity)
      return
    }
    state = .recovering
    let epoch = operationEpoch
    guard lifecycleTasks.count < Self.maximumLifecycleTasks else {
      exhaustRecovery(identity: identity)
      return
    }
    let taskID = UUID()
    lifecycleTasks[taskID] = Task { @MainActor [weak self] in
      await self?.recoverFromContentProcessTermination(
        releaseTaskID: releaseTaskID,
        document: document,
        identity: identity,
        epoch: epoch)
      self?.finishLifecycleTask(taskID)
    }
  }

  private func rendererFailed(sessionID: ObjectIdentifier, identity: DiffRendererIdentity) {
    guard state != .released, currentIdentity == identity, let session,
      ObjectIdentifier(session) == sessionID
    else { return }
    state = .degraded(.rendererFailed)
    record(
      "diff_renderer_failure", phase: .failure,
      failureCode: DiffRendererRuntimeFailure.rendererFailed.rawValue)
  }

  private func recoverFromContentProcessTermination(
    releaseTaskID: UUID,
    document: DiffDocument,
    identity: DiffRendererIdentity,
    epoch: UUID
  ) async {
    do {
      let hints = currentRestoreHints.flatMap {
        DiffRestoreHintValidator.validated($0, in: document)
      }
      try validate(epoch: epoch, identity: identity)
      let replacement = try prepareSession(epoch: epoch, identity: identity)
      try await deliver(
        document, identity: identity, session: replacement, hints: hints, epoch: epoch)
      await awaitRelease(taskID: releaseTaskID)
      try validate(epoch: epoch, identity: identity)
      guard session === replacement else { throw DiffRendererBridgeError.superseded }
      state = isVisible ? .ready : .hidden
      record("diff_renderer_recovery", phase: .recovery, recoveryAttempt: 1)
      retryPendingFocus()
    } catch {
      await awaitRelease(taskID: releaseTaskID)
      guard isCurrent(epoch: epoch, identity: identity) else { return }
      state = .degraded(.rendererFailed)
      record(
        "diff_renderer_failure", phase: .failure,
        failureCode: DiffRendererRuntimeFailure.rendererFailed.rawValue)
    }
  }

  private func beginOperation(identity: DiffRendererIdentity) -> UUID {
    if currentIdentity != nil {
      record("diff_renderer_cancellation", phase: .cancellation)
    }
    cancelDocumentRequest()
    lifecycleTasks.values.forEach { $0.cancel() }
    deliveryTasks.values.forEach { $0.cancel() }
    operationEpoch = UUID()
    if recoveryGeneration != identity.generation {
      recoveryGeneration = identity.generation
      recoveryTerminationCount = 0
    }
    return operationEpoch
  }

  private func validate(epoch: UUID, identity: DiffRendererIdentity) throws {
    guard isCurrent(epoch: epoch, identity: identity), !Task.isCancelled else {
      throw DiffRendererBridgeError.superseded
    }
  }

  private func isCurrent(epoch: UUID, identity: DiffRendererIdentity) -> Bool {
    state != .released && operationEpoch == epoch && currentIdentity == identity
  }

  private func completedThroughRecovery(
    _ error: Error,
    epoch: UUID,
    identity: DiffRendererIdentity
  ) async -> Bool {
    guard error as? DiffRendererBridgeError == .superseded,
      isCurrent(epoch: epoch, identity: identity)
    else { return false }
    if state == .recovering {
      for task in Array(lifecycleTasks.values) { await task.value }
    }
    guard isCurrent(epoch: epoch, identity: identity), session != nil else { return false }
    return state == .ready || state == .hidden
  }

  private func requestDocument(
    from provider: any DiffDocumentProviding,
    request: DiffDocumentRequest,
    epoch: UUID,
    identity: DiffRendererIdentity
  ) async throws -> DiffDocumentResult {
    try validate(epoch: epoch, identity: identity)
    let operation = provider.beginDocumentRequest(request)
    let token = UUID()
    providerOperation = OwnedProviderOperation(
      token: token,
      epoch: epoch,
      request: request,
      operation: operation
    )
    do {
      let result = try await withTaskCancellationHandler {
        try await operation.value()
      } onCancel: {
        operation.cancel()
      }
      try validateProviderOperation(token: token, epoch: epoch, request: request)
      providerOperation = nil
      return result
    } catch {
      if providerOperation?.token == token { providerOperation = nil }
      if !isCurrent(epoch: epoch, identity: identity) || Task.isCancelled
        || error as? DiffDocumentProviderOperationError == .cancelled
      {
        throw DiffRendererBridgeError.superseded
      }
      throw error
    }
  }

  private func validateProviderOperation(
    token: UUID,
    epoch: UUID,
    request: DiffDocumentRequest
  ) throws {
    guard let providerOperation,
      providerOperation.token == token,
      providerOperation.epoch == epoch,
      providerOperation.request == request,
      !Task.isCancelled
    else {
      throw DiffRendererBridgeError.superseded
    }
  }

  private func ownsRestoreSnapshot(
    epoch: UUID,
    identity: DiffRendererIdentity,
    document: DiffDocument,
    session snapshotSession: any DiffRendererRuntimeSession,
    sessionID: ObjectIdentifier
  ) -> Bool {
    guard !Task.isCancelled, isCurrent(epoch: epoch, identity: identity) else { return false }
    guard currentDocument == document, let session else { return false }
    return session === snapshotSession && ObjectIdentifier(session) == sessionID
  }

  private func retireSession(
    _ expectedSession: any DiffRendererRuntimeSession,
    epoch: UUID,
    identity: DiffRendererIdentity
  ) async throws {
    try validate(epoch: epoch, identity: identity)
    guard session === expectedSession else { throw DiffRendererBridgeError.superseded }
    invalidateFocusForSessionReplacement()
    session = nil
    expectedSession.contentProcessTerminationHandler = nil
    await Self.release(expectedSession, boundedBy: .milliseconds(250))
    try validate(epoch: epoch, identity: identity)
  }

  private func exhaustRecovery(identity: DiffRendererIdentity) {
    guard currentIdentity == identity else { return }
    lifecycleTasks.values.forEach { $0.cancel() }
    deliveryTasks.values.forEach { $0.cancel() }
    operationEpoch = UUID()
    state = .degraded(.boundedRecoveryExhausted)
    record(
      "diff_renderer_failure", phase: .failure,
      failureCode: DiffRendererRuntimeFailure.boundedRecoveryExhausted.rawValue)
  }

  private func scheduleRelease(of session: any DiffRendererRuntimeSession) -> UUID {
    let taskID = UUID()
    terminatedSessionReleaseTasks[taskID] = Task { @MainActor in
      await Self.release(session, boundedBy: .milliseconds(250))
    }
    return taskID
  }

  private func awaitRelease(taskID: UUID) async {
    guard let task = terminatedSessionReleaseTasks[taskID] else { return }
    await task.value
    terminatedSessionReleaseTasks.removeValue(forKey: taskID)
  }

  private func drainTerminatedSessionReleases() async {
    while let taskID = terminatedSessionReleaseTasks.keys.first {
      await awaitRelease(taskID: taskID)
    }
  }

  private func finishLifecycleTask(_ taskID: UUID) {
    lifecycleTasks.removeValue(forKey: taskID)
  }

  private func deliver(
    _ document: DiffDocument,
    identity: DiffRendererIdentity,
    session: any DiffRendererRuntimeSession,
    hints: DiffRestoreHints? = nil,
    epoch: UUID
  ) async throws {
    let taskID = UUID()
    let task = Task { @MainActor in
      try await session.render(document, identity: identity)
      if let hints { try await session.restore(hints) }
    }
    deliveryTasks[taskID] = task
    defer { deliveryTasks.removeValue(forKey: taskID) }
    do {
      try await task.value
    } catch {
      try validate(epoch: epoch, identity: identity)
      guard self.session === session else { throw DiffRendererBridgeError.superseded }
      throw error
    }
    try validate(epoch: epoch, identity: identity)
    guard self.session === session else { throw DiffRendererBridgeError.superseded }
    hostContainer.install(session.hostView)
  }

  private func retryPendingFocus() {
    guard hasPendingFocus else { return }
    _ = realizeFocus(intendedWindowID: pendingFocusWindowID)
  }

  private func invalidateFocusForSessionReplacement() {
    let shouldRetry = hasPendingFocus || hasRealizedFocus
    let intendedWindowID = pendingFocusWindowID ?? realizedFocusWindowID
    hasPendingFocus = shouldRetry
    pendingFocusWindowID = shouldRetry ? intendedWindowID : nil
    hasRealizedFocus = false
    realizedFocusWindowID = nil
  }

  private func windowID(for session: any DiffRendererRuntimeSession) -> String? {
    session.hostView.window.map { String($0.windowNumber) }
  }

  private func matches(windowID: String, intendedWindowID: String?) -> Bool {
    guard let intendedWindowID else { return true }
    if intendedWindowID == "main-window" {
      return NSApp.mainWindow.map { String($0.windowNumber) } == windowID
    }
    return intendedWindowID == windowID
  }

  private func isCancellation(_ error: Error) -> Bool {
    error is CancellationError || error as? DiffRendererBridgeError == .superseded
  }

  private static func release(
    _ session: (any DiffRendererRuntimeSession)?,
    boundedBy timeout: Duration
  ) async {
    guard let session else { return }
    let completion = DiffRendererReleaseCompletion()
    let task = Task { @MainActor in
      await session.release()
      completion.isComplete = true
    }
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while !completion.isComplete, ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(5))
    }
    if !completion.isComplete { task.cancel() }
  }

  private func record(
    _ eventID: String,
    phase: DiffRendererDiagnosticPhase,
    failureCode: String? = nil,
    recoveryAttempt: Int? = nil
  ) {
    diagnostics.record(
      DiffRendererDiagnosticEvent(
        trustedEventID: eventID,
        trustedPaneID: paneID,
        phase: phase,
        durationMilliseconds: 0,
        protocolVersion: 1,
        trustedBuildIdentity: "runtime",
        trustedRequestID: currentIdentity?.requestID,
        trustedDocumentID: currentIdentity?.documentID,
        generation: currentIdentity?.generation,
        failureCode: failureCode,
        recoveryAttempt: recoveryAttempt
      )
    )
  }
}

private struct OwnedProviderOperation {
  let token: UUID
  let epoch: UUID
  let request: DiffDocumentRequest
  let operation: any DiffDocumentProviderOperation
}

@MainActor
public final class DiffRendererRuntimeStateObservation {
  private var cancellation: (() -> Void)?

  fileprivate init(cancellation: @escaping () -> Void) {
    self.cancellation = cancellation
  }

  public func cancel() {
    cancellation?()
    cancellation = nil
  }
}

@MainActor
private final class DiffRendererRuntimeHostView: NSView {
  func install(_ child: NSView?) {
    guard let child else {
      subviews.forEach { $0.removeFromSuperview() }
      return
    }
    guard child.superview !== self else { return }
    subviews.forEach { $0.removeFromSuperview() }
    child.removeFromSuperview()
    child.translatesAutoresizingMaskIntoConstraints = false
    addSubview(child)
    NSLayoutConstraint.activate([
      child.leadingAnchor.constraint(equalTo: leadingAnchor),
      child.trailingAnchor.constraint(equalTo: trailingAnchor),
      child.topAnchor.constraint(equalTo: topAnchor),
      child.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }
}

@MainActor
private final class DiffRendererReleaseCompletion {
  var isComplete = false
}
