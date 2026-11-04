import AppKit
import Darwin
import GhosttyTerminal
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

/// Local panes never reach a server in these tests; the session only connects after a surface reports its grid.
let unreachableLocalServerSocketPath = "/nonexistent/ibudo-test.sock"

func sshProcessEvidencePreparationRequest(
  paneContentID: PaneContentID,
  executable: String = "/usr/bin/ssh"
) -> SSHTerminalPreparationRequest {
  SSHTerminalPreparationRequest(
    workspaceTabID: "tab-ssh-process-evidence",
    paneContentID: paneContentID,
    paneIndex: 0,
    launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "example.com"),
    argv: SSHInvocation(executable: executable, arguments: [])
  )
}

@MainActor
final class RecordingSSHTerminalSessionFactory: SSHTerminalSessionFactory {
  var startRequests: [SSHTerminalLaunchRequest] = []
  var startedSessions: [RecordingHostManagedSSHTerminalSession] = []

  func startSession(
    for request: SSHTerminalLaunchRequest,
    terminalSession: InMemoryTerminalSession,
    outputBridge: SSHTerminalOutputReceiving,
    onExec: @escaping @MainActor () -> Void,
    onExit: @escaping @MainActor (TerminalProcessExitReport) -> Void
  ) throws -> HostManagedSSHTerminalSession {
    startRequests.append(request)
    onExec()
    let session = RecordingHostManagedSSHTerminalSession(
      generation: request.generation,
      terminalSession: terminalSession,
      onExit: onExit
    )
    startedSessions.append(session)
    return session
  }
}

final class RecordingHostManagedSSHTerminalSession: HostManagedSSHTerminalSession {
  private let launchGeneration: SSHProcessGeneration
  var generationOverride: SSHProcessGeneration?
  let terminalSession: InMemoryTerminalSession
  let onExit: @MainActor (TerminalProcessExitReport) -> Void
  var writes: [Data] = []
  var resizes: [InMemoryTerminalViewport] = []
  var closeCount = 0
  var secretWriteRequests: [Data] = []

  var generation: SSHProcessGeneration { generationOverride ?? launchGeneration }
  var isClosed: Bool { closeCount > 0 }

  init(
    generation: SSHProcessGeneration = SSHProcessGeneration(),
    terminalSession: InMemoryTerminalSession,
    onExit: @escaping @MainActor (TerminalProcessExitReport) -> Void
  ) {
    launchGeneration = generation
    self.terminalSession = terminalSession
    self.onExit = onExit
  }

  func write(_ data: Data) {
    writes.append(data)
  }

  func writeSecret(
    _ data: Data,
    expectedGeneration: SSHProcessGeneration
  ) -> SSHSecretDeliveryResult {
    guard !isClosed, generation == expectedGeneration else {
      return .unavailable
    }
    secretWriteRequests.append(data)
    return .delivered
  }

  func resize(_ viewport: InMemoryTerminalViewport) {
    resizes.append(viewport)
  }

  func close() {
    closeCount += 1
  }

  @MainActor func simulateExit(_ report: TerminalProcessExitReport) {
    onExit(report)
  }
}

final class RecordingSSHOutputSurface: @unchecked Sendable {
  private let lock = NSLock()
  private var available = false
  private var acceptsDelivery = true
  private var receivedOutput: [Data] = []

  var isAvailable: Bool {
    get {
      lock.lock()
      defer { lock.unlock() }
      return available
    }
    set {
      lock.lock()
      available = newValue
      lock.unlock()
    }
  }

  var received: [Data] {
    lock.lock()
    defer { lock.unlock() }
    return receivedOutput
  }

  var shouldAcceptDelivery: Bool {
    get {
      lock.lock()
      defer { lock.unlock() }
      return acceptsDelivery
    }
    set {
      lock.lock()
      acceptsDelivery = newValue
      lock.unlock()
    }
  }

  func deliver(_ data: Data) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard available, acceptsDelivery else {
      return false
    }
    receivedOutput.append(data)
    return true
  }
}
