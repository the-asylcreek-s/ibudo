import Foundation

public enum SSHRemoteCWDChannelError: Error, Sendable, Equatable {
  case oversizedValue
  case malformedValue
  case unsupportedVersion
}

public struct SSHRemoteCWDChannel: Sendable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  public static let environmentName = "IBUDO_REMOTE_CWD_CHANNEL"
  public static let maximumEnvironmentValueBytes = 128

  private static let secretByteCount = 32
  private static let locatorByteCount = 16
  private let storage: Storage

  public init() {
    var generator = SystemRandomNumberGenerator()
    storage = Storage(
      secret: (0..<Self.secretByteCount).map { _ in
        UInt8.random(in: .min ... .max, using: &generator)
      },
      locator: (0..<Self.locatorByteCount).map { _ in
        UInt8.random(in: .min ... .max, using: &generator)
      }
    )
  }

  public init(environmentValue: String) throws {
    guard environmentValue.utf8.count <= Self.maximumEnvironmentValueBytes else {
      throw SSHRemoteCWDChannelError.oversizedValue
    }
    guard !environmentValue.isEmpty,
      environmentValue.utf8.allSatisfy({ $0 >= 0x21 && $0 <= 0x7e })
    else {
      throw SSHRemoteCWDChannelError.malformedValue
    }

    let fields = environmentValue.split(separator: ".", omittingEmptySubsequences: false)
    guard fields.count == 3 else { throw SSHRemoteCWDChannelError.malformedValue }
    guard fields[0] == "v1" else { throw SSHRemoteCWDChannelError.unsupportedVersion }
    guard var secret = Self.decode(String(fields[1])), secret.count == Self.secretByteCount,
      var locator = Self.decode(String(fields[2])), locator.count == Self.locatorByteCount
    else {
      throw SSHRemoteCWDChannelError.malformedValue
    }
    defer {
      secret.resetBytes(in: secret.indices)
      locator.resetBytes(in: locator.indices)
    }
    storage = Storage(secret: secret, locator: locator)
  }

  public var locator: String {
    storage.locator.map { String(format: "%02x", $0) }.joined()
  }

  public var environmentValue: String {
    "v1.\(Self.encode(storage.secret)).\(Self.encode(storage.locator))"
  }

  public func authenticates(_ presented: SSHRemoteCWDChannel) -> Bool {
    let secretMatches = Self.constantTimeEqual(storage.secret, presented.storage.secret)
    let locatorMatches = Self.constantTimeEqual(storage.locator, presented.storage.locator)
    return secretMatches && locatorMatches
  }

  public var description: String { "SSHRemoteCWDChannel(<redacted>)" }
  public var debugDescription: String { description }

  private static func encode(_ bytes: [UInt8]) -> String {
    Data(bytes).base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  private static func decode(_ value: String) -> [UInt8]? {
    guard !value.isEmpty,
      value.utf8.allSatisfy({ byte in
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
          || byte == 45 || byte == 95
      })
    else {
      return nil
    }
    var base64 = value.replacingOccurrences(of: "-", with: "+")
      .replacingOccurrences(of: "_", with: "/")
    base64.append(String(repeating: "=", count: (4 - base64.count % 4) % 4))
    guard let data = Data(base64Encoded: base64), encode([UInt8](data)) == value else {
      return nil
    }
    return [UInt8](data)
  }

  private static func constantTimeEqual(_ lhs: [UInt8], _ rhs: [UInt8]) -> Bool {
    var difference = lhs.count ^ rhs.count
    let count = min(lhs.count, rhs.count)
    for index in 0..<count {
      difference |= Int(lhs[index] ^ rhs[index])
    }
    return difference == 0
  }

  private final class Storage: @unchecked Sendable {
    var secret: [UInt8]
    var locator: [UInt8]

    init(secret: [UInt8], locator: [UInt8]) {
      self.secret = secret
      self.locator = locator
    }

    deinit {
      secret.resetBytes(in: secret.indices)
      locator.resetBytes(in: locator.indices)
    }
  }
}

public enum SSHRemoteCWDReportDecodeError: Error, Sendable, Equatable {
  case oversizedPayload
  case malformedPayload
}

public enum SSHRemoteCWDReportValidationError: Error, Sendable, Equatable {
  case invalidReporterInstanceID
  case invalidPath
}

public struct SSHRemoteCWDReporterInstanceID: Sendable, Codable, Equatable, Hashable {
  public static let maximumBytes = SSHRemoteCapabilityProtocolLimits.maximumTextFieldBytes
  public let rawValue: String

  public init(_ rawValue: String) throws {
    guard !rawValue.isEmpty, rawValue.utf8.count <= Self.maximumBytes,
      rawValue.utf8.allSatisfy({ byte in
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
          || byte == 45 || byte == 46 || byte == 95
      })
    else {
      throw SSHRemoteCWDReportValidationError.invalidReporterInstanceID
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

public enum SSHRemoteCWDShell: String, Sendable, Codable, Equatable {
  case bash
  case zsh
}

public struct SSHRemoteCWDReportInput: Sendable, Equatable {
  public static let maximumPathBytes = 4_096

  public let reporterInstanceID: SSHRemoteCWDReporterInstanceID
  public let reportSequence: UInt64
  public let shell: SSHRemoteCWDShell
  public let path: String

  public init(
    reporterInstanceID: SSHRemoteCWDReporterInstanceID,
    reportSequence: UInt64,
    shell: SSHRemoteCWDShell,
    path: String
  ) {
    self.reporterInstanceID = reporterInstanceID
    self.reportSequence = reportSequence
    self.shell = shell
    self.path = path
  }

  public var validationError: SSHRemoteCWDReportValidationError? {
    guard path.hasPrefix("/"), path.utf8.count <= Self.maximumPathBytes,
      !path.contains("\0")
    else {
      return .invalidPath
    }
    return nil
  }

  public static func decodePayload(_ data: Data) throws -> Self {
    guard !data.isEmpty,
      data.count <= SSHRemoteCapabilityProtocolLimits.maximumFrameBytes
    else {
      throw data.count > SSHRemoteCapabilityProtocolLimits.maximumFrameBytes
        ? SSHRemoteCWDReportDecodeError.oversizedPayload
        : SSHRemoteCWDReportDecodeError.malformedPayload
    }
    do {
      guard try !RemoteCapabilityStrictJSON.hasDuplicateTopLevelKeys(data) else {
        throw SSHRemoteCWDReportDecodeError.malformedPayload
      }
      return try JSONDecoder().decode(StrictPayload.self, from: data).report
    } catch {
      throw SSHRemoteCWDReportDecodeError.malformedPayload
    }
  }

  private struct StrictPayload: Decodable {
    let report: SSHRemoteCWDReportInput

    init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: AnyCodingKey.self)
      let expected = Set(["reporterInstanceID", "reportSequence", "shell", "path"])
      guard Set(container.allKeys.map(\.stringValue)) == expected else {
        throw SSHRemoteCWDReportDecodeError.malformedPayload
      }
      report = SSHRemoteCWDReportInput(
        reporterInstanceID: try container.decode(
          SSHRemoteCWDReporterInstanceID.self,
          forKey: AnyCodingKey("reporterInstanceID")
        ),
        reportSequence: try container.decode(
          UInt64.self,
          forKey: AnyCodingKey("reportSequence")
        ),
        shell: try container.decode(SSHRemoteCWDShell.self, forKey: AnyCodingKey("shell")),
        path: try container.decode(String.self, forKey: AnyCodingKey("path"))
      )
    }
  }

  private struct AnyCodingKey: CodingKey, Hashable {
    let stringValue: String
    let intValue: Int? = nil

    init(_ stringValue: String) {
      self.stringValue = stringValue
    }

    init?(stringValue: String) {
      self.init(stringValue)
    }

    init?(intValue: Int) {
      return nil
    }
  }
}

public struct SSHRemoteCWDHelperEvent: Sendable, Equatable {
  public let configurationGeneration: UInt64
  public let report: SSHRemoteCWDReportInput
  public let invalidCurrent: Bool

  public static func decodePayload(_ data: Data) throws -> Self {
    guard !data.isEmpty,
      data.count <= SSHRemoteCapabilityProtocolLimits.maximumFrameBytes
    else {
      throw data.count > SSHRemoteCapabilityProtocolLimits.maximumFrameBytes
        ? SSHRemoteCWDReportDecodeError.oversizedPayload
        : SSHRemoteCWDReportDecodeError.malformedPayload
    }
    do {
      guard try !RemoteCapabilityStrictJSON.hasDuplicateTopLevelKeys(data) else {
        throw SSHRemoteCWDReportDecodeError.malformedPayload
      }
      return try JSONDecoder().decode(StrictPayload.self, from: data).event
    } catch {
      throw SSHRemoteCWDReportDecodeError.malformedPayload
    }
  }

  private struct StrictPayload: Decodable {
    let event: SSHRemoteCWDHelperEvent

    init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: AnyCodingKey.self)
      let keys = Set(container.allKeys.map(\.stringValue))
      let validKeys = Set([
        "method", "configurationGeneration", "reporterInstanceID", "reportSequence", "shell",
        "path",
      ])
      let invalidKeys = Set([
        "method", "configurationGeneration", "reporterInstanceID", "reportSequence", "shell",
        "invalidCurrent",
      ])
      guard keys == validKeys || keys == invalidKeys else {
        throw SSHRemoteCWDReportDecodeError.malformedPayload
      }
      guard
        try container.decode(String.self, forKey: AnyCodingKey("method"))
          == "shell.cwd.report"
      else {
        throw SSHRemoteCWDReportDecodeError.malformedPayload
      }
      let configurationGeneration = try container.decode(
        UInt64.self, forKey: AnyCodingKey("configurationGeneration"))
      guard configurationGeneration > 0 else {
        throw SSHRemoteCWDReportDecodeError.malformedPayload
      }
      let invalidCurrent = keys == invalidKeys
      if invalidCurrent,
        try !container.decode(Bool.self, forKey: AnyCodingKey("invalidCurrent"))
      {
        throw SSHRemoteCWDReportDecodeError.malformedPayload
      }
      let report = SSHRemoteCWDReportInput(
        reporterInstanceID: try container.decode(
          SSHRemoteCWDReporterInstanceID.self,
          forKey: AnyCodingKey("reporterInstanceID")
        ),
        reportSequence: try container.decode(
          UInt64.self, forKey: AnyCodingKey("reportSequence")),
        shell: try container.decode(SSHRemoteCWDShell.self, forKey: AnyCodingKey("shell")),
        path: invalidCurrent
          ? "" : try container.decode(String.self, forKey: AnyCodingKey("path"))
      )
      guard invalidCurrent || report.validationError == nil else {
        throw SSHRemoteCWDReportDecodeError.malformedPayload
      }
      event = SSHRemoteCWDHelperEvent(
        configurationGeneration: configurationGeneration,
        report: report,
        invalidCurrent: invalidCurrent
      )
    }
  }

  private struct AnyCodingKey: CodingKey, Hashable {
    let stringValue: String
    let intValue: Int? = nil

    init(_ stringValue: String) { self.stringValue = stringValue }
    init?(stringValue: String) { self.init(stringValue) }
    init?(intValue: Int) { return nil }
  }
}

public struct SSHRemoteCWDSnapshot: Sendable, Equatable {
  public let paneContentID: PaneContentID
  public let processGeneration: SSHProcessGeneration
  public let capabilityConnectionGeneration: SSHCapabilityConnectionGeneration
  public let remoteCapabilitySessionID: String
  public let reporterInstanceID: SSHRemoteCWDReporterInstanceID
  public let reportSequence: UInt64
  public let location: RemoteLocation

  /// The owning server has already reduced reporter history. A reconnecting viewer
  /// can observe a current report whose sequence is greater than zero.
  public init?(
    ownerReport: ServerSSHHelperSnapshot.CWD, paneContentID: PaneContentID,
    processGeneration: SSHProcessGeneration,
    capabilityConnectionGeneration: SSHCapabilityConnectionGeneration,
    remoteCapabilitySessionID: String, launchIdentity: SSHPaneLaunchIdentity
  ) {
    guard ownerReport.method == "shell.cwd.report", ownerReport.invalidCurrent != true,
      let path = ownerReport.path,
      let reporter = try? SSHRemoteCWDReporterInstanceID(ownerReport.reporterInstanceID),
      let shell = SSHRemoteCWDShell(rawValue: ownerReport.shell),
      SSHRemoteCapabilityProjectionLimits.validatedSessionIdentifier(remoteCapabilitySessionID)
        != nil
    else { return nil }
    let report = SSHRemoteCWDReportInput(
      reporterInstanceID: reporter, reportSequence: ownerReport.reportSequence, shell: shell,
      path: path)
    guard report.validationError == nil else { return nil }
    self.init(
      event: SSHRemoteCWDReducerEvent(
        authentication: .authenticated, report: report, paneContentID: paneContentID,
        processGeneration: processGeneration,
        capabilityConnectionGeneration: capabilityConnectionGeneration,
        remoteCapabilitySessionID: remoteCapabilitySessionID, launchIdentity: launchIdentity))
  }

  fileprivate init(event: SSHRemoteCWDReducerEvent) {
    paneContentID = event.paneContentID
    processGeneration = event.processGeneration
    capabilityConnectionGeneration = event.capabilityConnectionGeneration
    remoteCapabilitySessionID = event.remoteCapabilitySessionID
    reporterInstanceID = event.report.reporterInstanceID
    reportSequence = event.report.reportSequence
    location = RemoteLocation(
      authority: event.launchIdentity.remoteCWDAuthority,
      path: event.report.path,
      trust: .reported
    )
  }
}

public enum SSHRemoteCWDReportAuthentication: Sendable, Equatable {
  case authenticated
  case unauthenticatedOrStale
}

public struct SSHRemoteCWDReducerEvent: Sendable, Equatable {
  public let authentication: SSHRemoteCWDReportAuthentication
  public let report: SSHRemoteCWDReportInput
  public let paneContentID: PaneContentID
  public let processGeneration: SSHProcessGeneration
  public let capabilityConnectionGeneration: SSHCapabilityConnectionGeneration
  public let remoteCapabilitySessionID: String
  public let launchIdentity: SSHPaneLaunchIdentity

  public init(
    authentication: SSHRemoteCWDReportAuthentication,
    report: SSHRemoteCWDReportInput,
    paneContentID: PaneContentID,
    processGeneration: SSHProcessGeneration,
    capabilityConnectionGeneration: SSHCapabilityConnectionGeneration,
    remoteCapabilitySessionID: String,
    launchIdentity: SSHPaneLaunchIdentity
  ) {
    self.authentication = authentication
    self.report = report
    self.paneContentID = paneContentID
    self.processGeneration = processGeneration
    self.capabilityConnectionGeneration = capabilityConnectionGeneration
    self.remoteCapabilitySessionID = remoteCapabilitySessionID
    self.launchIdentity = launchIdentity
  }
}

public struct SSHRemoteCWDReducerState: Sendable, Equatable {
  public let activeReporterInstanceID: SSHRemoteCWDReporterInstanceID
  public let lastReportSequence: UInt64
  public let snapshot: SSHRemoteCWDSnapshot?
  public let retiredReporterInstanceIDs: Set<SSHRemoteCWDReporterInstanceID>

  fileprivate init(
    activeReporterInstanceID: SSHRemoteCWDReporterInstanceID,
    lastReportSequence: UInt64,
    snapshot: SSHRemoteCWDSnapshot?,
    retiredReporterInstanceIDs: Set<SSHRemoteCWDReporterInstanceID>
  ) {
    self.activeReporterInstanceID = activeReporterInstanceID
    self.lastReportSequence = lastReportSequence
    self.snapshot = snapshot
    self.retiredReporterInstanceIDs = retiredReporterInstanceIDs
  }
}

public enum SSHRemoteCWDReductionError: Error, Sendable, Equatable {
  case unauthenticatedOrStale
  case invalidSessionIdentifier
  case sequenceMustStartAtZero
  case staleSequence
  case invalidPath
  case retiredReporter
  case reporterHistoryExhausted
}

public enum SSHRemoteCWDReductionDisposition: Sendable, Equatable {
  case accepted
  case rejected(SSHRemoteCWDReductionError)
}

public struct SSHRemoteCWDReduction: Sendable, Equatable {
  public let state: SSHRemoteCWDReducerState?
  public let disposition: SSHRemoteCWDReductionDisposition
}

public enum SSHRemoteCWDReducer {
  public static let maximumRetiredReporterInstances = 64

  public static func reduce(
    _ state: SSHRemoteCWDReducerState?,
    event: SSHRemoteCWDReducerEvent
  ) -> SSHRemoteCWDReduction {
    guard event.authentication == .authenticated else {
      return rejected(state, .unauthenticatedOrStale)
    }
    guard
      SSHRemoteCapabilityProjectionLimits.validatedSessionIdentifier(
        event.remoteCapabilitySessionID
      ) != nil
    else {
      return rejected(state, .invalidSessionIdentifier)
    }

    if let state, state.activeReporterInstanceID == event.report.reporterInstanceID {
      guard event.report.reportSequence > state.lastReportSequence else {
        return rejected(state, .staleSequence)
      }
      if event.report.validationError != nil {
        return rejected(
          SSHRemoteCWDReducerState(
            activeReporterInstanceID: state.activeReporterInstanceID,
            lastReportSequence: event.report.reportSequence,
            snapshot: nil,
            retiredReporterInstanceIDs: state.retiredReporterInstanceIDs
          ),
          .invalidPath
        )
      }
      return accepted(event, retiredReporterInstanceIDs: state.retiredReporterInstanceIDs)
    }

    if let state,
      state.retiredReporterInstanceIDs.contains(event.report.reporterInstanceID)
    {
      return rejected(state, .retiredReporter)
    }
    guard event.report.reportSequence == 0 else {
      return rejected(state, .sequenceMustStartAtZero)
    }
    var retiredReporterInstanceIDs = state?.retiredReporterInstanceIDs ?? []
    if let state {
      guard retiredReporterInstanceIDs.count < maximumRetiredReporterInstances else {
        return rejected(
          SSHRemoteCWDReducerState(
            activeReporterInstanceID: state.activeReporterInstanceID,
            lastReportSequence: state.lastReportSequence,
            snapshot: nil,
            retiredReporterInstanceIDs: state.retiredReporterInstanceIDs
          ),
          .reporterHistoryExhausted
        )
      }
      retiredReporterInstanceIDs.insert(state.activeReporterInstanceID)
    }
    guard event.report.validationError == nil else {
      return rejected(state, .invalidPath)
    }
    return accepted(event, retiredReporterInstanceIDs: retiredReporterInstanceIDs)
  }

  private static func accepted(
    _ event: SSHRemoteCWDReducerEvent,
    retiredReporterInstanceIDs: Set<SSHRemoteCWDReporterInstanceID>
  ) -> SSHRemoteCWDReduction {
    let snapshot = SSHRemoteCWDSnapshot(event: event)
    return SSHRemoteCWDReduction(
      state: SSHRemoteCWDReducerState(
        activeReporterInstanceID: event.report.reporterInstanceID,
        lastReportSequence: event.report.reportSequence,
        snapshot: snapshot,
        retiredReporterInstanceIDs: retiredReporterInstanceIDs
      ),
      disposition: .accepted
    )
  }

  private static func rejected(
    _ state: SSHRemoteCWDReducerState?,
    _ error: SSHRemoteCWDReductionError
  ) -> SSHRemoteCWDReduction {
    SSHRemoteCWDReduction(state: state, disposition: .rejected(error))
  }
}

extension SSHPaneLaunchIdentity {
  fileprivate var remoteCWDAuthority: String {
    switch self {
    case .profile(_, _, let snapshot):
      let host = snapshot.address.contains(":") ? "[\(snapshot.address)]" : snapshot.address
      let destination = snapshot.username.map { "\($0)@\(host)" } ?? host
      guard let port = snapshot.port, port != 22 else { return destination }
      return "\(destination):\(port)"
    }
  }
}
