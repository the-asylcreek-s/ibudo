import Foundation

public enum TerminalContextLocality: String, Sendable, Equatable {
  case local
  case remote
}

public struct TerminalContextTarget: Sendable, Equatable {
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
}

extension ResolvedTerminalContextSnapshot {
  public var selectedRemoteTool: RemoteToolRegistration? {
    guard paneKind == .sshTerminal, let remoteTools,
      remoteTools.address.paneContentID == paneContentID.rawValue,
      remoteTools.isFresh(at: resolvedAt)
    else { return nil }
    for kind in [RemoteToolKind.nvim, .tmux] {
      let candidates = remoteTools.registrations.filter {
        $0.address.session == remoteTools.address && $0.address.toolKind == kind
          && $0.isCurrent && Self.acceptedRemotePath($0.cwd)
      }
      if candidates.count == 1 {
        return candidates[0]
      }
    }
    return nil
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
      remoteSession: paneKind == .sshTerminal ? remoteTools?.address : nil,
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
