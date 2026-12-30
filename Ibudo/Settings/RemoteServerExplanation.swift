import IbudoCore

struct RemoteServerExplanation: Error {
  /// Where the failure is read, for the codes whose text depends on it.
  enum Context { case general, addByCode }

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
    if let text = Self.networkText(code, phase: phase, context: context) {
      (message, fix) = text
      return
    }
    // The versions are compared after the code has been used up.
    let afterUpdate =
      context == .addByCode ? "Then link it again with a new code." : "Then retry."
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
          afterUpdate
        )
      case ServerWireVersionMismatch.remoteLower.rawValue:
        ("Update ibùdó on \(remoteName ?? "the other Mac").", afterUpdate)
      case "version_mismatch":
        ("The Macs use different protocol versions. Update ibùdó on the older Mac.", afterUpdate)
      case "identity_mismatch":
        (
          "Something other than the linked ibùdó answered.",
          "If ibùdó was set up anew on the other Mac, remove the server and link it again."
        )
      case "duplicate_server":
        (
          "The profile leads to this Mac, or to a Mac that is already in the server list.",
          "Use the existing entry, or remove it first and link the Mac again. "
            + "If this is the wrong Mac, choose another SSH profile."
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

  /// The codes of network connections. Nil for the rest.
  private static func networkText(
    _ code: String, phase: RemoteServerPhase?, context: Context
  ) -> (String, String)? {
    switch (code, context) {
    case ("identity_mismatch", .addByCode):
      (
        "This Mac says it is one that is already in the server list, but its key is different.",
        "If it is the same Mac, remove it from the list, then link it again with a new code."
      )
    case ("invalid_request", .addByCode):
      ("That address is not valid.", "Enter the address the other Mac shows, such as 10.0.10.10.")
    case ("duplicate_server", .addByCode):
      ("That address leads to this Mac.", "Use the other Mac's address.")
    case ("saved_over_ssh", _):
      (
        "That Mac is already in the server list, over SSH.",
        "Remove it from the list, then link it again with a new code."
      )
    case (_, .addByCode)
    where phase == .checkVersion
      && [
        "network_unreachable", "network_refused", "network_silent", "name_not_found", "not_ibudo",
      ]
      .contains(code):
      (
        "The other Mac accepted the code, then stopped answering.",
        "Link it again with a new code."
      )
    case ("network_unreachable", _):
      (
        context == .addByCode
          ? "The other Mac did not answer at that address."
          : "The other Mac did not answer over the network.",
        "Check that both Macs are on the same network or VPN, "
          + "and that it allows connections over the network."
      )
    case ("network_refused", .addByCode):
      (
        "Nothing accepts connections at that address.",
        "Open ibùdó on the other Mac and turn on Allow connections over the network."
      )
    case ("network_refused", _):
      (
        "The connection was refused.",
        "Open ibùdó on the other Mac and check that it allows connections over the network. "
          + "Away from home, check the VPN on both Macs."
      )
    case ("network_silent", .addByCode):
      (
        "That address accepted the connection, then did not answer.",
        "A firewall on the other Mac, such as Little Snitch, "
          + "may be waiting for you to answer its prompt."
      )
    case ("network_silent", _):
      // Also what a VPN looks like for some seconds after a change of network.
      (
        "The connection opened, then no answer came.",
        "If this stays, a firewall on the other Mac, such as Little Snitch, "
          + "may be waiting for you to answer its prompt."
      )
    case ("name_not_found", .addByCode):
      (
        "No Mac with that name was found.",
        "Check the name, or use the address the other Mac shows."
      )
    case ("name_not_found", _):
      (
        "The other Mac's name was not found.",
        "Check that it is awake and on the same network or VPN."
      )
    case ("not_ibudo", .addByCode):
      (
        "Something other than ibùdó answered at that address.",
        "Check the address the other Mac shows."
      )
    case ("not_ibudo", _):
      (
        "Something other than ibùdó answered.",
        "Another program may be using port 2704 on the other Mac. Its Servers page says so. "
          + "Away from home, check the VPN on both Macs."
      )
    case ("wrong_code", _):
      ("That code is not right.", "Check the code on the other Mac.")
    case ("code_expired", _):
      (
        "That code has expired or was already used.",
        "Choose Link a Device again on the other Mac."
      )
    case ("network_unavailable", _):
      ("The other Mac could not save the link.", "Try again.")
    case ("not_paired", _):
      ("The other Mac no longer accepts this one.", "Link it again with a new code.")
    case ("public_address", _):
      ("ibùdó only connects over private networks.", "Use the Mac's home or VPN address.")
    default:
      nil
    }
  }
}
