import IbudoCore

struct RemoteServerExplanation: Error {
  /// Where the failure is read, for the codes whose text depends on it.
  enum Context { case general, addByCode, sshRoute }

  let message: String
  let fix: String
  let phase: RemoteServerPhase?

  init(
    error: Error, viewerName: String? = nil, remoteName: String? = nil, context: Context = .general
  ) {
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
    self.init(
      code: code, phase: phase, viewerName: viewerName, remoteName: remoteName, context: context)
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
    remoteName: String? = nil, context: Context = .general
  ) {
    self.phase = phase
    if let text = Self.networkText(code, context: context, other: remoteName ?? "the other Mac") {
      (message, fix) = text
      return
    }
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
        (
          "ibùdó is not running on the other Mac.",
          "Log in on \(remoteName ?? "the other Mac") if you enabled server startup at login. "
            + "Otherwise, open ibùdó there, then retry."
        )
      case ServerWireVersionMismatch.viewerLower.rawValue:
        (
          viewerName.map { "Update ibùdó on \($0) (this Mac)." } ?? "Update ibùdó on this Mac.",
          "Then retry."
        )
      case ServerWireVersionMismatch.remoteLower.rawValue:
        ("Update ibùdó on \(remoteName ?? "the other Mac").", "Then retry.")
      case "version_mismatch":
        ("The Macs use different protocol versions. Update ibùdó on the older Mac.", "Then retry.")
      case "identity_mismatch":
        (
          "A different ibùdó installation answered.",
          "If you intended to connect to it, remove the server and add it again."
        )
      case "duplicate_server":
        (
          "The profile leads to this Mac, or to a Mac that is already in the server list.",
          "Use the existing entry, where you can also add an SSH route, "
            + "or choose the SSH profile for a different Mac."
        )
      case "name_too_long":
        ("That name is too long.", "Choose a shorter one.")
      case "connection_lost":
        ("The connection was lost.", "Make sure the other Mac is reachable, then retry.")
      case "registry_unavailable":
        (
          "The server list is unavailable.",
          "Try again. If the problem persists, restart ibùdó on this Mac."
        )
      case "local_owner_required":
        (
          "This window cannot change the server list.",
          "Open ibùdó directly on this Mac and try again."
        )
      default:
        ("The server request could not be completed.", "Try again from Servers in Settings.")
      }
  }

  /// The codes of network connections and routes. Nil for the rest.
  private static func networkText(
    _ code: String, context: Context, other: String
  ) -> (String, String)? {
    switch (code, context) {
    case ("identity_mismatch", .sshRoute):
      ("This profile leads to a different Mac.", "Choose the SSH profile for \(other).")
    case ("identity_mismatch", .addByCode):
      (
        "This Mac says it is one that is already in the server list, but its key is different.",
        "If it is the same Mac, remove it from the list and add it again."
      )
    case ("invalid_request", .addByCode):
      ("That address is not valid.", "Enter the address the other Mac shows, such as 10.0.10.10.")
    case ("duplicate_server", .addByCode):
      ("That address leads to this Mac.", "Use the other Mac's address.")
    case ("duplicate_server", .sshRoute):
      ("Another server already uses this profile.", "Choose the SSH profile for \(other).")
    case ("network_unreachable", _):
      (
        context == .addByCode
          ? "The other Mac did not answer at that address."
          : "The other Mac did not answer over the network.",
        "Check that both Macs are on the same network or VPN, "
          + "and that it allows connections over the network."
      )
    case ("wrong_code", _):
      ("That code is not right.", "Check the code on the other Mac.")
    case ("code_expired", _):
      (
        "That code has expired or was already used.",
        "Choose Pair a Device again on the other Mac."
      )
    case ("network_unavailable", _):
      ("The other Mac could not save the pairing.", "Try again.")
    case ("not_paired", _):
      ("The other Mac no longer accepts this one.", "Add it again with a new code.")
    case ("public_address", _):
      ("ibùdó only connects over private networks.", "Use the Mac's home or VPN address.")
    case ("last_route", _):
      ("This is the only route to \(other).", "To forget \(other), choose Remove… in its menu.")
    default:
      nil
    }
  }
}
