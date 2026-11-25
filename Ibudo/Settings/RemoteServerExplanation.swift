import IbudoCore

struct RemoteServerExplanation: Error {
  let message: String
  let fix: String
  let phase: RemoteServerPhase?

  init(error: Error, viewerName: String? = nil, remoteName: String? = nil) {
    let code: String
    let phase: RemoteServerPhase?

    switch error {
    case ServerServiceError.remoteWithPhase(let reason, _, let failedPhase):
      code = reason
      phase = RemoteServerPhase(rawValue: failedPhase)
    case ServerServiceError.remote(let reason, _):
      code = reason
      phase = nil
    case ServerServiceError.versionMismatch(let mismatch):
      code = mismatch.rawValue
      phase = .checkVersion
    default:
      code = "local_unavailable"
      phase = nil
    }
    self.init(code: code, phase: phase, viewerName: viewerName, remoteName: remoteName)
  }

  static func isVersionMismatch(_ code: String) -> Bool {
    code == "version_mismatch" || ServerWireVersionMismatch(rawValue: code) != nil
  }

  init(unavailable message: String) {
    self.message = message
    fix = "Then retry."
    phase = nil
  }

  init(
    code: String, phase: RemoteServerPhase? = nil, viewerName: String? = nil,
    remoteName: String? = nil
  ) {
    self.phase = phase
    (message, fix) =
      switch code {
      case "profile_missing":
        ("The SSH profile is missing or unavailable.", "Check the SSH profile and try again.")
      case "host_key":
        (
          "The host key could not be verified.",
          "Connect with ssh in a terminal and follow its host key instructions. Then retry."
        )
      case "key_login_required":
        (
          "This Mac could not sign in with a key.",
          "Set up key login for this SSH profile, then retry."
        )
      case "ssh_failed":
        (
          "The connection could not be made.",
          "Check the SSH profile and make sure the other Mac is reachable. Then retry."
        )
      case "ssh_config_forward_failed":
        (
          "A forward in your SSH config for this host could not open.",
          "Close the other SSH session or remove the forward from your SSH config, then retry."
        )
      case "server_not_running":
        (
          "Ibudo is not running on the other Mac.",
          "Log in on \(remoteName ?? "the other Mac") if you enabled server startup at login. "
            + "Otherwise, open Ibudo there, then retry."
        )
      case ServerWireVersionMismatch.viewerLower.rawValue:
        (
          viewerName.map { "Update Ibudo on \($0) (this Mac)." } ?? "Update Ibudo on this Mac.",
          "Then retry."
        )
      case ServerWireVersionMismatch.remoteLower.rawValue:
        ("Update Ibudo on \(remoteName ?? "the other Mac").", "Then retry.")
      case "version_mismatch":
        ("The Macs use different protocol versions. Update Ibudo on the older Mac.", "Then retry.")
      case "identity_mismatch":
        (
          "A different Ibudo installation answered.",
          "If you intended to connect to it, remove the server and add it again."
        )
      case "duplicate_server":
        (
          "This Mac is already in the server list.",
          "Use the existing entry or choose the SSH profile for a different Mac."
        )
      case "connection_lost":
        ("The connection was lost.", "Make sure the other Mac is reachable, then retry.")
      case "registry_unavailable":
        (
          "The server list is unavailable.",
          "Try again. If the problem persists, restart Ibudo on this Mac."
        )
      case "local_owner_required":
        (
          "This window cannot change the server list.",
          "Open Ibudo directly on this Mac and try again."
        )
      default:
        ("The server request could not be completed.", "Try again from Servers in Settings.")
      }
  }
}
