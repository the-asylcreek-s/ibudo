import CryptoKit
import Darwin
import Foundation
import IbudoCore

struct SSHRemoteCapabilityLiveTransportIdentity: Hashable {
  let role: SSHCapabilityProcessRole
  let processID: pid_t
  let processGroupID: pid_t
}

final class SSHRemoteCapabilityAcceptanceFixture: @unchecked Sendable {
  let profileIdentity: SSHPaneLaunchIdentity
  let clientEnvironment: [String: String]
  let bundleRootURL: URL
  let temporaryDirectoryURL: URL
  let systemConfigURL: URL
  let sshExecutablePath: String

  private unowned let fixture: SSHOpenSSHFixture
  let remoteHomeURL: URL
  private let askpassSentinelURL: URL
  private let capabilityInvocationLogURL: URL

  init(
    fixture: SSHOpenSSHFixture,
    profileIdentity: SSHPaneLaunchIdentity,
    clientEnvironment: [String: String],
    bundleRootURL: URL,
    temporaryDirectoryURL: URL,
    systemConfigURL: URL,
    remoteHomeURL: URL,
    askpassSentinelURL: URL,
    capabilityInvocationLogURL: URL,
    sshExecutablePath: String
  ) {
    self.fixture = fixture
    self.profileIdentity = profileIdentity
    self.clientEnvironment = clientEnvironment
    self.bundleRootURL = bundleRootURL
    self.temporaryDirectoryURL = temporaryDirectoryURL
    self.systemConfigURL = systemConfigURL
    self.remoteHomeURL = remoteHomeURL
    self.askpassSentinelURL = askpassSentinelURL
    self.capabilityInvocationLogURL = capabilityInvocationLogURL
    self.sshExecutablePath = sshExecutablePath
  }

  var installedHelperExists: Bool {
    FileManager.default.isExecutableFile(atPath: installedHelperURL.path)
  }

  var installedHelperURL: URL {
    let manifestURL = bundleRootURL.appendingPathComponent("helper-manifest.json")
    guard let data = try? Data(contentsOf: manifestURL),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let appVersion = object["appVersion"] as? String
    else { return remoteHomeURL.appendingPathComponent("missing-helper") }
    return remoteHomeURL.appendingPathComponent(
      ".ibudo/bin/ibudo-remote/\(appVersion)/darwin-arm64/ibudo-remote")
  }

  var askpassSentinelExists: Bool {
    FileManager.default.fileExists(atPath: askpassSentinelURL.path)
  }

  var capabilityInvocationArguments: String {
    (try? String(contentsOf: capabilityInvocationLogURL, encoding: .utf8)) ?? ""
  }

  var userConfigURL: URL {
    URL(fileURLWithPath: clientEnvironment["HOME"]!).appendingPathComponent(".ssh/config")
  }

  var includeDirectoryURL: URL {
    userConfigURL.deletingLastPathComponent().appendingPathComponent("config.d")
  }

  var remoteTemporaryDirectoryURL: URL {
    remoteHomeURL.appendingPathComponent("tmp")
  }

  func writeUserConfig(_ source: String) throws {
    try Data(source.utf8).write(to: userConfigURL, options: .atomic)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o600], ofItemAtPath: userConfigURL.path)
  }

  func writeIncludedConfig(named name: String, source: String) throws -> URL {
    let url = includeDirectoryURL.appendingPathComponent(name)
    try Data(source.utf8).write(to: url, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    return url
  }

  func setRemoteTemporaryDirectoryMode(_ mode: Int) throws {
    try FileManager.default.setAttributes(
      [.posixPermissions: mode], ofItemAtPath: remoteTemporaryDirectoryURL.path)
  }

  func ingressPermissions() throws -> [(directory: Int, socket: Int)] {
    let entries = try ingressPaths()
    return try entries.map { directory in
      let directoryAttributes = try FileManager.default.attributesOfItem(atPath: directory.path)
      let socket = directory.appendingPathComponent("remote-tool-v1.sock")
      let socketAttributes = try FileManager.default.attributesOfItem(atPath: socket.path)
      return (
        (directoryAttributes[.posixPermissions] as? NSNumber)?.intValue ?? -1,
        (socketAttributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
      )
    }
  }

  func ingressPaths() throws -> [URL] {
    let namespace = remoteHomeURL.appendingPathComponent(".ibudo/remote-cwd-v1")
    guard FileManager.default.fileExists(atPath: namespace.path) else { return [] }
    let publications = try FileManager.default.contentsOfDirectory(
      at: namespace, includingPropertiesForKeys: nil
    )
    .filter {
      $0.lastPathComponent.range(of: #"^[0-9a-f]{32}$"#, options: .regularExpression) != nil
    }
    return try publications.map { publication in
      let fields = try String(contentsOf: publication, encoding: .utf8).split(separator: "\n")
      guard fields.count == 3, fields[0] == "v1" else {
        throw SSHOpenSSHFixture.FixtureError.unavailable("invalid ingress publication")
      }
      let socket = URL(fileURLWithPath: String(fields[1]))
      let directory = socket.deletingLastPathComponent()
      guard socket.lastPathComponent == "remote-tool-v1.sock",
        ["/tmp", "/private/tmp"].contains(directory.deletingLastPathComponent().path),
        directory.lastPathComponent.range(
          of: #"^ibudo-ingress-[0-9a-f]{32}$"#, options: .regularExpression) != nil
      else { throw SSHOpenSSHFixture.FixtureError.unsafePath(socket.path) }
      return directory
    }.filter { FileManager.default.fileExists(atPath: $0.path) }
  }

  func replaceInstalledHelper(with source: String) throws -> Data {
    let previous = try Data(contentsOf: installedHelperURL)
    try Data(source.utf8).write(to: installedHelperURL, options: .atomic)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o755], ofItemAtPath: installedHelperURL.path)
    return previous
  }

  func delayCapabilityInvocations(milliseconds: Int) throws {
    guard (1...2_000).contains(milliseconds) else {
      throw SSHOpenSSHFixture.FixtureError.unavailable("invalid capability delay")
    }
    let url = URL(fileURLWithPath: sshExecutablePath)
    var source = try String(contentsOf: url, encoding: .utf8)
    source = source.replacingOccurrences(
      of: "exec /usr/bin/ssh",
      with: "/bin/sleep \(Double(milliseconds) / 1_000)\nexec /usr/bin/ssh"
    )
    try Data(source.utf8).write(to: url, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
  }

  func makeInvalidSelfCheckBundle() throws -> URL {
    let root = temporaryDirectoryURL.appendingPathComponent("invalid-bundle")
    try FileManager.default.copyItem(at: bundleRootURL, to: root)
    let artifact = root.appendingPathComponent("bin/ibudo-remote/darwin-arm64/ibudo-remote")
    let invalid = Data("#!/bin/sh\nprintf invalid-self-check\\n\n".utf8)
    try invalid.write(to: artifact, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: artifact.path)
    let manifestURL = root.appendingPathComponent("helper-manifest.json")
    let manifestData = try Data(contentsOf: manifestURL)
    guard var manifest = try JSONSerialization.jsonObject(with: manifestData) as? [String: Any],
      var artifacts = manifest["artifacts"] as? [[String: Any]],
      let index = artifacts.firstIndex(where: { $0["platform"] as? String == "darwin-arm64" })
    else { throw SSHOpenSSHFixture.FixtureError.unavailable("invalid helper manifest") }
    artifacts[index]["size"] = invalid.count
    artifacts[index]["sha256"] = SHA256.hash(data: invalid).map { String(format: "%02x", $0) }
      .joined()
    manifest["artifacts"] = artifacts
    try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys])
      .write(to: manifestURL, options: .atomic)
    return root
  }

  func uploadCandidates() throws -> [URL] {
    let platform = installedHelperURL.deletingLastPathComponent()
    return try FileManager.default.contentsOfDirectory(
      at: platform, includingPropertiesForKeys: nil
    )
    .filter { $0.lastPathComponent.hasPrefix("ibudo-upload-") }
  }

  func seedCleanupArtifacts() throws -> (retained: URL, removed: URL, candidate: URL) {
    let root = installedHelperURL.deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent()
    let active = installedHelperURL.deletingLastPathComponent().deletingLastPathComponent()
    let retained = root.appendingPathComponent("0.8.0")
    let removed = root.appendingPathComponent("0.9.0")
    try FileManager.default.copyItem(at: active, to: retained)
    try FileManager.default.copyItem(at: active, to: removed)
    let candidate = installedHelperURL.deletingLastPathComponent()
      .appendingPathComponent("ibudo-upload-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
    try Data("another upload".utf8).write(to: candidate)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: candidate.path)
    return (retained, removed, candidate)
  }

  func startControlMaster() throws -> (processID: pid_t, socket: URL) {
    try fixture.startControlMaster(configURL: userConfigURL, host: "ssh-remote-capability-loopback")
  }

  func controlMasterIsRunning(socket: URL) throws -> Bool {
    try fixture.controlMasterIsRunning(
      configURL: userConfigURL, host: "ssh-remote-capability-loopback", socket: socket)
  }

  func runInstalledHelperSelfCheck() throws -> (status: Int32, output: String) {
    let launch = try ResolvedSSHCapabilityLaunch.resolve(
      paneContentID: PaneContentID("ssh-remote-capability-installed-self-check"),
      connectionGeneration: SSHCapabilityConnectionGeneration(),
      launchIdentity: profileIdentity)
    let destination = try SSHCapabilityArgvBuilder(executablePath: sshExecutablePath)
      .buildDestinationArgv(for: launch, commandKind: .probe)
    return try runSSH(
      arguments: destination.arguments + [
        "'\(installedHelperURL.path)' self-check --format json"
      ])
  }

  func killInstalledHelper(transport: RemoteCapabilityTransport) throws {
    let output = try runProcess(
      executable: "/bin/ps", arguments: ["-axo", "pid=,command="]
    ).output
    let marker = "\(installedHelperURL.path) serve --stdio --transport \(transport.rawValue)"
    let processIDs = output.split(separator: "\n").compactMap { line -> pid_t? in
      let value = line.trimmingCharacters(in: .whitespaces)
      guard value.contains(marker), let first = value.split(separator: " ").first,
        let processID = pid_t(first)
      else { return nil }
      return processID
    }
    guard !processIDs.isEmpty else {
      throw SSHOpenSSHFixture.FixtureError.unavailable("remote helper process unavailable")
    }
    for processID in processIDs { _ = Darwin.kill(processID, SIGKILL) }
  }

  func liveTransportProcessIdentities() throws -> [SSHRemoteCapabilityLiveTransportIdentity] {
    let output = try runProcess(
      executable: "/bin/ps", arguments: ["-axo", "pid=,pgid=,command="]
    ).output
    let marker = "\(installedHelperURL.path) serve --stdio --transport"
    return output.split(separator: "\n").compactMap { line in
      let fields = line.split(
        maxSplits: 2,
        omittingEmptySubsequences: true,
        whereSeparator: { $0 == " " || $0 == "\t" })
      guard fields.count == 3, fields[2].contains(marker),
        let processID = pid_t(fields[0]), let processGroupID = pid_t(fields[1])
      else { return nil }
      let role: SSHCapabilityProcessRole =
        fields[2].contains("transport primary")
        ? .primary : .filesystem
      return SSHRemoteCapabilityLiveTransportIdentity(
        role: role,
        processID: processID,
        processGroupID: processGroupID)
    }
  }

  func runIngressExchange(
    socketURL: URL,
    hello: String = #"{"protocolVersion":1,"channel":"remote_tool"}"#,
    frame: RemoteCapabilityFrame? = nil
  ) throws -> (status: Int32, output: String) {
    var input = Data((hello + "\n").utf8)
    if let frame {
      input.append(try JSONEncoder().encode(frame))
      input.append(0x0A)
    }
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else {
      throw SSHOpenSSHFixture.FixtureError.unavailable("ingress socket failed: \(errno)")
    }
    defer { Darwin.close(descriptor) }
    var address = sockaddr_un()
    address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
    address.sun_family = sa_family_t(AF_UNIX)
    let path = Array(socketURL.path.utf8CString)
    guard path.count <= MemoryLayout.size(ofValue: address.sun_path) else {
      throw SSHOpenSSHFixture.FixtureError.unavailable("ingress socket path too long")
    }
    withUnsafeMutableBytes(of: &address.sun_path) { bytes in
      bytes.copyBytes(from: path.map(UInt8.init(bitPattern:)))
    }
    let connected = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard connected == 0 else {
      throw SSHOpenSSHFixture.FixtureError.unavailable("ingress connect failed: \(errno)")
    }
    try input.withUnsafeBytes { bytes in
      var sent = 0
      while sent < bytes.count {
        let count = Darwin.write(descriptor, bytes.baseAddress! + sent, bytes.count - sent)
        guard count > 0 else {
          throw SSHOpenSSHFixture.FixtureError.unavailable("ingress write failed: \(errno)")
        }
        sent += count
      }
    }
    var timeout = timeval(tv_sec: 3, tv_usec: 0)
    _ = setsockopt(
      descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout.size(ofValue: timeout)))
    let expectedLineCount = frame == nil ? 1 : 2
    var output = Data()
    var buffer = [UInt8](repeating: 0, count: 4_096)
    while output.filter({ $0 == 0x0A }).count < expectedLineCount {
      let count = Darwin.read(descriptor, &buffer, buffer.count)
      if count > 0 {
        output.append(contentsOf: buffer.prefix(count))
      } else if count == 0 || errno == EAGAIN || errno == EWOULDBLOCK {
        break
      } else {
        throw SSHOpenSSHFixture.FixtureError.unavailable("ingress read failed: \(errno)")
      }
    }
    return (0, String(decoding: output, as: UTF8.self))
  }

  func ingressSocketURL(for directory: URL) throws -> URL {
    try fixture.ingressSocketURL(for: directory)
  }

  private func runSSH(arguments: [String]) throws -> (status: Int32, output: String) {
    try runProcess(executable: sshExecutablePath, arguments: arguments)
  }

  private func runProcess(
    executable: String,
    arguments: [String],
    stdin: Data? = nil,
    timeout: TimeInterval = 15
  ) throws -> (status: Int32, output: String) {
    let outputURL = temporaryDirectoryURL.appendingPathComponent(
      "fixture-process-\(UUID().uuidString).log")
    guard FileManager.default.createFile(atPath: outputURL.path, contents: nil) else {
      throw SSHOpenSSHFixture.FixtureError.unavailable("fixture output creation failed")
    }
    defer { try? FileManager.default.removeItem(at: outputURL) }
    let output = try FileHandle(forWritingTo: outputURL)
    defer { try? output.close() }
    let input = Pipe()
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.environment = clientEnvironment
    process.standardOutput = output
    process.standardError = output
    if stdin != nil { process.standardInput = input }
    try process.run()
    if let stdin {
      try input.fileHandleForWriting.write(contentsOf: stdin)
      try input.fileHandleForWriting.close()
    }
    try Self.waitForFixtureProcess(
      process,
      timeout: timeout,
      command: ([executable] + arguments).joined(separator: " ")
    )
    try output.synchronize()
    let data = try Data(contentsOf: outputURL)
    return (
      process.terminationStatus,
      String(decoding: data, as: UTF8.self)
    )
  }

  func runIndependentTerminalCommand(
    strictHostKeyChecking: String = "yes"
  ) throws -> (status: Int32, output: String) {
    let invocation = try fixture.invocation(
      knownHosts: strictHostKeyChecking == "yes" ? fixture.knownHostsURL : nil,
      strictHostKeyChecking: strictHostKeyChecking,
      batchMode: false,
      successMarker: "IBUDO_SSH_REMOTE_CAPABILITY_TERMINAL_STILL_USABLE"
    )
    return try runProcess(
      executable: invocation.executable,
      arguments: invocation.arguments
    )
  }

  func runProfileConnectionProbe() throws -> (status: Int32, output: String) {
    let launch = try ResolvedSSHCapabilityLaunch.resolve(
      paneContentID: PaneContentID("ssh-remote-capability-profile-probe"),
      connectionGeneration: SSHCapabilityConnectionGeneration(),
      launchIdentity: profileIdentity
    )
    let destination = try SSHCapabilityArgvBuilder(executablePath: sshExecutablePath)
      .buildDestinationArgv(for: launch, commandKind: .probe)
    return try runProcess(
      executable: sshExecutablePath,
      arguments: destination.arguments + ["printf SSH_REMOTE_CAPABILITY_PROFILE_PROBE_OK"]
    )
  }

  static func waitForFixtureProcess(
    _ process: Process,
    timeout: TimeInterval,
    command: String
  ) throws {
    let processID = process.processIdentifier
    let deadline = ProcessInfo.processInfo.systemUptime + timeout
    while process.isRunning, ProcessInfo.processInfo.systemUptime < deadline { usleep(10_000) }
    guard process.isRunning else {
      process.waitUntilExit()
      return
    }

    _ = Darwin.kill(processID, SIGTERM)
    let terminationDeadline = ProcessInfo.processInfo.systemUptime + 1
    while process.isRunning, ProcessInfo.processInfo.systemUptime < terminationDeadline {
      usleep(10_000)
    }
    if process.isRunning {
      _ = Darwin.kill(processID, SIGKILL)
      let killDeadline = ProcessInfo.processInfo.systemUptime + 1
      while process.isRunning, ProcessInfo.processInfo.systemUptime < killDeadline {
        usleep(10_000)
      }
    }
    guard !process.isRunning else {
      throw SSHOpenSSHFixture.FixtureError.unavailable(
        "fixture-owned process did not exit after timeout: \(command)")
    }
    process.waitUntilExit()
    throw SSHOpenSSHFixture.FixtureError.unavailable(
      "fixture-owned process timed out: \(command)")
  }
}
