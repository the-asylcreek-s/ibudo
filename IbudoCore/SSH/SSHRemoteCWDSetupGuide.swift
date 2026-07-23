import Foundation

public enum SSHRemoteCWDSetupPlatform: String, CaseIterable, Sendable {
  case linux = "Linux"
  case macOS = "macOS"
}

public enum SSHRemoteCWDSetupShell: String, CaseIterable, Sendable {
  case bash = "Bash"
  case zsh = "Zsh"
}

public struct SSHRemoteCWDSetupProfileSnapshot: Equatable, Sendable {
  public let profileID: UUID
  public let profileRevision: UInt64
  public let displayName: String
  public let username: String?
  public let address: String
  public let port: UInt16

  public init(profile: SSHProfile) {
    profileID = profile.id
    profileRevision = profile.profileRevision
    displayName = profile.displayName
    username = profile.username
    address = profile.address
    port = profile.port ?? 22
  }

  public var endpoint: String {
    let destination = username.map { "\($0)@\(address)" } ?? address
    return "\(destination):\(port)"
  }
}

public struct SSHRemoteCWDSetupGuideContent: Equatable, Sendable {
  public let profile: SSHRemoteCWDSetupProfileSnapshot
  public var platform: SSHRemoteCWDSetupPlatform
  public var shell: SSHRemoteCWDSetupShell

  public init(
    profile: SSHRemoteCWDSetupProfileSnapshot,
    platform: SSHRemoteCWDSetupPlatform = .linux,
    shell: SSHRemoteCWDSetupShell = .bash
  ) {
    self.profile = profile
    self.platform = platform
    self.shell = shell
  }

  public let serverConfigurationPath = "/etc/ssh/sshd_config"
  public let serverConfigurationLine = "AcceptEnv IBUDO_REMOTE_CWD_CHANNEL"
  public let serverEditInstruction =
    "On the remote host, open this SSH server configuration file as an administrator."
  public let serverSettingInstruction =
    "Add IBUDO_REMOTE_CWD_CHANNEL to an existing AcceptEnv directive. If there is no AcceptEnv directive, add the complete line below."

  public var shellStartupPaths: [String] {
    switch shell {
    case .bash: ["~/.bash_profile", "~/.bash_login", "~/.profile"]
    case .zsh: ["~/.zshrc"]
    }
  }

  public var shellSourceLine: String {
    switch shell {
    case .bash:
      #"[ -r "$HOME/.ibudo/shell-integration/ibudo.bash" ] && . "$HOME/.ibudo/shell-integration/ibudo.bash""#
    case .zsh:
      #"[ -r "$HOME/.ibudo/shell-integration/ibudo.zsh" ] && . "$HOME/.ibudo/shell-integration/ibudo.zsh""#
    }
  }

  public var shellEditInstruction: String {
    switch shell {
    case .bash:
      "On the remote host, edit the first existing file in this order. Do not add the hook to all three files."
    case .zsh:
      "On the remote host, edit this file in the profile user's home directory."
    }
  }

  public let shellSettingInstruction =
    "Add this line after existing prompt or theme setup so Ibudo observes the final prompt."

  public var validationCommand: String {
    switch platform {
    case .linux: "sudo sshd -t"
    case .macOS: "sudo /usr/sbin/sshd -t"
    }
  }

  public var applyGuidance: String {
    switch platform {
    case .linux:
      "After validation succeeds, run the command matching the SSH service name used by the distribution."
    case .macOS:
      "Apply the change from System Settings → General → Sharing → Remote Login on the remote Mac."
    }
  }

  public var reloadCommands: [String] {
    switch platform {
    case .linux:
      ["sudo systemctl reload ssh", "sudo systemctl reload sshd"]
    case .macOS:
      []
    }
  }

  public let rollbackGuidance =
    "Remove IBUDO_REMOTE_CWD_CHANNEL without removing unrelated AcceptEnv names, remove the shell source line, validate the server configuration, and reconnect."
}
