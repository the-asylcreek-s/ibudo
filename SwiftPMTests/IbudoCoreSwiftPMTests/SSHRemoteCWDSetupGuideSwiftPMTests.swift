import Foundation
import Testing

@testable import IbudoCore

@Suite("SSH remote cwd setup guide")
struct SSHRemoteCWDSetupGuideSwiftPMTests {
  @Test("profile snapshot formats an immutable endpoint")
  func profileSnapshotEndpoint() throws {
    let profile = try Self.profile(username: "lasyl", port: 2222)

    let snapshot = SSHRemoteCWDSetupProfileSnapshot(profile: profile)

    #expect(snapshot.profileID == profile.id)
    #expect(snapshot.profileRevision == profile.profileRevision)
    #expect(snapshot.displayName == "Lasyl Book")
    #expect(snapshot.endpoint == "lasyl@lasyl-book:2222")
  }

  @Test("missing username and port use the address and default SSH port")
  func profileSnapshotDefaults() throws {
    let snapshot = SSHRemoteCWDSetupProfileSnapshot(
      profile: try Self.profile(username: nil, port: nil))

    #expect(snapshot.endpoint == "lasyl-book:22")
  }

  @Test("guide defaults to Linux and Bash with exact setup payloads")
  func defaultContent() throws {
    let guide = SSHRemoteCWDSetupGuideContent(
      profile: SSHRemoteCWDSetupProfileSnapshot(profile: try Self.profile()))

    #expect(guide.platform == .linux)
    #expect(guide.shell == .bash)
    #expect(guide.serverConfigurationPath == "/etc/ssh/sshd_config")
    #expect(guide.serverConfigurationLine == "AcceptEnv IBUDO_REMOTE_CWD_CHANNEL")
    #expect(guide.serverEditInstruction.contains("remote host"))
    #expect(guide.serverSettingInstruction.contains("existing AcceptEnv"))
    #expect(guide.shellStartupPaths == ["~/.bash_profile", "~/.bash_login", "~/.profile"])
    #expect(guide.shellEditInstruction.contains("first existing file"))
    #expect(guide.shellEditInstruction.contains("Do not add"))
    #expect(
      guide.shellSourceLine
        == #"[ -r "$HOME/.ibudo/shell-integration/ibudo.bash" ] && . "$HOME/.ibudo/shell-integration/ibudo.bash""#
    )
    #expect(guide.validationCommand == "sudo sshd -t")
    #expect(
      guide.reloadCommands
        == ["sudo systemctl reload ssh", "sudo systemctl reload sshd"]
    )
  }

  @Test("macOS and Zsh selections derive matching instructions")
  func selectedContent() throws {
    var guide = SSHRemoteCWDSetupGuideContent(
      profile: SSHRemoteCWDSetupProfileSnapshot(profile: try Self.profile()))

    guide.platform = .macOS
    guide.shell = .zsh

    #expect(guide.shellStartupPaths == ["~/.zshrc"])
    #expect(
      guide.shellSourceLine
        == #"[ -r "$HOME/.ibudo/shell-integration/ibudo.zsh" ] && . "$HOME/.ibudo/shell-integration/ibudo.zsh""#
    )
    #expect(guide.validationCommand == "sudo /usr/sbin/sshd -t")
    #expect(guide.applyGuidance.contains("Remote Login"))
    #expect(guide.applyGuidance.contains("System Settings"))
    #expect(guide.reloadCommands.isEmpty)
  }

  @Test("rollback preserves unrelated AcceptEnv names")
  func rollbackGuidance() throws {
    let guide = SSHRemoteCWDSetupGuideContent(
      profile: SSHRemoteCWDSetupProfileSnapshot(profile: try Self.profile()))

    #expect(guide.rollbackGuidance.contains("IBUDO_REMOTE_CWD_CHANNEL"))
    #expect(guide.rollbackGuidance.contains("unrelated AcceptEnv names"))
  }

  private static func profile(
    username: String? = "lasyl",
    port: UInt16? = 22
  ) throws -> SSHProfile {
    try SSHProfile(
      id: UUID(uuidString: "10000000-0000-0000-0000-000000000001")!,
      profileRevision: 7,
      displayName: "Lasyl Book",
      address: "lasyl-book",
      username: username,
      port: port,
      createdAt: Date(timeIntervalSince1970: 1),
      updatedAt: Date(timeIntervalSince1970: 2)
    )
  }
}
