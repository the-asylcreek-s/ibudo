import Darwin
import Foundation
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
struct GhosttyTerminalRuntimeRealChildRaceTests {
  @Test func exitBeforeAcceptedCloseRemainsExited() async throws {
    let childProcesses = PIDScopedChildProcesses()
    let waitResults = AsyncStream<TerminalProcessExitStatus>.makeStream()
    let reaper = SSHChildProcessReaper(waitForChild: { pid in
      let status = childProcesses.waitForChild(pid)
      waitResults.continuation.yield(status)
      return status
    })
    let adapter = GhosttyTerminalRuntimeAdapter(
      localServerSocketPath: unreachableLocalServerSocketPath,
      sshSessionFactory: FoundationSSHTerminalSessionFactory(childProcessReaper: reaper)
    )
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let paneID = PaneContentID("pane-ssh-real-exit-first")
    let transitions = AsyncStream<SSHProcessState>.makeStream()
    var states: [SSHProcessState] = []
    registry.bindSSHProcessTransitionHandler { _, snapshot in
      states.append(snapshot.state)
      transitions.continuation.yield(snapshot.state)
    }
    defer {
      registry.destroy(paneID)
      childProcesses.terminateRemainingChildren()
      transitions.continuation.finish()
      waitResults.continuation.finish()
    }

    _ = registry.prepareSSHTerminal(
      realChildPreparationRequest(paneContentID: paneID, executable: "/usr/bin/true")
    )
    adapter.terminalDidAttachSurface(paneID)

    #expect(try await waitForValue(in: waitResults.stream) { _ in true } == .exited(code: 0))
    #expect(try await waitForValue(in: transitions.stream) { $0 == .exited } == .exited)
    #expect(registry.sshProcessSnapshot(for: paneID)?.state == .exited)

    #expect(registry.preflightUserClose(paneID, reason: .userRequested) == .notRunning(paneID))
    #expect(!registry.commitUserClose(paneID))
    #expect(registry.sshProcessSnapshot(for: paneID)?.state == .exited)
    #expect(states == [.notStarted, .launching, .running, .exited])
  }

  @Test func acceptedCloseBeforeExitRemainsCancelledThroughWaitPIDCleanup() async throws {
    let childProcesses = PIDScopedChildProcesses()
    let waitResults = AsyncStream<TerminalProcessExitStatus>.makeStream()
    let processEvidence = AsyncStream<ObservedSSHProcessEvidence>.makeStream()
    let reaper = SSHChildProcessReaper(waitForChild: { pid in
      let status = childProcesses.waitForChild(pid)
      waitResults.continuation.yield(status)
      return status
    })
    let adapter = GhosttyTerminalRuntimeAdapter(
      localServerSocketPath: unreachableLocalServerSocketPath,
      sshSessionFactory: FoundationSSHTerminalSessionFactory(childProcessReaper: reaper)
    )
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let registryEvidenceHandler = adapter.sshProcessEvidenceHandler
    adapter.sshProcessEvidenceHandler = { paneID, generation, evidence in
      processEvidence.continuation.yield(
        ObservedSSHProcessEvidence(
          paneContentID: paneID,
          generation: generation,
          evidence: evidence
        )
      )
      registryEvidenceHandler?(paneID, generation, evidence)
    }
    let paneID = PaneContentID("pane-ssh-real-cancel-first")
    var states: [SSHProcessState] = []
    registry.bindSSHProcessTransitionHandler { _, snapshot in
      states.append(snapshot.state)
    }
    let sleeperScript = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-real-child-sleep-\(UUID().uuidString).sh")
    try Data("#!/bin/sh\nexec /bin/sleep 10\n".utf8).write(to: sleeperScript)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: sleeperScript.path)
    defer {
      registry.destroy(paneID)
      childProcesses.terminateRemainingChildren()
      waitResults.continuation.finish()
      processEvidence.continuation.finish()
      try? FileManager.default.removeItem(at: sleeperScript)
    }

    _ = registry.prepareSSHTerminal(
      realChildPreparationRequest(
        paneContentID: paneID,
        executable: sleeperScript.path
      )
    )
    adapter.terminalDidAttachSurface(paneID)

    #expect(registry.sshProcessSnapshot(for: paneID)?.state == .running)
    let firstClose = registry.preflightUserClose(paneID, reason: .userRequested)
    let prompt = try #require(confirmationPrompt(from: firstClose))
    #expect(
      registry.preflightUserClose(paneID, reason: .userConfirmed(prompt.id)) == .closed(paneID)
    )
    #expect(registry.commitUserClose(paneID))
    #expect(registry.sshProcessSnapshot(for: paneID)?.state == .cancelled)
    let cancelledGeneration = try #require(
      registry.sshProcessSnapshot(for: paneID)?.generation
    )
    registry.destroy(paneID)

    let waitStatus = try await waitForValue(in: waitResults.stream) { _ in true }
    // Termination sends SIGTERM and closes the PTY (SIGHUP): /bin/sh dies from either signal
    // before line 138's `trap 'exit 130' HUP INT TERM` installs, or exits 130 once trapped.
    #expect(
      waitStatus == .signaled(signal: SIGTERM)
        || waitStatus == .signaled(signal: SIGHUP)
        || waitStatus == .exited(code: 130)
    )
    let exitEvidence = try await waitForValue(in: processEvidence.stream) {
      if case .exited = $0.evidence {
        return true
      }
      return false
    }
    #expect(exitEvidence.paneContentID == paneID)
    #expect(exitEvidence.generation == cancelledGeneration)
    #expect(registry.sshProcessSnapshot(for: paneID)?.state == .cancelled)
    #expect(states == [.notStarted, .launching, .running, .cancelled])
  }
}

private struct ObservedSSHProcessEvidence: Sendable {
  let paneContentID: PaneContentID
  let generation: SSHProcessGeneration
  let evidence: SSHProcessEvidence
}

private func realChildPreparationRequest(
  paneContentID: PaneContentID,
  executable: String,
  arguments: [String] = []
) -> SSHTerminalPreparationRequest {
  SSHTerminalPreparationRequest(
    workspaceTabID: "tab-ssh-real-child-race",
    paneContentID: paneContentID,
    paneIndex: 0,
    launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "example.com"),
    argv: SSHInvocation(executable: executable, arguments: arguments)
  )
}

private enum RealChildTestError: Error {
  case streamFinished
  case timedOut
}

private func confirmationPrompt(
  from result: TerminalClosePolicyResult
) -> ActionConfirmationPrompt? {
  guard case .requiresConfirmation(let prompt) = result else {
    return nil
  }
  return prompt
}

private func waitForValue<Element: Sendable>(
  in stream: AsyncStream<Element>,
  matching predicate: @escaping @Sendable (Element) -> Bool
) async throws -> Element {
  try await withThrowingTaskGroup(of: Element.self) { group in
    group.addTask {
      for await value in stream where predicate(value) {
        return value
      }
      throw RealChildTestError.streamFinished
    }
    group.addTask {
      try await Task.sleep(for: .seconds(3))
      throw RealChildTestError.timedOut
    }

    let value = try await group.next() ?? { throw RealChildTestError.streamFinished }()
    group.cancelAll()
    return value
  }
}

private final class PIDScopedChildProcesses: @unchecked Sendable {
  private let lock = NSLock()
  private var childPIDs: Set<pid_t> = []

  func waitForChild(_ pid: pid_t) -> TerminalProcessExitStatus {
    _ = lock.withLock {
      childPIDs.insert(pid)
    }
    let status = SSHChildProcessReaper.waitUsingWaitPID(pid)
    _ = lock.withLock {
      childPIDs.remove(pid)
    }
    return status
  }

  func terminateRemainingChildren() {
    let pids = lock.withLock { childPIDs }
    for pid in pids {
      _ = kill(pid, SIGKILL)
    }
  }
}
