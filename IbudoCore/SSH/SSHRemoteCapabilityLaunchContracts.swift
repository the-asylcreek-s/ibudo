import Foundation

public struct SSHCapabilityConnectionGeneration: Sendable, Equatable, Hashable {
  private let value: UUID
  private let lifecycle: Lifecycle

  public init() {
    self.value = UUID()
    lifecycle = Lifecycle()
  }

  public static func == (lhs: Self, rhs: Self) -> Bool { lhs.value == rhs.value }

  public func hash(into hasher: inout Hasher) { hasher.combine(value) }

  @_spi(SSHCapabilityLifecycle) public var isEnded: Bool { lifecycle.isEnded }

  @_spi(SSHCapabilityLifecycle) public func markEnded() { lifecycle.markEnded() }

  private final class Lifecycle: @unchecked Sendable {
    private let lock = NSLock()
    private var ended = false

    var isEnded: Bool { lock.withLock { ended } }

    func markEnded() { lock.withLock { ended = true } }
  }
}

public enum SSHCapabilityProcessRole: String, Sendable, Codable, Equatable, Hashable, CaseIterable {
  case evaluation
  case probe
  case upload
  case bootstrap
  case cleanup
  case primary
  case filesystem
}

public enum SSHCapabilityAgentAuthenticationPolicy: String, Sendable, Equatable {
  case allowed
  case disabled

  public static func resolve(for identity: SSHPaneLaunchIdentity) -> Self {
    switch identity {
    case .manual(let intent):
      return intent.agentPolicy == .openSSHDefault ? .allowed : .disabled
    case .profile(_, _, let snapshot):
      return snapshot.authenticationMode == .agentOrDefault ? .allowed : .disabled
    }
  }
}

public struct SSHCapabilitySafetyPolicyVersion: Sendable, Equatable, Hashable,
  RawRepresentable
{
  public static let current = Self(rawValue: 1)

  public let rawValue: UInt16

  public init(rawValue: UInt16) {
    self.rawValue = rawValue
  }
}

public enum SSHCapabilityDestinationSemantics: Sendable, Equatable {
  case manual(configFilePath: String)
  case profile(SSHProfileLaunchSnapshot)
}

public struct ResolvedSSHCapabilityLaunch: Sendable, Equatable {
  public let paneContentID: PaneContentID
  public let connectionGeneration: SSHCapabilityConnectionGeneration
  public let launchIdentity: SSHPaneLaunchIdentity
  public let destinationSemantics: SSHCapabilityDestinationSemantics
  public let agentAuthenticationPolicy: SSHCapabilityAgentAuthenticationPolicy
  public let safetyPolicyVersion: SSHCapabilitySafetyPolicyVersion

  private init(
    paneContentID: PaneContentID,
    connectionGeneration: SSHCapabilityConnectionGeneration,
    launchIdentity: SSHPaneLaunchIdentity,
    destinationSemantics: SSHCapabilityDestinationSemantics,
    agentAuthenticationPolicy: SSHCapabilityAgentAuthenticationPolicy,
    safetyPolicyVersion: SSHCapabilitySafetyPolicyVersion = .current
  ) {
    self.paneContentID = paneContentID
    self.connectionGeneration = connectionGeneration
    self.launchIdentity = launchIdentity
    self.destinationSemantics = destinationSemantics
    self.agentAuthenticationPolicy = agentAuthenticationPolicy
    self.safetyPolicyVersion = safetyPolicyVersion
  }

  public static func resolve(
    paneContentID: PaneContentID,
    connectionGeneration: SSHCapabilityConnectionGeneration,
    launchIdentity: SSHPaneLaunchIdentity,
    manualConfigFilePath: String? = nil
  ) throws -> Self {
    let destinationSemantics: SSHCapabilityDestinationSemantics
    switch launchIdentity {
    case .manual:
      guard let manualConfigFilePath else {
        throw ResolvedSSHCapabilityLaunchError.missingManualConfig
      }
      guard manualConfigFilePath.hasPrefix("/"), !manualConfigFilePath.contains("\0"),
        !manualConfigFilePath.contains("\n")
      else {
        throw ResolvedSSHCapabilityLaunchError.invalidManualConfigPath
      }
      destinationSemantics = .manual(configFilePath: manualConfigFilePath)
    case .profile(_, _, let snapshot):
      guard manualConfigFilePath == nil else {
        throw ResolvedSSHCapabilityLaunchError.unexpectedManualConfig
      }
      destinationSemantics = .profile(snapshot)
    }

    return Self(
      paneContentID: paneContentID,
      connectionGeneration: connectionGeneration,
      launchIdentity: launchIdentity,
      destinationSemantics: destinationSemantics,
      agentAuthenticationPolicy: .resolve(for: launchIdentity)
    )
  }
}

public enum ResolvedSSHCapabilityLaunchError: Error, Sendable, Equatable {
  case missingManualConfig
  case unexpectedManualConfig
  case invalidManualConfigPath
}

public struct SSHCapabilityEventIdentity: Sendable, Equatable {
  public let paneContentID: PaneContentID
  public let generation: SSHCapabilityConnectionGeneration

  public init(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration
  ) {
    self.paneContentID = paneContentID
    self.generation = generation
  }
}

public struct SSHCapabilityProcessIdentity: Sendable, Equatable, Hashable {
  public let paneContentID: PaneContentID
  public let generation: SSHCapabilityConnectionGeneration
  public let role: SSHCapabilityProcessRole

  public init(
    paneContentID: PaneContentID,
    generation: SSHCapabilityConnectionGeneration,
    role: SSHCapabilityProcessRole
  ) {
    self.paneContentID = paneContentID
    self.generation = generation
    self.role = role
  }
}

public enum SSHCapabilityEnvironmentPolicy {
  public static let systemPath = "/usr/bin:/bin:/usr/sbin:/sbin"
  private static let appOwnedControlNames: Set<String> = [
    "IBUDO_WORKSPACE_ID", "IBUDO_WORKSPACE_TAB_ID", "IBUDO_PANE_ID", "IBUDO_PANE_INDEX",
    "IBUDO_SOCKET_PATH", "IBUDO_APP_BOOT_ID", "IBUDO_LOCAL_CONTROL_SOCKET",
  ]

  public static func manual(
    captured: [String: String],
    agentAuthentication: SSHCapabilityAgentAuthenticationPolicy
  ) -> [String: String] {
    var environment = captured.filter { key, _ in
      !appOwnedControlNames.contains(key)
        && !(key.hasPrefix("IBUDO_") && key.contains("CREDENTIAL"))
        && key != "SSH_ASKPASS" && key != "SSH_ASKPASS_REQUIRE"
    }
    environment["SSH_ASKPASS_REQUIRE"] = "never"
    if agentAuthentication == .disabled {
      environment.removeValue(forKey: "SSH_AUTH_SOCK")
    }
    return environment
  }

  public static func profile(
    captured: [String: String],
    agentAuthentication: SSHCapabilityAgentAuthenticationPolicy
  ) -> [String: String] {
    let permittedNames = ["HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "LC_CTYPE"]
    var environment = captured.filter { permittedNames.contains($0.key) }
    environment["PATH"] = systemPath
    environment["SSH_ASKPASS_REQUIRE"] = "never"
    if agentAuthentication == .allowed, let socket = captured["SSH_AUTH_SOCK"] {
      environment["SSH_AUTH_SOCK"] = socket
    }
    return environment
  }
}
