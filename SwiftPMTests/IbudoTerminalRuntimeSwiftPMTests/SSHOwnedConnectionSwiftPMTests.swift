import Darwin
import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@Suite("SSHOwnedConnectionSwiftPMTests")
struct SSHOwnedConnectionSwiftPMTests {
  @Test func coderProxyRunsOnlyOnOwnedMaster() throws {
    let command = "/opt/homebrew/bin/coder ssh --stdio %h"
    let profile = try SSHProfile(
      displayName: "Coder", address: "workspace.coder",
      supportedOptions: SSHProfileOptions(proxyCommand: command),
      createdAt: .distantPast, updatedAt: .distantPast)
    let base = try SSHArgvBuilder().buildInvocation(for: SSHPaneLaunchIdentity(profile: profile))
    let connection = try SSHOwnedConnection(base: base)
    defer { connection.close() }
    #expect(!base.arguments.contains("-F"))
    #expect(connection.slaveArguments(base.arguments).starts(with: ["-F", "/dev/null"]))
    #expect(connection.checkInvocation.arguments.starts(with: ["-F", "/dev/null"]))
    #expect(option("ProxyCommand", in: base.arguments) == command)
    #expect(option("ProxyCommand", in: connection.slaveArguments(base.arguments)) == "/usr/bin/false")
    let wrapper = connection.invocation(session: base)
    let script = try #require(wrapper.arguments.last)
    let ownerLine = try #require(script.split(separator: "\n").first { $0.contains("</dev/tty &") })
    #expect(!ownerLine.split(separator: " ").contains("'-F'"))
    #expect(script.contains("ProxyCommand=\(command)"))
  }

  @Test func privateDirectoriesAreFreshAndFitOpenSSHSocketLimit() throws {
    let first = try connection()
    let second = try connection()
    defer {
      first.close()
      second.close()
    }
    #expect(first.directoryURL != second.directoryURL)
    #expect(first.socketPath.utf8.count <= 86)
    var metadata = stat()
    #expect(lstat(first.directoryURL.path, &metadata) == 0)
    #expect(metadata.st_mode & S_IFMT == S_IFDIR)
    #expect(metadata.st_mode & 0o777 == 0o700)
  }

  @Test func helperDestinationsReuseOnlyOwnedConnection() async throws {
    let connection = try connection()
    defer { connection.close() }
    let resolver = SSHCapabilityLaunchResolver()
    let generation = SSHCapabilityConnectionGeneration()
    defer { resolver.endGeneration(paneContentID: "owned", generation: generation) }
    let contract = try await resolver.resolve(
      paneContentID: "owned", generation: generation, launchIdentity: profileIdentity(),
      capturedEnvironment: [:])
    for kind in SSHCapabilityDestinationCommandKind.allCases {
      let original = try contract.prepareDestination(commandKind: kind)
      let reused = original.reusing(connection)
      #expect(option("ControlPath", in: reused.arguments) == connection.socketPath)
      #expect(option("ProxyCommand", in: reused.arguments) == "/usr/bin/false")
      #expect(option("ControlMaster", in: reused.arguments) == "no")
      #expect(option("ControlPersist", in: reused.arguments) == "no")
      #expect(option("PermitLocalCommand", in: reused.arguments) == "no")
      #expect(option("BatchMode", in: reused.arguments) == "yes")
      #expect(reused.environment["SSH_ASKPASS_REQUIRE"] == "never")
      #expect(original.reusing(nil) === original)
    }
  }

  @Test func ownedMasterKeepsIdentityFilesButSlavesDoNotReadThem() async throws {
    let identityFiles = ["~/.ssh/id_rsa", "~/.ssh/id_ed25519"]
    let profile = try SSHProfile(
      displayName: "Example", address: "example.com", username: "remote", port: 2200,
      identityFileReferences: try identityFiles.map(SSHIdentityFileReference.init(path:)),
      createdAt: .distantPast, updatedAt: .distantPast)
    let launchIdentity = try SSHPaneLaunchIdentity(profile: profile)
    let base = try SSHArgvBuilder().buildInvocation(for: launchIdentity)
    let connection = try SSHOwnedConnection(base: base)
    defer { connection.close() }
    #expect(base.arguments.filter { $0 == "-i" }.count == identityFiles.count)

    let resolver = SSHCapabilityLaunchResolver()
    let generation = SSHCapabilityConnectionGeneration()
    defer { resolver.endGeneration(paneContentID: "identity-reuse", generation: generation) }
    let contract = try await resolver.resolve(
      paneContentID: "identity-reuse", generation: generation,
      launchIdentity: launchIdentity, capturedEnvironment: [:])
    for kind in SSHCapabilityDestinationCommandKind.allCases {
      let reused = try contract.prepareDestination(commandKind: kind).reusing(connection)
      #expect(!reused.arguments.contains("-i"))
      #expect(reused.arguments.contains("remote"))
      #expect(reused.arguments.contains("2200"))
      #expect(reused.arguments.contains("example.com"))
      #expect(option("ControlPath", in: reused.arguments) == connection.socketPath)
      #expect(option("ProxyCommand", in: reused.arguments) == "/usr/bin/false")
    }
    let session = connection.slaveArguments(base.arguments)
    #expect(!session.contains("-i"))
    #expect(session.contains("remote"))
    #expect(session.contains("2200"))
  }

  @Test func slaveIdentityRemovalPreservesOtherValuesAndRemoteCommand() throws {
    let connection = try connection()
    defer { connection.close() }
    let arguments = [
      "-tt", "-F", "/dev/null", "-l", "-i", "-p", "2200", "-i", "/keys/id",
      "-o", "SetEnv=LABEL=-i", "example.com", "-i",
    ]
    let reused = connection.slaveArguments(arguments)
    #expect(reused.starts(with: ["-F", "/dev/null"]))
    #expect(reused.suffix(arguments.count - 4) == [
      "-tt", "-l", "-i", "-p", "2200",
      "-o", "SetEnv=LABEL=-i", "example.com", "-i",
    ])
  }

  @Test func authenticationWaitDoesNotPublishProbeOrFailure() async throws {
    let connection = try connection()
    defer { connection.close() }
    try Data().write(to: URL(filePath: connection.socketPath))
    let recorder = OwnedConnectionEventRecorder()
    let runtime = SSHRemoteCapabilityRuntimeCoordinator(
      bundleRootURL: URL(filePath: "/missing-bundle"))
    let generation = SSHCapabilityConnectionGeneration()
    runtime.start(
      paneContentID: "owned", processGeneration: SSHProcessGeneration(), generation: generation,
      remoteCWDChannel: SSHRemoteCWDChannel(), ownedConnection: connection,
      launchIdentity: try profileIdentity(), environment: [:],
      snapshotHandler: { recorder.record($0.state) }, remoteCWDHandler: { _ in },
      diagnosticHandler: { recorder.diagnostic($0) })
    try await Task.sleep(for: .milliseconds(350))
    #expect(recorder.states == [.notStarted])
    let waiting = SSHRemoteCapabilityDiagnosticEvent(
      operation: .waitForAuthentication, role: nil, state: .notStarted, result: .started)
    #expect(recorder.diagnostics == [waiting])
    _ = runtime.end(paneContentID: "owned", generation: generation)
    try await Task.sleep(for: .milliseconds(150))
    #expect(recorder.diagnostics == [waiting])
  }

  @Test func cancelledAuthenticationCheckStopsPromptWait() async throws {
    let connection = try connection()
    defer { connection.close() }
    let task = Task { try await connection.waitUntilAuthenticated(environment: [:]) }
    try await Task.sleep(for: .milliseconds(100))
    task.cancel()
    do {
      try await task.value
      Issue.record("Cancelled authentication wait returned ready")
    } catch is CancellationError {} catch { Issue.record("Unexpected error: \(error)") }
  }

  @Test func closedGenerationCannotStartItsPreparedWrapper() async throws {
    let connection = try connection()
    let invocation = connection.invocation(
      session: SSHInvocation(executable: "/usr/bin/ssh", arguments: ["host"]))
    connection.close()
    let deadline = ContinuousClock.now.advanced(by: .seconds(2))
    while FileManager.default.fileExists(atPath: connection.directoryURL.path)
      && ContinuousClock.now < deadline
    {
      try await Task.sleep(for: .milliseconds(20))
    }
    let process = Process()
    process.executableURL = URL(filePath: invocation.executable)
    process.arguments = invocation.arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    while process.isRunning { try await Task.sleep(for: .milliseconds(20)) }
    #expect(process.terminationStatus == 130)
    #expect(!FileManager.default.fileExists(atPath: connection.directoryURL.path))
  }

  @Test func wrapperOwnsDistinctMasterAndSlave() throws {
    let connection = try connection()
    defer { connection.close() }
    let session = SSHInvocation(executable: "/usr/bin/ssh", arguments: ["-tt", "host", "exit 17"])
    let invocation = connection.invocation(session: session)
    #expect(invocation.executable == "/bin/sh")
    let script = try #require(invocation.arguments.last)
    #expect(script.contains("'-M' '-N' '-S'"))
    #expect(script.contains("owner=$!"))
    #expect(script.contains("session=$!"))
    #expect(script.contains("wait \"$session\""))
    #expect(script.contains("exit \"$result\""))
    #expect(script.contains("trap cleanup EXIT"))
    #expect(!script.contains("ControlPersist=yes"))
  }

  @Test func interactiveSessionReadsSSHConfigWithoutOpeningForwardings() throws {
    let connection = try connection()
    defer { connection.close() }
    let session = SSHInvocation(executable: "/usr/bin/ssh", arguments: ["-tt", "mini"])
    let wrapper = connection.invocation(session: session)
    let script = try #require(wrapper.arguments.last)
    let sessionLine = try #require(script.split(separator: "\n").first { $0.contains("'-tt'") })
    #expect(!sessionLine.contains("'-F' '/dev/null'"))
    #expect(sessionLine.contains("'ClearAllForwardings=yes'"))
    #expect(sessionLine.contains("'ProxyCommand=/usr/bin/false'"))
    #expect(sessionLine.contains("'PermitLocalCommand=no'"))
    #expect(connection.slaveArguments(session.arguments).starts(with: ["-F", "/dev/null"]))
  }

  @Test func interactiveSessionUsesOpenSSHSetEnvWithPrivateConnectionGuards() throws {
    let connection = try connection()
    defer { connection.close() }
    let config = FileManager.default.temporaryDirectory
      .appending(path: "ibudo-ssh-config-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: config) }
    try """
      Host fixture-host
        HostName example.invalid
        User fixture-user
        Port 2222
        SetEnv TERM=xterm-256color
        ProxyCommand /usr/bin/true
        PermitLocalCommand yes
        LocalCommand /usr/bin/true
        LocalForward 127.0.0.1:18080 127.0.0.1:80
      """.write(to: config, atomically: true, encoding: .utf8)

    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/ssh")
    process.arguments = ["-F", config.path, "-G"] + connection.sessionArguments(["fixture-host"])
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    try process.run()
    let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()

    #expect(process.terminationStatus == 0)
    #expect(text.contains("setenv TERM=xterm-256color\n"))
    #expect(text.contains("hostname example.invalid\n"))
    #expect(text.contains("user fixture-user\n"))
    #expect(text.contains("port 2222\n"))
    #expect(text.contains("clearallforwardings yes\n"))
    #expect(!text.contains("localforward "))
    #expect(text.contains("proxycommand /usr/bin/false\n"))
    #expect(text.contains("permitlocalcommand no\n"))
  }

  private func connection() throws -> SSHOwnedConnection {
    try SSHOwnedConnection(base: SSHInvocation(executable: "/usr/bin/ssh", arguments: ["host"]))
  }

  private func profileIdentity() throws -> SSHPaneLaunchIdentity {
    try SSHPaneLaunchIdentity(
      profile: SSHProfile(
        profileRevision: 1, displayName: "Example", address: "example.com",
        authenticationMode: .interactive, createdAt: Date(), updatedAt: Date()))
  }

  private func option(_ name: String, in arguments: [String]) -> String? {
    arguments.first { $0.hasPrefix(name + "=") }.map { String($0.dropFirst(name.count + 1)) }
  }
}

private final class OwnedConnectionEventRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var recordedStates: [SSHRemoteCapabilityState] = []
  private var recordedDiagnostics: [SSHRemoteCapabilityDiagnosticEvent] = []
  var states: [SSHRemoteCapabilityState] { lock.withLock { recordedStates } }
  var diagnostics: [SSHRemoteCapabilityDiagnosticEvent] { lock.withLock { recordedDiagnostics } }
  func record(_ state: SSHRemoteCapabilityState) { lock.withLock { recordedStates.append(state) } }
  func diagnostic(_ event: SSHRemoteCapabilityDiagnosticEvent) {
    lock.withLock { recordedDiagnostics.append(event) }
  }
}
