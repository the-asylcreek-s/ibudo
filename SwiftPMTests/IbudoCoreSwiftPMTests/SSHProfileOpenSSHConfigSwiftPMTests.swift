import Foundation
import IbudoCore
import Testing

@Suite("SSH profile OpenSSH config")
struct SSHProfileOpenSSHConfigSwiftPMTests {
  @Test func aliasInheritsOpenSSHSettingsWhenProfileFieldsAreUnset() throws {
    try withConfig { path in
      let profile = try SSHProfile(
        displayName: "Alias", address: "ibudo-test-alias",
        createdAt: .distantPast, updatedAt: .distantPast)
      let identity = try SSHPaneLaunchIdentity(profile: profile)
      let invocation = try SSHArgvBuilder().buildInvocation(for: identity)
      #expect(!invocation.arguments.contains("-F"))
      #expect(!invocation.arguments.contains("-p"))
      #expect(!invocation.arguments.contains("-l"))
      let settings = try effectiveSettings(invocation, config: path)
      #expect(settings["hostname"] == "127.0.0.1")
      #expect(settings["user"] == "inherited")
      #expect(settings["port"] == "2209")
      #expect(settings["proxycommand"] == "/usr/bin/false")
      #expect(settings["connecttimeout"] == "42")
      #expect(settings["stricthostkeychecking"] == "true")
      #expect(settings["userknownhostsfile"] == "/tmp/ibudo-config-known-hosts")
      #expect(settings["loglevel"] == "QUIET")
    }
  }

  @Test func explicitProfileValuesOverrideAliasSettings() throws {
    try withConfig { path in
      let profile = try SSHProfile(
        displayName: "Alias", address: "ibudo-test-alias", username: "explicit", port: 2222,
        supportedOptions: SSHProfileOptions(
          proxyCommand: "/usr/bin/true", connectTimeout: 7,
          strictHostKeyChecking: .no,
          userKnownHostsFile: "/tmp/ibudo-explicit-known-hosts", logLevel: .error),
        createdAt: .distantPast, updatedAt: .distantPast)
      let invocation = try SSHArgvBuilder().buildInvocation(
        for: SSHPaneLaunchIdentity(profile: profile))
      let settings = try effectiveSettings(invocation, config: path)
      #expect(settings["hostname"] == "127.0.0.1")
      #expect(settings["user"] == "explicit")
      #expect(settings["port"] == "2222")
      #expect(settings["proxycommand"] == "/usr/bin/true")
      #expect(settings["connecttimeout"] == "7")
      #expect(settings["stricthostkeychecking"] == "false")
      #expect(settings["userknownhostsfile"] == "/tmp/ibudo-explicit-known-hosts")
      #expect(settings["loglevel"] == "ERROR")
    }
  }

  @Test func legacySnapshotWithExplicitPortStillDecodes() throws {
    let legacy = Data("""
      {
        "kind":"profile",
        "profileID":"A6C24E85-1D43-4B74-915E-2C8993F9A103",
        "profileRevision":1,
        "snapshot":{
          "address":"ibudo-test-alias",
          "port":22,
          "authenticationMode":"agent_or_default",
          "identityFileReferences":[],
          "supportedOptions":{}
        }
      }
      """.utf8)
    let identity = try JSONDecoder().decode(SSHPaneLaunchIdentity.self, from: legacy)
    guard case .profile(_, _, let snapshot) = identity else {
      Issue.record("Expected profile snapshot")
      return
    }
    #expect(snapshot.port == 22)
    let invocation = try SSHArgvBuilder().buildInvocation(for: identity)
    #expect(invocation.arguments.contains("22"))
  }

  private func withConfig(_ body: (String) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-ssh-config-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: directory) }
    let config = directory.appendingPathComponent("config")
    try """
      Host ibudo-test-alias
        HostName 127.0.0.1
        User inherited
        Port 2209
        ProxyCommand /usr/bin/false
        ConnectTimeout 42
        StrictHostKeyChecking yes
        UserKnownHostsFile /tmp/ibudo-config-known-hosts
        LogLevel QUIET
      """.write(to: config, atomically: true, encoding: .utf8)
    try body(config.path)
  }

  private func effectiveSettings(_ invocation: SSHInvocation, config: String) throws
    -> [String: String]
  {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: invocation.executable)
    process.arguments = ["-G", "-F", config] + invocation.arguments
    let output = Pipe()
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    #expect(process.terminationStatus == 0)
    return String(decoding: data, as: UTF8.self)
      .split(separator: "\n").reduce(into: [String: String]()) { settings, line in
        guard let space = line.firstIndex(of: " ") else { return }
        let key = String(line[..<space])
        if settings[key] == nil {
          settings[key] = String(line[space...].dropFirst())
        }
      }
  }
}
