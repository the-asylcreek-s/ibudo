import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore

public protocol SSHRemoteCapabilityRuntimeManaging: Sendable {
  var bundledHelperDigests: [String] { get }
  func start(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration,
    launchIdentity: SSHPaneLaunchIdentity,
    environment: [String: String],
    snapshotHandler: @escaping @Sendable (SSHRemoteCapabilitySnapshot) -> Void,
    diagnosticHandler: @escaping @Sendable (SSHRemoteCapabilityDiagnosticEvent) -> Void
  )

  func end(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration
  ) -> SSHRemoteCapabilitySnapshot
}

extension SSHRemoteCapabilityRuntimeManaging {
  public func start(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration,
    launchIdentity: SSHPaneLaunchIdentity,
    environment: [String: String],
    snapshotHandler: @escaping @Sendable (SSHRemoteCapabilitySnapshot) -> Void
  ) {
    start(
      paneContentID: paneContentID,
      generation: generation,
      launchIdentity: launchIdentity,
      environment: environment,
      snapshotHandler: snapshotHandler,
      diagnosticHandler: { _ in }
    )
  }
}

protocol SSHRemoteCapabilityBindingRuntimeManaging: SSHRemoteCapabilityRuntimeManaging {
  func start(
    paneContentID: PaneContentID,
    processGeneration: SSHProcessGeneration,
    generation: SSHCapabilityConnectionGeneration,
    remoteCWDChannel: SSHRemoteCWDChannel,
    ownedConnection: SSHOwnedConnection?,
    launchIdentity: SSHPaneLaunchIdentity,
    environment: [String: String],
    snapshotHandler: @escaping @Sendable (SSHRemoteCapabilitySnapshot) -> Void,
    remoteCWDHandler: @escaping @Sendable (SSHRemoteCWDStoreTransition) -> Void,
    diagnosticHandler: @escaping @Sendable (SSHRemoteCapabilityDiagnosticEvent) -> Void
  )
}

public final class SSHRemoteCapabilityRuntimeCoordinator: SSHRemoteCapabilityBindingRuntimeManaging,
  SSHRemoteToolRuntimeManaging,
  @unchecked Sendable
{
  internal struct Entry {
    let processGeneration: SSHProcessGeneration
    let generation: SSHCapabilityConnectionGeneration
    let remoteCWDChannel: SSHRemoteCWDChannel
    let launchIdentity: SSHPaneLaunchIdentity
    let handler: @Sendable (SSHRemoteCapabilitySnapshot) -> Void
    let diagnosticHandler: @Sendable (SSHRemoteCapabilityDiagnosticEvent) -> Void
    let remoteCWDHandler: @Sendable (SSHRemoteCWDStoreTransition) -> Void
    var remoteToolDiagnosticHandler: (@Sendable (RemoteToolBridgeDiagnosticEvent) -> Void)?
    var pendingRemoteToolDiagnostics: [RemoteToolBridgeDiagnosticEvent]
    var remoteToolRevision: UInt64
    var remoteToolSnapshot: RemoteToolProviderSnapshot?
    var remoteCommentHandler: RemoteNvimCommentHandler?
    var remoteToolHandler: (@Sendable (UInt64, RemoteToolProviderSnapshot?) -> Void)?
    var snapshot: SSHRemoteCapabilitySnapshot
    var task: Task<Void, Never>?
    var store: SSHRemoteCapabilityStore?
  }

  internal let bundleRootURL: URL
  private let resolver: SSHCapabilityLaunchResolver
  private let processAdapter: SSHCapabilityProcessAdapter
  internal let lock = NSLock()
  internal var entries: [PaneContentID: Entry] = [:]

  public init(
    bundleRootURL: URL,
    resolver: SSHCapabilityLaunchResolver = SSHCapabilityLaunchResolver(),
    processAdapter: SSHCapabilityProcessAdapter = SSHCapabilityProcessAdapter()
  ) {
    self.bundleRootURL = bundleRootURL
    self.resolver = resolver
    self.processAdapter = processAdapter
  }

  public func start(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration,
    launchIdentity: SSHPaneLaunchIdentity,
    environment: [String: String],
    snapshotHandler: @escaping @Sendable (SSHRemoteCapabilitySnapshot) -> Void,
    diagnosticHandler: @escaping @Sendable (SSHRemoteCapabilityDiagnosticEvent) -> Void
  ) {
    start(
      paneContentID: paneContentID,
      processGeneration: SSHProcessGeneration(),
      generation: generation,
      remoteCWDChannel: SSHRemoteCWDChannel(),
      launchIdentity: launchIdentity,
      environment: SSHTerminalLaunchRequest.environmentWithoutRemoteCWDChannel(environment),
      snapshotHandler: snapshotHandler,
      remoteCWDHandler: { _ in },
      diagnosticHandler: diagnosticHandler
    )
  }

  func start(
    paneContentID: PaneContentID,
    processGeneration: SSHProcessGeneration,
    generation: SSHCapabilityConnectionGeneration,
    remoteCWDChannel: SSHRemoteCWDChannel,
    ownedConnection: SSHOwnedConnection? = nil,
    launchIdentity: SSHPaneLaunchIdentity,
    environment: [String: String],
    snapshotHandler: @escaping @Sendable (SSHRemoteCapabilitySnapshot) -> Void,
    remoteCWDHandler: @escaping @Sendable (SSHRemoteCWDStoreTransition) -> Void,
    diagnosticHandler: @escaping @Sendable (SSHRemoteCapabilityDiagnosticEvent) -> Void
  ) {
    let snapshot = SSHRemoteCapabilitySnapshot(
      paneContentID: paneContentID,
      generation: generation
    )
    lock.withLock {
      entries[paneContentID] = Entry(
        processGeneration: processGeneration,
        generation: generation,
        remoteCWDChannel: remoteCWDChannel,
        launchIdentity: launchIdentity,
        handler: snapshotHandler,
        diagnosticHandler: diagnosticHandler,
        remoteCWDHandler: remoteCWDHandler,
        remoteToolDiagnosticHandler: nil,
        pendingRemoteToolDiagnostics: [],
        remoteToolRevision: 0,
        remoteToolSnapshot: nil,
        remoteCommentHandler: nil,
        remoteToolHandler: nil,
        snapshot: snapshot,
        task: nil,
        store: nil
      )
    }
    snapshotHandler(snapshot)
    let task = Task { [weak self] in
      guard let self else { return }
      await self.run(
        paneContentID: paneContentID,
        processGeneration: processGeneration,
        generation: generation,
        remoteCWDChannel: remoteCWDChannel,
        ownedConnection: ownedConnection,
        launchIdentity: launchIdentity,
        environment: environment
      )
    }
    let installed = lock.withLock { () -> Bool in
      guard var entry = entries[paneContentID], entry.generation == generation else {
        return false
      }
      entry.task = task
      entries[paneContentID] = entry
      return true
    }
    if !installed { task.cancel() }
  }

  public func end(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration
  ) -> SSHRemoteCapabilitySnapshot {
    let removed = lock.withLock { () -> Entry? in
      guard entries[paneContentID]?.generation == generation else { return nil }
      return entries.removeValue(forKey: paneContentID)
    }
    generation.markEnded()
    resolver.endGeneration(paneContentID: paneContentID, generation: generation)
    removed?.task?.cancel()
    removed?.remoteToolHandler?(UInt64.max, nil)
    if let removed {
      removed.remoteCWDHandler(
        SSHRemoteCWDStoreTransition(
          revision: UInt64.max,
          paneContentID: paneContentID,
          processGeneration: removed.processGeneration,
          capabilityGeneration: generation,
          remoteCapabilitySessionID: removed.snapshot.sessionID,
          channel: removed.remoteCWDChannel,
          launchIdentity: removed.launchIdentity,
          snapshot: nil,
          diagnostic: .cleared
        ))
    }
    if let store = removed?.store {
      Task { await store.end() }
    }
    let current =
      removed?.snapshot
      ?? SSHRemoteCapabilitySnapshot(paneContentID: paneContentID, generation: generation)
    let ended =
      SSHRemoteCapabilityReducer.reduce(
        current,
        event: .owningEnded(paneContentID: paneContentID, generation: generation)
      ) ?? current
    return ended
  }

  public func bindRemoteCommentHandler(
    for paneContentID: PaneContentID, generation: SSHCapabilityConnectionGeneration,
    handler: @escaping RemoteNvimCommentHandler
  ) {
    lock.withLock {
      if entries[paneContentID]?.generation == generation {
        entries[paneContentID]?.remoteCommentHandler = handler
      }
    }
  }

  private func receiveRemoteComment(
    _ request: RemoteNvimCommentRequest, paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration
  ) async -> RemoteNvimCommentResult {
    let handler = lock.withLock { () -> RemoteNvimCommentHandler? in
      guard entries[paneContentID]?.generation == generation, !generation.isEnded else {
        return nil
      }
      return entries[paneContentID]?.remoteCommentHandler
    }
    return await handler?(request) ?? .rejected("stale_tool_identity")
  }

  public func bindRemoteToolTransitionHandler(
    for paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration,
    handler: @escaping @Sendable (UInt64, RemoteToolProviderSnapshot?) -> Void
  ) {
    let current = lock.withLock { () -> (UInt64, RemoteToolProviderSnapshot)? in
      guard entries[paneContentID]?.generation == generation else { return nil }
      entries[paneContentID]?.remoteToolHandler = handler
      guard let entry = entries[paneContentID], let snapshot = entry.remoteToolSnapshot else {
        return nil
      }
      return (entry.remoteToolRevision, snapshot)
    }
    if let current { handler(current.0, current.1) }
  }

  public func bindRemoteToolDiagnosticHandler(
    for paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration,
    handler: @escaping @Sendable (RemoteToolBridgeDiagnosticEvent) -> Void
  ) {
    let buffered = lock.withLock { () -> [RemoteToolBridgeDiagnosticEvent] in
      guard entries[paneContentID]?.generation == generation else { return [] }
      entries[paneContentID]?.remoteToolDiagnosticHandler = handler
      let events = entries[paneContentID]?.pendingRemoteToolDiagnostics ?? []
      entries[paneContentID]?.pendingRemoteToolDiagnostics = []
      return events
    }
    for event in buffered { handler(event) }
  }

  private func acceptRemoteToolDiagnostic(
    _ event: RemoteToolBridgeDiagnosticEvent,
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration
  ) {
    let handler = lock.withLock { () -> (@Sendable (RemoteToolBridgeDiagnosticEvent) -> Void)? in
      guard var entry = entries[paneContentID], entry.generation == generation else { return nil }
      if let handler = entry.remoteToolDiagnosticHandler { return handler }
      if entry.pendingRemoteToolDiagnostics.count < 32 {
        entry.pendingRemoteToolDiagnostics.append(event)
      }
      entries[paneContentID] = entry
      return nil
    }
    handler?(event)
  }

  internal func remoteFilesStore(
    target: TerminalContextTarget, processGeneration: SSHProcessGeneration,
    launchIdentity: SSHPaneLaunchIdentity
  ) throws -> SSHRemoteCapabilityStore {
    try lock.withLock {
      guard let entry = entries[target.paneContentID] else {
        throw SSHRemoteFilesError.unavailable
      }
      guard entry.generation == target.remoteConnectionGeneration,
        entry.processGeneration == processGeneration, entry.launchIdentity == launchIdentity
      else { throw SSHRemoteFilesError.staleContext }
      guard let store = entry.store else { throw SSHRemoteFilesError.unavailable }
      return store
    }
  }

  public func performRemoteToolAction(_ action: RemoteToolActionRequest) async throws {
    let store = lock.withLock { entries[PaneContentID(action.address.paneContentID)]?.store }
    guard let store else {
      let paneID = PaneContentID(action.address.paneContentID)
      if let generation = lock.withLock({ entries[paneID]?.generation }) {
        acceptRemoteToolDiagnostic(
          .init(
            operation: action.method == .selectTmux ? .selectTmux : .openNvim,
            result: .rejected, reason: .unavailable, toolKind: action.address.toolKind,
            durationMilliseconds: 0),
          paneContentID: paneID, generation: generation)
      }
      throw RemoteToolBridgeError.unavailable
    }
    try await store.performRemoteToolAction(action)
  }

  private func acceptRemoteTools(
    _ snapshot: RemoteToolProviderSnapshot?,
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration
  ) {
    let publication = lock.withLock {
      () -> (UInt64, (@Sendable (UInt64, RemoteToolProviderSnapshot?) -> Void)?)? in
      guard var entry = entries[paneContentID], entry.generation == generation,
        !generation.isEnded,
        snapshot == nil
          || (entry.snapshot.state == .ready
            && snapshot?.address.remoteCapabilitySessionID == entry.snapshot.sessionID)
      else { return nil }
      entry.remoteToolRevision &+= 1
      entry.remoteToolSnapshot = snapshot
      entries[paneContentID] = entry
      return (entry.remoteToolRevision, entry.remoteToolHandler)
    }
    if let publication { publication.1?(publication.0, snapshot) }
  }

  static func waitForAuthentication(
    diagnosticHandler: (SSHRemoteCapabilityDiagnosticEvent) -> Void,
    authenticate: () async throws -> Void
  ) async throws {
    let start = ContinuousClock.now
    func emit(
      _ result: SSHRemoteCapabilityDiagnosticResult,
      diagnostic: SSHRemoteCapabilityDiagnostic? = nil
    ) {
      diagnosticHandler(
        SSHRemoteCapabilityDiagnosticEvent(
          operation: .waitForAuthentication, role: nil, state: .notStarted, result: result,
          diagnostic: diagnostic,
          durationMilliseconds: result == .started
            ? nil
            : SSHRemoteHelperBootstrapCoordinator.elapsedMilliseconds(since: start)))
    }
    emit(.started)
    do {
      try await authenticate()
      try Task.checkCancellation()
      emit(.succeeded)
    } catch {
      let cancelled = error is CancellationError || Task.isCancelled
      emit(
        cancelled ? .cancelled : .failed, diagnostic: cancelled ? nil : Self.diagnostic(for: error))
      throw error
    }
  }

  private func run(
    paneContentID: PaneContentID,
    processGeneration: SSHProcessGeneration,
    generation: SSHCapabilityConnectionGeneration,
    remoteCWDChannel: SSHRemoteCWDChannel,
    ownedConnection: SSHOwnedConnection? = nil,
    launchIdentity: SSHPaneLaunchIdentity,
    environment: [String: String]
  ) async {
    do {
      if let ownedConnection {
        try await Self.waitForAuthentication(
          diagnosticHandler: {
            self.emitDiagnostic($0, paneContentID: paneContentID, generation: generation)
          },
          authenticate: {
            try await ownedConnection.waitUntilAuthenticated(environment: environment)
          })
      }
      advance(
        .evaluationStarted(paneContentID: paneContentID, generation: generation),
        paneContentID: paneContentID,
        generation: generation
      )
      let resolutionStart = ContinuousClock.now
      emitDiagnostic(
        SSHRemoteCapabilityDiagnosticEvent(
          operation: .resolveProfileContract,
          role: nil,
          state: .evaluating,
          result: .started
        ),
        paneContentID: paneContentID,
        generation: generation
      )
      let contract: SSHCapabilityResolvedContract
      do {
        contract = try await resolver.resolve(
          paneContentID: paneContentID,
          generation: generation,
          launchIdentity: launchIdentity,
          capturedEnvironment: environment
        )
        emitDiagnostic(
          SSHRemoteCapabilityDiagnosticEvent(
            operation: .resolveProfileContract,
            role: nil,
            state: .evaluating,
            result: .succeeded,
            durationMilliseconds: SSHRemoteHelperBootstrapCoordinator.elapsedMilliseconds(
              since: resolutionStart)
          ),
          paneContentID: paneContentID,
          generation: generation
        )
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        emitDiagnostic(
          SSHRemoteCapabilityDiagnosticEvent(
            operation: .resolveProfileContract,
            role: nil,
            state: .evaluating,
            result: .failed,
            diagnostic: Self.diagnostic(for: error),
            durationMilliseconds: SSHRemoteHelperBootstrapCoordinator.elapsedMilliseconds(
              since: resolutionStart)
          ),
          paneContentID: paneContentID,
          generation: generation
        )
        throw error
      }
      let executor = SSHRemoteHelperAdapterExecutor(
        contract: contract, adapter: processAdapter, ownedConnection: ownedConnection)
      let bootstrap = try await SSHRemoteHelperBootstrapCoordinator(
        bundleRootURL: bundleRootURL,
        executor: executor,
        allowVerifiedIntegrationReuse: {
          if case .profile = launchIdentity { true } else { false }
        }(),
        diagnosticHandler: { [weak self] event in
          self?.acceptHelperDiagnosticEvent(
            event,
            paneContentID: paneContentID,
            generation: generation
          )
        }
      ).start()
      let commentDiagnosticSink = lock.withLock {
        entries[paneContentID]?.generation == generation
          ? entries[paneContentID]?.remoteToolDiagnosticHandler : nil
      }
      let store = SSHRemoteCapabilityStore(
        paneContentID: paneContentID,
        processGeneration: processGeneration,
        generation: generation,
        remoteCWDChannel: remoteCWDChannel,
        launchIdentity: launchIdentity,
        bootstrapResult: bootstrap,
        snapshotHandler: { [weak self] snapshot in self?.accept(snapshot) },
        remoteCWDHandler: { [weak self] transition in
          self?.acceptRemoteCWD(
            transition,
            paneContentID: paneContentID,
            processGeneration: processGeneration,
            generation: generation
          )
        },
        remoteCommentHandler: { [weak self] request in
          await self?.receiveRemoteComment(
            request, paneContentID: paneContentID, generation: generation)
            ?? .rejected("tool_unavailable")
        },
        remoteToolHandler: { [weak self] snapshot in
          self?.acceptRemoteTools(snapshot, paneContentID: paneContentID, generation: generation)
        },
        remoteToolDiagnosticHandler: { [weak self] event in
          if event.operation == .nvimComment, let commentDiagnosticSink {
            commentDiagnosticSink(event)
            return
          }
          self?.acceptRemoteToolDiagnostic(
            event, paneContentID: paneContentID, generation: generation)
        }
      )
      guard install(store, paneContentID: paneContentID, generation: generation) else {
        await store.end()
        return
      }
      try await store.start()
    } catch is CancellationError {
      return
    } catch {
      fail(
        paneContentID: paneContentID,
        generation: generation,
        diagnostic: Self.diagnostic(for: error)
      )
    }
  }

  private func install(
    _ store: SSHRemoteCapabilityStore,
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration
  ) -> Bool {
    lock.withLock {
      guard var entry = entries[paneContentID], entry.generation == generation else {
        return false
      }
      entry.store = store
      entries[paneContentID] = entry
      return true
    }
  }

  private func advance(
    _ event: SSHRemoteCapabilityEvent,
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration
  ) {
    let publication = lock.withLock {
      () -> (SSHRemoteCapabilitySnapshot, @Sendable (SSHRemoteCapabilitySnapshot) -> Void)? in
      guard var entry = entries[paneContentID], entry.generation == generation,
        let next = SSHRemoteCapabilityReducer.reduce(entry.snapshot, event: event)
      else { return nil }
      entry.snapshot = next
      entries[paneContentID] = entry
      return (next, entry.handler)
    }
    if let publication {
      publication.1(publication.0)
    }
  }

  private func accept(_ snapshot: SSHRemoteCapabilitySnapshot) {
    let handlers = lock.withLock {
      () -> (
        @Sendable (SSHRemoteCapabilitySnapshot) -> Void,
        @Sendable (SSHRemoteCapabilityDiagnosticEvent) -> Void,
        (@Sendable (SSHRemoteCWDStoreTransition) -> Void)?,
        SSHRemoteCWDStoreTransition?
      )? in
      guard var entry = entries[snapshot.paneContentID], entry.generation == snapshot.generation,
        Self.stateRank(snapshot.state) >= Self.stateRank(entry.snapshot.state)
      else { return nil }
      entry.snapshot = snapshot
      entries[snapshot.paneContentID] = entry
      let clear =
        snapshot.state == .degraded || snapshot.state == .ended
        ? SSHRemoteCWDStoreTransition(
          revision: UInt64.max,
          paneContentID: snapshot.paneContentID,
          processGeneration: entry.processGeneration,
          capabilityGeneration: entry.generation,
          remoteCapabilitySessionID: snapshot.sessionID,
          channel: entry.remoteCWDChannel,
          launchIdentity: entry.launchIdentity,
          snapshot: nil,
          diagnostic: .cleared
        ) : nil
      return (
        entry.handler, entry.diagnosticHandler, clear == nil ? nil : entry.remoteCWDHandler, clear
      )
    }
    if let clear = handlers?.3 { handlers?.2?(clear) }
    handlers?.0(snapshot)
    guard let handlers else { return }
    let result: SSHRemoteCapabilityDiagnosticResult
    switch snapshot.state {
    case .ready: result = .succeeded
    case .degraded: result = .degraded
    case .unavailable: result = .failed
    case .ended: result = .ended
    default: return
    }
    handlers.1(
      SSHRemoteCapabilityDiagnosticEvent(
        operation: .sessionTransition,
        role: nil,
        state: snapshot.state,
        result: result,
        diagnostic: snapshot.diagnostic,
        protocolCategory: snapshot.summary?.protocolCategory,
        helperVersionCategory: snapshot.summary?.helperVersionCategory,
        capabilityCount: snapshot.summary?.capabilities.count
      ))
  }

  private func acceptRemoteCWD(
    _ transition: SSHRemoteCWDStoreTransition,
    paneContentID: PaneContentID,
    processGeneration: SSHProcessGeneration,
    generation: SSHCapabilityConnectionGeneration
  ) {
    let handler = lock.withLock { () -> (@Sendable (SSHRemoteCWDStoreTransition) -> Void)? in
      guard let entry = entries[paneContentID],
        entry.processGeneration == processGeneration,
        entry.generation == generation,
        entry.snapshot.state == .ready,
        transition.paneContentID == paneContentID,
        transition.processGeneration == processGeneration,
        transition.capabilityGeneration == generation,
        transition.channel.authenticates(entry.remoteCWDChannel),
        transition.launchIdentity == entry.launchIdentity,
        transition.remoteCapabilitySessionID == entry.snapshot.sessionID
      else {
        return nil
      }
      return entry.remoteCWDHandler
    }
    handler?(transition)
  }

  private func acceptHelperDiagnosticEvent(
    _ event: SSHRemoteCapabilityDiagnosticEvent,
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration
  ) {
    if event.result == .started {
      let transition: SSHRemoteCapabilityEvent?
      switch event.role {
      case .probe:
        transition = .probeStarted(paneContentID: paneContentID, generation: generation)
      case .upload, .bootstrap, .cleanup:
        transition = .bootstrapStarted(paneContentID: paneContentID, generation: generation)
      case .primary, .filesystem:
        advance(
          .bootstrapStarted(paneContentID: paneContentID, generation: generation),
          paneContentID: paneContentID,
          generation: generation
        )
        transition = .helperStartBegan(paneContentID: paneContentID, generation: generation)
      case .git, .none:
        transition = nil
      }
      if let transition {
        advance(transition, paneContentID: paneContentID, generation: generation)
      }
    }
    emitDiagnostic(event, paneContentID: paneContentID, generation: generation)
  }

  private func emitDiagnostic(
    _ event: SSHRemoteCapabilityDiagnosticEvent,
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration
  ) {
    let handler = lock.withLock { () -> (@Sendable (SSHRemoteCapabilityDiagnosticEvent) -> Void)? in
      guard let entry = entries[paneContentID], entry.generation == generation,
        !generation.isEnded
      else { return nil }
      return entry.diagnosticHandler
    }
    handler?(event)
  }

  private static func stateRank(_ state: SSHRemoteCapabilityState) -> Int {
    switch state {
    case .notStarted: 0
    case .evaluating: 1
    case .probing: 2
    case .bootstrapping: 3
    case .startingHelper: 4
    case .ready, .unavailable: 5
    case .degraded: 6
    case .ended: 7
    }
  }

  private func fail(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration,
    diagnostic: SSHRemoteCapabilityDiagnostic
  ) {
    let alreadyUnavailable = lock.withLock {
      entries[paneContentID]?.generation == generation
        && entries[paneContentID]?.snapshot.state == .unavailable
    }
    guard !alreadyUnavailable else { return }
    advance(
      .failedBeforeReady(
        paneContentID: paneContentID,
        generation: generation,
        diagnostic: diagnostic
      ),
      paneContentID: paneContentID,
      generation: generation
    )
    emitDiagnostic(
      SSHRemoteCapabilityDiagnosticEvent(
        operation: .sessionTransition,
        role: nil,
        state: .unavailable,
        result: .failed,
        diagnostic: diagnostic
      ),
      paneContentID: paneContentID,
      generation: generation
    )
  }

  static func diagnostic(for error: Error) -> SSHRemoteCapabilityDiagnostic {
    switch error {
    case SSHCapabilityLaunchResolverError.generationAlreadyResolved,
      SSHCapabilityLaunchResolverError.generationIdentityMismatch,
      SSHCapabilityLaunchResolverError.generationEnded:
      return .staleGeneration
    case SSHRemoteHelperBootstrapError.invalidLocalManifest:
      return .invalidLocalManifest
    case SSHRemoteHelperBootstrapError.unsupportedPlatform:
      return .unsupportedPlatform
    case SSHRemoteHelperBootstrapError.localProcessLaunchFailure:
      return .localProcessLaunchFailure
    case SSHRemoteHelperBootstrapError.preHandshakeUnavailable:
      return .preHandshakeUnavailable
    default:
      return .localProcessLaunchFailure
    }
  }
}

extension TerminalRuntimeRegistry {
  public func bindSSHRemoteCapabilityTransitionHandler(
    _ handler: (@MainActor (PaneContentID, SSHRemoteCapabilitySnapshot) -> Void)?
  ) {
    sshRemoteCapabilityTransitionHandler = handler
  }

  public func sshRemoteCapabilitySnapshot(
    for paneContentID: PaneContentID
  ) -> SSHRemoteCapabilitySnapshot? {
    sshRemoteCapabilitySnapshots[paneContentID]
  }

  public func bindSSHRemoteCWDTransitionHandler(
    _ handler: (@MainActor (PaneContentID, SSHRemoteCWDSnapshot?) -> Void)?
  ) {
    sshRemoteCWDTransitionHandler = handler
  }

  public func sshRemoteCWDSnapshot(for paneContentID: PaneContentID) -> SSHRemoteCWDSnapshot? {
    sshRemoteCWDSnapshots[paneContentID]
  }

  internal func startSSHRemoteCapability(
    for paneContentID: PaneContentID,
    binding: SSHRemoteCWDProcessBinding
  ) {
    endSSHRemoteCapability(for: paneContentID)
    guard let runtime = sshRemoteCapabilityRuntime, let channel = binding.channel else { return }
    let generation = SSHCapabilityConnectionGeneration()
    sshRemoteCapabilityGenerations[paneContentID] = generation
    attachSSHStartupCapability(for: paneContentID, generation: generation)
    remoteToolPublicationRevisions[paneContentID] = nil
    remoteToolTransitionRevisions[paneContentID] = nil
    let initial = SSHRemoteCapabilitySnapshot(
      paneContentID: paneContentID,
      generation: generation
    )
    applySSHRemoteCapabilitySnapshot(initial)
    let snapshotHandler: @Sendable (SSHRemoteCapabilitySnapshot) -> Void = { [weak self] snapshot in
      Task { @MainActor [weak self] in
        self?.applySSHRemoteCapabilitySnapshot(snapshot)
      }
    }
    let diagnosticHandler: @Sendable (SSHRemoteCapabilityDiagnosticEvent) -> Void = {
      [weak self] event in
      Task { @MainActor [weak self] in
        self?.recordSSHRemoteCapabilityDiagnostic(
          event,
          paneContentID: paneContentID,
          generation: generation
        )
      }
    }
    let remoteCWDHandler: @Sendable (SSHRemoteCWDStoreTransition) -> Void = {
      [weak self] transition in
      Task { @MainActor [weak self] in
        self?.applySSHRemoteCWDSnapshot(
          transition,
          paneContentID: paneContentID,
          binding: binding,
          generation: generation
        )
      }
    }
    if let bindingRuntime = runtime as? any SSHRemoteCapabilityBindingRuntimeManaging {
      bindingRuntime.start(
        paneContentID: paneContentID,
        processGeneration: binding.processGeneration,
        generation: generation,
        remoteCWDChannel: channel,
        ownedConnection: binding.ownedConnection,
        launchIdentity: binding.launchIdentity,
        environment: binding.capabilityEnvironment,
        snapshotHandler: snapshotHandler,
        remoteCWDHandler: remoteCWDHandler,
        diagnosticHandler: diagnosticHandler
      )
    } else {
      runtime.start(
        paneContentID: paneContentID,
        generation: generation,
        launchIdentity: binding.launchIdentity,
        environment: binding.capabilityEnvironment,
        snapshotHandler: snapshotHandler,
        diagnosticHandler: diagnosticHandler
      )
    }
    if let toolRuntime = runtime as? any SSHRemoteToolRuntimeManaging {
      toolRuntime.bindRemoteCommentHandler(for: paneContentID, generation: generation) {
        [weak self] request in
        await self?.receiveRemoteComment(request, generation: generation)
          ?? .rejected("tool_unavailable")
      }
      toolRuntime.bindRemoteToolDiagnosticHandler(for: paneContentID, generation: generation) {
        [weak self] event in
        Task { @MainActor [weak self] in
          self?.recordRemoteToolDiagnostic(
            event, paneContentID: paneContentID, generation: generation)
        }
      }
      toolRuntime.bindRemoteToolTransitionHandler(for: paneContentID, generation: generation) {
        [weak self] revision, snapshot in
        Task { @MainActor [weak self] in
          self?.applyRemoteToolSnapshot(
            snapshot, revision: revision, for: paneContentID, generation: generation)
        }
      }
    }
  }

  @discardableResult
  public func retrySSHRemoteCapability(for paneContentID: PaneContentID) -> Bool {
    guard canRetrySSHRemoteCapability(for: paneContentID) else { return false }
    return replaceSSHRemoteCapability(for: paneContentID)
  }

  public func canRetrySSHRemoteCapability(for paneContentID: PaneContentID) -> Bool {
    guard let snapshot = sshRemoteCapabilitySnapshots[paneContentID],
      snapshot.state == .unavailable || snapshot.state == .degraded,
      let binding = sshRemoteCWDBindings[paneContentID],
      let process = sshProcessLifecycleStore.snapshot(for: paneContentID),
      process.generation == binding.processGeneration,
      process.state == .launching || process.state == .running
    else { return false }
    return true
  }

  @discardableResult
  internal func replaceSSHRemoteCapability(for paneContentID: PaneContentID) -> Bool {
    guard let binding = sshRemoteCWDBindings[paneContentID],
      let process = sshProcessLifecycleStore.snapshot(for: paneContentID),
      process.generation == binding.processGeneration,
      process.state == .launching || process.state == .running
    else {
      return false
    }
    startSSHRemoteCapability(for: paneContentID, binding: binding)
    return true
  }

  internal func endSSHRemoteCapability(for paneContentID: PaneContentID) {
    if sshRemoteCapabilityGenerations[paneContentID] != nil {
      recordRemoteToolDiagnosticTrace(
        .init(
          operation: .invalidate, result: .invalidated,
          reason: .owningEnded, count: remoteToolSnapshots[paneContentID]?.registrations.count ?? 0)
      )
    }
    clearSSHRemoteCWD(for: paneContentID)
    clearRemoteToolSnapshot(for: paneContentID)
    guard let generation = sshRemoteCapabilityGenerations.removeValue(forKey: paneContentID) else {
      return
    }
    let current = SSHRemoteCapabilitySnapshot(paneContentID: paneContentID, generation: generation)
    let ended = sshRemoteCapabilityRuntime?.end(paneContentID: paneContentID, generation: generation)
      ?? SSHRemoteCapabilityReducer.reduce(current, event: .owningEnded(paneContentID: paneContentID, generation: generation))
      ?? current
    generation.markEnded()
    sshRemoteCapabilitySnapshots[paneContentID] = ended
    updateSSHStartupCapability(ended)
    sshRemoteCapabilityTransitionHandler?(paneContentID, ended)
    recordOwnedSSHRemoteCapabilityEnd(paneContentID: paneContentID)
  }

  internal func applySSHRemoteCapabilitySnapshot(_ snapshot: SSHRemoteCapabilitySnapshot) {
    guard sshRemoteCapabilityGenerations[snapshot.paneContentID] == snapshot.generation else {
      return
    }
    if snapshot.state == .degraded || snapshot.state == .ended || snapshot.state == .unavailable {
      clearSSHRemoteCWD(for: snapshot.paneContentID)
      clearRemoteToolSnapshot(for: snapshot.paneContentID)
    }
    sshRemoteCapabilitySnapshots[snapshot.paneContentID] = snapshot
    updateSSHStartupCapability(snapshot)
    sshRemoteCapabilityTransitionHandler?(snapshot.paneContentID, snapshot)
    if snapshot.state == .ready,
      let pending = pendingRemoteToolSnapshots.removeValue(forKey: snapshot.paneContentID)
    {
      applyRemoteToolSnapshot(
        pending.snapshot, revision: pending.revision,
        for: snapshot.paneContentID, generation: pending.generation)
    }
    if snapshot.state == .ready,
      let pending = pendingSSHRemoteCWDTransitions.removeValue(forKey: snapshot.paneContentID)
    {
      applySSHRemoteCWDSnapshot(
        pending.transition,
        paneContentID: snapshot.paneContentID,
        binding: pending.binding,
        generation: pending.generation
      )
    }
  }

  internal func applySSHRemoteCWDSnapshot(
    _ transition: SSHRemoteCWDStoreTransition,
    paneContentID: PaneContentID,
    binding: SSHRemoteCWDProcessBinding,
    generation: SSHCapabilityConnectionGeneration
  ) {
    guard let currentBinding = sshRemoteCWDBindings[paneContentID],
      currentBinding.processGeneration == binding.processGeneration,
      let channel = binding.channel, currentBinding.channel?.authenticates(channel) == true,
      currentBinding.launchIdentity == binding.launchIdentity,
      sshRemoteCapabilityGenerations[paneContentID] == generation,
      transition.paneContentID == paneContentID,
      transition.processGeneration == binding.processGeneration,
      transition.capabilityGeneration == generation,
      transition.channel.authenticates(channel),
      transition.launchIdentity == binding.launchIdentity,
      let capabilitySnapshot = sshRemoteCapabilitySnapshots[paneContentID],
      transition.revision
        > max(
          sshRemoteCWDTransitionRevisions[paneContentID, default: 0],
          pendingSSHRemoteCWDTransitions[paneContentID]?.transition.revision ?? 0
        )
    else {
      return
    }
    guard capabilitySnapshot.state == .ready else {
      switch capabilitySnapshot.state {
      case .notStarted, .evaluating, .probing, .bootstrapping, .startingHelper:
        pendingSSHRemoteCWDTransitions[paneContentID] = PendingSSHRemoteCWDTransition(
          transition: transition,
          binding: binding,
          generation: generation
        )
      case .ready, .unavailable, .degraded, .ended:
        break
      }
      return
    }
    guard transition.remoteCapabilitySessionID == capabilitySnapshot.sessionID else {
      return
    }
    pendingSSHRemoteCWDTransitions[paneContentID] = nil
    sshRemoteCWDTransitionRevisions[paneContentID] = transition.revision
    sshRemoteCWDSnapshots[paneContentID] = transition.snapshot
    applySSHStartupEvent(
      transition.snapshot == nil ? .directoryTrackingCleared : .directoryTrackingAccepted,
      for: paneContentID)
    sshRemoteCWDTransitionHandler?(paneContentID, transition.snapshot)
    recordSSHRemoteCWDTransition(
      paneContentID: paneContentID,
      result: transition.snapshot == nil ? .unavailable : .available,
      diagnostic: transition.diagnostic
    )
  }

  internal func clearSSHRemoteCWD(for paneContentID: PaneContentID) {
    let hadSnapshot = sshRemoteCWDSnapshots[paneContentID] != nil
    pendingSSHRemoteCWDTransitions[paneContentID] = nil
    sshRemoteCWDSnapshots[paneContentID] = nil
    applySSHStartupEvent(.directoryTrackingCleared, for: paneContentID)
    sshRemoteCWDTransitionRevisions[paneContentID] = nil
    sshRemoteCWDTransitionHandler?(paneContentID, nil)
    if hadSnapshot {
      recordSSHRemoteCWDTransition(
        paneContentID: paneContentID,
        result: .unavailable,
        diagnostic: .cleared
      )
    }
  }
}
