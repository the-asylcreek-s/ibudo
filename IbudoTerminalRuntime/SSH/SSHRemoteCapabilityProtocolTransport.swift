import CryptoKit
import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore

public enum SSHRemoteCapabilityTransportError: Error, Sendable, Equatable {
  case invalidRole
  case preHandshakeUnavailable
  case protocolMismatch
  case transportClosed
  case configurationInProgress
}

public actor SSHRemoteCapabilityProtocolTransport {
  public nonisolated let processID: pid_t
  public nonisolated let processGroupID: pid_t

  private struct PendingRequest {
    let channel: RemoteCapabilityChannel
    let deadlineFailureClosesTransport: Bool
    let continuation: CheckedContinuation<RemoteCapabilityFrame, Error>
  }

  private struct OutboundFrame {
    let data: Data
    let token: RemoteCapabilityQueueToken
    var commentResult: RemoteToolBridgeDiagnosticEvent? = nil
  }

  private struct BufferedRemoteCWDEvent {
    let event: SSHRemoteCWDHelperEvent
    let rawWireByteCount: Int
  }

  private struct ActiveRemoteCWDConfiguration {
    let generation: UInt64
    let eventHandler: @Sendable (SSHRemoteCWDHelperEvent) async -> Void
    let failureHandler: @Sendable () async -> Void
  }

  private struct CandidateRemoteCWDConfiguration {
    let token: UUID
    let eventHandler: @Sendable (SSHRemoteCWDHelperEvent) async -> Void
    let failureHandler: @Sendable () async -> Void
    let configurationHandler: @Sendable (UInt64) async -> Void
    var committedGeneration: UInt64?
    var bufferedEvents: [BufferedRemoteCWDEvent]
    var bufferedBytes: Int
  }

  private let paneContentID: PaneContentID
  private let generation: SSHCapabilityConnectionGeneration
  private let transport: RemoteCapabilityTransport
  private let platform: SSHRemoteHelperPlatform
  private let buildDigest: String
  private let io: any SSHRemoteHelperStreamingHandle
  private var clientHello: RemoteCapabilityClientHello?
  private var sessionSecret: Data?
  private var validator: RemoteCapabilityFrameValidator
  private var pending: [RemoteCapabilityRequestID: PendingRequest] = [:]
  private var queues: [RemoteCapabilityChannel: [OutboundFrame]] = [:]
  private var readerTask: Task<Void, Never>?
  private var deadlineTasks: [RemoteCapabilityRequestID: Task<Void, Never>] = [:]
  private var closureWaiters: [CheckedContinuation<SSHRemoteCapabilityDiagnostic, Never>] = []
  private var closureDiagnostic: SSHRemoteCapabilityDiagnostic?
  private var input = Data()
  private var writing = false
  private var inFlightCommentResult: RemoteToolBridgeDiagnosticEvent?
  private var closed = false
  private var started = false
  private var controlBurst = 0
  private var releasedSecretWasZeroed = false
  private var commentDiagnosticHandler: (@Sendable (RemoteToolBridgeDiagnosticEvent) -> Void)?
  private var remoteCommentHandler: RemoteNvimCommentHandler?
  private var remoteCommentTasks: [RemoteCapabilityRequestID: Task<Void, Never>] = [:]
  private var remoteToolEventHandler: (@Sendable (Data) async -> Void)?
  private var activeRemoteCWDConfiguration: ActiveRemoteCWDConfiguration?
  private var candidateRemoteCWDConfiguration: CandidateRemoteCWDConfiguration?
  private var ignoredLateResponses: [RemoteCapabilityRequestID: RemoteCapabilityChannel] = [:]
  private var remoteCWDEventRequestIDs: Set<RemoteCapabilityRequestID> = []
  private var remoteCWDEventRequestIDOrder: [RemoteCapabilityRequestID] = []

  public init(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration,
    transport: RemoteCapabilityTransport,
    platform: SSHRemoteHelperPlatform,
    buildDigest: String,
    io: any SSHRemoteHelperStreamingHandle
  ) {
    self.init(
      paneContentID: paneContentID,
      generation: generation,
      transport: transport,
      platform: platform,
      buildDigest: buildDigest,
      io: io,
      randomBytes: Self.secureRandomBytes,
      sessionSecret: { Self.secureRandomBytes(32) }
    )
  }

  init(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration,
    transport: RemoteCapabilityTransport,
    platform: SSHRemoteHelperPlatform,
    buildDigest: String,
    io: any SSHRemoteHelperStreamingHandle,
    randomBytes: @Sendable (Int) -> Data,
    sessionSecret: @Sendable () -> Data
  ) {
    self.paneContentID = paneContentID
    self.generation = generation
    self.transport = transport
    self.platform = platform
    self.buildDigest = buildDigest
    self.io = io
    processID = io.processID
    processGroupID = io.processGroupID
    let challenge = randomBytes(SSHRemoteCapabilityProtocolLimits.handshakeByteCount)
    let secret = sessionSecret()
    clientHello = RemoteCapabilityClientHello(
      minimumProtocolVersion: 1,
      maximumProtocolVersion: 1,
      requestedCapabilities: transport.requiredCapabilities,
      challenge: challenge,
      sessionSecret: secret
    )
    self.sessionSecret = secret
    validator = RemoteCapabilityFrameValidator(
      paneContentID: paneContentID,
      generation: generation
    )
  }

  deinit {
    readerTask?.cancel()
    for task in deadlineTasks.values { task.cancel() }
    io.cancel()
  }

  public var hasReleasedHandshakeMaterial: Bool { sessionSecret == nil }

  #if DEBUG
    var zeroedHandshakeSecretForTesting: Bool { releasedSecretWasZeroed }

    var hasQueuedControlAndRemoteToolFramesForTesting: Bool {
      queues[.control]?.isEmpty == false && queues[.remoteTool]?.isEmpty == false
    }

    var clientHelloForTesting: RemoteCapabilityClientHello {
      precondition(clientHello != nil)
      return clientHello!
    }
  #endif

  @discardableResult
  public func start() async throws -> [SSHRemoteHelperCapability] {
    try await start(readFrames: true)
  }

  func startGit() async throws -> [SSHRemoteHelperCapability] {
    guard transport == .git else { throw SSHRemoteCapabilityTransportError.invalidRole }
    return try await start(readFrames: false)
  }

  private func start(readFrames: Bool) async throws -> [SSHRemoteHelperCapability] {
    guard !started, !closed, Self.role(io.role, matches: transport),
      let clientHello, clientHello.validationError == nil, sessionSecret?.count == 32
    else {
      close(with: SSHRemoteCapabilityTransportError.protocolMismatch)
      throw SSHRemoteCapabilityTransportError.protocolMismatch
    }
    let line: Data
    do {
      try await io.write(try Self.encodeLine(clientHello))
      line = try await readHandshakeLine()
    } catch let validation as RemoteCapabilityFrameValidationError {
      releaseHandshakeMaterial()
      close(with: validation)
      throw SSHRemoteCapabilityTransportError.protocolMismatch
    } catch {
      releaseHandshakeMaterial()
      close(with: SSHRemoteCapabilityTransportError.preHandshakeUnavailable)
      throw SSHRemoteCapabilityTransportError.preHandshakeUnavailable
    }
    do {
      let hello = try Self.decodeStrict(RemoteCapabilityServerHello.self, line: line)
      guard let secret = sessionSecret else {
        throw SSHRemoteCapabilityTransportError.protocolMismatch
      }
      let response = Data(
        HMAC<SHA256>.authenticationCode(
          for: hello.canonicalTranscript(clientHello: clientHello),
          using: SymmetricKey(data: secret)
        ))
      let expectation = RemoteCapabilityServerHelloExpectation(
        helperName: RemoteCapabilityServerHello.supportedHelperName,
        helperVersion: SSHRemoteHelperManifest.supportedHelperVersion,
        protocolVersion: SSHRemoteHelperManifest.supportedProtocolVersion,
        offeredProtocolRange: 1...1,
        platform: platform,
        buildDigest: buildDigest,
        transport: transport,
        expectedChallengeResponse: response
      )
      guard hello.validationError(expected: expectation) == nil else {
        throw SSHRemoteCapabilityTransportError.protocolMismatch
      }
      guard await io.acceptHandshake() else {
        throw SSHRemoteCapabilityTransportError.preHandshakeUnavailable
      }
      releaseHandshakeMaterial()
      started = true
      if readFrames { readerTask = Task { [weak self] in await self?.readFrames() } }
      return hello.supportedCapabilities
    } catch let transportError as SSHRemoteCapabilityTransportError {
      releaseHandshakeMaterial()
      close(with: transportError)
      throw transportError
    } catch {
      releaseHandshakeMaterial()
      close(with: SSHRemoteCapabilityTransportError.protocolMismatch)
      throw SSHRemoteCapabilityTransportError.protocolMismatch
    }
  }

  public func request(
    channel: RemoteCapabilityChannel,
    requestID: RemoteCapabilityRequestID,
    payload: Data,
    deadline: Duration = .seconds(30)
  ) async throws -> RemoteCapabilityFrame {
    guard channel != .remoteTool else {
      throw RemoteCapabilityFrameValidationError.channelNotAllowed
    }
    return try await request(
      channel: channel,
      requestID: requestID,
      payload: payload,
      deadline: deadline,
      requiresCurrentGeneration: true,
      deadlineFailureClosesTransport: true
    )
  }

  public func configureRemoteTools(
    address: RemoteToolSessionAddress,
    channel: SSHRemoteCWDChannel,
    eventHandler: @escaping @Sendable (Data) async -> Void,
    commentHandler: RemoteNvimCommentHandler? = nil,
    commentDiagnosticHandler: (@Sendable (RemoteToolBridgeDiagnosticEvent) -> Void)? = nil
  ) async throws {
    guard transport == .primary else { throw RemoteToolBridgeError.unavailable }
    remoteToolEventHandler = eventHandler
    remoteCommentHandler = commentHandler
    self.commentDiagnosticHandler = commentDiagnosticHandler
    struct Configuration: Encodable {
      let method = "control.configure_remote_tools"
      let address: RemoteToolSessionAddress
      let channel: String
    }
    do {
      let response = try await request(
        channel: .control,
        requestID: try RemoteCapabilityRequestID("tool-configure-\(UUID().uuidString)"),
        payload: JSONEncoder().encode(
          Configuration(address: address, channel: channel.environmentValue)),
        deadline: .seconds(5), requiresCurrentGeneration: true,
        deadlineFailureClosesTransport: false
      )
      struct Response: Decodable { let status: String }
      guard response.messageKind == .response,
        (try? JSONDecoder().decode(Response.self, from: response.payload).status) == "configured"
      else { throw RemoteToolBridgeError.unavailable }
    } catch {
      remoteToolEventHandler = nil
      remoteCommentHandler = nil
      throw error
    }
  }

  public func performRemoteToolAction(_ action: RemoteToolActionRequest) async throws {
    guard transport == .primary, remoteToolEventHandler != nil else {
      throw RemoteToolBridgeError.unavailable
    }
    let response = try await request(
      channel: .control,
      requestID: try RemoteCapabilityRequestID("tool-action-\(UUID().uuidString)"),
      payload: JSONEncoder().encode(action), deadline: .seconds(5),
      requiresCurrentGeneration: true, deadlineFailureClosesTransport: false
    )
    try RemoteToolActionResponse.validate(kind: response.messageKind, payload: response.payload)
  }

  public func configureRemoteCWD(
    channel: SSHRemoteCWDChannel,
    eventHandler: @escaping @Sendable (SSHRemoteCWDHelperEvent) async -> Void,
    failureHandler: @escaping @Sendable () async -> Void = {},
    configurationHandler: @escaping @Sendable (UInt64) async -> Void = { _ in },
    deadline: Duration = .seconds(10)
  ) async throws -> UInt64 {
    guard transport == .primary else {
      throw RemoteCapabilityFrameValidationError.channelNotAllowed
    }
    guard candidateRemoteCWDConfiguration == nil else {
      throw SSHRemoteCapabilityTransportError.configurationInProgress
    }
    let token = UUID()
    candidateRemoteCWDConfiguration = CandidateRemoteCWDConfiguration(
      token: token,
      eventHandler: eventHandler,
      failureHandler: failureHandler,
      configurationHandler: configurationHandler,
      committedGeneration: nil,
      bufferedEvents: [],
      bufferedBytes: 0
    )
    do {
      struct Configuration: Encodable {
        let method = "control.configure_remote_cwd"
        let channel: String
      }
      let response = try await request(
        channel: .control,
        requestID: try RemoteCapabilityRequestID("control-configure-cwd-\(UUID().uuidString)"),
        payload: try JSONEncoder().encode(
          Configuration(channel: channel.environmentValue)
        ),
        deadline: deadline,
        requiresCurrentGeneration: true,
        deadlineFailureClosesTransport: false
      )
      guard response.messageKind == .response,
        let generation = try Self.configuredRemoteCWDGeneration(response.payload),
        var candidate = candidateRemoteCWDConfiguration,
        candidate.token == token
      else {
        throw RemoteCapabilityFrameValidationError.malformedFrame
      }
      candidate.committedGeneration = generation
      candidateRemoteCWDConfiguration = candidate
      activeRemoteCWDConfiguration = ActiveRemoteCWDConfiguration(
        generation: generation,
        eventHandler: candidate.eventHandler,
        failureHandler: candidate.failureHandler
      )
      await candidate.configurationHandler(generation)
      guard await drainCandidateRemoteCWDEvents(token: token, generation: generation) else {
        throw RemoteCapabilityFrameValidationError.malformedFrame
      }
      guard candidateRemoteCWDConfiguration?.token == token else {
        throw SSHRemoteCapabilityTransportError.transportClosed
      }
      candidateRemoteCWDConfiguration = nil
      return generation
    } catch {
      await failRemoteCWDConfiguration(token: token)
      throw error
    }
  }

  private func request(
    channel: RemoteCapabilityChannel,
    requestID: RemoteCapabilityRequestID,
    payload: Data,
    deadline: Duration,
    requiresCurrentGeneration: Bool,
    deadlineFailureClosesTransport: Bool = true
  ) async throws -> RemoteCapabilityFrame {
    guard !requiresCurrentGeneration || !generation.isEnded else {
      close(with: RemoteCapabilityFrameValidationError.staleGeneration)
      throw RemoteCapabilityFrameValidationError.staleGeneration
    }
    guard started, !closed else { throw SSHRemoteCapabilityTransportError.transportClosed }
    let frame = RemoteCapabilityFrame(
      protocolVersion: 1,
      channel: channel,
      requestID: requestID,
      sequence: 0,
      messageKind: .request,
      payload: payload
    )
    let data = try Self.encodeLine(frame)
    if let error = validator.accept(
      frame,
      rawWireByteCount: data.count,
      transport: transport,
      paneContentID: paneContentID,
      generation: generation
    ) {
      close(with: error)
      throw error
    }
    let token: RemoteCapabilityQueueToken
    switch validator.enqueue(channel: channel, rawWireByteCount: data.count) {
    case .accepted(let accepted): token = accepted
    case .rejected(let error):
      close(with: error)
      throw error
    }
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        pending[requestID] = PendingRequest(
          channel: channel,
          deadlineFailureClosesTransport: deadlineFailureClosesTransport,
          continuation: continuation
        )
        queues[channel, default: []].append(OutboundFrame(data: data, token: token))
        deadlineTasks[requestID] = Task { [weak self] in
          try? await Task.sleep(for: deadline)
          guard !Task.isCancelled else { return }
          await self?.deadlineExpired(requestID)
        }
        scheduleWriter()
      }
    } onCancel: {
      Task { await self.cancel(requestID: requestID) }
    }
  }

  public func cancel(requestID: RemoteCapabilityRequestID) async {
    guard let request = pending.removeValue(forKey: requestID) else { return }
    deadlineTasks.removeValue(forKey: requestID)?.cancel()
    validator.cancel(requestID: requestID)
    request.continuation.resume(throwing: CancellationError())
    // The helper may have queued a terminal reply before receiving our cancellation.
    if request.channel == .filesystem || !request.deadlineFailureClosesTransport {
      ignoredLateResponses[requestID] = request.channel
    }
    guard request.deadlineFailureClosesTransport else {
      return
    }
    let cancellation = RemoteCapabilityFrame(
      protocolVersion: 1,
      channel: request.channel,
      requestID: requestID,
      sequence: 1,
      messageKind: .cancellation,
      payload: Data()
    )
    if let data = try? Self.encodeLine(cancellation),
      case .accepted(let token) = validator.enqueue(
        channel: request.channel,
        rawWireByteCount: data.count
      )
    {
      queues[request.channel, default: []].append(OutboundFrame(data: data, token: token))
      scheduleWriter()
    }
  }

  public func end() async {
    close(with: SSHRemoteCapabilityTransportError.transportClosed)
    await io.closeStdin()
    _ = await io.wait()
  }

  public func gracefulEnd(deadline: Duration) async {
    guard transport == .primary, started, !closed else {
      await end()
      return
    }
    let shutdownDeadline = ContinuousClock.now.advanced(by: deadline)
    do {
      let requestID = try RemoteCapabilityRequestID("control-shutdown-\(UUID().uuidString)")
      let payload = try JSONEncoder().encode(["method": "control.shutdown"])
      let response = try await request(
        channel: .control,
        requestID: requestID,
        payload: payload,
        deadline: deadline,
        requiresCurrentGeneration: false
      )
      struct Shutdown: Decodable { let status: String }
      let shutdown = try JSONDecoder().decode(Shutdown.self, from: response.payload)
      guard response.messageKind == .response, shutdown.status == "shutting_down" else {
        throw SSHRemoteCapabilityTransportError.protocolMismatch
      }
      guard await io.waitUntilExit(before: shutdownDeadline) else {
        await end()
        return
      }
    } catch {}
    await end()
  }

  public func waitUntilClosed() async -> SSHRemoteCapabilityDiagnostic {
    if let closureDiagnostic { return closureDiagnostic }
    return await withCheckedContinuation { closureWaiters.append($0) }
  }

  private func readHandshakeLine() async throws -> Data {
    while true {
      if let newline = input.firstIndex(of: 0x0A) {
        let line = Data(input[...newline])
        input.removeSubrange(...newline)
        guard line.count <= SSHRemoteCapabilityProtocolLimits.maximumFrameBytes else {
          throw RemoteCapabilityFrameValidationError.oversizedFrame
        }
        return line
      }
      guard input.count <= SSHRemoteCapabilityProtocolLimits.maximumUndecodedInputBytes,
        input.count <= SSHRemoteCapabilityProtocolLimits.maximumFrameBytes
      else {
        throw RemoteCapabilityFrameValidationError.oversizedInput
      }
      guard let chunk = try await io.read(maxBytes: 64 * 1_024), !chunk.isEmpty else {
        throw SSHRemoteCapabilityTransportError.preHandshakeUnavailable
      }
      input.append(chunk)
    }
  }

  private func readFrames() async {
    do {
      while !closed {
        while let newline = input.firstIndex(of: 0x0A) {
          let line = Data(input[...newline])
          input.removeSubrange(...newline)
          try await receive(line)
        }
        guard input.count <= SSHRemoteCapabilityProtocolLimits.maximumUndecodedInputBytes,
          input.count <= SSHRemoteCapabilityProtocolLimits.maximumFrameBytes
        else {
          throw RemoteCapabilityFrameValidationError.oversizedInput
        }
        guard let chunk = try await io.read(maxBytes: 64 * 1_024), !chunk.isEmpty else {
          throw SSHRemoteCapabilityTransportError.transportClosed
        }
        input.append(chunk)
      }
    } catch {
      close(with: error)
    }
  }

  private func receive(_ line: Data) async throws {
    if try RemoteCapabilityStrictJSON.hasDuplicateTopLevelKeys(Data(line.dropLast())),
      let object = try? JSONSerialization.jsonObject(with: line.dropLast()) as? [String: Any],
      object["messageKind"] as? String == RemoteCapabilityMessageKind.event.rawValue,
      object["channel"] as? String == RemoteCapabilityChannel.remoteTool.rawValue
    {
      if (object["requestID"] as? String)?.hasPrefix("cwd-") == true {
        await disableRemoteCWD()
      } else {
        await remoteToolEventHandler?(Data())
      }
      return
    }
    let frame = try Self.decodeStrict(RemoteCapabilityFrame.self, line: line)
    if frame.messageKind == .event, !frame.requestID.rawValue.hasPrefix("cwd-") {
      guard frame.requestID.rawValue.hasPrefix("tool-snapshot-"),
        transport == .primary, frame.protocolVersion == 1,
        frame.channel == .remoteTool, frame.sequence == 0, !generation.isEnded
      else {
        await remoteToolEventHandler?(Data())
        return
      }
      await remoteToolEventHandler?(frame.payload)
      return
    }
    if frame.messageKind == .event {
      await receiveRemoteCWDEvent(frame, rawWireByteCount: line.count)
      return
    }
    if frame.protocolVersion == 1,
      ignoredLateResponses[frame.requestID] == frame.channel,
      frame.sequence == 1,
      frame.messageKind == .response || frame.messageKind == .error
    {
      ignoredLateResponses.removeValue(forKey: frame.requestID)
      return
    }
    if let error = validator.accept(
      frame,
      rawWireByteCount: line.count,
      transport: transport,
      paneContentID: paneContentID,
      generation: generation
    ) {
      throw error
    }
    if transport == .primary, frame.channel == .remoteTool, frame.messageKind == .request {
      if let handler = remoteCommentHandler,
        let request = try? RemoteNvimCommentRequest.decode(frame.payload)
      {
        remoteCommentTasks[frame.requestID] = Task { [weak self] in
          let result = await handler(request)
          guard !Task.isCancelled else { return }
          await self?.finishRemoteComment(frame, result: result)
        }
      } else {
        do { try enqueueRemoteToolResponse(for: frame, result: .rejected("unsupported_method")) }
        catch {
          recordCommentDeliveryFailure(requestID: frame.requestID.rawValue)
          throw error
        }
      }
      return
    }
    if transport == .primary, frame.channel == .remoteTool, frame.messageKind == .cancellation {
      if let task = remoteCommentTasks.removeValue(forKey: frame.requestID) {
        task.cancel()
        recordCommentDeliveryFailure(requestID: frame.requestID.rawValue)
      }
      validator.complete(requestID: frame.requestID)
      return
    }
    guard frame.messageKind == .response || frame.messageKind == .error,
      let request = pending.removeValue(forKey: frame.requestID),
      request.channel == frame.channel
    else {
      throw RemoteCapabilityFrameValidationError.sequenceGap
    }
    deadlineTasks.removeValue(forKey: frame.requestID)?.cancel()
    validator.complete(requestID: frame.requestID)
    request.continuation.resume(returning: frame)
  }

  private func receiveRemoteCWDEvent(
    _ frame: RemoteCapabilityFrame,
    rawWireByteCount: Int
  ) async {
    guard transport == .primary,
      frame.protocolVersion == 1,
      frame.channel == .remoteTool,
      frame.sequence == 0,
      rawWireByteCount > 0,
      rawWireByteCount <= SSHRemoteCapabilityProtocolLimits.maximumFrameBytes,
      Self.isRemoteCWDEventRequestID(frame.requestID),
      let event = try? SSHRemoteCWDHelperEvent.decodePayload(frame.payload),
      activeRemoteCWDConfiguration != nil || candidateRemoteCWDConfiguration != nil
    else {
      await disableRemoteCWD()
      return
    }
    if remoteCWDEventRequestIDs.contains(frame.requestID) { return }
    if remoteCWDEventRequestIDOrder.count
      == SSHRemoteCapabilityProtocolLimits.maximumTrackedRequestIDs
    {
      remoteCWDEventRequestIDs.remove(remoteCWDEventRequestIDOrder.removeFirst())
    }
    remoteCWDEventRequestIDs.insert(frame.requestID)
    remoteCWDEventRequestIDOrder.append(frame.requestID)
    if let candidate = candidateRemoteCWDConfiguration {
      if candidate.committedGeneration == nil,
        let active = activeRemoteCWDConfiguration,
        event.configurationGeneration == active.generation
      {
        await active.eventHandler(event)
        return
      }
      if let committedGeneration = candidate.committedGeneration,
        event.configurationGeneration != committedGeneration
      {
        return
      }
      guard
        bufferCandidateRemoteCWDEvent(
          event, rawWireByteCount: rawWireByteCount, token: candidate.token)
      else {
        await disableRemoteCWD()
        return
      }
      return
    }
    guard let active = activeRemoteCWDConfiguration,
      event.configurationGeneration == active.generation
    else {
      return
    }
    await active.eventHandler(event)
  }

  private func disableRemoteCWD() async {
    let failureHandler =
      candidateRemoteCWDConfiguration?.failureHandler
      ?? activeRemoteCWDConfiguration?.failureHandler
    discardRemoteCWD()
    await failureHandler?()
  }

  private func failRemoteCWDConfiguration(token: UUID) async {
    guard candidateRemoteCWDConfiguration?.token == token else { return }
    await disableRemoteCWD()
  }

  private func bufferCandidateRemoteCWDEvent(
    _ event: SSHRemoteCWDHelperEvent,
    rawWireByteCount: Int,
    token: UUID
  ) -> Bool {
    guard var candidate = candidateRemoteCWDConfiguration,
      candidate.token == token,
      candidate.bufferedEvents.count
        < SSHRemoteCapabilityProtocolLimits.maximumQueuedFramesPerChannel,
      candidate.bufferedBytes + rawWireByteCount
        <= SSHRemoteCapabilityProtocolLimits.maximumQueuedBytesPerChannel
    else {
      return false
    }
    candidate.bufferedEvents.append(
      BufferedRemoteCWDEvent(event: event, rawWireByteCount: rawWireByteCount))
    candidate.bufferedBytes += rawWireByteCount
    candidateRemoteCWDConfiguration = candidate
    return true
  }

  private func drainCandidateRemoteCWDEvents(token: UUID, generation: UInt64) async -> Bool {
    while var candidate = candidateRemoteCWDConfiguration,
      candidate.token == token,
      !candidate.bufferedEvents.isEmpty
    {
      let buffered = candidate.bufferedEvents.removeFirst()
      candidate.bufferedBytes -= buffered.rawWireByteCount
      candidateRemoteCWDConfiguration = candidate
      guard buffered.event.configurationGeneration == generation else { continue }
      await candidate.eventHandler(buffered.event)
    }
    return candidateRemoteCWDConfiguration?.token == token
  }

  private func discardRemoteCWD() {
    activeRemoteCWDConfiguration = nil
    candidateRemoteCWDConfiguration = nil
  }

  private func finishRemoteComment(
    _ request: RemoteCapabilityFrame, result: RemoteNvimCommentResult
  ) {
    guard remoteCommentTasks.removeValue(forKey: request.requestID) != nil, !closed else { return }
    do { try enqueueRemoteToolResponse(for: request, result: result) } catch {
      recordCommentDeliveryFailure(requestID: request.requestID.rawValue)
      close(with: error)
    }
  }

  private func recordCommentDeliveryFailure(requestID: String?) {
    commentDiagnosticHandler?(.init(
      operation: .nvimComment, result: .unavailable, reason: .acknowledgementFailed,
      toolKind: .nvim, requestID: requestID))
  }

  private func enqueueRemoteToolResponse(
    for request: RemoteCapabilityFrame, result: RemoteNvimCommentResult
  ) throws {
    let payload: Data
    let kind: RemoteCapabilityMessageKind
    switch result {
    case .accepted:
      payload = try JSONEncoder().encode(["status": "ok"])
      kind = .response
    case .rejected(let code):
      payload = try JSONEncoder().encode(["code": String(code.prefix(128))])
      kind = .error
    }
    let response = RemoteCapabilityFrame(
      protocolVersion: 1,
      channel: .remoteTool,
      requestID: request.requestID,
      sequence: request.sequence + 1,
      messageKind: kind,
      payload: payload
    )
    let data = try Self.encodeLine(response)
    if let error = validator.accept(
      response,
      rawWireByteCount: data.count,
      transport: transport,
      paneContentID: paneContentID,
      generation: generation
    ) {
      throw error
    }
    guard
      case .accepted(let token) = validator.enqueue(
        channel: .remoteTool,
        rawWireByteCount: data.count
      )
    else {
      throw RemoteCapabilityFrameValidationError.queueExhausted
    }
    validator.complete(requestID: request.requestID)
    let reason: RemoteToolBridgeDiagnosticReason
    let outcome: RemoteToolBridgeDiagnosticResult
    switch result {
    case .accepted: outcome = .accepted; reason = .actionCompleted
    case .rejected(let code):
      outcome = .rejected
      reason = RemoteToolBridgeDiagnosticReason(rawValue: code) ?? .actionRejected
    }
    queues[.remoteTool, default: []].append(OutboundFrame(
      data: data, token: token, commentResult: .init(
        operation: .nvimComment, result: outcome, reason: reason, toolKind: .nvim,
        requestID: request.requestID.rawValue)))
    scheduleWriter()
  }

  private func scheduleWriter() {
    guard !writing else { return }
    writing = true
    Task { [weak self] in await self?.drainOutbound() }
  }

  private func drainOutbound() async {
    while !closed, let outbound = nextOutbound() {
      inFlightCommentResult = outbound.commentResult
      do {
        try await io.write(outbound.data)
        guard !closed else { return }
        if let error = validator.dequeue(outbound.token) { throw error }
        inFlightCommentResult = nil
        if let event = outbound.commentResult { commentDiagnosticHandler?(event) }
      } catch {
        close(with: error)
        return
      }
    }
    writing = false
  }

  private func nextOutbound() -> OutboundFrame? {
    if let control = queues[.control]?.first,
      controlBurst < 8 || queues[.remoteTool, default: []].isEmpty
    {
      queues[.control]?.removeFirst()
      controlBurst += 1
      return control
    }
    let nonControl: RemoteCapabilityChannel =
      transport == .filesystem ? .filesystem : .remoteTool
    if let frame = queues[nonControl]?.first {
      queues[nonControl]?.removeFirst()
      controlBurst = 0
      return frame
    }
    if let control = queues[.control]?.first {
      queues[.control]?.removeFirst()
      return control
    }
    return nil
  }

  private func deadlineExpired(_ requestID: RemoteCapabilityRequestID) {
    guard let request = pending[requestID] else { return }
    guard !request.deadlineFailureClosesTransport else {
      close(with: RemoteCapabilityFrameValidationError.deadline)
      return
    }
    pending[requestID] = nil
    deadlineTasks[requestID] = nil
    validator.complete(requestID: requestID)
    ignoredLateResponses[requestID] = request.channel
    request.continuation.resume(throwing: RemoteCapabilityFrameValidationError.deadline)
  }

  private func close(with error: Error) {
    guard !closed else { return }
    closed = true
    if let event = inFlightCommentResult { recordCommentDeliveryFailure(requestID: event.requestID) }
    inFlightCommentResult = nil
    let diagnostic = Self.diagnostic(for: error)
    closureDiagnostic = diagnostic
    readerTask?.cancel()
    readerTask = nil
    for task in deadlineTasks.values { task.cancel() }
    deadlineTasks.removeAll()
    for request in pending.values { request.continuation.resume(throwing: error) }
    pending.removeAll()
    for frame in queues.values.flatMap({ $0 }) {
      if let event = frame.commentResult { recordCommentDeliveryFailure(requestID: event.requestID) }
    }
    queues.removeAll()
    for (id, task) in remoteCommentTasks {
      task.cancel()
      recordCommentDeliveryFailure(requestID: id.rawValue)
    }
    remoteCommentTasks.removeAll()
    remoteCommentHandler = nil
    discardRemoteCWD()
    releaseHandshakeMaterial()
    io.cancel()
    for waiter in closureWaiters { waiter.resume(returning: diagnostic) }
    closureWaiters.removeAll()
  }

  private func releaseHandshakeMaterial() {
    clientHello = nil
    if var secret = sessionSecret {
      sessionSecret = nil
      secret.resetBytes(in: secret.indices)
      releasedSecretWasZeroed = secret.allSatisfy { $0 == 0 }
    }
    sessionSecret = nil
  }

  private static func role(
    _ role: SSHCapabilityProcessRole,
    matches transport: RemoteCapabilityTransport
  ) -> Bool {
    (role == .primary && transport == .primary)
      || (role == .filesystem && transport == .filesystem)
      || (role == .git && transport == .git)
  }

  private static func diagnostic(for error: Error) -> SSHRemoteCapabilityDiagnostic {
    if let validation = error as? RemoteCapabilityFrameValidationError {
      switch validation {
      case .deadline: return .deadline
      case .staleGeneration: return .staleGeneration
      default: return .malformedFrame
      }
    }
    if error is CancellationError { return .cancellation }
    if let transport = error as? SSHRemoteCapabilityTransportError,
      transport == .preHandshakeUnavailable
    {
      return .preHandshakeUnavailable
    }
    return .protocolMismatch
  }

  private static func encodeLine<T: Encodable>(_ value: T) throws -> Data {
    var data = try JSONEncoder().encode(value)
    data.append(0x0A)
    guard data.count <= SSHRemoteCapabilityProtocolLimits.maximumFrameBytes else {
      throw RemoteCapabilityFrameValidationError.oversizedFrame
    }
    return data
  }

  private static func decodeStrict<T: Decodable>(_ type: T.Type, line: Data) throws -> T {
    guard !line.isEmpty, line.last == 0x0A,
      line.count <= SSHRemoteCapabilityProtocolLimits.maximumFrameBytes
    else {
      throw RemoteCapabilityFrameValidationError.oversizedFrame
    }
    let body = line.dropLast()
    guard try !RemoteCapabilityStrictJSON.hasDuplicateTopLevelKeys(Data(body)) else {
      throw RemoteCapabilityFrameValidationError.malformedFrame
    }
    guard let object = try JSONSerialization.jsonObject(with: body) as? [String: Any] else {
      throw RemoteCapabilityFrameValidationError.malformedFrame
    }
    let expected: Set<String>
    if type == RemoteCapabilityServerHello.self {
      expected = [
        "helperName", "helperVersion", "negotiatedProtocolVersion", "platform",
        "buildDigest", "supportedCapabilities", "challengeResponse",
      ]
    } else {
      expected = ["protocolVersion", "channel", "requestID", "sequence", "messageKind", "payload"]
    }
    guard Set(object.keys) == expected else {
      throw RemoteCapabilityFrameValidationError.malformedFrame
    }
    do {
      return try JSONDecoder().decode(T.self, from: body)
    } catch {
      throw RemoteCapabilityFrameValidationError.malformedFrame
    }
  }

  private static func isRemoteCWDEventRequestID(_ requestID: RemoteCapabilityRequestID) -> Bool {
    let value = requestID.rawValue
    guard value.utf8.count == 36, value.hasPrefix("cwd-") else { return false }
    return value.dropFirst(4).utf8.allSatisfy { byte in
      (48...57).contains(byte) || (97...102).contains(byte)
    }
  }

  private static func configuredRemoteCWDGeneration(_ payload: Data) throws -> UInt64? {
    struct Response: Decodable {
      let status: String
      let configurationGeneration: UInt64
    }
    guard try !RemoteCapabilityStrictJSON.hasDuplicateTopLevelKeys(payload),
      let object = try JSONSerialization.jsonObject(with: payload) as? [String: Any],
      Set(object.keys) == ["status", "configurationGeneration"],
      let response = try? JSONDecoder().decode(Response.self, from: payload),
      response.status == "configured",
      response.configurationGeneration > 0
    else {
      return nil
    }
    return response.configurationGeneration
  }

  private static func secureRandomBytes(_ count: Int) -> Data {
    var generator = SystemRandomNumberGenerator()
    return Data((0..<count).map { _ in UInt8.random(in: .min ... .max, using: &generator) })
  }
}
