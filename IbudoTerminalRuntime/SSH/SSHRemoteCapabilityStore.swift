import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore

public actor SSHRemoteCapabilityStore {
  private let paneContentID: PaneContentID
  private let generation: SSHCapabilityConnectionGeneration
  private let primary: SSHRemoteCapabilityProtocolTransport
  private let filesystem: SSHRemoteCapabilityProtocolTransport
  private let snapshotHandler: @Sendable (SSHRemoteCapabilitySnapshot) -> Void
  private let sessionIdentifier: @Sendable () -> String
  private var markTransportsReady: (@Sendable () async -> Void)?
  private var monitorTasks: [Task<Void, Never>] = []
  public private(set) var remoteToolIngressAvailable = false
  public private(set) var snapshot: SSHRemoteCapabilitySnapshot

  public init(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration,
    primary: SSHRemoteCapabilityProtocolTransport,
    filesystem: SSHRemoteCapabilityProtocolTransport,
    sessionIdentifier: @escaping @Sendable () -> String = { UUID().uuidString },
    snapshotHandler: @escaping @Sendable (SSHRemoteCapabilitySnapshot) -> Void = { _ in }
  ) {
    self.paneContentID = paneContentID
    self.generation = generation
    self.primary = primary
    self.filesystem = filesystem
    self.sessionIdentifier = sessionIdentifier
    self.snapshotHandler = snapshotHandler
    markTransportsReady = nil
    snapshot = SSHRemoteCapabilitySnapshot(
      paneContentID: paneContentID,
      generation: generation
    )
  }

  public init(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration,
    bootstrapResult: SSHRemoteHelperBootstrapResult,
    sessionIdentifier: @escaping @Sendable () -> String = { UUID().uuidString },
    snapshotHandler: @escaping @Sendable (SSHRemoteCapabilitySnapshot) -> Void = { _ in }
  ) {
    self.paneContentID = paneContentID
    self.generation = generation
    self.snapshotHandler = snapshotHandler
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
      transition(
        .becameReady(
          paneContentID: paneContentID,
          generation: generation,
          sessionID: sessionIdentifier(),
          summary: summary
        ))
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
