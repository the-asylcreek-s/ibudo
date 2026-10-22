import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore

public struct SSHRemoteCWDStoreTransition: Sendable {
  public let revision: UInt64
  public let paneContentID: PaneContentID
  public let processGeneration: SSHProcessGeneration
  public let capabilityGeneration: SSHCapabilityConnectionGeneration
  public let remoteCapabilitySessionID: String?
  public let channel: SSHRemoteCWDChannel
  public let launchIdentity: SSHPaneLaunchIdentity
  public let snapshot: SSHRemoteCWDSnapshot?
  public let diagnostic: SSHRemoteCWDDiagnosticCode

  public init(
    revision: UInt64,
    paneContentID: PaneContentID,
    processGeneration: SSHProcessGeneration,
    capabilityGeneration: SSHCapabilityConnectionGeneration,
    remoteCapabilitySessionID: String?,
    channel: SSHRemoteCWDChannel,
    launchIdentity: SSHPaneLaunchIdentity,
    snapshot: SSHRemoteCWDSnapshot?,
    diagnostic: SSHRemoteCWDDiagnosticCode
  ) {
    self.revision = revision
    self.paneContentID = paneContentID
    self.processGeneration = processGeneration
    self.capabilityGeneration = capabilityGeneration
    self.remoteCapabilitySessionID = remoteCapabilitySessionID
    self.channel = channel
    self.launchIdentity = launchIdentity
    self.snapshot = snapshot
    self.diagnostic = diagnostic
  }
}

public actor SSHRemoteCapabilityStore {
  internal let paneContentID: PaneContentID
  internal let processGeneration: SSHProcessGeneration
  internal let generation: SSHCapabilityConnectionGeneration
  private let remoteCWDChannel: SSHRemoteCWDChannel
  internal let launchIdentity: SSHPaneLaunchIdentity?
  internal var uploadFactory: (@Sendable (SSHUploadHelperCommand) async throws -> any SSHRemoteHelperStreamingHandle)?
  internal var gitFactory: (@Sendable () async throws -> SSHRemoteGitTransport)?
  internal var gitRepositories:
    [String: (
      binding: GitRemoteRepositoryBinding, receipt: GitRemoteExecutionReceipt,
      channelRevision: UInt64
    )] = [:]
  internal var gitStart: Task<SSHRemoteGitTransport, Error>?
  internal var gitChannelRevision: UInt64 = 0
  internal var githubContexts: [String: (repository: String, root: String, revision: UInt64)] = [:]
  private let primary: SSHRemoteCapabilityProtocolTransport
  internal let filesystem: SSHRemoteCapabilityProtocolTransport
  private let snapshotHandler: @Sendable (SSHRemoteCapabilitySnapshot) -> Void
  private let remoteCWDHandler: @Sendable (SSHRemoteCWDStoreTransition) -> Void
  private let sessionIdentifier: @Sendable () -> String
  private var markTransportsReady: (@Sendable () async -> Void)?
  private var monitorTasks: [Task<Void, Never>] = []
  public private(set) var remoteToolIngressAvailable = false
  public private(set) var snapshot: SSHRemoteCapabilitySnapshot
  public private(set) var remoteCWDSnapshot: SSHRemoteCWDSnapshot?
  private var remoteCWDReducerState: SSHRemoteCWDReducerState?
  private var remoteCWDConfigurationGeneration: UInt64?
  private var remoteCWDConfigurationEpoch: UInt64 = 0
  private var acceptsRemoteCWDEvents = false
  private var remoteCWDRevision: UInt64 = 0
  private let remoteCommentHandler: RemoteNvimCommentHandler
  private let remoteToolHandler: @Sendable (RemoteToolProviderSnapshot?) -> Void
  internal var remoteFilesContextRevision: UInt64 = 0
  internal var remoteToolBridge: RemoteToolBridge?
  private var remoteToolExpiryTask: Task<Void, Never>?
  private let remoteToolDiagnosticHandler: @Sendable (RemoteToolBridgeDiagnosticEvent) -> Void
  private var remoteToolDiagnostics = RemoteToolDiagnosticLifecycle()

  private enum RemoteFilesResource: Equatable {
    case tool(RemoteToolResourceIdentity)
    case shell(SSHRemoteCWDSnapshot?)
  }

  private func remoteFilesResource(at now: Date) -> RemoteFilesResource {
    if let tools = remoteToolBridge?.snapshot, tools.isFresh(at: now),
      tools.selectedResourceTool != nil
    {
      return .tool(tools.resourceIdentity)
    }
    return .shell(remoteCWDSnapshot)
  }

  private func receiveRemoteComment(_ request: RemoteNvimCommentRequest) async
    -> RemoteNvimCommentResult
  {
    guard !generation.isEnded, snapshot.state == .ready,
      let tools = remoteToolBridge?.snapshot, tools.isFresh(at: Date()),
      tools.address == request.address.session,
      tools.registrations.contains(where: request.matches), !Task.isCancelled
    else { return .rejected("stale_tool_identity") }
    return await remoteCommentHandler(request)
  }

  public init(
    paneContentID: PaneContentID,
    processGeneration: SSHProcessGeneration = SSHProcessGeneration(),
    generation: SSHCapabilityConnectionGeneration,
    remoteCWDChannel: SSHRemoteCWDChannel = SSHRemoteCWDChannel(),
    launchIdentity: SSHPaneLaunchIdentity? = nil,
    primary: SSHRemoteCapabilityProtocolTransport,
    filesystem: SSHRemoteCapabilityProtocolTransport,
    sessionIdentifier: @escaping @Sendable () -> String = { UUID().uuidString },
    snapshotHandler: @escaping @Sendable (SSHRemoteCapabilitySnapshot) -> Void = { _ in },
    remoteCWDHandler: @escaping @Sendable (SSHRemoteCWDStoreTransition) -> Void = { _ in },
    remoteCommentHandler: @escaping RemoteNvimCommentHandler = { _ in .rejected("tool_unavailable")
    },
    remoteToolHandler: @escaping @Sendable (RemoteToolProviderSnapshot?) -> Void = { _ in },
    remoteToolDiagnosticHandler: @escaping @Sendable (RemoteToolBridgeDiagnosticEvent) -> Void = {
      _ in
    }
  ) {
    self.paneContentID = paneContentID
    self.processGeneration = processGeneration
    self.generation = generation
    self.remoteCWDChannel = remoteCWDChannel
    self.launchIdentity = launchIdentity
    self.primary = primary
    self.filesystem = filesystem
    self.sessionIdentifier = sessionIdentifier
    self.snapshotHandler = snapshotHandler
    self.remoteCWDHandler = remoteCWDHandler
    self.remoteToolHandler = remoteToolHandler
    self.remoteCommentHandler = remoteCommentHandler
    self.remoteToolDiagnosticHandler = remoteToolDiagnosticHandler
    markTransportsReady = nil
    snapshot = SSHRemoteCapabilitySnapshot(
      paneContentID: paneContentID,
      generation: generation
    )
  }

  public init(
    paneContentID: PaneContentID,
    processGeneration: SSHProcessGeneration = SSHProcessGeneration(),
    generation: SSHCapabilityConnectionGeneration,
    remoteCWDChannel: SSHRemoteCWDChannel = SSHRemoteCWDChannel(),
    launchIdentity: SSHPaneLaunchIdentity? = nil,
    bootstrapResult: SSHRemoteHelperBootstrapResult,
    sessionIdentifier: @escaping @Sendable () -> String = { UUID().uuidString },
    snapshotHandler: @escaping @Sendable (SSHRemoteCapabilitySnapshot) -> Void = { _ in },
    remoteCWDHandler: @escaping @Sendable (SSHRemoteCWDStoreTransition) -> Void = { _ in },
    remoteCommentHandler: @escaping RemoteNvimCommentHandler = { _ in .rejected("tool_unavailable")
    },
    remoteToolHandler: @escaping @Sendable (RemoteToolProviderSnapshot?) -> Void = { _ in },
    remoteToolDiagnosticHandler: @escaping @Sendable (RemoteToolBridgeDiagnosticEvent) -> Void = {
      _ in
    }
  ) {
    self.paneContentID = paneContentID
    self.processGeneration = processGeneration
    self.generation = generation
    self.remoteCWDChannel = remoteCWDChannel
    self.launchIdentity = launchIdentity
    self.snapshotHandler = snapshotHandler
    self.remoteCWDHandler = remoteCWDHandler
    self.remoteToolHandler = remoteToolHandler
    self.remoteCommentHandler = remoteCommentHandler
    self.remoteToolDiagnosticHandler = remoteToolDiagnosticHandler
    self.sessionIdentifier = sessionIdentifier
    primary = SSHRemoteCapabilityProtocolTransport(
      paneContentID: paneContentID,
      generation: generation,
      transport: .primary,
      platform: bootstrapResult.selection.selection.platform,
      buildDigest: bootstrapResult.selection.selection.sha256,
      io: bootstrapResult.primary
    )
    filesystem = SSHRemoteCapabilityProtocolTransport(
      paneContentID: paneContentID,
      generation: generation,
      transport: .filesystem,
      platform: bootstrapResult.selection.selection.platform,
      buildDigest: bootstrapResult.selection.selection.sha256,
      io: bootstrapResult.filesystem
    )
    uploadFactory = bootstrapResult.startUpload
    if let startGit = bootstrapResult.startGit {
      gitFactory = {
        let io = try await startGit()
        let transport = SSHRemoteGitTransport(
          paneContentID: paneContentID, generation: generation,
          platform: bootstrapResult.selection.selection.platform,
          buildDigest: bootstrapResult.selection.selection.sha256, io: io)
        try await transport.start()
        return transport
      }
    }
    markTransportsReady = { await bootstrapResult.markTransportsReady() }
    snapshot = SSHRemoteCapabilitySnapshot(
      paneContentID: paneContentID,
      generation: generation
    )
  }

  public func start() async throws {
    transition(.evaluationStarted(paneContentID: paneContentID, generation: generation))
    transition(.probeStarted(paneContentID: paneContentID, generation: generation))
    transition(.bootstrapStarted(paneContentID: paneContentID, generation: generation))
    transition(.helperStartBegan(paneContentID: paneContentID, generation: generation))
    do {
      guard primary.processID != filesystem.processID,
        primary.processGroupID != filesystem.processGroupID
      else {
        throw SSHRemoteCapabilityTransportError.invalidRole
      }
      async let primaryCapabilities = primary.start()
      async let filesystemCapabilities = filesystem.start()
      let negotiatedCapabilities = Set(
        try await primaryCapabilities + filesystemCapabilities
      )
      let ingressAvailable =
        if negotiatedCapabilities.contains(.remoteToolIngress) {
          try await loadIngressAvailability()
        } else {
          false
        }
      let summaryCapabilities = SSHRemoteHelperCapability.allCases.filter {
        negotiatedCapabilities.contains($0)
          && ($0 != .remoteToolIngress || ingressAvailable)
      }
      let summary = try SSHRemoteCapabilitySessionSummary(
        protocolCategory: .version1,
        helperVersionCategory: .bundledCompatible,
        capabilities: summaryCapabilities
      )
      let remoteCapabilitySessionID = sessionIdentifier()
      transition(
        .becameReady(
          paneContentID: paneContentID,
          generation: generation,
          sessionID: remoteCapabilitySessionID,
          summary: summary
        ))
      if ingressAvailable {
        let address = RemoteToolSessionAddress(
          remoteCapabilitySessionID: remoteCapabilitySessionID,
          paneContentID: paneContentID.rawValue,
          connectionGeneration: UUID().uuidString
        )
        remoteToolBridge = RemoteToolBridge(address: address)
        let configurationStart = ContinuousClock.now
        emitRemoteToolDiagnostic(.init(operation: .configure, result: .started))
        do {
          try await primary.configureRemoteTools(
            address: address, channel: remoteCWDChannel,
            eventHandler: { [weak self] payload in await self?.receiveRemoteTools(payload) },
            commentHandler: { [weak self] request in
              await self?.receiveRemoteComment(request) ?? .rejected("tool_unavailable")
            },
            commentDiagnosticHandler: remoteToolDiagnosticHandler
          )
          if snapshot.state == .ready, !generation.isEnded {
            remoteToolHandler(remoteToolBridge?.snapshot)
            emitRemoteToolDiagnostic(
              .init(
                operation: .configure, result: .succeeded,
                reason: .configured,
                durationMilliseconds: Self.remoteToolDuration(since: configurationStart)))
          } else {
            clearRemoteTools(reason: .owningEnded)
          }
        } catch {
          emitRemoteToolDiagnostic(
            .init(
              operation: .configure, result: .unavailable,
              reason: .configurationFailed,
              durationMilliseconds: Self.remoteToolDuration(since: configurationStart)))
          clearRemoteTools(reason: .configurationFailed)
        }
      } else {
        emitRemoteToolDiagnostic(
          .init(operation: .configure, result: .unavailable, reason: .ingressUnavailable))
      }
      if let launchIdentity {
        remoteCWDConfigurationEpoch &+= 1
        let configurationEpoch = remoteCWDConfigurationEpoch
        if ingressAvailable {
          do {
            let configurationGeneration = try await primary.configureRemoteCWD(
              channel: remoteCWDChannel,
              eventHandler: { [weak self] event in
                await self?.receiveRemoteCWDEvent(
                  event,
                  remoteCapabilitySessionID: remoteCapabilitySessionID,
                  launchIdentity: launchIdentity
                )
              },
              failureHandler: { [weak self] in
                await self?.clearRemoteCWD(diagnostic: .configurationFailed)
              },
              configurationHandler: { [weak self] configurationGeneration in
                await self?.acceptRemoteCWDConfiguration(
                  configurationGeneration,
                  configurationEpoch: configurationEpoch
                )
              }
            )
            if remoteCWDConfigurationEpoch == configurationEpoch,
              snapshot.state == .ready, !generation.isEnded
            {
              remoteCWDConfigurationGeneration = configurationGeneration
              acceptsRemoteCWDEvents = true
            }
          } catch {
            if remoteCWDConfigurationEpoch == configurationEpoch {
              clearRemoteCWD(diagnostic: .configurationFailed)
            }
          }
        } else {
          clearRemoteCWD(diagnostic: .ingressUnavailable)
        }
      }
      if let markTransportsReady {
        self.markTransportsReady = nil
        await markTransportsReady()
      }
      monitorTasks = [
        Task { [weak self, primary] in
          let diagnostic = await primary.waitUntilClosed()
          guard !Task.isCancelled else { return }
          await self?.requiredTransportLost(.primary, diagnostic: diagnostic)
        },
        Task { [weak self, filesystem] in
          let diagnostic = await filesystem.waitUntilClosed()
          guard !Task.isCancelled else { return }
          await self?.requiredTransportLost(.filesystem, diagnostic: diagnostic)
        },
      ]
    } catch {
      await primary.end()
      await filesystem.end()
      transition(
        .failedBeforeReady(
          paneContentID: paneContentID,
          generation: generation,
          diagnostic: Self.startupDiagnostic(for: error)
        ))
      throw error
    }
  }

  public func request(
    channel: RemoteCapabilityChannel,
    requestID: RemoteCapabilityRequestID,
    payload: Data,
    deadline: Duration = .seconds(30)
  ) async throws -> RemoteCapabilityFrame {
    guard snapshot.state == .ready || snapshot.state == .degraded else {
      throw SSHRemoteCapabilityTransportError.transportClosed
    }
    switch channel {
    case .control:
      return try await primary.request(
        channel: channel,
        requestID: requestID,
        payload: payload,
        deadline: deadline
      )
    case .git, .remoteTool:
      throw RemoteCapabilityFrameValidationError.channelNotAllowed
    case .filesystem:
      return try await filesystem.request(
        channel: channel,
        requestID: requestID,
        payload: payload,
        deadline: deadline
      )
    }
  }

  public func ingressAvailable() {
    remoteToolIngressAvailable = true
  }

  public func ingressUnavailable() {
    clearRemoteTools(reason: .ingressUnavailable)
    remoteToolIngressAvailable = false
  }

  public func requiredTransportLost(
    _ transport: RemoteCapabilityTransport,
    diagnostic: SSHRemoteCapabilityDiagnostic
  ) async {
    if snapshot.state == .ready {
      transition(
        .requiredTransportFailed(
          paneContentID: paneContentID, generation: generation, diagnostic: diagnostic))
    }
    clearRemoteCWD()
    clearRemoteTools(reason: .transportLost)
    remoteToolIngressAvailable = false
    await primary.end()
    await filesystem.end()
    await endGit()
  }

  public func end() async {
    clearRemoteCWD()
    clearRemoteTools(reason: .owningEnded)
    transition(.owningEnded(paneContentID: paneContentID, generation: generation))
    remoteToolIngressAvailable = false
    generation.markEnded()
    for task in monitorTasks { task.cancel() }
    monitorTasks.removeAll()
    async let primaryEnd: Void = primary.gracefulEnd(deadline: .seconds(1))
    async let filesystemEnd: Void = filesystem.end()
    _ = await (primaryEnd, filesystemEnd)
    await endGit()
  }

  public func performRemoteToolAction(_ action: RemoteToolActionRequest) async throws {
    let started = ContinuousClock.now
    let operation: RemoteToolBridgeDiagnosticOperation =
      action.method == .selectTmux ? .selectTmux : .openNvim
    do {
      guard snapshot.state == .ready, !generation.isEnded, let bridge = remoteToolBridge else {
        throw RemoteToolBridgeError.unavailable
      }
      try bridge.validate(action)
      try await primary.performRemoteToolAction(action)
      guard snapshot.state == .ready, !generation.isEnded, let current = remoteToolBridge else {
        throw RemoteToolBridgeError.staleRegistration
      }
      try current.validate(action)
      emitRemoteToolDiagnostic(
        .init(
          operation: operation, result: .succeeded,
          reason: .actionCompleted, toolKind: action.address.toolKind,
          durationMilliseconds: Self.remoteToolDuration(since: started)))
    } catch {
      emitRemoteToolDiagnostic(
        .init(
          operation: operation, result: .rejected,
          reason: RemoteToolDiagnosticLifecycle.reason(for: error),
          toolKind: action.address.toolKind,
          durationMilliseconds: Self.remoteToolDuration(since: started)))
      throw error
    }
  }

  private func receiveRemoteTools(_ payload: Data) {
    guard snapshot.state == .ready, !generation.isEnded, remoteToolBridge != nil else { return }
    let previous = remoteToolBridge?.snapshot
    let now = Date()
    let previousResource = remoteFilesResource(at: now)
    do {
      try remoteToolBridge?.accept(payload, now: now)
      if let current = remoteToolBridge?.snapshot {
        if previousResource != remoteFilesResource(at: now) {
          remoteFilesContextRevision &+= 1
        }
        for event in remoteToolDiagnostics.snapshotEvents(
          previous: previous, current: current, now: Date())
        {
          remoteToolDiagnosticHandler(event)
        }
      }
      remoteToolHandler(remoteToolBridge?.snapshot)
      remoteToolExpiryTask?.cancel()
      let revision = remoteToolBridge?.snapshot?.revision
      remoteToolExpiryTask = Task { [weak self] in
        try? await Task.sleep(for: .seconds(15))
        guard !Task.isCancelled else { return }
        await self?.expireRemoteTools(revision: revision)
      }
    } catch {
      let reason = remoteToolBridge?.rejectionDiagnostic(for: payload) ?? .malformedSnapshot
      emitRemoteToolDiagnostic(
        .init(operation: .snapshotRejected, result: .rejected, reason: reason))
      clearRemoteTools(reason: reason)
    }
  }

  private func expireRemoteTools(revision: UInt64?) {
    guard remoteToolBridge?.snapshot?.revision == revision else { return }
    clearRemoteTools(reason: .heartbeatExpired)
  }

  private func clearRemoteTools(reason: RemoteToolBridgeDiagnosticReason) {
    // Expiry must record the transition away from the last live tool resource.
    let previousResource = remoteFilesResource(
      at: remoteToolBridge?.snapshot?.receivedAt ?? Date())
    let count = remoteToolBridge?.snapshot?.registrations.count ?? 0
    remoteToolExpiryTask?.cancel()
    remoteToolExpiryTask = nil
    remoteToolBridge?.invalidate()
    if reason != .transportLost && reason != .owningEnded,
      previousResource != remoteFilesResource(at: Date())
    {
      remoteFilesContextRevision &+= 1
    }
    remoteToolHandler(nil)
    emitRemoteToolDiagnostic(
      .init(operation: .invalidate, result: .invalidated, reason: reason, count: count))
  }

  private func emitRemoteToolDiagnostic(_ event: RemoteToolBridgeDiagnosticEvent) {
    if remoteToolDiagnostics.admit(event, now: Date()) { remoteToolDiagnosticHandler(event) }
  }

  private static func remoteToolDuration(since start: ContinuousClock.Instant) -> Int {
    SSHRemoteHelperBootstrapCoordinator.elapsedMilliseconds(since: start)
  }

  private func transition(_ event: SSHRemoteCapabilityEvent) {
    if let next = SSHRemoteCapabilityReducer.reduce(snapshot, event: event) {
      snapshot = next
      snapshotHandler(next)
    }
  }

  private func receiveRemoteCWDEvent(
    _ event: SSHRemoteCWDHelperEvent,
    remoteCapabilitySessionID: String,
    launchIdentity: SSHPaneLaunchIdentity
  ) {
    guard !generation.isEnded,
      acceptsRemoteCWDEvents,
      event.configurationGeneration == remoteCWDConfigurationGeneration,
      snapshot.sessionID == remoteCapabilitySessionID,
      snapshot.state == .ready
    else {
      return
    }
    let reduction = SSHRemoteCWDReducer.reduce(
      remoteCWDReducerState,
      event: SSHRemoteCWDReducerEvent(
        authentication: .authenticated,
        report: event.report,
        paneContentID: paneContentID,
        processGeneration: processGeneration,
        capabilityConnectionGeneration: generation,
        remoteCapabilitySessionID: remoteCapabilitySessionID,
        launchIdentity: launchIdentity
      )
    )
    let previousSnapshot = remoteCWDSnapshot
    let now = Date()
    let previousResource = remoteFilesResource(at: now)
    remoteCWDReducerState = reduction.state
    remoteCWDSnapshot = reduction.state?.snapshot
    if remoteCWDSnapshot != previousSnapshot {
      if previousResource != remoteFilesResource(at: now) { remoteFilesContextRevision &+= 1 }
      publishRemoteCWDTransition(
        diagnostic: remoteCWDSnapshot == nil ? .currentInvalid : .accepted
      )
    }
  }

  private func acceptRemoteCWDConfiguration(
    _ configurationGeneration: UInt64,
    configurationEpoch: UInt64
  ) {
    guard remoteCWDConfigurationEpoch == configurationEpoch,
      snapshot.state == .ready,
      !generation.isEnded
    else {
      return
    }
    remoteCWDConfigurationGeneration = configurationGeneration
    acceptsRemoteCWDEvents = true
  }

  private func clearRemoteCWD(diagnostic: SSHRemoteCWDDiagnosticCode = .cleared) {
    let now = Date()
    let previousResource = remoteFilesResource(at: now)
    remoteCWDConfigurationEpoch &+= 1
    acceptsRemoteCWDEvents = false
    remoteCWDConfigurationGeneration = nil
    remoteCWDReducerState = nil
    remoteCWDSnapshot = nil
    if diagnostic != .cleared, previousResource != remoteFilesResource(at: now) {
      remoteFilesContextRevision &+= 1
    }
    publishRemoteCWDTransition(diagnostic: diagnostic)
  }

  private func publishRemoteCWDTransition(diagnostic: SSHRemoteCWDDiagnosticCode) {
    guard let launchIdentity else { return }
    remoteCWDRevision &+= 1
    remoteCWDHandler(
      SSHRemoteCWDStoreTransition(
        revision: remoteCWDRevision,
        paneContentID: paneContentID,
        processGeneration: processGeneration,
        capabilityGeneration: generation,
        remoteCapabilitySessionID: snapshot.sessionID,
        channel: remoteCWDChannel,
        launchIdentity: launchIdentity,
        snapshot: remoteCWDSnapshot,
        diagnostic: diagnostic
      ))
  }

  private func loadIngressAvailability() async throws -> Bool {
    let request = try RemoteCapabilityRequestID("control-health-\(UUID().uuidString)")
    let payload = try JSONEncoder().encode(["method": "control.health"])
    let response = try await primary.request(
      channel: .control,
      requestID: request,
      payload: payload,
      deadline: .seconds(10)
    )
    guard response.messageKind == .response else {
      throw RemoteCapabilityFrameValidationError.malformedFrame
    }
    struct Health: Decodable {
      let status: String
      let ingressAvailable: Bool
    }
    let health = try JSONDecoder().decode(Health.self, from: response.payload)
    guard health.status == "ok" else {
      throw RemoteCapabilityFrameValidationError.malformedFrame
    }
    remoteToolIngressAvailable = health.ingressAvailable
    return health.ingressAvailable
  }

  private static func startupDiagnostic(for error: Error) -> SSHRemoteCapabilityDiagnostic {
    guard let transportError = error as? SSHRemoteCapabilityTransportError else {
      return .protocolMismatch
    }
    switch transportError {
    case .preHandshakeUnavailable: return .preHandshakeUnavailable
    default: return .protocolMismatch
    }
  }
}
