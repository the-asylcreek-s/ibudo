import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore

public protocol SSHRemoteCapabilityRuntimeManaging: Sendable {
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

public final class SSHRemoteCapabilityRuntimeCoordinator: SSHRemoteCapabilityRuntimeManaging,
  @unchecked Sendable
{
  private struct Entry {
    let generation: SSHCapabilityConnectionGeneration
    let handler: @Sendable (SSHRemoteCapabilitySnapshot) -> Void
    let diagnosticHandler: @Sendable (SSHRemoteCapabilityDiagnosticEvent) -> Void
    var snapshot: SSHRemoteCapabilitySnapshot
    var task: Task<Void, Never>?
    var store: SSHRemoteCapabilityStore?
  }

  private let bundleRootURL: URL
  private let resolver: SSHCapabilityLaunchResolver
  private let processAdapter: SSHCapabilityProcessAdapter
  private let temporaryDirectoryURL: URL
  private let systemConfigURL: URL
  private let lock = NSLock()
  private var entries: [PaneContentID: Entry] = [:]

  public init(
    bundleRootURL: URL,
    resolver: SSHCapabilityLaunchResolver = SSHCapabilityLaunchResolver(),
    processAdapter: SSHCapabilityProcessAdapter = SSHCapabilityProcessAdapter(),
    temporaryDirectoryURL: URL = FileManager.default.temporaryDirectory,
    systemConfigURL: URL = URL(filePath: "/etc/ssh/ssh_config")
  ) {
    self.bundleRootURL = bundleRootURL
    self.resolver = resolver
    self.processAdapter = processAdapter
    self.temporaryDirectoryURL = temporaryDirectoryURL
    self.systemConfigURL = systemConfigURL
  }

  public func start(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration,
    launchIdentity: SSHPaneLaunchIdentity,
    environment: [String: String],
    snapshotHandler: @escaping @Sendable (SSHRemoteCapabilitySnapshot) -> Void,
    diagnosticHandler: @escaping @Sendable (SSHRemoteCapabilityDiagnosticEvent) -> Void
  ) {
    let snapshot = SSHRemoteCapabilitySnapshot(
      paneContentID: paneContentID,
      generation: generation
    )
    lock.withLock {
      entries[paneContentID] = Entry(
        generation: generation,
        handler: snapshotHandler,
        diagnosticHandler: diagnosticHandler,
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
        generation: generation,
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

  private func run(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration,
    launchIdentity: SSHPaneLaunchIdentity,
    environment: [String: String]
  ) async {
    do {
      advance(
        .evaluationStarted(paneContentID: paneContentID, generation: generation),
        paneContentID: paneContentID,
        generation: generation
      )
      let evaluationStart = ContinuousClock.now
      emitDiagnostic(
        SSHRemoteCapabilityDiagnosticEvent(
          operation: .evaluateConfiguration,
          role: .evaluation,
          state: .evaluating,
          result: .started
        ),
        paneContentID: paneContentID,
        generation: generation
      )
      let homeURL = environment["HOME"].map { URL(filePath: $0, directoryHint: .isDirectory) }
      let contract: SSHCapabilityResolvedContract
      do {
        contract = try await resolver.resolve(
          paneContentID: paneContentID,
          generation: generation,
          launchIdentity: launchIdentity,
          userConfigURL: homeURL?.appending(path: ".ssh/config"),
          systemConfigURL: systemConfigURL,
          capturedEnvironment: environment,
          temporaryDirectoryURL: temporaryDirectoryURL
        )
        emitDiagnostic(
          SSHRemoteCapabilityDiagnosticEvent(
            operation: .evaluateConfiguration,
            role: .evaluation,
            state: .evaluating,
            result: .succeeded,
            durationMilliseconds: SSHRemoteHelperBootstrapCoordinator.elapsedMilliseconds(
              since: evaluationStart)
          ),
          paneContentID: paneContentID,
          generation: generation
        )
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        emitDiagnostic(
          SSHRemoteCapabilityDiagnosticEvent(
            operation: .evaluateConfiguration,
            role: .evaluation,
            state: .evaluating,
            result: .failed,
            diagnostic: Self.diagnostic(for: error),
            durationMilliseconds: SSHRemoteHelperBootstrapCoordinator.elapsedMilliseconds(
              since: evaluationStart)
          ),
          paneContentID: paneContentID,
          generation: generation
        )
        throw error
      }
      let executor = SSHRemoteHelperAdapterExecutor(contract: contract, adapter: processAdapter)
      let bootstrap = try await SSHRemoteHelperBootstrapCoordinator(
        bundleRootURL: bundleRootURL,
        executor: executor,
        diagnosticHandler: { [weak self] event in
          self?.acceptHelperDiagnosticEvent(
            event,
            paneContentID: paneContentID,
            generation: generation
          )
        }
      ).start()
      let store = SSHRemoteCapabilityStore(
        paneContentID: paneContentID,
        generation: generation,
        bootstrapResult: bootstrap,
        snapshotHandler: { [weak self] snapshot in self?.accept(snapshot) }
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
        @Sendable (SSHRemoteCapabilityDiagnosticEvent) -> Void
      )? in
      guard var entry = entries[snapshot.paneContentID], entry.generation == snapshot.generation,
        Self.stateRank(snapshot.state) >= Self.stateRank(entry.snapshot.state)
      else { return nil }
      entry.snapshot = snapshot
      entries[snapshot.paneContentID] = entry
      return (entry.handler, entry.diagnosticHandler)
    }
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
      case .evaluation, .none:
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
      guard let entry = entries[paneContentID], entry.generation == generation else { return nil }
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
    case SSHCapabilityLaunchResolverError.unsupportedMatchExec:
      return .unsupportedMatchExec
    case SSHCapabilityLaunchResolverError.unsupportedDynamicInclude:
      return .unsupportedDynamicInclude
    case SSHCapabilityLaunchResolverError.unsupportedDynamicMatch:
      return .unsupportedDynamicMatch
    case SSHCapabilityLaunchResolverError.effectiveProxyUnsupported:
      return .unsupportedProxyConfiguration
    case SSHCapabilityLaunchResolverError.manualConfigDrift:
      return .manualConfigDrift
    case SSHCapabilityLaunchResolverError.generationAlreadyResolved,
      SSHCapabilityLaunchResolverError.generationIdentityMismatch,
      SSHCapabilityLaunchResolverError.generationEnded:
      return .staleGeneration
    case SSHRemoteHelperBootstrapError.invalidLocalManifest:
      return .invalidLocalManifest
    case SSHRemoteHelperBootstrapError.unsupportedPlatform:
      return .unsupportedPlatform
    case SSHRemoteHelperBootstrapError.manualConfigDrift:
      return .manualConfigDrift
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

  internal func startSSHRemoteCapability(
    for request: SSHTerminalPreparationRequest
  ) {
    endSSHRemoteCapability(for: request.paneContentID)
    guard let runtime = sshRemoteCapabilityRuntime else { return }
    let generation = SSHCapabilityConnectionGeneration()
    sshRemoteCapabilityGenerations[request.paneContentID] = generation
    let initial = SSHRemoteCapabilitySnapshot(
      paneContentID: request.paneContentID,
      generation: generation
    )
    applySSHRemoteCapabilitySnapshot(initial)
    runtime.start(
      paneContentID: request.paneContentID,
      generation: generation,
      launchIdentity: request.launchIdentity,
      environment: request.environment,
      snapshotHandler: { [weak self] snapshot in
        Task { @MainActor [weak self] in
          self?.applySSHRemoteCapabilitySnapshot(snapshot)
        }
      },
      diagnosticHandler: { [weak self] event in
        Task { @MainActor [weak self] in
          self?.recordSSHRemoteCapabilityDiagnostic(
            event,
            paneContentID: request.paneContentID,
            generation: generation
          )
        }
      }
    )
  }

  internal func endSSHRemoteCapability(for paneContentID: PaneContentID) {
    guard let generation = sshRemoteCapabilityGenerations[paneContentID] else { return }
    guard let runtime = sshRemoteCapabilityRuntime else { return }
    applySSHRemoteCapabilitySnapshot(
      runtime.end(paneContentID: paneContentID, generation: generation)
    )
    recordSSHRemoteCapabilityDiagnostic(
      SSHRemoteCapabilityDiagnosticEvent(
        operation: .sessionTransition,
        role: nil,
        state: .ended,
        result: .ended
      ),
      paneContentID: paneContentID,
      generation: generation
    )
    sshRemoteCapabilityGenerations[paneContentID] = nil
  }

  internal func applySSHRemoteCapabilitySnapshot(_ snapshot: SSHRemoteCapabilitySnapshot) {
    guard sshRemoteCapabilityGenerations[snapshot.paneContentID] == snapshot.generation else {
      return
    }
    sshRemoteCapabilitySnapshots[snapshot.paneContentID] = snapshot
    sshRemoteCapabilityTransitionHandler?(snapshot.paneContentID, snapshot)
  }
}
