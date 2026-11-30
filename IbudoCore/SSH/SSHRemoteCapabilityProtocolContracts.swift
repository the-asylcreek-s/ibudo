import Foundation

public enum SSHRemoteCapabilityProtocolLimits {
  public static let maximumManifestBytes = 256 * 1_024
  public static let maximumArtifactBytes = 64 * 1_024 * 1_024
  public static let maximumFrameBytes = 1 * 1_024 * 1_024
  public static let maximumTextFieldBytes = 256
  public static let maximumUndecodedInputBytes = 2 * 1_024 * 1_024
  public static let maximumQueuedFramesPerChannel = 64
  public static let maximumQueuedBytesPerChannel = 4 * 1_024 * 1_024
  public static let maximumOutstandingRequests = 64
  public static let maximumOutstandingRequestsPerChannel = 32
  public static let minimumReservedControlSchedulerSlots = 8
  public static let maximumTrackedRequestIDs = 4_096
  public static let handshakeByteCount = 32
}

public enum RemoteCapabilityStrictJSON {
  public static func hasDuplicateTopLevelKeys(_ data: Data) throws -> Bool {
    let bytes = [UInt8](data)
    var seenKeys: Set<String> = []
    var objectDepth = 0
    var arrayDepth = 0
    var index = 0
    while index < bytes.count {
      switch bytes[index] {
      case 0x7b:
        objectDepth += 1
        index += 1
      case 0x7d:
        objectDepth -= 1
        index += 1
      case 0x5b:
        arrayDepth += 1
        index += 1
      case 0x5d:
        arrayDepth -= 1
        index += 1
      case 0x22:
        let start = index
        let end = try jsonStringEnd(in: bytes, startingAt: start)
        if objectDepth == 1, arrayDepth == 0,
          previousNonWhitespaceByte(in: bytes, before: start).map({ $0 == 0x7b || $0 == 0x2c })
            == true,
          nextNonWhitespaceByte(in: bytes, after: end) == 0x3a
        {
          let key = try JSONDecoder().decode(String.self, from: Data(bytes[start...end]))
          guard seenKeys.insert(key).inserted else { return true }
        }
        index = end + 1
      default: index += 1
      }
    }
    return false
  }

  private static func jsonStringEnd(in bytes: [UInt8], startingAt start: Int) throws -> Int {
    var index = start + 1
    while index < bytes.count {
      if bytes[index] == 0x5c {
        index += 2
      } else if bytes[index] == 0x22 {
        return index
      } else {
        index += 1
      }
    }
    throw RemoteCapabilityFrameValidationError.malformedFrame
  }

  private static func previousNonWhitespaceByte(in bytes: [UInt8], before index: Int) -> UInt8? {
    guard index > 0 else { return nil }
    return bytes[..<index].reversed().first(where: { !isWhitespace($0) })
  }

  private static func nextNonWhitespaceByte(in bytes: [UInt8], after index: Int) -> UInt8? {
    guard index + 1 < bytes.count else { return nil }
    return bytes[(index + 1)...].first(where: { !isWhitespace($0) })
  }

  private static func isWhitespace(_ byte: UInt8) -> Bool {
    byte == 0x20 || byte == 0x09 || byte == 0x0a || byte == 0x0d
  }
}

public enum SSHRemoteHelperCapability: String, Sendable, Codable, Equatable, Hashable,
  CaseIterable
{
  case control
  case filesystemTransport = "filesystem.transport"
  case gitTransport = "git.transport"
  case githubHTTP = "github.http"
  case remoteToolIngress = "remote_tool.ingress"
  case tmuxNotifications = "terminal.tmux_notifications"
}

public enum RemoteCapabilityTransport: String, Sendable, Codable, Equatable {
  case primary
  case filesystem
  case git
}

extension RemoteCapabilityTransport {
  public var requiredCapabilities: [SSHRemoteHelperCapability] {
    switch self {
    case .primary:
      [.control, .remoteToolIngress]
    case .filesystem:
      [.filesystemTransport]
    case .git:
      [.gitTransport]
    }
  }
}

public enum RemoteCapabilityHelloValidationError: Error, Sendable, Equatable {
  case invalidProtocolRange
  case invalidChallengeLength
  case invalidSecretLength
  case invalidResponseLength
  case missingCapabilities
  case invalidTextField
  case unexpectedHelper
  case unexpectedHelperVersion
  case unexpectedPlatform
  case unexpectedBuildDigest
  case unexpectedProtocolVersion
  case invalidChallengeResponse
}

public struct RemoteCapabilityServerHelloExpectation: Sendable, Equatable {
  public let helperName: String
  public let helperVersion: String
  public let protocolVersion: UInt16
  public let offeredProtocolRange: ClosedRange<UInt16>
  public let platform: SSHRemoteHelperPlatform
  public let buildDigest: String
  public let transport: RemoteCapabilityTransport
  public let expectedChallengeResponse: Data

  public init(
    helperName: String,
    helperVersion: String,
    protocolVersion: UInt16,
    offeredProtocolRange: ClosedRange<UInt16>,
    platform: SSHRemoteHelperPlatform,
    buildDigest: String,
    transport: RemoteCapabilityTransport,
    expectedChallengeResponse: Data
  ) {
    self.helperName = helperName
    self.helperVersion = helperVersion
    self.protocolVersion = protocolVersion
    self.offeredProtocolRange = offeredProtocolRange
    self.platform = platform
    self.buildDigest = buildDigest
    self.transport = transport
    self.expectedChallengeResponse = expectedChallengeResponse
  }
}

public struct RemoteCapabilityClientHello: Sendable, Codable, Equatable {
  public let minimumProtocolVersion: UInt16
  public let maximumProtocolVersion: UInt16
  public let requestedCapabilities: [SSHRemoteHelperCapability]
  public let challenge: Data
  public let sessionSecret: Data

  public init(
    minimumProtocolVersion: UInt16,
    maximumProtocolVersion: UInt16,
    requestedCapabilities: [SSHRemoteHelperCapability],
    challenge: Data,
    sessionSecret: Data
  ) {
    self.minimumProtocolVersion = minimumProtocolVersion
    self.maximumProtocolVersion = maximumProtocolVersion
    self.requestedCapabilities = requestedCapabilities
    self.challenge = challenge
    self.sessionSecret = sessionSecret
  }

  public var validationError: RemoteCapabilityHelloValidationError? {
    guard minimumProtocolVersion > 0, minimumProtocolVersion <= maximumProtocolVersion else {
      return .invalidProtocolRange
    }
    guard challenge.count == SSHRemoteCapabilityProtocolLimits.handshakeByteCount else {
      return .invalidChallengeLength
    }
    guard sessionSecret.count == SSHRemoteCapabilityProtocolLimits.handshakeByteCount else {
      return .invalidSecretLength
    }
    guard !requestedCapabilities.isEmpty,
      Set(requestedCapabilities).count == requestedCapabilities.count
    else {
      return .missingCapabilities
    }
    return nil
  }
}

public struct RemoteCapabilityServerHello: Sendable, Codable, Equatable {
  public static let supportedHelperName = "ibudo-remote"

  public let helperName: String
  public let helperVersion: String
  public let negotiatedProtocolVersion: UInt16
  public let platform: SSHRemoteHelperPlatform
  public let buildDigest: String
  public let supportedCapabilities: [SSHRemoteHelperCapability]
  public let challengeResponse: Data

  public init(
    helperName: String,
    helperVersion: String,
    negotiatedProtocolVersion: UInt16,
    platform: SSHRemoteHelperPlatform,
    buildDigest: String,
    supportedCapabilities: [SSHRemoteHelperCapability],
    challengeResponse: Data
  ) {
    self.helperName = helperName
    self.helperVersion = helperVersion
    self.negotiatedProtocolVersion = negotiatedProtocolVersion
    self.platform = platform
    self.buildDigest = buildDigest
    self.supportedCapabilities = supportedCapabilities
    self.challengeResponse = challengeResponse
  }

  public func validationError(
    expected: RemoteCapabilityServerHelloExpectation
  ) -> RemoteCapabilityHelloValidationError? {
    guard Self.validText(helperName), Self.validText(helperVersion) else {
      return .invalidTextField
    }
    guard helperName == Self.supportedHelperName,
      expected.helperName == Self.supportedHelperName
    else {
      return .unexpectedHelper
    }
    guard helperVersion == SSHRemoteHelperManifest.supportedHelperVersion,
      expected.helperVersion == SSHRemoteHelperManifest.supportedHelperVersion,
      Self.isValidSemanticVersion(helperVersion)
    else {
      return .unexpectedHelperVersion
    }
    guard negotiatedProtocolVersion == SSHRemoteHelperManifest.supportedProtocolVersion,
      expected.protocolVersion == SSHRemoteHelperManifest.supportedProtocolVersion,
      expected.offeredProtocolRange.contains(negotiatedProtocolVersion)
    else {
      return .unexpectedProtocolVersion
    }
    guard platform == expected.platform else { return .unexpectedPlatform }
    guard Self.isLowercaseSHA256(buildDigest), buildDigest == expected.buildDigest else {
      return .unexpectedBuildDigest
    }
    let capabilities = Set(supportedCapabilities)
    guard capabilities.count == supportedCapabilities.count,
      Set(expected.transport.requiredCapabilities).isSubset(of: capabilities)
    else {
      return .missingCapabilities
    }
    guard challengeResponse.count == SSHRemoteCapabilityProtocolLimits.handshakeByteCount,
      expected.expectedChallengeResponse.count
        == SSHRemoteCapabilityProtocolLimits.handshakeByteCount,
      challengeResponse == expected.expectedChallengeResponse
    else {
      return .invalidChallengeResponse
    }
    return nil
  }

  public func canonicalTranscript(clientHello: RemoteCapabilityClientHello) -> Data {
    let fields = [
      String(clientHello.minimumProtocolVersion),
      String(clientHello.maximumProtocolVersion),
      clientHello.requestedCapabilities.map(\.rawValue).joined(separator: ","),
      clientHello.challenge.base64EncodedString(),
      helperName,
      helperVersion,
      String(negotiatedProtocolVersion),
      platform.rawValue,
      buildDigest,
      supportedCapabilities.map(\.rawValue).joined(separator: ","),
    ]
    return Data(fields.joined(separator: "\n").utf8)
  }

  private static func validText(_ value: String) -> Bool {
    !value.isEmpty && value.utf8.count <= SSHRemoteCapabilityProtocolLimits.maximumTextFieldBytes
      && !value.contains("\0") && !value.contains("\n")
  }

  private static func isValidSemanticVersion(_ value: String) -> Bool {
    let components = value.split(separator: ".", omittingEmptySubsequences: false)
    return components.count == 3
      && components.allSatisfy { component in
        !component.isEmpty && component.allSatisfy { $0.isASCII && $0.isNumber }
      }
  }

  private static func isLowercaseSHA256(_ value: String) -> Bool {
    value.utf8.count == 64
      && value.utf8.allSatisfy { byte in
        (48...57).contains(byte) || (97...102).contains(byte)
      }
  }
}

public struct RemoteCapabilityRequestID: Sendable, Codable, Equatable, Hashable,
  RawRepresentable
{
  public let rawValue: String

  public init(rawValue: String) {
    self.rawValue = rawValue
  }

  public init(_ rawValue: String) throws {
    guard !rawValue.isEmpty,
      rawValue.utf8.count <= SSHRemoteCapabilityProtocolLimits.maximumTextFieldBytes,
      !rawValue.contains("\0"), !rawValue.contains("\n")
    else {
      throw RemoteCapabilityFrameValidationError.invalidTextField
    }
    self.rawValue = rawValue
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    try self.init(container.decode(String.self))
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.singleValueContainer()
    try container.encode(rawValue)
  }
}

public enum RemoteCapabilityChannel: String, Sendable, Codable, Equatable, CaseIterable {
  case control
  case filesystem
  case git
  case remoteTool = "remote_tool"
}

public enum RemoteCapabilityMessageKind: String, Sendable, Codable, Equatable, CaseIterable {
  case request
  case response
  case event
  case cancellation
  case error
}

public struct RemoteCapabilityFrame: Sendable, Codable, Equatable {
  public let protocolVersion: UInt16
  public let channel: RemoteCapabilityChannel
  public let requestID: RemoteCapabilityRequestID
  public let sequence: UInt64
  public let messageKind: RemoteCapabilityMessageKind
  public let payload: Data

  public init(
    protocolVersion: UInt16,
    channel: RemoteCapabilityChannel,
    requestID: RemoteCapabilityRequestID,
    sequence: UInt64,
    messageKind: RemoteCapabilityMessageKind,
    payload: Data
  ) {
    self.protocolVersion = protocolVersion
    self.channel = channel
    self.requestID = requestID
    self.sequence = sequence
    self.messageKind = messageKind
    self.payload = payload
  }
}

public enum RemoteCapabilityFrameValidationError: Error, Sendable, Equatable {
  case unsupportedProtocolVersion
  case channelNotAllowed
  case invalidTextField
  case oversizedFrame
  case oversizedInput
  case duplicateRequestID
  case sequenceGap
  case queueExhausted
  case unknownQueueToken
  case outstandingRequestExhausted
  case deadline
  case postCancellation
  case staleGeneration
  case malformedFrame
}

public struct RemoteCapabilityQueueToken: Sendable, Equatable, Hashable {
  fileprivate let ownerID: UUID
  fileprivate let paneContentID: PaneContentID
  fileprivate let generation: SSHCapabilityConnectionGeneration
  fileprivate let value: UInt64
}

public enum RemoteCapabilityQueueEnqueueResult: Sendable, Equatable {
  case accepted(RemoteCapabilityQueueToken)
  case rejected(RemoteCapabilityFrameValidationError)
}

public struct RemoteCapabilityFrameValidator: Sendable {
  private let paneContentID: PaneContentID
  private let generation: SSHCapabilityConnectionGeneration
  private let queueOwnerID: UUID
  private var nextSequenceByRequest: [RemoteCapabilityRequestID: UInt64] = [:]
  private var seenRequestIDs: Set<RemoteCapabilityRequestID> = []
  private var activeRequestChannels: [RemoteCapabilityRequestID: RemoteCapabilityChannel] = [:]
  private var outstandingByChannel: [RemoteCapabilityChannel: Int] = [:]
  private var cancelledRequests: Set<RemoteCapabilityRequestID> = []
  private var queuedFramesByChannel: [RemoteCapabilityChannel: Int] = [:]
  private var queuedBytesByChannel: [RemoteCapabilityChannel: Int] = [:]
  private var queuedFramesByToken: [RemoteCapabilityQueueToken: QueuedFrame] = [:]
  private var nextQueueTokenValue: UInt64 = 0
  private var historyExhausted = false

  public init(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration
  ) {
    self.paneContentID = paneContentID
    self.generation = generation
    self.queueOwnerID = UUID()
  }

  public mutating func accept(
    _ frame: RemoteCapabilityFrame,
    rawWireByteCount: Int,
    transport: RemoteCapabilityTransport,
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration,
    deadlineExpired: Bool = false
  ) -> RemoteCapabilityFrameValidationError? {
    guard paneContentID == self.paneContentID, generation == self.generation else {
      return .staleGeneration
    }
    guard !deadlineExpired else { return .deadline }
    guard frame.protocolVersion == 1 else { return .unsupportedProtocolVersion }
    guard rawWireByteCount > 0,
      rawWireByteCount <= SSHRemoteCapabilityProtocolLimits.maximumFrameBytes
    else {
      return rawWireByteCount > SSHRemoteCapabilityProtocolLimits.maximumFrameBytes
        ? .oversizedFrame : .malformedFrame
    }
    guard Self.channel(frame.channel, isAllowedOn: transport) else {
      return .channelNotAllowed
    }
    guard (try? RemoteCapabilityRequestID(frame.requestID.rawValue)) != nil else {
      return .invalidTextField
    }
    if cancelledRequests.contains(frame.requestID) { return .postCancellation }
    if frame.messageKind == .request, seenRequestIDs.contains(frame.requestID) {
      return .duplicateRequestID
    }
    guard !historyExhausted else { return .outstandingRequestExhausted }

    if frame.messageKind == .request {
      guard seenRequestIDs.count < SSHRemoteCapabilityProtocolLimits.maximumTrackedRequestIDs
      else {
        historyExhausted = true
        return .outstandingRequestExhausted
      }
      guard frame.sequence == 0 else { return .sequenceGap }
      guard
        activeRequestChannels.count
          < SSHRemoteCapabilityProtocolLimits.maximumOutstandingRequests,
        outstandingByChannel[frame.channel, default: 0]
          < SSHRemoteCapabilityProtocolLimits.maximumOutstandingRequestsPerChannel
      else {
        return .outstandingRequestExhausted
      }
      seenRequestIDs.insert(frame.requestID)
      activeRequestChannels[frame.requestID] = frame.channel
      outstandingByChannel[frame.channel, default: 0] += 1
      nextSequenceByRequest[frame.requestID] = 1
      return nil
    }

    guard let expectedSequence = nextSequenceByRequest[frame.requestID] else {
      return .sequenceGap
    }
    guard frame.sequence == expectedSequence else { return .sequenceGap }

    nextSequenceByRequest[frame.requestID] = expectedSequence + 1
    if frame.messageKind == .cancellation {
      cancel(requestID: frame.requestID)
    }
    return nil
  }

  public func validateUndecodedInput(
    byteCount: Int
  ) -> RemoteCapabilityFrameValidationError? {
    guard byteCount >= 0 else { return .malformedFrame }
    return byteCount <= SSHRemoteCapabilityProtocolLimits.maximumUndecodedInputBytes
      ? nil : .oversizedInput
  }

  public mutating func enqueue(
    channel: RemoteCapabilityChannel,
    rawWireByteCount: Int
  ) -> RemoteCapabilityQueueEnqueueResult {
    guard rawWireByteCount > 0 else { return .rejected(.malformedFrame) }
    guard rawWireByteCount <= SSHRemoteCapabilityProtocolLimits.maximumFrameBytes else {
      return .rejected(.oversizedFrame)
    }
    let nextFrames = queuedFramesByChannel[channel, default: 0] + 1
    let nextBytes = queuedBytesByChannel[channel, default: 0] + rawWireByteCount
    guard nextFrames <= SSHRemoteCapabilityProtocolLimits.maximumQueuedFramesPerChannel,
      nextBytes <= SSHRemoteCapabilityProtocolLimits.maximumQueuedBytesPerChannel
    else {
      return .rejected(.queueExhausted)
    }
    let token = RemoteCapabilityQueueToken(
      ownerID: queueOwnerID,
      paneContentID: paneContentID,
      generation: generation,
      value: nextQueueTokenValue
    )
    nextQueueTokenValue &+= 1
    queuedFramesByChannel[channel] = nextFrames
    queuedBytesByChannel[channel] = nextBytes
    queuedFramesByToken[token] = QueuedFrame(channel: channel, byteCount: rawWireByteCount)
    return .accepted(token)
  }

  public mutating func dequeue(
    _ token: RemoteCapabilityQueueToken
  ) -> RemoteCapabilityFrameValidationError? {
    guard token.ownerID == queueOwnerID, token.paneContentID == paneContentID,
      token.generation == generation
    else {
      return .unknownQueueToken
    }
    guard let queuedFrame = queuedFramesByToken.removeValue(forKey: token) else {
      return .unknownQueueToken
    }
    queuedFramesByChannel[queuedFrame.channel] = max(
      0, queuedFramesByChannel[queuedFrame.channel, default: 0] - 1
    )
    queuedBytesByChannel[queuedFrame.channel] = max(
      0,
      queuedBytesByChannel[queuedFrame.channel, default: 0] - queuedFrame.byteCount
    )
    return nil
  }

  public mutating func complete(requestID: RemoteCapabilityRequestID) {
    nextSequenceByRequest.removeValue(forKey: requestID)
    guard let channel = activeRequestChannels.removeValue(forKey: requestID) else { return }
    outstandingByChannel[channel] = max(0, outstandingByChannel[channel, default: 0] - 1)
  }

  public mutating func cancel(requestID: RemoteCapabilityRequestID) {
    if cancelledRequests.contains(requestID) {
      complete(requestID: requestID)
      return
    }
    let unknownCancellationCount = cancelledRequests.subtracting(seenRequestIDs).count
    guard
      seenRequestIDs.count + unknownCancellationCount
        < SSHRemoteCapabilityProtocolLimits.maximumTrackedRequestIDs
    else {
      historyExhausted = true
      complete(requestID: requestID)
      return
    }
    cancelledRequests.insert(requestID)
    complete(requestID: requestID)
  }

  private static func channel(
    _ channel: RemoteCapabilityChannel,
    isAllowedOn transport: RemoteCapabilityTransport
  ) -> Bool {
    switch transport {
    case .primary:
      channel == .control || channel == .remoteTool
    case .filesystem:
      channel == .filesystem
    case .git:
      channel == .git
    }
  }

  private struct QueuedFrame: Sendable {
    let channel: RemoteCapabilityChannel
    let byteCount: Int
  }
}

public struct RemoteCapabilitySchedulerCapacity: Sendable, Equatable {
  public let totalSlots: Int

  public init(totalSlots: Int) throws {
    guard totalSlots >= SSHRemoteCapabilityProtocolLimits.minimumReservedControlSchedulerSlots
    else {
      throw RemoteCapabilityFrameValidationError.queueExhausted
    }
    self.totalSlots = totalSlots
  }

  public func allowsStarting(
    channel: RemoteCapabilityChannel,
    activeTotalSlots: Int,
    activeNonControlSlots: Int
  ) -> Bool {
    guard activeTotalSlots >= 0, activeTotalSlots < totalSlots,
      activeNonControlSlots >= 0, activeNonControlSlots <= activeTotalSlots
    else {
      return false
    }
    if channel == .control { return true }
    return activeNonControlSlots
      < totalSlots - SSHRemoteCapabilityProtocolLimits.minimumReservedControlSchedulerSlots
  }
}
