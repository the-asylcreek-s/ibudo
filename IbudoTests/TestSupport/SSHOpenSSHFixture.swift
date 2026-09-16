import Darwin
import Foundation
import IbudoCore

final class SSHOpenSSHFixture {
  struct DaemonOwnershipSnapshot {
    let processIsRunning: Bool
    let pidFileMatchesProcess: Bool
    let loopbackConnects: Bool
  }
  enum HostKey {
    case a
    case b
  }

  enum SensitivePath: CaseIterable {
    case clientIdentity
    case knownHosts
    case daemonConfig
  }

  enum FixtureError: Error, CustomStringConvertible {
    case unsafePath(String)
    case commandFailed(String, Int32, String)
    case daemonFailed(String)
    case unavailable(String)

    var description: String {
      switch self {
      case .unsafePath(let path): "Unsafe fixture path: \(path)"
      case .commandFailed(let command, let status, let output):
        "\(command) exited \(status): \(output)"
      case .daemonFailed(let output): "sshd did not become ready: \(output)"
      case .unavailable(let reason): reason
      }
    }
  }

  static let sshURL = URL(fileURLWithPath: "/usr/bin/ssh")
  static let sshdURL = URL(fileURLWithPath: "/usr/sbin/sshd")
  static let sshKeygenURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
  static let sftpServerURL = URL(fileURLWithPath: "/usr/libexec/sftp-server")

  let rootURL: URL
  private(set) var port: UInt16
  let username: String
  let knownHostsURL: URL
  let revokedHostsURL: URL
  let version: String
  private(set) var lastDaemonProcessIdentifier: Int32 = -1
  private(set) var daemonStartAttemptPorts: [UInt16] = []

  var daemonProcessIdentifier: Int32 {
    daemon?.processIdentifier ?? -1
  }

  private let markerURL: URL
  private let homeURL: URL
  private let remoteHomeURL: URL
  private let forceCommandURL: URL
  private let ingressAliasURL: URL
  let controlMasterSocketURL: URL
  private let capabilitySSHURL: URL
  private let capabilityInvocationLogURL: URL
  private let hostKeyAURL: URL
  private let hostKeyBURL: URL
  private let clientKeyURL: URL
  private let authorizedKeysURL: URL
  private let configURL: URL
  private let pidURL: URL
  private let logURL: URL
  private var daemon: Process?
  private var daemonPipe: Pipe?
  private var controlMasterProcesses: [Process] = []
  private var daemonOutput = SSHOpenSSHLockedBuffer()
  private var capabilityIsolationEnabled = false
  private var remoteCWDAcceptEnvEnabled = false

  static func make(initialPort: UInt16? = nil) throws -> SSHOpenSSHFixture {
    let fileManager = FileManager.default
    let temporaryDirectory = try canonicalExistingURL(fileManager.temporaryDirectory)
    let rootURL = temporaryDirectory.appendingPathComponent("ibudo-ssh09-\(UUID().uuidString)")
    guard !fileManager.fileExists(atPath: rootURL.path) else {
      throw FixtureError.unsafePath(rootURL.path)
    }
    try fileManager.createDirectory(at: rootURL, withIntermediateDirectories: false)
    do {
      return try SSHOpenSSHFixture(rootURL: rootURL, initialPort: initialPort)
    } catch {
      try? fileManager.removeItem(at: rootURL)
      throw error
    }
  }

  private init(rootURL: URL, initialPort: UInt16?) throws {
    self.rootURL = try Self.canonicalExistingURL(rootURL)
    port = try initialPort ?? Self.availableLoopbackPort()
    username = NSUserName()
    markerURL = self.rootURL.appendingPathComponent(".ibudo-ssh09-fixture")
    homeURL = self.rootURL.appendingPathComponent("home")
    remoteHomeURL = self.rootURL.appendingPathComponent("remote-home")
    forceCommandURL = self.rootURL.appendingPathComponent("force-command")
    ingressAliasURL = URL(
      fileURLWithPath: "/private/tmp/i12-\(UUID().uuidString.prefix(8))"
    )
    controlMasterSocketURL = URL(
      fileURLWithPath: "/private/tmp/i12m-\(UUID().uuidString.prefix(8))"
    )
    capabilitySSHURL = self.rootURL.appendingPathComponent("capability-ssh")
    capabilityInvocationLogURL = self.rootURL.appendingPathComponent("capability-ssh-argv")
    hostKeyAURL = self.rootURL.appendingPathComponent("host-a")
    hostKeyBURL = self.rootURL.appendingPathComponent("host-b")
    clientKeyURL = self.rootURL.appendingPathComponent("client")
    authorizedKeysURL = self.rootURL.appendingPathComponent("authorized_keys")
    knownHostsURL = self.rootURL.appendingPathComponent("known_hosts")
    revokedHostsURL = self.rootURL.appendingPathComponent("revoked_hosts")
    configURL = self.rootURL.appendingPathComponent("sshd_config")
    pidURL = self.rootURL.appendingPathComponent("sshd.pid")
    logURL = self.rootURL.appendingPathComponent("sshd.log")
    version = try Self.command(Self.sshURL, ["-V"], acceptsStderr: true).output

    try validateRoot()
    try preflightBinaries()
    try safeWrite(Data("ibudo-ssh09\n".utf8), to: markerURL, mode: 0o600)
    try FileManager.default.createDirectory(at: homeURL, withIntermediateDirectories: false)
    try FileManager.default.createDirectory(at: remoteHomeURL, withIntermediateDirectories: false)
    try FileManager.default.createDirectory(
      at: remoteHomeURL.appendingPathComponent("tmp"),
      withIntermediateDirectories: false
    )
    try setPermissions(rootURL, mode: 0o700)
    try setPermissions(homeURL, mode: 0o700)
    try setPermissions(remoteHomeURL, mode: 0o700)
    try setPermissions(remoteHomeURL.appendingPathComponent("tmp"), mode: 0o700)
    try safeWrite(
      Data(
        "#!/bin/sh\nHOME='\(remoteHomeURL.path)'\nTMPDIR='\(ingressAliasURL.path)'\nexport HOME TMPDIR\nif [ -r \"$HOME/.acceptance-shell\" ]; then SHELL=$(cat \"$HOME/.acceptance-shell\"); export SHELL; fi\ncd \"$HOME\" || exit 1\nif [ -n \"${SSH_ORIGINAL_COMMAND-}\" ]; then exec /bin/sh -c \"$SSH_ORIGINAL_COMMAND\"; fi\ncd \"$HOME\" || exit 1\nexec /bin/bash --noprofile --rcfile \"$HOME/.bashrc\" -i\n"
          .utf8
      ),
      to: forceCommandURL,
      mode: 0o700
    )
    try generateKeys()
    try safeWrite(Data(), to: knownHostsURL, mode: 0o600)
    try safeWrite(Data(), to: revokedHostsURL, mode: 0o600)
    try safeWrite(
      Data(
        "#!/bin/sh\nprintf '%s\\n' \"$@\" >> '\(capabilityInvocationLogURL.path)'\nexec /usr/bin/ssh -o UserKnownHostsFile='\(knownHostsURL.path)' -o GlobalKnownHostsFile=/dev/null -o StrictHostKeyChecking=yes \"$@\"\n"
          .utf8
      ),
      to: capabilitySSHURL,
      mode: 0o700
    )
    try FileManager.default.createSymbolicLink(
      at: ingressAliasURL,
      withDestinationURL: remoteHomeURL.appendingPathComponent("tmp")
    )
  }

  func startDaemon(hostKey: HostKey) throws {
    guard daemon == nil else { throw FixtureError.unavailable("sshd is already running") }
    let hostKeyURL = hostKey == .a ? hostKeyAURL : hostKeyBURL
    var failures: [String] = []
    for attempt in 0..<3 {
      if attempt > 0 { port = try Self.availableLoopbackPort() }
      daemonStartAttemptPorts.append(port)
      try removeFileIfPresent(pidURL)
      try writeConfig(hostKeyURL: hostKeyURL)
      _ = try Self.command(
        Self.sshdURL,
        ["-T", "-f", configURL.path, "-C", "user=\(username),host=localhost,addr=127.0.0.1"]
      )
      try launchDaemonProcess()

      let deadline = Date().addingTimeInterval(5)
      while Date() < deadline {
        let ownership = try daemonOwnershipSnapshot()
        if ownership.processIsRunning,
          ownership.pidFileMatchesProcess,
          ownership.loopbackConnects
        {
          return
        }
        if ownership.processIsRunning == false { break }
        usleep(20_000)
      }
      failures.append(daemonOutput.string)
      try stopDaemon()
    }
    throw FixtureError.daemonFailed(failures.joined(separator: " | "))
  }

  func enableRemoteCapabilityIsolation() {
    precondition(daemon == nil)
    capabilityIsolationEnabled = true
  }

  func enableRemoteCWDAcceptEnv() {
    precondition(daemon == nil)
    remoteCWDAcceptEnvEnabled = true
  }

  func stopDaemon() throws {
    guard let process = daemon else { return }
    let recordedPID = process.processIdentifier
    if process.isRunning { process.terminate() }
    if process.isRunning, !Self.waitForExit(process, timeout: 3) {
      let pidText = try? String(contentsOf: pidURL, encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      guard pidText == String(recordedPID) else {
        throw FixtureError.daemonFailed("refused SIGKILL because fixture PID did not match")
      }
      _ = kill(recordedPID, SIGKILL)
      guard Self.waitForExit(process, timeout: 2) else {
        throw FixtureError.daemonFailed("fixture sshd did not exit after SIGKILL")
      }
    }
    process.waitUntilExit()
    daemonPipe?.fileHandleForReading.readabilityHandler = nil
    try? daemonPipe?.fileHandleForReading.close()
    daemonPipe = nil
    daemon = nil
  }

  func daemonOwnershipSnapshot() throws -> DaemonOwnershipSnapshot {
    guard let process = daemon else {
      return DaemonOwnershipSnapshot(
        processIsRunning: false,
        pidFileMatchesProcess: false,
        loopbackConnects: false
      )
    }
    let pidFileMatchesProcess: Bool
    var pidInformation = stat()
    if lstat(pidURL.path, &pidInformation) == 0 {
      try validateExistingDescendant(pidURL)
      let text = try String(contentsOf: pidURL, encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines)
      pidFileMatchesProcess = text == String(process.processIdentifier)
    } else {
      guard errno == ENOENT else { throw FixtureError.unsafePath(pidURL.path) }
      pidFileMatchesProcess = false
    }
    return DaemonOwnershipSnapshot(
      processIsRunning: process.isRunning,
      pidFileMatchesProcess: pidFileMatchesProcess,
      loopbackConnects: Self.canConnect(to: port)
    )
  }

  func cleanup() throws {
    for process in controlMasterProcesses where process.isRunning {
      process.terminate()
      _ = Self.waitForExit(process, timeout: 2)
    }
    controlMasterProcesses.removeAll()
    try stopDaemon()
    try removeControlMasterSocket()
    try removeIngressAlias()
    var rootInformation = stat()
    if lstat(rootURL.path, &rootInformation) == -1 {
      guard errno == ENOENT else { throw FixtureError.unsafePath(rootURL.path) }
      return
    }
    try validateRoot()
    try validateCleanupRoot()
    try FileManager.default.removeItem(at: rootURL)
  }

  func startControlMaster(configURL: URL, host: String) throws -> (processID: pid_t, socket: URL) {
    try validateExistingDescendant(configURL)
    let socket = controlMasterSocketURL
    let process = Process()
    process.executableURL = Self.sshURL
    process.arguments = ["-F", configURL.path, "-M", "-N", host]
    process.environment = clientEnvironment()
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    controlMasterProcesses.append(process)
    let deadline = Date().addingTimeInterval(5)
    while Date() < deadline {
      if FileManager.default.fileExists(atPath: socket.path) {
        return (process.processIdentifier, socket)
      }
      if !process.isRunning { break }
      usleep(20_000)
    }
    throw FixtureError.unavailable("control master did not become ready")
  }

  func controlMasterIsRunning(configURL: URL, host: String, socket: URL) throws -> Bool {
    try validateExistingDescendant(configURL)
    guard socket == controlMasterSocketURL else { throw FixtureError.unsafePath(socket.path) }
    let result = try Self.command(
      Self.sshURL,
      ["-F", configURL.path, "-S", socket.path, "-O", "check", host],
      acceptsStderr: true)
    return result.status == 0
  }

  func ingressSocketURL(for directory: URL) throws -> URL {
    let socket = directory.appendingPathComponent("remote-tool-v1.sock")
    let namespace = remoteHomeURL.appendingPathComponent(".ibudo/remote-cwd-v1")
    let publications = try FileManager.default.contentsOfDirectory(
      at: namespace, includingPropertiesForKeys: nil)
    let published = try publications.contains { publication in
      let fields = try String(contentsOf: publication, encoding: .utf8).split(separator: "\n")
      return fields.count == 3 && fields[0] == "v1" && fields[1] == socket.path
    }
    guard published else { throw FixtureError.unsafePath(socket.path) }
    return socket
  }

  private func removeIngressAlias() throws {
    var information = stat()
    if lstat(ingressAliasURL.path, &information) == -1 {
      guard errno == ENOENT else { throw FixtureError.unsafePath(ingressAliasURL.path) }
      return
    }
    guard ingressAliasURL.deletingLastPathComponent().path == "/private/tmp",
      ingressAliasURL.lastPathComponent.hasPrefix("i12-"),
      information.st_mode & S_IFMT == S_IFLNK,
      try FileManager.default.destinationOfSymbolicLink(atPath: ingressAliasURL.path)
        == remoteHomeURL.appendingPathComponent("tmp").path
    else { throw FixtureError.unsafePath(ingressAliasURL.path) }
    try FileManager.default.removeItem(at: ingressAliasURL)
  }

  private func removeControlMasterSocket() throws {
    var information = stat()
    if lstat(controlMasterSocketURL.path, &information) == -1 {
      guard errno == ENOENT else { throw FixtureError.unsafePath(controlMasterSocketURL.path) }
      return
    }
    guard controlMasterSocketURL.deletingLastPathComponent().path == "/private/tmp",
      controlMasterSocketURL.lastPathComponent.hasPrefix("i12m-"),
      information.st_mode & S_IFMT == S_IFSOCK
    else { throw FixtureError.unsafePath(controlMasterSocketURL.path) }
    try FileManager.default.removeItem(at: controlMasterSocketURL)
  }

  func fingerprint(for hostKey: HostKey) throws -> String {
    let publicKeyURL = (hostKey == .a ? hostKeyAURL : hostKeyBURL)
      .appendingPathExtension("pub")
    try validateExistingDescendant(publicKeyURL)
    let output = try Self.command(Self.sshKeygenURL, ["-lf", publicKeyURL.path, "-E", "sha256"])
      .output
    guard
      let fingerprint = output.split(whereSeparator: \Character.isWhitespace)
        .map(String.init).first(where: { $0.hasPrefix("SHA256:") })
    else { throw FixtureError.unavailable("ssh-keygen returned no SHA256 fingerprint") }
    return fingerprint
  }

  func writeKnownHost(_ hostKey: HostKey, revoked: Bool = false) throws {
    let publicKeyURL = (hostKey == .a ? hostKeyAURL : hostKeyBURL)
      .appendingPathExtension("pub")
    try validateExistingDescendant(publicKeyURL)
    let fields = try String(contentsOf: publicKeyURL, encoding: .utf8)
      .split(whereSeparator: \Character.isWhitespace)
    guard fields.count >= 2 else { throw FixtureError.unavailable("invalid fixture public key") }
    let prefix = revoked ? "@revoked " : ""
    let line = "\(prefix)[127.0.0.1]:\(port) \(fields[0]) \(fields[1])\n"
    try safeWrite(Data(line.utf8), to: knownHostsURL, mode: 0o600)
  }

  func clearKnownHosts() throws {
    try safeWrite(Data(), to: knownHostsURL, mode: 0o600)
  }

  func knownHostsContents() throws -> String {
    try validateExistingDescendant(knownHostsURL)
    return try String(contentsOf: knownHostsURL, encoding: .utf8)
  }

  func invocation(
    knownHosts: URL?,
    strictHostKeyChecking: String,
    batchMode: Bool = false,
    successMarker: String = "IBUDO_SSH09_REMOTE_COMMAND_RAN"
  ) throws -> SSHInvocation {
    let trustURL = knownHosts ?? URL(fileURLWithPath: "/dev/null")
    try validateClientPath(trustURL)
    let options = [
      "IdentitiesOnly=yes", "IdentityAgent=none", "UserKnownHostsFile=\(trustURL.path)",
      "GlobalKnownHostsFile=/dev/null", "CheckHostIP=no", "HashKnownHosts=no",
      "UpdateHostKeys=no", "VerifyHostKeyDNS=no", "PasswordAuthentication=no",
      "KbdInteractiveAuthentication=no", "PreferredAuthentications=publickey",
      "ConnectTimeout=3", "ConnectionAttempts=1", "ControlMaster=no",
      "StrictHostKeyChecking=\(strictHostKeyChecking)",
      "BatchMode=\(batchMode ? "yes" : "no")",
    ]
    var arguments = [
      "-F", "/dev/null", "-4", "-tt", "-p", String(port), "-l", username,
      "-i", clientKeyURL.path,
    ]
    for option in options { arguments += ["-o", option] }
    arguments += ["127.0.0.1", "/usr/bin/printf \(successMarker)"]
    try validateInvocation(arguments)
    return SSHInvocation(executable: Self.sshURL.path, arguments: arguments)
  }

  func clientEnvironment() -> [String: String] {
    [
      "HOME": homeURL.path,
      "SSH_AUTH_SOCK": "/dev/null",
      "SSH_ASKPASS_REQUIRE": "never",
      "TERM": "xterm-256color",
    ]
  }

  func makeRemoteCapabilityAcceptanceFixture(
    trustHost: Bool = true
  ) throws -> SSHRemoteCapabilityAcceptanceFixture {
    let sshDirectoryURL = homeURL.appendingPathComponent(".ssh")
    let includeDirectoryURL = sshDirectoryURL.appendingPathComponent("config.d")
    let temporaryDirectoryURL = rootURL.appendingPathComponent("capability-temp")
    let systemConfigURL = rootURL.appendingPathComponent("ssh_config")
    for directory in [
      sshDirectoryURL, includeDirectoryURL, temporaryDirectoryURL,
    ] {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
      try setPermissions(directory, mode: 0o700)
    }

    let clientKnownHostsURL = sshDirectoryURL.appendingPathComponent("known_hosts")
    let knownHosts = trustHost ? try knownHostsContents() : ""
    try safeWrite(Data(knownHosts.utf8), to: clientKnownHostsURL, mode: 0o600)
    let includedConfigURL = includeDirectoryURL.appendingPathComponent("connection.conf")
    let strictHostKeyChecking = trustHost ? "yes" : "ask"
    let includedConfig = """
      Host ssh-remote-capability-loopback
        HostName 127.0.0.1
        User \(username)
        Port \(port)
        IdentityFile \(clientKeyURL.path)
        IdentitiesOnly yes
        UserKnownHostsFile \(clientKnownHostsURL.path)
        GlobalKnownHostsFile /dev/null
        StrictHostKeyChecking \(strictHostKeyChecking)
        PasswordAuthentication no
        KbdInteractiveAuthentication no
        PreferredAuthentications publickey
        ConnectTimeout 3
        ConnectionAttempts 1
        SetEnv HOME=\(remoteHomeURL.path)
      """
    try safeWrite(Data(includedConfig.utf8), to: includedConfigURL, mode: 0o600)
    let rootConfigURL = sshDirectoryURL.appendingPathComponent("config")
    try safeWrite(
      Data("Include config.d/connection.conf\n".utf8),
      to: rootConfigURL,
      mode: 0o600
    )
    try safeWrite(Data(), to: systemConfigURL, mode: 0o600)
    let askpassSentinelURL = rootURL.appendingPathComponent("askpass-called")
    let askpassURL = rootURL.appendingPathComponent("askpass")
    try safeWrite(
      Data("#!/bin/sh\nprintf called > '\(askpassSentinelURL.path)'\nexit 1\n".utf8),
      to: askpassURL,
      mode: 0o700
    )
    let profile = try SSHProfile(
      displayName: "SSH remote capability loopback",
      address: "127.0.0.1",
      username: username,
      port: port,
      authenticationMode: .identityFile,
      identityFileReferences: [try SSHIdentityFileReference(path: clientKeyURL.path)],
      supportedOptions: try SSHProfileOptions(
        identitiesOnly: .yes,
        setEnv: [try SSHEnvironmentAssignment(name: "HOME", value: remoteHomeURL.path)]
      ),
      createdAt: .distantPast,
      updatedAt: .distantPast
    )
    let repositoryRootURL = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .deletingLastPathComponent()
    var environment = clientEnvironment()
    environment["HOME"] = homeURL.path
    environment["PATH"] = SSHCapabilityEnvironmentPolicy.systemPath
    environment["SSH_ASKPASS"] = askpassURL.path
    environment["SSH_ASKPASS_REQUIRE"] = "force"
    environment["DISPLAY"] = "SSH_REMOTE_CAPABILITY_SHOULD_NOT_ENABLE_ASKPASS"
    return SSHRemoteCapabilityAcceptanceFixture(
      fixture: self,
      profileIdentity: try SSHPaneLaunchIdentity(profile: profile),
      clientEnvironment: environment,
      bundleRootURL: repositoryRootURL.appendingPathComponent("Ibudo/remote-helpers"),
      temporaryDirectoryURL: temporaryDirectoryURL,
      systemConfigURL: systemConfigURL,
      remoteHomeURL: remoteHomeURL,
      askpassSentinelURL: askpassSentinelURL,
      capabilityInvocationLogURL: capabilityInvocationLogURL,
      sshExecutablePath: capabilitySSHURL.path
    )
  }

  @MainActor
  func makeRemoteCWDAcceptanceFixture(
    acceptEnvironment: Bool = false
  ) throws -> SSHRemoteCWDAcceptanceFixture {
    enableRemoteCapabilityIsolation()
    try selectRemoteCWDShell("/bin/bash")
    if acceptEnvironment { enableRemoteCWDAcceptEnv() }
    try startDaemon(hostKey: .a)
    try writeKnownHost(.a)
    let capability = try makeRemoteCapabilityAcceptanceFixture()
    let terminalSSHURL = rootURL.appendingPathComponent("remote-cwd-ssh")
    try safeWrite(
      Data(
        "#!/bin/sh\nexec /usr/bin/ssh -F /dev/null -o UserKnownHostsFile='\(knownHostsURL.path)' -o GlobalKnownHostsFile=/dev/null -o StrictHostKeyChecking=yes \"$@\"\n"
          .utf8
      ),
      to: terminalSSHURL,
      mode: 0o700
    )
    return SSHRemoteCWDAcceptanceFixture(
      fixture: self,
      capability: capability,
      terminalSSHExecutablePath: terminalSSHURL.path
    )
  }

  func selectRemoteCWDShell(_ executable: String) throws {
    try safeWrite(
      Data(executable.utf8), to: remoteHomeURL.appendingPathComponent(".acceptance-shell"),
      mode: 0o600)
  }

  func safetySnapshot(invocation: SSHInvocation) -> [String] {
    [rootURL.path, invocation.executable] + invocation.arguments
  }

  var privacySensitivePaths: [String] {
    [
      rootURL.path, knownHostsURL.path, revokedHostsURL.path, clientKeyURL.path,
      configURL.path, pidURL.path, logURL.path,
    ]
  }

  var acceptanceKnownHostsPath: String { knownHostsURL.path }

  func replaceWithSymlinkForSafetyTest(
    _ sensitivePath: SensitivePath,
    destination: URL
  ) throws {
    let url = url(for: sensitivePath)
    if FileManager.default.fileExists(atPath: url.path) {
      try FileManager.default.removeItem(at: url)
    }
    try FileManager.default.createSymbolicLink(at: url, withDestinationURL: destination)
  }

  func exerciseSensitivePathForSafetyTest(_ sensitivePath: SensitivePath) throws {
    switch sensitivePath {
    case .clientIdentity:
      _ = try invocation(knownHosts: knownHostsURL, strictHostKeyChecking: "yes")
    case .knownHosts:
      try clearKnownHosts()
    case .daemonConfig:
      try startDaemon(hostKey: .a)
    }
  }

  private func generateKeys() throws {
    for keyURL in [hostKeyAURL, hostKeyBURL, clientKeyURL] {
      try validateCreateTarget(keyURL)
      try validateCreateTarget(keyURL.appendingPathExtension("pub"))
      _ = try Self.command(Self.sshKeygenURL, ["-q", "-t", "ed25519", "-N", "", "-f", keyURL.path])
      try setPermissions(keyURL, mode: 0o600)
    }
    try validateExistingDescendant(clientKeyURL.appendingPathExtension("pub"))
    let publicKey = try Data(contentsOf: clientKeyURL.appendingPathExtension("pub"))
    try safeWrite(publicKey, to: authorizedKeysURL, mode: 0o600)
  }

  private func writeConfig(hostKeyURL: URL) throws {
    for url in [hostKeyURL, authorizedKeysURL] { try validateExistingDescendant(url) }
    for url in [pidURL, logURL, configURL] { try validateCreateTarget(url) }
    let forceCommand = capabilityIsolationEnabled ? "ForceCommand \(forceCommandURL.path)" : ""
    let acceptEnvironment =
      remoteCWDAcceptEnvEnabled
      ? "AcceptEnv \(SSHRemoteCWDChannel.environmentName)" : ""
    let config = """
      Port \(port)
      ListenAddress 127.0.0.1
      AddressFamily inet
      HostKey \(hostKeyURL.path)
      PidFile \(pidURL.path)
      AuthorizedKeysFile \(authorizedKeysURL.path)
      StrictModes no
      UsePAM no
      PasswordAuthentication no
      KbdInteractiveAuthentication no
      PubkeyAuthentication yes
      PermitEmptyPasswords no
      PermitRootLogin no
      UseDNS no
      PrintMotd no
      LogLevel VERBOSE
      AllowUsers \(username)
      Subsystem sftp \(Self.sftpServerURL.path)
      \(acceptEnvironment)
      \(forceCommand)
      """
    try safeWrite(Data(config.utf8), to: configURL, mode: 0o600)
  }

  private func launchDaemonProcess() throws {
    daemonOutput = SSHOpenSSHLockedBuffer()
    let pipe = Pipe()
    pipe.fileHandleForReading.readabilityHandler = { [daemonOutput] handle in
      daemonOutput.append(handle.availableData)
    }
    let process = Process()
    process.executableURL = Self.sshdURL
    process.arguments = ["-D", "-e", "-f", configURL.path]
    process.standardOutput = pipe
    process.standardError = pipe
    do {
      try process.run()
    } catch {
      pipe.fileHandleForReading.readabilityHandler = nil
      try? pipe.fileHandleForReading.close()
      throw error
    }
    daemon = process
    daemonPipe = pipe
    lastDaemonProcessIdentifier = process.processIdentifier
  }

  private func removeFileIfPresent(_ url: URL) throws {
    var information = stat()
    if lstat(url.path, &information) == -1 {
      guard errno == ENOENT else { throw FixtureError.unsafePath(url.path) }
      return
    }
    try validateExistingDescendant(url)
    try FileManager.default.removeItem(at: url)
  }

  private func preflightBinaries() throws {
    for url in [Self.sshURL, Self.sshdURL, Self.sshKeygenURL, Self.sftpServerURL] {
      guard FileManager.default.isExecutableFile(atPath: url.path) else {
        throw FixtureError.unavailable("required binary unavailable: \(url.path)")
      }
    }
  }

  private func validateRoot() throws {
    let temporaryDirectory = try Self.canonicalExistingURL(
      FileManager.default.temporaryDirectory)
    guard rootURL.path == (try Self.canonicalExistingURL(rootURL)).path,
      rootURL.deletingLastPathComponent().path == temporaryDirectory.path,
      rootURL.lastPathComponent.hasPrefix("ibudo-ssh09-"),
      rootURL.path != "/", rootURL.path != FileManager.default.homeDirectoryForCurrentUser.path,
      rootURL.path
        != FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".ssh").path
    else { throw FixtureError.unsafePath(rootURL.path) }
    try rejectSymbolicLink(rootURL)
  }

  private func validateCleanupRoot() throws {
    try validateRoot()
    try validateExistingDescendant(markerURL)
  }

  private func validateLexicalDescendant(_ url: URL) throws {
    let path = url.standardizedFileURL.path
    guard path.hasPrefix(rootURL.path + "/") else { throw FixtureError.unsafePath(path) }
  }

  private func validateExistingDescendant(_ url: URL) throws {
    try validateLexicalDescendant(url)
    try rejectSymbolicLink(url)
    let resolved = try Self.canonicalExistingURL(url).path
    guard resolved.hasPrefix(rootURL.path + "/") else {
      throw FixtureError.unsafePath(resolved)
    }
  }

  private func validateCreateTarget(_ url: URL) throws {
    try validateLexicalDescendant(url)
    try validateExistingRootOrDescendant(url.deletingLastPathComponent())
    var information = stat()
    if lstat(url.path, &information) == 0 {
      try rejectSymbolicLink(url)
      try validateExistingDescendant(url)
    } else if errno != ENOENT {
      throw FixtureError.unsafePath(url.path)
    }
  }

  private func validateClientPath(_ url: URL) throws {
    if url.path != "/dev/null" { try validateExistingDescendant(url) }
  }

  private func validateInvocation(_ arguments: [String]) throws {
    let joined = arguments.joined(separator: " ")
    guard !joined.contains("~/.ssh"), !joined.contains("/Users/\(username)/.ssh") else {
      throw FixtureError.unsafePath(joined)
    }
    for url in [clientKeyURL, knownHostsURL, revokedHostsURL, homeURL] {
      try validateExistingDescendant(url)
    }
  }

  private func setPermissions(_ url: URL, mode: mode_t) throws {
    try validateExistingRootOrDescendant(url)
    guard chmod(url.path, mode) == 0 else {
      throw FixtureError.unavailable("chmod failed for \(url.path): \(errno)")
    }
  }

  private func safeWrite(_ data: Data, to url: URL, mode: mode_t) throws {
    try validateCreateTarget(url)
    let descriptor = open(url.path, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, mode)
    guard descriptor >= 0 else { throw FixtureError.unsafePath(url.path) }
    defer { Darwin.close(descriptor) }
    var offset = 0
    try data.withUnsafeBytes { bytes in
      while offset < bytes.count {
        let result = Darwin.write(
          descriptor,
          bytes.baseAddress?.advanced(by: offset),
          bytes.count - offset
        )
        guard result > 0 else {
          throw FixtureError.unavailable("write failed for \(url.path): \(errno)")
        }
        offset += result
      }
    }
    guard fchmod(descriptor, mode) == 0 else {
      throw FixtureError.unavailable("chmod failed for \(url.path): \(errno)")
    }
  }

  private func rejectSymbolicLink(_ url: URL) throws {
    var information = stat()
    guard lstat(url.path, &information) == 0 else {
      throw FixtureError.unsafePath(url.path)
    }
    guard information.st_mode & S_IFMT != S_IFLNK else {
      throw FixtureError.unsafePath(url.path)
    }
  }

  private func validateExistingRootOrDescendant(_ url: URL) throws {
    if url.standardizedFileURL.path == rootURL.path {
      try validateRoot()
    } else {
      try validateExistingDescendant(url)
    }
  }

  private func url(for sensitivePath: SensitivePath) -> URL {
    switch sensitivePath {
    case .clientIdentity: clientKeyURL
    case .knownHosts: knownHostsURL
    case .daemonConfig: configURL
    }
  }

  private static func canonicalExistingURL(_ url: URL) throws -> URL {
    guard let resolvedPath = realpath(url.path, nil) else {
      throw FixtureError.unsafePath(url.path)
    }
    defer { free(resolvedPath) }
    return URL(fileURLWithPath: String(cString: resolvedPath)).standardizedFileURL
  }

  private static func command(
    _ executable: URL,
    _ arguments: [String],
    acceptsStderr: Bool = false
  ) throws -> (status: Int32, output: String) {
    let pipe = Pipe()
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    if !waitForExit(process, timeout: 5) {
      process.terminate()
      if !waitForExit(process, timeout: 1) {
        _ = kill(process.processIdentifier, SIGKILL)
        guard waitForExit(process, timeout: 1) else {
          throw FixtureError.unavailable("command did not exit: \(executable.path)")
        }
      }
    }
    process.waitUntilExit()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard process.terminationStatus == 0 || acceptsStderr else {
      throw FixtureError.commandFailed(executable.path, process.terminationStatus, output)
    }
    return (process.terminationStatus, output)
  }

  private static func waitForExit(_ process: Process, timeout: TimeInterval) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while process.isRunning, Date() < deadline { usleep(20_000) }
    return !process.isRunning
  }

  private static func availableLoopbackPort() throws -> UInt16 {
    let fileDescriptor = socket(AF_INET, SOCK_STREAM, 0)
    guard fileDescriptor >= 0 else { throw FixtureError.unavailable("socket failed: \(errno)") }
    defer { Darwin.close(fileDescriptor) }
    var address = sockaddr_in(
      sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET),
      sin_port: 0, sin_addr: in_addr(s_addr: inet_addr("127.0.0.1")),
      sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
    let bindResult = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(fileDescriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard bindResult == 0 else { throw FixtureError.unavailable("bind failed: \(errno)") }
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let nameResult = withUnsafeMutablePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        getsockname(fileDescriptor, $0, &length)
      }
    }
    guard nameResult == 0 else { throw FixtureError.unavailable("getsockname failed: \(errno)") }
    return UInt16(bigEndian: address.sin_port)
  }

  private static func canConnect(to port: UInt16) -> Bool {
    let fileDescriptor = socket(AF_INET, SOCK_STREAM, 0)
    guard fileDescriptor >= 0 else { return false }
    defer { Darwin.close(fileDescriptor) }
    var address = sockaddr_in(
      sin_len: UInt8(MemoryLayout<sockaddr_in>.size), sin_family: sa_family_t(AF_INET),
      sin_port: port.bigEndian, sin_addr: in_addr(s_addr: inet_addr("127.0.0.1")),
      sin_zero: (0, 0, 0, 0, 0, 0, 0, 0))
    return withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(fileDescriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
      }
    }
  }
}

final class SSHOpenSSHLockedBuffer: @unchecked Sendable {
  private let lock = NSLock()
  private var data = Data()

  func append(_ newData: Data) {
    guard !newData.isEmpty else { return }
    lock.lock()
    data.append(newData)
    lock.unlock()
  }

  var string: String {
    lock.lock()
    defer { lock.unlock() }
    return String(decoding: data, as: UTF8.self)
  }
}

final class SSHOpenSSHLoopbackPortReservation {
  let port: UInt16
  private var descriptor: Int32

  var isOpen: Bool { descriptor >= 0 }

  init() throws {
    let descriptor = socket(AF_INET, SOCK_STREAM, 0)
    guard descriptor >= 0 else {
      throw SSHOpenSSHFixture.FixtureError.unavailable("socket failed: \(errno)")
    }
    var address = sockaddr_in(
      sin_len: UInt8(MemoryLayout<sockaddr_in>.size),
      sin_family: sa_family_t(AF_INET),
      sin_port: 0,
      sin_addr: in_addr(s_addr: inet_addr("127.0.0.1")),
      sin_zero: (0, 0, 0, 0, 0, 0, 0, 0)
    )
    let bindResult = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
      }
    }
    guard bindResult == 0, listen(descriptor, 1) == 0 else {
      Darwin.close(descriptor)
      throw SSHOpenSSHFixture.FixtureError.unavailable("port reservation failed: \(errno)")
    }
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let nameResult = withUnsafeMutablePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        getsockname(descriptor, $0, &length)
      }
    }
    guard nameResult == 0 else {
      Darwin.close(descriptor)
      throw SSHOpenSSHFixture.FixtureError.unavailable("getsockname failed: \(errno)")
    }
    self.descriptor = descriptor
    port = UInt16(bigEndian: address.sin_port)
  }

  func close() {
    guard descriptor >= 0 else { return }
    Darwin.close(descriptor)
    descriptor = -1
  }

  deinit {
    close()
  }
}
