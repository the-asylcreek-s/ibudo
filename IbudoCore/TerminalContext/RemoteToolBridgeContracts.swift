import Foundation

public enum RemoteToolKind: String, Codable, Sendable, Equatable, Hashable {
  case tmux
  case nvim
}

public struct RemoteToolSessionAddress: Codable, Sendable, Equatable, Hashable {
  public let remoteCapabilitySessionID: String
  public let paneContentID: String
  public let connectionGeneration: String

  public init(
    remoteCapabilitySessionID: String, paneContentID: String, connectionGeneration: String
  ) {
    self.remoteCapabilitySessionID = remoteCapabilitySessionID
    self.paneContentID = paneContentID
    self.connectionGeneration = connectionGeneration
  }
}

public struct RemoteToolContextAddress: Codable, Sendable, Equatable, Hashable {
  public let remoteCapabilitySessionID: String
  public let paneContentID: String
  public let connectionGeneration: String
  public let toolKind: RemoteToolKind
  public let toolInstanceID: String
  public let toolGeneration: UInt64

  public var session: RemoteToolSessionAddress {
    RemoteToolSessionAddress(
      remoteCapabilitySessionID: remoteCapabilitySessionID,
      paneContentID: paneContentID,
      connectionGeneration: connectionGeneration
    )
  }

  public init(
    session: RemoteToolSessionAddress, toolKind: RemoteToolKind,
    toolInstanceID: String, toolGeneration: UInt64
  ) {
    remoteCapabilitySessionID = session.remoteCapabilitySessionID
    paneContentID = session.paneContentID
    connectionGeneration = session.connectionGeneration
    self.toolKind = toolKind
    self.toolInstanceID = toolInstanceID
    self.toolGeneration = toolGeneration
  }
}

public struct RemoteTmuxIdentity: Codable, Sendable, Equatable {
  public let serverID: String
  public let sessionID: String
  public let windowID: String
  public let paneID: String
  public let targets: [RemoteTmuxTarget]

  public init(
    serverID: String, sessionID: String, windowID: String, paneID: String,
    targets: [RemoteTmuxTarget] = []
  ) {
    self.serverID = serverID
    self.sessionID = sessionID
    self.windowID = windowID
    self.paneID = paneID
    self.targets = targets
  }
}

public struct RemoteTmuxTarget: Codable, Sendable, Equatable {
  public let kind: RemoteTmuxTargetKind
  public let id: String
  public let name: String
  public let subtitle: String?

  public init(kind: RemoteTmuxTargetKind, id: String, name: String, subtitle: String? = nil) {
    self.kind = kind
    self.id = id
    self.name = name
    self.subtitle = subtitle
  }
}

public struct RemoteToolRegistration: Codable, Sendable, Equatable {
  public let address: RemoteToolContextAddress
  public let registrationID: String
  public let registrationGeneration: UInt64
  public let capabilityID: String
  public let cwd: String?
  public let tmux: RemoteTmuxIdentity?
  public let capabilities: [String]
  public let currentFile: String?
  public let buffers: [String]
  public let isCurrent: Bool
  public let tmuxPaneID: String?

  public init(
    address: RemoteToolContextAddress, registrationID: String,
    registrationGeneration: UInt64, capabilityID: String, cwd: String? = nil,
    tmux: RemoteTmuxIdentity? = nil, capabilities: [String] = [],
    currentFile: String? = nil, buffers: [String] = [], isCurrent: Bool = true,
    tmuxPaneID: String? = nil
  ) {
    self.address = address
    self.registrationID = registrationID
    self.registrationGeneration = registrationGeneration
    self.capabilityID = capabilityID
    self.cwd = cwd
    self.tmux = tmux
    self.capabilities = capabilities
    self.currentFile = currentFile
    self.buffers = buffers
    self.isCurrent = isCurrent
    self.tmuxPaneID = tmuxPaneID
  }
}

public struct RemoteToolProviderSnapshot: Sendable, Equatable, Codable {
  public let address: RemoteToolSessionAddress
  public let revision: UInt64
  public let registrations: [RemoteToolRegistration]
  public let receivedAt: Date
  private var expiresAt: ContinuousClock.Instant? = nil

  private enum CodingKeys: String, CodingKey {
    case address, revision, registrations, receivedAt
  }

  public init(
    address: RemoteToolSessionAddress, revision: UInt64,
    registrations: [RemoteToolRegistration], receivedAt: Date,
    expiresAt: ContinuousClock.Instant? = nil
  ) {
    self.address = address
    self.revision = revision
    self.registrations = registrations
    self.receivedAt = receivedAt
    self.expiresAt = expiresAt
  }

  public func isFresh(
    at now: Date, clockNow: ContinuousClock.Instant = .now
  ) -> Bool {
    if let expiresAt { return clockNow < expiresAt }
    return now >= receivedAt && now.timeIntervalSince(receivedAt) < 15
  }
}

public struct RemoteToolSnapshotEvent: Codable, Sendable, Equatable {
  public let method: String
  public let address: RemoteToolSessionAddress
  public let revision: UInt64
  public let registrations: [RemoteToolRegistration]

  public init(
    address: RemoteToolSessionAddress, revision: UInt64,
    registrations: [RemoteToolRegistration]
  ) {
    method = "tool.snapshot"
    self.address = address
    self.revision = revision
    self.registrations = registrations
  }
}

public enum RemoteToolActionMethod: String, Codable, Sendable, Equatable {
  case selectTmux = "tool.tmux.select"
  case openNvim = "tool.nvim.open"
}

public enum RemoteTmuxTargetKind: String, Codable, Sendable, Equatable {
  case session
  case window
  case pane
}

public enum RemoteNvimOpenMode: String, Codable, Sendable, Equatable {
  case currentWindow = "current_window"
  case verticalSplit = "vertical_split"
  case horizontalSplit = "horizontal_split"
}

public struct RemoteToolActionRequest: Codable, Sendable, Equatable {
  public let method: RemoteToolActionMethod
  public let address: RemoteToolContextAddress
  public let registrationID: String
  public let registrationGeneration: UInt64
  public let capabilityID: String
  public let targetKind: RemoteTmuxTargetKind?
  public let targetID: String?
  public let absoluteRemotePath: String?
  public let openMode: RemoteNvimOpenMode?

  public init(
    registration: RemoteToolRegistration, method: RemoteToolActionMethod,
    targetKind: RemoteTmuxTargetKind? = nil, targetID: String? = nil,
    absoluteRemotePath: String? = nil, openMode: RemoteNvimOpenMode? = nil
  ) {
    self.method = method
    address = registration.address
    registrationID = registration.registrationID
    registrationGeneration = registration.registrationGeneration
    capabilityID = registration.capabilityID
    self.targetKind = targetKind
    self.targetID = targetID
    self.absoluteRemotePath = absoluteRemotePath
    self.openMode = openMode
  }
}

public enum RemoteToolBridgeError: Error, Sendable, Equatable {
  case unavailable
  case invalidSnapshot
  case staleRegistration
  case unsupportedAction
  case rejected
  case helperRejected(RemoteToolHelperFailureCode)
}

public enum RemoteToolHelperFailureCode: String, Sendable, CaseIterable {
  case staleToolIdentity = "stale_tool_identity"
  case invalidToolTarget = "invalid_tool_target"
  case toolActionFailed = "tool_action_failed"
  case invalidToolMessage = "invalid_tool_message"
  case invalidToolAction = "invalid_tool_action"
  case tmuxUnavailable = "tmux_unavailable"
  case unsupportedMethod = "unsupported_method"
}
