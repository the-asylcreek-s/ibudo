import IbudoCore

struct RemoteServerExplanation {
  let message: String
  let fix: String
  let phase: RemoteServerPhase?

  init(error: Error) {
    switch error {
    case ServerServiceError.remoteWithPhase(let code, _, let phase):
      self.init(code: code, phase: RemoteServerPhase(rawValue: phase))
    case ServerServiceError.remote(let code, _):
      self.init(code: code)
    default:
      self.init(code: "local_unavailable")
    }
  }

  init(code: String, phase: RemoteServerPhase? = nil) {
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
      case "server_not_running":
        ("Ibudo is not running on the other Mac.", "Open Ibudo on that Mac, then retry.")
      case "version_mismatch":
        ("The Macs use different protocol versions.", "Update Ibudo on the older Mac, then retry.")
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
