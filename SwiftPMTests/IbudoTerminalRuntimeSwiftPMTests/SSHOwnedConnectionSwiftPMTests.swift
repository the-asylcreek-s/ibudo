import Darwin
import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@Suite("SSHOwnedConnectionSwiftPMTests")
struct SSHOwnedConnectionSwiftPMTests {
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
      userConfigURL: nil, systemConfigURL: nil, capturedEnvironment: [:])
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
      diagnosticHandler: { _ in recorder.diagnostic() })
    try await Task.sleep(for: .milliseconds(350))
    #expect(recorder.states == [.notStarted])
    #expect(recorder.diagnosticCount == 0)
    _ = runtime.end(paneContentID: "owned", generation: generation)
    try await Task.sleep(for: .milliseconds(150))
    #expect(recorder.diagnosticCount == 0)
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
      && ContinuousClock.now < deadline {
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
  private var diagnostics = 0
  var states: [SSHRemoteCapabilityState] { lock.withLock { recordedStates } }
  var diagnosticCount: Int { lock.withLock { diagnostics } }
  func record(_ state: SSHRemoteCapabilityState) { lock.withLock { recordedStates.append(state) } }
  func diagnostic() { lock.withLock { diagnostics += 1 } }
}
