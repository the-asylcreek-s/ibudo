import Foundation

public enum TerminalContextLocality: String, Codable, Sendable, Equatable {
  case local
  case remote
}

public struct TerminalContextTarget: Codable, Sendable, Equatable {
  public let locality: TerminalContextLocality
  public let paneContentID: PaneContentID
  public let cwdSource: TerminalContextCWDSource
  public let path: String?
  public let remoteConnectionGeneration: SSHCapabilityConnectionGeneration?
  public let remoteCapabilitySessionID: String?
  public let remoteSession: RemoteToolSessionAddress?
  public let remoteTool: RemoteToolContextAddress?
  public let registrationGeneration: UInt64?
  public let localToolInstanceID: String?

  public func rebindingManagedSSHConnection(to live: Self) -> Self? {
    guard locality == .remote, live.locality == .remote, paneContentID == live.paneContentID,
      let sessionID = remoteCapabilitySessionID, !sessionID.isEmpty,
      sessionID == live.remoteCapabilitySessionID, let generation = live.remoteConnectionGeneration
    else { return nil }
    // A captured file keeps its root and tool provenance while viewers track their own generation.
    return Self(
      locality: locality, paneContentID: paneContentID, cwdSource: cwdSource, path: path,
      remoteConnectionGeneration: generation, remoteCapabilitySessionID: sessionID,
      remoteSession: remoteSession, remoteTool: remoteTool, registrationGeneration: registrationGeneration,
      localToolInstanceID: localToolInstanceID)
  }
}

extension ResolvedTerminalContextSnapshot {
  public var selectedRemoteTool: RemoteToolRegistration? {
    guard paneKind == .sshTerminal, let remoteTools,
      remoteTools.address.paneContentID == paneContentID.rawValue,
      remoteTools.isFresh(at: resolvedAt)
    else { return nil }
    return remoteTools.selectedResourceTool
  }

  public var contextTarget: TerminalContextTarget {
    let selected = selectedRemoteTool
    return TerminalContextTarget(
      locality: paneKind == .sshTerminal ? .remote : .local,
      paneContentID: paneContentID,
      cwdSource: cwdSource,
      path: paneKind == .sshTerminal ? remoteCWD?.path : localCWD,
      remoteConnectionGeneration: remoteConnectionGeneration,
      remoteCapabilitySessionID: remoteCapabilitySessionID,
      remoteSession: selected?.address.session,
      remoteTool: selected?.address,
      registrationGeneration: selected?.registrationGeneration,
      localToolInstanceID: paneKind == .terminal ? nvim.instanceID : nil
    )
  }

  public static func acceptedRemotePath(_ value: String?) -> Bool {
    guard let value, value.hasPrefix("/"), value.utf8.count <= 4096,
      !value.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
    else { return false }
    return !value.split(separator: "/", omittingEmptySubsequences: false).contains("..")
  }
}
