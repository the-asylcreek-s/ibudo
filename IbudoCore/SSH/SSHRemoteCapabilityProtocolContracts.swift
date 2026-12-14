import Foundation

public enum SSHRemoteCapabilityProtocolLimits {
  public static let maximumFrameBytes = 1 * 1_024 * 1_024
  public static let maximumTextFieldBytes = 256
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
