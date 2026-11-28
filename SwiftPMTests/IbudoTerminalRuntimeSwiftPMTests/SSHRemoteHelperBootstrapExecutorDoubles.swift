import Darwin
import Foundation
import IbudoCore

@testable import IbudoTerminalRuntime

actor LocalBootstrapExecutor: SSHRemoteHelperProcessExecuting {
  private let home: URL
  private let writesStdin: Bool
  private let failAfterSuccessfulRole: SSHCapabilityProcessRole?
  private var nextPID: Int32 = 500
  private(set) var roles: [SSHCapabilityProcessRole] = []
  private(set) var failures: [String] = []

  init(
    home: URL,
    writesStdin: Bool = true,
    failAfterSuccessfulRole: SSHCapabilityProcessRole? = nil
  ) {
    self.home = home
    self.writesStdin = writesStdin
    self.failAfterSuccessfulRole = failAfterSuccessfulRole
  }

  func run(_ request: SSHRemoteHelperProcessRequest) async throws -> SSHRemoteHelperProcessOutput {
    roles.append(request.role)
    if request.role == .probe {
      return SSHRemoteHelperProcessOutput(
        stdout: Data("Darwin\0arm64\0\(home.path)\0\0".utf8),
        processID: allocatePID(),
        processGroupID: nextPID - 1
      )
    }
    let process = Process()
    let standardInput = Pipe()
    let standardOutput = Pipe()
    let standardError = Pipe()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", request.remoteCommand]
    process.environment = ["HOME": home.path, "PATH": SSHCapabilityEnvironmentPolicy.systemPath]
    process.standardInput = standardInput
    process.standardOutput = standardOutput
    process.standardError = standardError
    try process.run()
    if writesStdin, let stdin = request.stdin {
      try standardInput.fileHandleForWriting.write(contentsOf: stdin)
    }
    try standardInput.fileHandleForWriting.close()
    process.waitUntilExit()
    let stdout = try standardOutput.fileHandleForReading.readToEnd() ?? Data()
    let stderr = try standardError.fileHandleForReading.readToEnd() ?? Data()
    guard process.terminationStatus == 0 else {
      failures.append(String(decoding: stderr, as: UTF8.self))
      throw SSHRemoteHelperBootstrapError.preHandshakeUnavailable
    }
    if request.role == failAfterSuccessfulRole {
      throw SSHRemoteHelperBootstrapError.preHandshakeUnavailable
    }
    return SSHRemoteHelperProcessOutput(
      stdout: stdout,
      processID: process.processIdentifier,
      processGroupID: process.processIdentifier
    )
  }

  func start(_ request: SSHRemoteHelperProcessRequest) async throws
    -> any SSHRemoteHelperStreamingHandle
  {
    roles.append(request.role)
    let pid = allocatePID()
    return TestStreamingHandle(identity: request.role, processID: pid, processGroupID: pid)
  }

  private func allocatePID() -> Int32 {
    defer { nextPID += 1 }
    return nextPID
  }
}

actor RecordingBootstrapExecutor: SSHRemoteHelperProcessExecuting {
  enum Probe {
    case compatible(SSHRemoteHelperSelfCheck)
    case incompatible
  }

  private(set) var roles: [SSHCapabilityProcessRole] = []
  private(set) var commands: [String] = []
  private(set) var uploadedBytes: Data?
  private(set) var processIDs: [Int32] = []
  private(set) var processGroupIDs: [Int32] = []
  private(set) var startedHandles: [TestStreamingHandle] = []
  private let probeOutput: Data
  private let failingRole: SSHCapabilityProcessRole?
  private let executionFailure: BootstrapExecutionFailure
  private let unexpectedOutputRole: SSHCapabilityProcessRole?
  private var nextPID: Int32 = 100

  init(
    probe: Probe,
    failingRole: SSHCapabilityProcessRole? = nil,
    executionFailure: BootstrapExecutionFailure = .remoteUnavailable,
    unexpectedOutputRole: SSHCapabilityProcessRole? = nil
  ) {
    switch probe {
    case .compatible(let selfCheck):
      probeOutput = Self.probeData(selfCheck: selfCheck)
    case .incompatible:
      probeOutput = Self.probeData(selfCheck: nil)
    }
    self.failingRole = failingRole
    self.executionFailure = executionFailure
    self.unexpectedOutputRole = unexpectedOutputRole
  }

  init(rawProbe: Data) {
    probeOutput = rawProbe
    failingRole = nil
    executionFailure = .remoteUnavailable
    unexpectedOutputRole = nil
  }

  func run(_ request: SSHRemoteHelperProcessRequest) async throws -> SSHRemoteHelperProcessOutput {
    roles.append(request.role)
    commands.append(request.remoteCommand)
    if request.role == .upload { uploadedBytes = request.stdin }
    let pid = nextPID
    nextPID += 1
    processIDs.append(pid)
    processGroupIDs.append(pid)
    if request.role == failingRole { throw executionFailure.bootstrapError }
    let stdout =
      request.role == .probe
      ? probeOutput
      : request.role == unexpectedOutputRole ? Data("unexpected".utf8) : Data()
    return SSHRemoteHelperProcessOutput(
      stdout: stdout,
      processID: pid,
      processGroupID: pid
    )
  }

  func start(_ request: SSHRemoteHelperProcessRequest) async throws
    -> any SSHRemoteHelperStreamingHandle
  {
    roles.append(request.role)
    commands.append(request.remoteCommand)
    let pid = nextPID
    nextPID += 1
    processIDs.append(pid)
    processGroupIDs.append(pid)
    if request.role == failingRole { throw executionFailure.bootstrapError }
    let handle = TestStreamingHandle(identity: request.role, processID: pid, processGroupID: pid)
    startedHandles.append(handle)
    return handle
  }

  private static func probeData(selfCheck: SSHRemoteHelperSelfCheck?) -> Data {
    let check =
      selfCheck.map { value in
        let capabilities = value.capabilities.map { "\"\($0.rawValue)\"" }.joined(separator: ",")
        return Data(
          "{\"helperName\":\"\(value.helperName)\",\"helperVersion\":\"\(value.helperVersion)\",\"protocolVersion\":\(value.protocolVersion),\"platform\":\"\(value.platform.rawValue)\",\"buildDigest\":\"\(value.buildDigest)\",\"capabilities\":[\(capabilities)]}\n"
            .utf8)
      } ?? Data()
    return Data("Linux\0x86_64\0/home/test\0".utf8) + check + Data([0])
  }
}

enum BootstrapExecutionFailure: CaseIterable {
  case localProcessLaunchFailure
  case remoteUnavailable

  var bootstrapError: SSHRemoteHelperBootstrapError {
    switch self {
    case .localProcessLaunchFailure: .localProcessLaunchFailure
    case .remoteUnavailable: .preHandshakeUnavailable
    }
  }

  var diagnostic: SSHRemoteCapabilityDiagnostic {
    SSHRemoteHelperBootstrapCoordinator.diagnostic(for: bootstrapError)
  }
}

final class TestStreamingHandle: SSHRemoteHelperStreamingHandle, @unchecked Sendable {
  let role: SSHCapabilityProcessRole
  let processID: Int32
  let processGroupID: Int32
  private let lock = NSLock()
  private var cancelled = false

  var wasCancelled: Bool { lock.withLock { cancelled } }

  init(identity: SSHCapabilityProcessRole, processID: Int32, processGroupID: Int32) {
    role = identity
    self.processID = processID
    self.processGroupID = processGroupID
  }

  func cancel() { lock.withLock { cancelled = true } }

  func write(_: Data) async throws {}

  func read(maxBytes _: Int) async throws -> Data? { nil }

  func acceptHandshake() -> Bool { true }

  func closeStdin() async {}

  func waitUntilExit(before _: ContinuousClock.Instant) async -> Bool { true }

  func wait() async -> SSHCapabilityProcessResult {
    SSHCapabilityProcessResult(
      identity: SSHCapabilityProcessIdentity(
        paneContentID: "bootstrap-test",
        generation: SSHCapabilityConnectionGeneration(),
        role: role
      ),
      stdout: Data(),
      stderr: Data(),
      exitCode: 0,
      timedOut: false,
      cancelled: wasCancelled,
      stdoutTruncated: false,
      stderrTruncated: false,
      processID: processID,
      processGroupID: processGroupID,
      wasReaped: true,
      processGroupTerminated: true
    )
  }
}
