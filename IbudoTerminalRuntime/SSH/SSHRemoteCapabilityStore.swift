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
  private let paneContentID: PaneContentID
  private let processGeneration: SSHProcessGeneration
  private let generation: SSHCapabilityConnectionGeneration
  private let remoteCWDChannel: SSHRemoteCWDChannel
  private let launchIdentity: SSHPaneLaunchIdentity?
  private let primary: SSHRemoteCapabilityProtocolTransport
  private let filesystem: SSHRemoteCapabilityProtocolTransport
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
    remoteCWDHandler: @escaping @Sendable (SSHRemoteCWDStoreTransition) -> Void = { _ in }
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
    remoteCWDHandler: @escaping @Sendable (SSHRemoteCWDStoreTransition) -> Void = { _ in }
  ) {
    self.paneContentID = paneContentID
    self.processGeneration = processGeneration
    self.generation = generation
    self.remoteCWDChannel = remoteCWDChannel
    self.launchIdentity = launchIdentity
    self.snapshotHandler = snapshotHandler
    self.remoteCWDHandler = remoteCWDHandler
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
    case .remoteTool:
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
    remoteToolIngressAvailable = false
  }

  public func requiredTransportLost(
    _ transport: RemoteCapabilityTransport,
    diagnostic: SSHRemoteCapabilityDiagnostic
  ) async {
    clearRemoteCWD()
    remoteToolIngressAvailable = false
    await primary.end()
    await filesystem.end()
    if snapshot.state == .ready {
      transition(
        .requiredTransportFailed(
          paneContentID: paneContentID,
          generation: generation,
          diagnostic: diagnostic
        ))
    }
  }

  public func end() async {
    clearRemoteCWD()
    transition(.owningEnded(paneContentID: paneContentID, generation: generation))
    remoteToolIngressAvailable = false
    generation.markEnded()
    for task in monitorTasks { task.cancel() }
    monitorTasks.removeAll()
    async let primaryEnd: Void = primary.gracefulEnd(deadline: .seconds(1))
    async let filesystemEnd: Void = filesystem.end()
    _ = await (primaryEnd, filesystemEnd)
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
    remoteCWDReducerState = reduction.state
    remoteCWDSnapshot = reduction.state?.snapshot
    if remoteCWDSnapshot != previousSnapshot {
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
    remoteCWDConfigurationEpoch &+= 1
    acceptsRemoteCWDEvents = false
    remoteCWDConfigurationGeneration = nil
    remoteCWDReducerState = nil
    remoteCWDSnapshot = nil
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
