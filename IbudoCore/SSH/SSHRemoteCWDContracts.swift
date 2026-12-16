import Foundation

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
        report: report, paneContentID: paneContentID, processGeneration: processGeneration,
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

public struct SSHRemoteCWDReducerEvent: Sendable, Equatable {
  public let report: SSHRemoteCWDReportInput
  public let paneContentID: PaneContentID
  public let processGeneration: SSHProcessGeneration
  public let capabilityConnectionGeneration: SSHCapabilityConnectionGeneration
  public let remoteCapabilitySessionID: String
  public let launchIdentity: SSHPaneLaunchIdentity

  public init(
    report: SSHRemoteCWDReportInput,
    paneContentID: PaneContentID,
    processGeneration: SSHProcessGeneration,
    capabilityConnectionGeneration: SSHCapabilityConnectionGeneration,
    remoteCapabilitySessionID: String,
    launchIdentity: SSHPaneLaunchIdentity
  ) {
    self.report = report
    self.paneContentID = paneContentID
    self.processGeneration = processGeneration
    self.capabilityConnectionGeneration = capabilityConnectionGeneration
    self.remoteCapabilitySessionID = remoteCapabilitySessionID
    self.launchIdentity = launchIdentity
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

extension RemoteLocation {
  /// The directory the helper read from the kernel for the shell in front, or nil when the helper
  /// named none or the path is not an absolute, printable path of at most 4096 bytes.
  public init?(helperFallbackPath path: String?, launchIdentity: SSHPaneLaunchIdentity) {
    guard let path, path.hasPrefix("/"),
      path.utf8.count <= SSHRemoteCWDReportInput.maximumPathBytes,
      !path.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
    else { return nil }
    self.init(authority: launchIdentity.remoteCWDAuthority, path: path, trust: .reported)
  }
}
