import Foundation

public enum TmuxTerminalContextDiagnosticCode: String, Sendable, Codable, Equatable {
  case missing = "tmux_missing"
  case serverMissing = "tmux_server_missing"
  case identityUnavailable = "tmux_identity_unavailable"
  case clientIdentityUnavailable = "tmux_client_identity_unavailable"
  case targetMissing = "tmux_target_missing"
  case timeout = "tmux_timeout"
  case parseFailed = "tmux_parse_failed"
  case commandFailed = "tmux_command_failed"
  case unsupportedPaneKind = "tmux_unsupported_pane_kind"
  case staleContext = "tmux_stale_context"
  case invalidContext = "tmux_invalid_context"
}

public enum TmuxTerminalContextSwitchCapability: String, Sendable, Codable, Equatable {
  case selectSession = "tool.tmux.select_session"
  case selectWindow = "tool.tmux.select_window"
  case selectPane = "tool.tmux.select_pane"
}

public struct TmuxSessionSnapshot: Sendable, Codable, Equatable {
  public var id: String
  public var name: String
  public var isAttached: Bool?
  public var isActive: Bool?

  public init(
    id: String,
    name: String,
    isAttached: Bool? = nil,
    isActive: Bool? = nil
  ) {
    self.id = TerminalContextProviderDetailLimits.bounded(id) ?? ""
    self.name = TerminalContextProviderDetailLimits.bounded(name) ?? ""
    self.isAttached = isAttached
    self.isActive = isActive
  }

  private enum CodingKeys: String, CodingKey {
    case id
    case name
    case isAttached
    case isActive
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      id: try container.decode(String.self, forKey: .id),
      name: try container.decode(String.self, forKey: .name),
      isAttached: try container.decodeIfPresent(Bool.self, forKey: .isAttached),
      isActive: try container.decodeIfPresent(Bool.self, forKey: .isActive)
    )
  }
}

public struct TmuxWindowSnapshot: Sendable, Codable, Equatable {
  public var sessionID: String
  public var id: String
  public var index: Int?
  public var name: String
  public var isActive: Bool?

  public init(
    sessionID: String,
    id: String,
    index: Int? = nil,
    name: String,
    isActive: Bool? = nil
  ) {
    self.sessionID = TerminalContextProviderDetailLimits.bounded(sessionID) ?? ""
    self.id = TerminalContextProviderDetailLimits.bounded(id) ?? ""
    self.index = index
    self.name = TerminalContextProviderDetailLimits.bounded(name) ?? ""
    self.isActive = isActive
  }

  private enum CodingKeys: String, CodingKey {
    case sessionID
    case id
    case index
    case name
    case isActive
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      sessionID: try container.decode(String.self, forKey: .sessionID),
      id: try container.decode(String.self, forKey: .id),
      index: try container.decodeIfPresent(Int.self, forKey: .index),
      name: try container.decode(String.self, forKey: .name),
      isActive: try container.decodeIfPresent(Bool.self, forKey: .isActive)
    )
  }
}

public struct TmuxPaneSnapshot: Sendable, Codable, Equatable {
  public var sessionID: String
  public var windowID: String
  public var id: String
  public var index: Int?
  public var currentCommand: String?
  public var pid: Int?
  public var cwd: String?
  public var title: String?
  public var isActive: Bool?

  public init(
    sessionID: String,
    windowID: String,
    id: String,
    index: Int? = nil,
    currentCommand: String? = nil,
    pid: Int? = nil,
    cwd: String? = nil,
    title: String? = nil,
    isActive: Bool? = nil
  ) {
    self.sessionID = TerminalContextProviderDetailLimits.bounded(sessionID) ?? ""
    self.windowID = TerminalContextProviderDetailLimits.bounded(windowID) ?? ""
    self.id = TerminalContextProviderDetailLimits.bounded(id) ?? ""
    self.index = index
    self.currentCommand = TerminalContextProviderDetailLimits.bounded(currentCommand)
    self.pid = pid
    self.cwd = TerminalContextProviderDetailLimits.acceptedLocalCWD(cwd)
    self.title = TerminalContextProviderDetailLimits.bounded(title)
    self.isActive = isActive
  }

  private enum CodingKeys: String, CodingKey {
    case sessionID
    case windowID
    case id
    case index
    case currentCommand
    case pid
    case cwd
    case title
    case isActive
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      sessionID: try container.decode(String.self, forKey: .sessionID),
      windowID: try container.decode(String.self, forKey: .windowID),
      id: try container.decode(String.self, forKey: .id),
      index: try container.decodeIfPresent(Int.self, forKey: .index),
      currentCommand: try container.decodeIfPresent(String.self, forKey: .currentCommand),
      pid: try container.decodeIfPresent(Int.self, forKey: .pid),
      cwd: try container.decodeIfPresent(String.self, forKey: .cwd),
      title: try container.decodeIfPresent(String.self, forKey: .title),
      isActive: try container.decodeIfPresent(Bool.self, forKey: .isActive)
    )
  }
}

public struct TmuxActiveWindowPaneSnapshot: Sendable, Codable, Equatable {
  public var windowID: String
  public var id: String
  public var left: Int
  public var top: Int
  public var width: Int
  public var height: Int
  public var isActive: Bool
  public var isZoomed: Bool

  public init(
    windowID: String,
    id: String,
    left: Int,
    top: Int,
    width: Int,
    height: Int,
    isActive: Bool,
    isZoomed: Bool
  ) {
    self.windowID = TerminalContextProviderDetailLimits.bounded(windowID) ?? ""
    self.id = TerminalContextProviderDetailLimits.bounded(id) ?? ""
    self.left = max(0, left)
    self.top = max(0, top)
    self.width = max(0, width)
    self.height = max(0, height)
    self.isActive = isActive
    self.isZoomed = isZoomed
  }

  private enum CodingKeys: String, CodingKey {
    case windowID
    case id
    case left
    case top
    case width
    case height
    case isActive
    case isZoomed
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      windowID: try container.decode(String.self, forKey: .windowID),
      id: try container.decode(String.self, forKey: .id),
      left: try container.decode(Int.self, forKey: .left),
      top: try container.decode(Int.self, forKey: .top),
      width: try container.decode(Int.self, forKey: .width),
      height: try container.decode(Int.self, forKey: .height),
      isActive: try container.decode(Bool.self, forKey: .isActive),
      isZoomed: try container.decode(Bool.self, forKey: .isZoomed)
    )
  }
}

public struct TmuxClientSnapshot: Sendable, Codable, Equatable {
  public var socketPath: String?
  public var socketName: String?
  public var clientTarget: String?
  public var sessionID: String?
  public var windowID: String?
  public var paneID: String?
  public var proofSource: String?
  public var proofValue: String?

  public init(
    socketPath: String? = nil,
    socketName: String? = nil,
    clientTarget: String? = nil,
    sessionID: String? = nil,
    windowID: String? = nil,
    paneID: String? = nil,
    proofSource: String? = nil,
    proofValue: String? = nil
  ) {
    self.socketPath = TerminalContextProviderDetailLimits.bounded(socketPath)
    self.socketName = TerminalContextProviderDetailLimits.bounded(socketName)
    self.clientTarget = TerminalContextProviderDetailLimits.bounded(clientTarget)
    self.sessionID = TerminalContextProviderDetailLimits.bounded(sessionID)
    self.windowID = TerminalContextProviderDetailLimits.bounded(windowID)
    self.paneID = TerminalContextProviderDetailLimits.bounded(paneID)
    self.proofSource = TerminalContextProviderDetailLimits.bounded(proofSource)
    self.proofValue = TerminalContextProviderDetailLimits.bounded(proofValue)
  }

  private enum CodingKeys: String, CodingKey {
    case socketPath
    case socketName
    case clientTarget
    case sessionID
    case windowID
    case paneID
    case proofSource
    case proofValue
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      socketPath: try container.decodeIfPresent(String.self, forKey: .socketPath),
      socketName: try container.decodeIfPresent(String.self, forKey: .socketName),
      clientTarget: try container.decodeIfPresent(String.self, forKey: .clientTarget),
      sessionID: try container.decodeIfPresent(String.self, forKey: .sessionID),
      windowID: try container.decodeIfPresent(String.self, forKey: .windowID),
      paneID: try container.decodeIfPresent(String.self, forKey: .paneID),
      proofSource: try container.decodeIfPresent(String.self, forKey: .proofSource),
      proofValue: try container.decodeIfPresent(String.self, forKey: .proofValue)
    )
  }
}

public struct TmuxTerminalIdentityHint: Sendable, Codable, Equatable {
  public var workspaceTabID: WorkspaceTabID
  public var paneContentID: PaneContentID
  public var socketPath: String?
  public var socketName: String?
  public var tmuxPaneID: String?
  public var serverPID: Int?
  public var focusedTerminalProofSource: String?
  public var focusedTerminalProofValue: String?
  public var observedAt: Date

  public var canMatchFocusedClient: Bool {
    focusedTerminalProofSource?.isEmpty == false && focusedTerminalProofValue?.isEmpty == false
  }

  public init(
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    socketPath: String? = nil,
    socketName: String? = nil,
    tmuxPaneID: String? = nil,
    serverPID: Int? = nil,
    focusedTerminalProofSource: String? = nil,
    focusedTerminalProofValue: String? = nil,
    observedAt: Date
  ) {
    self.workspaceTabID = workspaceTabID
    self.paneContentID = paneContentID
    self.socketPath = TerminalContextProviderDetailLimits.bounded(socketPath)
    self.socketName = TerminalContextProviderDetailLimits.bounded(socketName)
    self.tmuxPaneID = TerminalContextProviderDetailLimits.bounded(tmuxPaneID)
    self.serverPID = serverPID
    self.focusedTerminalProofSource = TerminalContextProviderDetailLimits.bounded(
      focusedTerminalProofSource
    )
    self.focusedTerminalProofValue = TerminalContextProviderDetailLimits.bounded(
      focusedTerminalProofValue
    )
    self.observedAt = observedAt
  }

  private enum CodingKeys: String, CodingKey {
    case workspaceTabID
    case paneContentID
    case socketPath
    case socketName
    case tmuxPaneID
    case serverPID
    case focusedTerminalProofSource
    case focusedTerminalProofValue
    case observedAt
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      workspaceTabID: WorkspaceTabID(try container.decode(String.self, forKey: .workspaceTabID)),
      paneContentID: PaneContentID(try container.decode(String.self, forKey: .paneContentID)),
      socketPath: try container.decodeIfPresent(String.self, forKey: .socketPath),
      socketName: try container.decodeIfPresent(String.self, forKey: .socketName),
      tmuxPaneID: try container.decodeIfPresent(String.self, forKey: .tmuxPaneID),
      serverPID: try container.decodeIfPresent(Int.self, forKey: .serverPID),
      focusedTerminalProofSource: try container.decodeIfPresent(
        String.self,
        forKey: .focusedTerminalProofSource
      ),
      focusedTerminalProofValue: try container.decodeIfPresent(
        String.self,
        forKey: .focusedTerminalProofValue
      ),
      observedAt: try container.decode(Date.self, forKey: .observedAt)
    )
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(workspaceTabID.rawValue, forKey: .workspaceTabID)
    try container.encode(paneContentID.rawValue, forKey: .paneContentID)
    try container.encodeIfPresent(socketPath, forKey: .socketPath)
    try container.encodeIfPresent(socketName, forKey: .socketName)
    try container.encodeIfPresent(tmuxPaneID, forKey: .tmuxPaneID)
    try container.encodeIfPresent(serverPID, forKey: .serverPID)
    try container.encodeIfPresent(focusedTerminalProofSource, forKey: .focusedTerminalProofSource)
    try container.encodeIfPresent(focusedTerminalProofValue, forKey: .focusedTerminalProofValue)
    try container.encode(observedAt, forKey: .observedAt)
  }
}

public enum TmuxFormatParser {
  public enum ParseError: Error, Sendable, Equatable {
    case malformedRow
    case controlCharacter
    case oversizedField
    case oversizedResultSet
    case invalidPID
    case invalidTargetID
    case invalidCWD
  }

  public static let fieldDelimiter = "\u{1F}"

  public static func parseSessions(_ output: String) throws -> [TmuxSessionSnapshot] {
    try rows(from: output).map { fields in
      guard fields.count == 4 else {
        throw ParseError.malformedRow
      }
      try validateSessionID(fields[0])
      try validateDisplayField(fields[1])
      return TmuxSessionSnapshot(
        id: fields[0],
        name: fields[1],
        isAttached: try parseBool(fields[2]),
        isActive: try parseBool(fields[3])
      )
    }
  }

  public static func parseWindows(_ output: String) throws -> [TmuxWindowSnapshot] {
    try rows(from: output).map { fields in
      guard fields.count == 5 else {
        throw ParseError.malformedRow
      }
      try validateSessionID(fields[0])
      try validateWindowID(fields[1])
      try validateDisplayField(fields[3])
      return TmuxWindowSnapshot(
        sessionID: fields[0],
        id: fields[1],
        index: try parseIndex(fields[2]),
        name: fields[3],
        isActive: try parseBool(fields[4])
      )
    }
  }

  public static func parsePanes(_ output: String) throws -> [TmuxPaneSnapshot] {
    try rows(from: output, validatingFieldContent: false).map { fields in
      guard fields.count == 9 else {
        throw ParseError.malformedRow
      }
      try validateSessionID(fields[0])
      try validateWindowID(fields[1])
      try validatePaneID(fields[2])
      try validateDisplayField(fields[6])
      try validateDisplayField(fields[8])
      return TmuxPaneSnapshot(
        sessionID: fields[0],
        windowID: fields[1],
        id: fields[2],
        index: try parseIndex(fields[3]),
        currentCommand: fields[6],
        pid: try parsePID(fields[7]),
        cwd: validCWD(fields[5]),
        title: fields[8],
        isActive: try parseBool(fields[4])
      )
    }
  }

  public static func parseActiveWindowPanes(
    _ output: String
  ) throws -> [TmuxActiveWindowPaneSnapshot] {
    try rows(from: output).map { fields in
      guard fields.count == 8 else {
        throw ParseError.malformedRow
      }
      try validateWindowID(fields[0])
      try validatePaneID(fields[1])
      return TmuxActiveWindowPaneSnapshot(
        windowID: fields[0],
        id: fields[1],
        left: try parseNonnegativeInt(fields[2]),
        top: try parseNonnegativeInt(fields[3]),
        width: try parseNonnegativeInt(fields[4]),
        height: try parseNonnegativeInt(fields[5]),
        isActive: try parseBool(fields[6]),
        isZoomed: try parseBool(fields[7])
      )
    }
  }

  public static func parseClients(_ output: String) throws -> [TmuxClientSnapshot] {
    try rows(from: output).map { fields in
      guard fields.count == 8 else {
        throw ParseError.malformedRow
      }
      try validateSocketPath(fields[0])
      try validateDisplayField(fields[1])
      try validateDisplayField(fields[2])
      try validateSessionID(fields[3])
      try validateWindowID(fields[4])
      try validatePaneID(fields[5])
      try validateDisplayField(fields[6])
      try validateDisplayField(fields[7])
      return TmuxClientSnapshot(
        socketPath: fields[0],
        socketName: nilIfEmpty(fields[1]),
        clientTarget: nilIfEmpty(fields[2]),
        sessionID: fields[3],
        windowID: fields[4],
        paneID: fields[5],
        proofSource: nilIfEmpty(fields[6]),
        proofValue: nilIfEmpty(fields[7])
      )
    }
  }

  private static func rows(
    from output: String,
    validatingFieldContent: Bool = true
  ) throws -> [[String]] {
    if output.isEmpty {
      return []
    }

    var lines = output.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    if lines.last == "" {
      lines.removeLast()
    }
    guard lines.count <= TerminalContextProviderDetailLimits.maxListCount else {
      throw ParseError.oversizedResultSet
    }

    return try lines.map { line in
      guard !line.isEmpty else {
        throw ParseError.malformedRow
      }
      return try line.components(separatedBy: fieldDelimiter).map { field in
        guard validatingFieldContent else {
          return field
        }
        try validateScalarContent(field)
        return field
      }
    }
  }

  private static func validateDisplayField(_ field: String) throws {
    try validateScalarContent(field)
    guard field.count <= TerminalContextProviderDetailLimits.maxStringLength else {
      throw ParseError.oversizedField
    }
  }

  private static func validateScalarContent(_ field: String) throws {
    if field.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) {
      throw ParseError.controlCharacter
    }
  }

  private static func validateSessionID(_ value: String) throws {
    try validateTargetID(value, prefix: "$")
  }

  private static func validateWindowID(_ value: String) throws {
    try validateTargetID(value, prefix: "@")
  }

  private static func validatePaneID(_ value: String) throws {
    try validateTargetID(value, prefix: "%")
  }

  private static func validateTargetID(_ value: String, prefix: Character) throws {
    try validateDisplayField(value)
    let numericIdentity = value.dropFirst()
    guard value.first == prefix, !numericIdentity.isEmpty, numericIdentity.allSatisfy(\.isNumber)
    else {
      throw ParseError.invalidTargetID
    }
  }

  private static func validateSocketPath(_ value: String) throws {
    try validateDisplayField(value)
    guard value.hasPrefix("/") else {
      throw ParseError.invalidCWD
    }
  }

  private static func validCWD(_ value: String) -> String? {
    TerminalContextProviderDetailLimits.acceptedLocalCWD(value)
  }

  private static func nilIfEmpty(_ value: String) -> String? {
    value.isEmpty ? nil : value
  }

  private static func parseBool(_ value: String) throws -> Bool {
    try validateDisplayField(value)
    switch value {
    case "1":
      return true
    case "0":
      return false
    default:
      throw ParseError.malformedRow
    }
  }

  private static func parseIndex(_ value: String) throws -> Int {
    try validateDisplayField(value)
    guard let index = Int(value), index >= 0 else {
      throw ParseError.malformedRow
    }
    return index
  }

  private static func parseNonnegativeInt(_ value: String) throws -> Int {
    try validateDisplayField(value)
    guard let result = Int(value), result >= 0 else {
      throw ParseError.malformedRow
    }
    return result
  }

  private static func parsePID(_ value: String) throws -> Int {
    try validateDisplayField(value)
    guard let pid = Int(value), pid > 0, pid <= Int(Int32.max) else {
      throw ParseError.invalidPID
    }
    return pid
  }
}
