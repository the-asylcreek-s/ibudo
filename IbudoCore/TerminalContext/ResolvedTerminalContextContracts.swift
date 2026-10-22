import Foundation

public enum TerminalContextCWDSource: String, Sendable, Codable, Equatable {
  case nvimPlugin = "nvim_plugin"
  case tmuxActivePane = "tmux_active_pane"
  case shellReported = "shell_reported"
  case sshRemote = "ssh_remote"
  case requested
  case none
}

public enum TerminalContextProviderStatus: String, Sendable, Codable, Equatable {
  case available
  case unavailable
  case stale
  case invalid
  case notRegistered = "not_registered"
  case notApplicable = "not_applicable"
}

public enum TerminalContextProviderKind: String, Sendable, Codable, Equatable {
  case shell
  case requestedCWD = "requested"
  case ssh
  case tmux
  case nvimPlugin = "nvim"
}

public enum TerminalContextCapability: String, Sendable, Codable, Equatable {
  case reportLocalCWD = "report_local_cwd"
  case reportRemoteCWD = "report_remote_cwd"
  case describeRemoteLocation = "describe_remote_location"
  case reportFocusedFile = "report_focused_file"
  case reportActivePane = "report_active_pane"
  case reportRunningProgram = "report_running_program"
}

public enum TerminalContextUnavailableReason: String, Sendable, Codable, Equatable {
  case providerUnavailable = "provider_unavailable"
  case providerNotRegistered = "provider_not_registered"
  case providerNotApplicable = "provider_not_applicable"
  case staleContext = "stale_context"
  case invalidContext = "invalid_context"
  case unsupportedPaneKind = "unsupported_pane_kind"
  case noReportedCWD = "no_reported_cwd"
  case noRemoteCWD = "remote_cwd_unavailable"
}

public enum NvimOpenFileMode: String, Sendable, Codable, Equatable {
  case currentWindow = "current_window"
  case verticalSplit = "vertical_split"
  case horizontalSplit = "horizontal_split"
}

public enum NvimTerminalContextCapability: String, Sendable, Codable, Equatable {
  case openFileInCurrentWindow = "open_file_current_window"
  case openFileInVerticalSplit = "open_file_vertical_split"
  case openFileInHorizontalSplit = "open_file_horizontal_split"
}

public enum NvimTerminalContextDiagnosticCode: String, Sendable, Codable, Equatable {
  case instanceMissing = "nvim_instance_missing"
  case instanceStale = "nvim_instance_stale"
  case pathOutsideTrustedContext = "nvim_path_outside_trusted_context"
  case rpcUnavailable = "nvim_rpc_unavailable"
  case rpcRejected = "nvim_rpc_rejected"
}

public enum TerminalContextProviderDetailLimits {
  public static let maxStringLength = 256
  public static let maxListCount = 16

  public static func bounded(_ value: String?) -> String? {
    value.map { String($0.prefix(maxStringLength)) }
  }

  public static func bounded(_ values: [String]) -> [String] {
    values.prefix(maxListCount).map { String($0.prefix(maxStringLength)) }
  }

  public static func bounded<T>(_ values: [T]) -> [T] {
    Array(values.prefix(maxListCount))
  }

  public static func acceptedLocalCWD(_ value: String?) -> String? {
    guard let value, !value.isEmpty, value.hasPrefix("/") else {
      return nil
    }
    guard !hasControlCharacters(value) else {
      return nil
    }
    return value
  }

  static func diagnosticLocalCWD(_ value: String?) -> String? {
    guard let value, !value.isEmpty else {
      return nil
    }
    if let accepted = acceptedLocalCWD(value) {
      return accepted
    }
    guard !hasControlCharacters(value) else {
      return nil
    }
    return bounded(value)
  }

  private static func hasControlCharacters(_ value: String) -> Bool {
    value.unicodeScalars.contains { $0.value < 32 || $0.value == 127 }
  }

}

public struct TerminalToolContextSnapshot: Sendable, Codable, Equatable {
  public static let maxStringLength = TerminalContextProviderDetailLimits.maxStringLength
  public static let maxListCount = TerminalContextProviderDetailLimits.maxListCount

  public var providerKind: TerminalContextProviderKind
  public var displayName: String?
  public var displayDetails: [String]

  public init(
    providerKind: TerminalContextProviderKind,
    displayName: String? = nil,
    displayDetails: [String] = []
  ) {
    self.providerKind = providerKind
    self.displayName = TerminalContextProviderDetailLimits.bounded(displayName)
    self.displayDetails = TerminalContextProviderDetailLimits.bounded(displayDetails)
  }

  private enum CodingKeys: String, CodingKey {
    case providerKind
    case displayName
    case displayDetails
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      providerKind: try container.decode(TerminalContextProviderKind.self, forKey: .providerKind),
      displayName: try container.decodeIfPresent(String.self, forKey: .displayName),
      displayDetails: try container.decodeIfPresent([String].self, forKey: .displayDetails) ?? []
    )
  }
}

public struct TerminalContextProviderStatusSnapshot: Sendable, Codable, Equatable {
  public var kind: TerminalContextProviderKind
  public var status: TerminalContextProviderStatus

  public init(
    kind: TerminalContextProviderKind,
    status: TerminalContextProviderStatus
  ) {
    self.kind = kind
    self.status = status
  }
}

public struct ShellTerminalContextProviderSnapshot: Sendable, Codable, Equatable {
  public var status: TerminalContextProviderStatus
  public var reportedCWD: String?
  public var toolContext: TerminalToolContextSnapshot?
  public var capabilities: [TerminalContextCapability]
  public var unavailableReasons: [TerminalContextUnavailableReason]

  public init(
    status: TerminalContextProviderStatus = .notRegistered,
    reportedCWD: String? = nil,
    toolContext: TerminalToolContextSnapshot? = nil,
    capabilities: [TerminalContextCapability] = [],
    unavailableReasons: [TerminalContextUnavailableReason] = []
  ) {
    self.status = status
    self.reportedCWD = reportedCWD
    self.toolContext = toolContext
    self.capabilities = TerminalContextProviderDetailLimits.bounded(capabilities)
    self.unavailableReasons = TerminalContextProviderDetailLimits.bounded(unavailableReasons)
  }

  private enum CodingKeys: String, CodingKey {
    case status
    case reportedCWD
    case toolContext
    case capabilities
    case unavailableReasons
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      status: try container.decodeIfPresent(TerminalContextProviderStatus.self, forKey: .status)
        ?? .notRegistered,
      reportedCWD: try container.decodeIfPresent(String.self, forKey: .reportedCWD),
      toolContext: try container.decodeIfPresent(
        TerminalToolContextSnapshot.self,
        forKey: .toolContext
      ),
      capabilities: try container.decodeIfPresent(
        [TerminalContextCapability].self,
        forKey: .capabilities
      ) ?? [],
      unavailableReasons: try container.decodeIfPresent(
        [TerminalContextUnavailableReason].self,
        forKey: .unavailableReasons
      ) ?? []
    )
  }
}

public struct RequestedCWDTerminalContextProviderSnapshot: Sendable, Codable, Equatable {
  public var status: TerminalContextProviderStatus
  public var requestedCWD: String?
  public var toolContext: TerminalToolContextSnapshot?
  public var capabilities: [TerminalContextCapability]
  public var unavailableReasons: [TerminalContextUnavailableReason]

  public init(
    status: TerminalContextProviderStatus = .notRegistered,
    requestedCWD: String? = nil,
    toolContext: TerminalToolContextSnapshot? = nil,
    capabilities: [TerminalContextCapability] = [],
    unavailableReasons: [TerminalContextUnavailableReason] = []
  ) {
    self.status = status
    self.requestedCWD = requestedCWD
    self.toolContext = toolContext
    self.capabilities = TerminalContextProviderDetailLimits.bounded(capabilities)
    self.unavailableReasons = TerminalContextProviderDetailLimits.bounded(unavailableReasons)
  }

  private enum CodingKeys: String, CodingKey {
    case status
    case requestedCWD
    case toolContext
    case capabilities
    case unavailableReasons
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      status: try container.decodeIfPresent(TerminalContextProviderStatus.self, forKey: .status)
        ?? .notRegistered,
      requestedCWD: try container.decodeIfPresent(String.self, forKey: .requestedCWD),
      toolContext: try container.decodeIfPresent(
        TerminalToolContextSnapshot.self,
        forKey: .toolContext
      ),
      capabilities: try container.decodeIfPresent(
        [TerminalContextCapability].self,
        forKey: .capabilities
      ) ?? [],
      unavailableReasons: try container.decodeIfPresent(
        [TerminalContextUnavailableReason].self,
        forKey: .unavailableReasons
      ) ?? []
    )
  }
}

public struct SSHTerminalContextProviderSnapshot: Sendable, Codable, Equatable {
  public var status: TerminalContextProviderStatus
  public var remoteCWD: RemoteLocation?
  public var toolContext: TerminalToolContextSnapshot?
  public var capabilities: [TerminalContextCapability]
  public var unavailableReasons: [TerminalContextUnavailableReason]

  public init(
    status: TerminalContextProviderStatus = .notRegistered,
    remoteCWD: RemoteLocation? = nil,
    toolContext: TerminalToolContextSnapshot? = nil,
    capabilities: [TerminalContextCapability] = [],
    unavailableReasons: [TerminalContextUnavailableReason] = []
  ) {
    self.status = status
    self.remoteCWD = remoteCWD
    self.toolContext = toolContext
    self.capabilities = TerminalContextProviderDetailLimits.bounded(capabilities)
    self.unavailableReasons = TerminalContextProviderDetailLimits.bounded(unavailableReasons)
  }

  private enum CodingKeys: String, CodingKey {
    case status
    case remoteCWD
    case toolContext
    case capabilities
    case unavailableReasons
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      status: try container.decodeIfPresent(TerminalContextProviderStatus.self, forKey: .status)
        ?? .notRegistered,
      remoteCWD: try container.decodeIfPresent(RemoteLocation.self, forKey: .remoteCWD),
      toolContext: try container.decodeIfPresent(
        TerminalToolContextSnapshot.self,
        forKey: .toolContext
      ),
      capabilities: try container.decodeIfPresent(
        [TerminalContextCapability].self,
        forKey: .capabilities
      ) ?? [],
      unavailableReasons: try container.decodeIfPresent(
        [TerminalContextUnavailableReason].self,
        forKey: .unavailableReasons
      ) ?? []
    )
  }
}

public struct TmuxTerminalContextProviderSnapshot: Sendable, Codable, Equatable {
  public var status: TerminalContextProviderStatus
  public var socketPath: String?
  public var socketName: String?
  public let serverPID: Int?
  public var activeSessionID: String?
  public var activeSessionName: String?
  public var activeWindowID: String?
  public var activeWindowName: String?
  public var activePaneID: String?
  public var activePaneCWD: String?
  public var activePaneCurrentCommand: String?
  public var activePanePID: Int?
  public var selectableSessions: [TmuxSessionSnapshot]
  public var selectableWindows: [TmuxWindowSnapshot]
  public var selectablePanes: [TmuxPaneSnapshot]
  public var clientIdentity: TmuxClientSnapshot?
  public var lastSeenAt: Date?
  public var staleAfter: TimeInterval?
  public var tmuxCapabilities: [TmuxTerminalContextSwitchCapability]
  public var toolContext: TerminalToolContextSnapshot?
  public var capabilities: [TerminalContextCapability]
  public var unavailableReasons: [TerminalContextUnavailableReason]

  public init(
    status: TerminalContextProviderStatus = .notRegistered,
    socketPath: String? = nil,
    socketName: String? = nil,
    serverPID: Int? = nil,
    activeSessionID: String? = nil,
    activeSessionName: String? = nil,
    activeWindowID: String? = nil,
    activeWindowName: String? = nil,
    activePaneID: String? = nil,
    activePaneCWD: String? = nil,
    activePaneCurrentCommand: String? = nil,
    activePanePID: Int? = nil,
    selectableSessions: [TmuxSessionSnapshot] = [],
    selectableWindows: [TmuxWindowSnapshot] = [],
    selectablePanes: [TmuxPaneSnapshot] = [],
    clientIdentity: TmuxClientSnapshot? = nil,
    lastSeenAt: Date? = nil,
    staleAfter: TimeInterval? = nil,
    tmuxCapabilities: [TmuxTerminalContextSwitchCapability] = [],
    toolContext: TerminalToolContextSnapshot? = nil,
    capabilities: [TerminalContextCapability] = [],
    unavailableReasons: [TerminalContextUnavailableReason] = []
  ) {
    self.status = status
    self.socketPath = TerminalContextProviderDetailLimits.bounded(socketPath)
    self.socketName = TerminalContextProviderDetailLimits.bounded(socketName)
    self.serverPID = serverPID.flatMap { $0 > 0 ? $0 : nil }
    self.activeSessionID = TerminalContextProviderDetailLimits.bounded(activeSessionID)
    self.activeSessionName = TerminalContextProviderDetailLimits.bounded(activeSessionName)
    self.activeWindowID = TerminalContextProviderDetailLimits.bounded(activeWindowID)
    self.activeWindowName = TerminalContextProviderDetailLimits.bounded(activeWindowName)
    self.activePaneID = TerminalContextProviderDetailLimits.bounded(activePaneID)
    self.activePaneCWD = TerminalContextProviderDetailLimits.diagnosticLocalCWD(activePaneCWD)
    self.activePaneCurrentCommand = TerminalContextProviderDetailLimits.bounded(
      activePaneCurrentCommand
    )
    self.activePanePID = activePanePID
    self.selectableSessions = TerminalContextProviderDetailLimits.bounded(selectableSessions)
    self.selectableWindows = TerminalContextProviderDetailLimits.bounded(selectableWindows)
    self.selectablePanes = TerminalContextProviderDetailLimits.bounded(selectablePanes)
    self.clientIdentity = clientIdentity
    self.lastSeenAt = lastSeenAt
    self.staleAfter = staleAfter
    self.tmuxCapabilities = TerminalContextProviderDetailLimits.bounded(tmuxCapabilities)
    self.toolContext = toolContext
    self.capabilities = TerminalContextProviderDetailLimits.bounded(capabilities)
    self.unavailableReasons = TerminalContextProviderDetailLimits.bounded(unavailableReasons)
  }

  private enum CodingKeys: String, CodingKey {
    case status
    case socketPath
    case socketName
    case serverPID
    case activeSessionID
    case activeSessionName
    case activeWindowID
    case activeWindowName
    case activePaneID
    case activePaneCWD
    case activePaneCurrentCommand
    case activePanePID
    case selectableSessions
    case selectableWindows
    case selectablePanes
    case clientIdentity
    case lastSeenAt
    case staleAfter
    case tmuxCapabilities
    case toolContext
    case capabilities
    case unavailableReasons
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      status: try container.decodeIfPresent(TerminalContextProviderStatus.self, forKey: .status)
        ?? .notRegistered,
      socketPath: try container.decodeIfPresent(String.self, forKey: .socketPath),
      socketName: try container.decodeIfPresent(String.self, forKey: .socketName),
      serverPID: try container.decodeIfPresent(Int.self, forKey: .serverPID),
      activeSessionID: try container.decodeIfPresent(String.self, forKey: .activeSessionID),
      activeSessionName: try container.decodeIfPresent(String.self, forKey: .activeSessionName),
      activeWindowID: try container.decodeIfPresent(String.self, forKey: .activeWindowID),
      activeWindowName: try container.decodeIfPresent(String.self, forKey: .activeWindowName),
      activePaneID: try container.decodeIfPresent(String.self, forKey: .activePaneID),
      activePaneCWD: try container.decodeIfPresent(String.self, forKey: .activePaneCWD),
      activePaneCurrentCommand: try container.decodeIfPresent(
        String.self,
        forKey: .activePaneCurrentCommand
      ),
      activePanePID: try container.decodeIfPresent(Int.self, forKey: .activePanePID),
      selectableSessions: try container.decodeIfPresent(
        [TmuxSessionSnapshot].self,
        forKey: .selectableSessions
      ) ?? [],
      selectableWindows: try container.decodeIfPresent(
        [TmuxWindowSnapshot].self,
        forKey: .selectableWindows
      ) ?? [],
      selectablePanes: try container.decodeIfPresent(
        [TmuxPaneSnapshot].self,
        forKey: .selectablePanes
      ) ?? [],
      clientIdentity: try container.decodeIfPresent(
        TmuxClientSnapshot.self,
        forKey: .clientIdentity
      ),
      lastSeenAt: try container.decodeIfPresent(Date.self, forKey: .lastSeenAt),
      staleAfter: try container.decodeIfPresent(TimeInterval.self, forKey: .staleAfter),
      tmuxCapabilities: try container.decodeIfPresent(
        [TmuxTerminalContextSwitchCapability].self,
        forKey: .tmuxCapabilities
      ) ?? [],
      toolContext: try container.decodeIfPresent(
        TerminalToolContextSnapshot.self,
        forKey: .toolContext
      ),
      capabilities: try container.decodeIfPresent(
        [TerminalContextCapability].self,
        forKey: .capabilities
      ) ?? [],
      unavailableReasons: try container.decodeIfPresent(
        [TerminalContextUnavailableReason].self,
        forKey: .unavailableReasons
      ) ?? []
    )
  }
}

public struct NvimTerminalContextProviderSnapshot: Sendable, Codable, Equatable {
  public var status: TerminalContextProviderStatus
  public var instanceID: String?
  public var currentFilePath: String?
  public var workingDirectory: String?
  public var bufferFilePaths: [String]
  public var rpcAddress: String?
  public var tmuxPaneID: String?
  public var surfaceIdentity: NvimTerminalSurfaceIdentity
  public var supportedOpenModes: [NvimOpenFileMode]
  public private(set) var nvimCapabilities: [NvimTerminalContextCapability]
  public var lastSeenAt: Date?
  public var staleAfter: TimeInterval?
  public var toolContext: TerminalToolContextSnapshot?
  public var capabilities: [TerminalContextCapability]
  public var unavailableReasons: [TerminalContextUnavailableReason]

  public var focusedFilePath: String? {
    get {
      currentFilePath
    }
    set {
      currentFilePath = TerminalContextProviderDetailLimits.bounded(newValue)
    }
  }

  public init(
    status: TerminalContextProviderStatus = .notRegistered,
    focusedFilePath: String? = nil,
    workingDirectory: String? = nil,
    instanceID: String? = nil,
    currentFilePath: String? = nil,
    bufferFilePaths: [String] = [],
    rpcAddress: String? = nil,
    tmuxPaneID: String? = nil,
    surfaceIdentity: NvimTerminalSurfaceIdentity = .local,
    supportedOpenModes: [NvimOpenFileMode] = [],
    nvimCapabilities: [NvimTerminalContextCapability] = [],
    lastSeenAt: Date? = nil,
    staleAfter: TimeInterval? = nil,
    toolContext: TerminalToolContextSnapshot? = nil,
    capabilities: [TerminalContextCapability] = [],
    unavailableReasons: [TerminalContextUnavailableReason] = []
  ) {
    self.status = status
    self.instanceID = TerminalContextProviderDetailLimits.bounded(instanceID)
    self.currentFilePath = TerminalContextProviderDetailLimits.bounded(
      currentFilePath ?? focusedFilePath
    )
    self.workingDirectory = TerminalContextProviderDetailLimits.bounded(workingDirectory)
    self.bufferFilePaths = TerminalContextProviderDetailLimits.bounded(bufferFilePaths)
    self.rpcAddress = TerminalContextProviderDetailLimits.bounded(rpcAddress)
    self.tmuxPaneID = TerminalContextProviderDetailLimits.bounded(tmuxPaneID)
    self.surfaceIdentity = surfaceIdentity
    self.supportedOpenModes = TerminalContextProviderDetailLimits.bounded(supportedOpenModes)
    self.nvimCapabilities = TerminalContextProviderDetailLimits.bounded(nvimCapabilities)
    self.lastSeenAt = lastSeenAt
    self.staleAfter = staleAfter
    self.toolContext = toolContext
    self.capabilities = TerminalContextProviderDetailLimits.bounded(capabilities)
    self.unavailableReasons = TerminalContextProviderDetailLimits.bounded(unavailableReasons)
  }

  private enum CodingKeys: String, CodingKey {
    case status
    case instanceID
    case currentFilePath
    case focusedFilePath
    case workingDirectory
    case bufferFilePaths
    case rpcAddress
    case tmuxPaneID
    case surfaceIdentity
    case supportedOpenModes
    case nvimCapabilities
    case lastSeenAt
    case staleAfter
    case toolContext
    case capabilities
    case unavailableReasons
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    self.init(
      status: try container.decodeIfPresent(TerminalContextProviderStatus.self, forKey: .status)
        ?? .notRegistered,
      focusedFilePath: try container.decodeIfPresent(String.self, forKey: .focusedFilePath),
      workingDirectory: try container.decodeIfPresent(String.self, forKey: .workingDirectory),
      instanceID: try container.decodeIfPresent(String.self, forKey: .instanceID),
      currentFilePath: try container.decodeIfPresent(String.self, forKey: .currentFilePath),
      bufferFilePaths: try container.decodeIfPresent([String].self, forKey: .bufferFilePaths) ?? [],
      rpcAddress: try container.decodeIfPresent(String.self, forKey: .rpcAddress),
      tmuxPaneID: try container.decodeIfPresent(String.self, forKey: .tmuxPaneID),
      surfaceIdentity: try container.decodeIfPresent(
        NvimTerminalSurfaceIdentity.self,
        forKey: .surfaceIdentity
      ) ?? .local,
      supportedOpenModes: try container.decodeIfPresent(
        [NvimOpenFileMode].self,
        forKey: .supportedOpenModes
      ) ?? [],
      nvimCapabilities: try container.decodeIfPresent(
        [NvimTerminalContextCapability].self,
        forKey: .nvimCapabilities
      ) ?? [],
      lastSeenAt: try container.decodeIfPresent(Date.self, forKey: .lastSeenAt),
      staleAfter: try container.decodeIfPresent(TimeInterval.self, forKey: .staleAfter),
      toolContext: try container.decodeIfPresent(
        TerminalToolContextSnapshot.self,
        forKey: .toolContext
      ),
      capabilities: try container.decodeIfPresent(
        [TerminalContextCapability].self,
        forKey: .capabilities
      ) ?? [],
      unavailableReasons: try container.decodeIfPresent(
        [TerminalContextUnavailableReason].self,
        forKey: .unavailableReasons
      ) ?? []
    )
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(status, forKey: .status)
    try container.encodeIfPresent(instanceID, forKey: .instanceID)
    try container.encodeIfPresent(currentFilePath, forKey: .currentFilePath)
    try container.encodeIfPresent(focusedFilePath, forKey: .focusedFilePath)
    try container.encodeIfPresent(workingDirectory, forKey: .workingDirectory)
    try container.encode(bufferFilePaths, forKey: .bufferFilePaths)
    try container.encodeIfPresent(rpcAddress, forKey: .rpcAddress)
    try container.encodeIfPresent(tmuxPaneID, forKey: .tmuxPaneID)
    try container.encode(surfaceIdentity, forKey: .surfaceIdentity)
    try container.encode(supportedOpenModes, forKey: .supportedOpenModes)
    try container.encode(nvimCapabilities, forKey: .nvimCapabilities)
    try container.encodeIfPresent(lastSeenAt, forKey: .lastSeenAt)
    try container.encodeIfPresent(staleAfter, forKey: .staleAfter)
    try container.encodeIfPresent(toolContext, forKey: .toolContext)
    try container.encode(capabilities, forKey: .capabilities)
    try container.encode(unavailableReasons, forKey: .unavailableReasons)
  }
}

public struct ResolvedTerminalContextSnapshot: Sendable, Codable, Equatable {
  public var workspaceID: WorkspaceID
  public var workspaceTabID: WorkspaceTabID
  public var paneContentID: PaneContentID
  public var paneKind: PaneKind
  public var resolvedAt: Date
  public var remoteTools: RemoteToolProviderSnapshot?
  public var remoteConnectionGeneration: SSHCapabilityConnectionGeneration?
  public var remoteCapabilitySessionID: String?
  public var localCWD: String?
  public var remoteCWD: RemoteLocation?
  public var providerGeneration: UInt64?
  public var providerResourceGeneration: UInt64?
  public var cwdSource: TerminalContextCWDSource
  public var providerStatuses: [TerminalContextProviderStatusSnapshot]
  public var toolContexts: [TerminalToolContextSnapshot]
  public var shell: ShellTerminalContextProviderSnapshot
  public var requestedCWD: RequestedCWDTerminalContextProviderSnapshot
  public var ssh: SSHTerminalContextProviderSnapshot
  public var tmux: TmuxTerminalContextProviderSnapshot
  public var nvim: NvimTerminalContextProviderSnapshot
  public var capabilities: [TerminalContextCapability]
  public var unavailableReasons: [TerminalContextUnavailableReason]

  public init(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    paneKind: PaneKind,
    resolvedAt: Date,
    remoteTools: RemoteToolProviderSnapshot? = nil,
    remoteConnectionGeneration: SSHCapabilityConnectionGeneration? = nil,
    remoteCapabilitySessionID: String? = nil,
    localCWD: String? = nil,
    remoteCWD: RemoteLocation? = nil,
    providerGeneration: UInt64? = nil,
    providerResourceGeneration: UInt64? = nil,
    cwdSource: TerminalContextCWDSource = .none,
    providerStatuses: [TerminalContextProviderStatusSnapshot] = [],
    toolContexts: [TerminalToolContextSnapshot] = [],
    shell: ShellTerminalContextProviderSnapshot = ShellTerminalContextProviderSnapshot(),
    requestedCWD: RequestedCWDTerminalContextProviderSnapshot =
      RequestedCWDTerminalContextProviderSnapshot(),
    ssh: SSHTerminalContextProviderSnapshot = SSHTerminalContextProviderSnapshot(),
    tmux: TmuxTerminalContextProviderSnapshot = TmuxTerminalContextProviderSnapshot(),
    nvim: NvimTerminalContextProviderSnapshot = NvimTerminalContextProviderSnapshot(),
    capabilities: [TerminalContextCapability] = [],
    unavailableReasons: [TerminalContextUnavailableReason] = []
  ) {
    self.workspaceID = workspaceID
    self.workspaceTabID = workspaceTabID
    self.paneContentID = paneContentID
    self.paneKind = paneKind
    self.resolvedAt = resolvedAt
    self.remoteTools = remoteTools
    self.remoteConnectionGeneration = remoteConnectionGeneration
    self.remoteCapabilitySessionID = remoteCapabilitySessionID
    self.localCWD = localCWD
    self.remoteCWD = remoteCWD
    self.providerGeneration = providerGeneration
    self.providerResourceGeneration = providerResourceGeneration
    self.cwdSource = cwdSource
    self.providerStatuses = TerminalContextProviderDetailLimits.bounded(providerStatuses)
    self.toolContexts = TerminalContextProviderDetailLimits.bounded(toolContexts)
    self.shell = shell
    self.requestedCWD = requestedCWD
    self.ssh = ssh
    self.tmux = tmux
    self.nvim = nvim
    self.capabilities = TerminalContextProviderDetailLimits.bounded(capabilities)
    self.unavailableReasons = TerminalContextProviderDetailLimits.bounded(unavailableReasons)
  }

  private enum CodingKeys: String, CodingKey {
    case workspaceID
    case workspaceTabID
    case paneContentID
    case paneKind
    case resolvedAt
    case localCWD
    case remoteCWD
    case providerGeneration
    case providerResourceGeneration
    case cwdSource
    case providerStatuses
    case toolContexts
    case shell
    case requestedCWD
    case ssh
    case tmux
    case nvim
    case capabilities
    case unavailableReasons
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let paneKindRawValue = try container.decode(String.self, forKey: .paneKind)

    guard let paneKind = PaneKind(rawValue: paneKindRawValue) else {
      throw DecodingError.dataCorruptedError(
        forKey: .paneKind,
        in: container,
        debugDescription: "Unknown pane kind: \(paneKindRawValue)"
      )
    }

    self.init(
      workspaceID: WorkspaceID(try container.decode(String.self, forKey: .workspaceID)),
      workspaceTabID: WorkspaceTabID(try container.decode(String.self, forKey: .workspaceTabID)),
      paneContentID: PaneContentID(try container.decode(String.self, forKey: .paneContentID)),
      paneKind: paneKind,
      resolvedAt: try container.decode(Date.self, forKey: .resolvedAt),
      localCWD: try container.decodeIfPresent(String.self, forKey: .localCWD),
      remoteCWD: try container.decodeIfPresent(RemoteLocation.self, forKey: .remoteCWD),
      providerGeneration: try container.decodeIfPresent(UInt64.self, forKey: .providerGeneration),
      providerResourceGeneration: try container.decodeIfPresent(UInt64.self, forKey: .providerResourceGeneration),
      cwdSource: try container.decodeIfPresent(TerminalContextCWDSource.self, forKey: .cwdSource)
        ?? .none,
      providerStatuses: try container.decodeIfPresent(
        [TerminalContextProviderStatusSnapshot].self,
        forKey: .providerStatuses
      ) ?? [],
      toolContexts: try container.decodeIfPresent(
        [TerminalToolContextSnapshot].self,
        forKey: .toolContexts
      ) ?? [],
      shell: try container.decodeIfPresent(
        ShellTerminalContextProviderSnapshot.self,
        forKey: .shell
      ) ?? ShellTerminalContextProviderSnapshot(),
      requestedCWD: try container.decodeIfPresent(
        RequestedCWDTerminalContextProviderSnapshot.self,
        forKey: .requestedCWD
      ) ?? RequestedCWDTerminalContextProviderSnapshot(),
      ssh: try container.decodeIfPresent(SSHTerminalContextProviderSnapshot.self, forKey: .ssh)
        ?? SSHTerminalContextProviderSnapshot(),
      tmux: try container.decodeIfPresent(TmuxTerminalContextProviderSnapshot.self, forKey: .tmux)
        ?? TmuxTerminalContextProviderSnapshot(),
      nvim: try container.decodeIfPresent(NvimTerminalContextProviderSnapshot.self, forKey: .nvim)
        ?? NvimTerminalContextProviderSnapshot(),
      capabilities: try container.decodeIfPresent(
        [TerminalContextCapability].self,
        forKey: .capabilities
      ) ?? [],
      unavailableReasons: try container.decodeIfPresent(
        [TerminalContextUnavailableReason].self,
        forKey: .unavailableReasons
      ) ?? []
    )
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(workspaceID.rawValue, forKey: .workspaceID)
    try container.encode(workspaceTabID.rawValue, forKey: .workspaceTabID)
    try container.encode(paneContentID.rawValue, forKey: .paneContentID)
    try container.encode(paneKind.rawValue, forKey: .paneKind)
    try container.encode(resolvedAt, forKey: .resolvedAt)
    try container.encodeIfPresent(localCWD, forKey: .localCWD)
    try container.encodeIfPresent(remoteCWD, forKey: .remoteCWD)
    try container.encodeIfPresent(providerGeneration, forKey: .providerGeneration)
    try container.encodeIfPresent(providerResourceGeneration, forKey: .providerResourceGeneration)
    try container.encode(cwdSource, forKey: .cwdSource)
    try container.encode(providerStatuses, forKey: .providerStatuses)
    try container.encode(toolContexts, forKey: .toolContexts)
    try container.encode(shell, forKey: .shell)
    try container.encode(requestedCWD, forKey: .requestedCWD)
    try container.encode(ssh, forKey: .ssh)
    try container.encode(tmux, forKey: .tmux)
    try container.encode(nvim, forKey: .nvim)
    try container.encode(capabilities, forKey: .capabilities)
    try container.encode(unavailableReasons, forKey: .unavailableReasons)
  }
}
