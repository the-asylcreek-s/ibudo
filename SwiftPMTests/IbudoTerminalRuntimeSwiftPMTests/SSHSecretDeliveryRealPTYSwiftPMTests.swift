import Darwin
import Foundation
import GhosttyTerminal
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@Suite(.serialized)
@MainActor
struct SSHSecretDeliveryRealPTYSwiftPMTests {
  @Test func realPTYDeliversExactBytesWithoutAppendedData() async throws {
    let received = LockedDataBuffer()
    let outputBridge = BoundedSSHTerminalOutputBridge(deliver: {
      received.append($0)
      return true
    })
    let terminalSession = InMemoryTerminalSession(write: { _ in }, resize: { _ in })
    let generation = SSHProcessGeneration()
    let secret = Data("p@ss phrase".utf8)
    let request = SSHTerminalLaunchRequest(
      workspaceTabID: "tab-secret-real-pty",
      paneContentID: "pane-secret-real-pty",
      paneIndex: 0,
      launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "example.com"),
      argv: SSHInvocation(
        executable: "/bin/sh",
        arguments: [
          "-c",
          "stty -echo -icanon min 1 time 0; printf '|ready|'; dd bs=1 count=11 2>/dev/null; stty min 0 time 2; printf '|trail|'; dd bs=4096 count=1 2>/dev/null; printf '|done|'",
        ]
      ),
      generation: generation
    )
    let session = try FoundationSSHTerminalSessionFactory().startSession(
      for: request,
      terminalSession: terminalSession,
      outputBridge: outputBridge,
      onExec: {},
      onExit: { _ in }
    )
    defer { session.close() }

    for _ in 0..<200 where !received.data.contains(Data("|ready|".utf8)) {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(received.data == Data("|ready|".utf8))
    received.removeAll()

    #expect(session.writeSecret(secret, expectedGeneration: generation) == .delivered)

    for _ in 0..<200 where !received.data.contains(Data("|done|".utf8)) {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(received.data == secret + Data("|trail||done|".utf8))
  }

  @Test func secretRequestIsNotSplitByOrdinaryWrite() async throws {
    let generation = SSHProcessGeneration()
    let writerEntered = DispatchSemaphore(value: 0)
    let allowWriter = DispatchSemaphore(value: 0)
    let ordinaryAttempted = DispatchSemaphore(value: 0)
    let ordinaryCompleted = DispatchSemaphore(value: 0)
    let written = LockedDataBuffer()
    let session = try makeFoundationSession(
      generation: generation,
      secretWriteOperation: { _, pointer, count in
        writerEntered.signal()
        guard waitBounded(allowWriter), let pointer else { return -1 }
        written.append(Data(bytes: pointer, count: count))
        return count
      },
      ordinaryWriteOperation: { _, pointer, count in
        if let pointer { written.append(Data(bytes: pointer, count: count)) }
        ordinaryCompleted.signal()
        return count
      },
      ordinaryWriteWillAttemptLockForTesting: { ordinaryAttempted.signal() }
    )
    defer {
      allowWriter.signal()
      session.close()
    }

    let secretTask = runOffCooperativePool {
      session.writeSecret(Data("secret".utf8), expectedGeneration: generation)
    }
    #expect(await waitAsync(writerEntered))
    let ordinaryTask = runOffCooperativePool {
      session.write(Data("ordinary".utf8))
    }
    #expect(await waitAsync(ordinaryAttempted))
    #expect(!completedSynchronously(ordinaryCompleted))

    allowWriter.signal()
    #expect(await secretTask.value == .delivered)
    await ordinaryTask.value
    #expect(await waitAsync(ordinaryCompleted))
    #expect(written.data == Data("secretordinary".utf8))
  }

  @Test func secretRequestIsSerializedWithClose() async throws {
    let generation = SSHProcessGeneration()
    let writerEntered = DispatchSemaphore(value: 0)
    let allowWriter = DispatchSemaphore(value: 0)
    let closeAttempted = DispatchSemaphore(value: 0)
    let closeCompleted = DispatchSemaphore(value: 0)
    let session = try makeFoundationSession(
      generation: generation,
      secretWriteOperation: { _, _, count in
        writerEntered.signal()
        return waitBounded(allowWriter) ? count : -1
      },
      closeWillAttemptLockForTesting: { closeAttempted.signal() }
    )
    defer {
      allowWriter.signal()
      session.close()
    }

    let secretTask = runOffCooperativePool {
      session.writeSecret(Data("secret".utf8), expectedGeneration: generation)
    }
    #expect(await waitAsync(writerEntered))
    let closeTask = runOffCooperativePool {
      session.close()
      closeCompleted.signal()
    }
    #expect(await waitAsync(closeAttempted))
    #expect(!completedSynchronously(closeCompleted))

    allowWriter.signal()
    #expect(await secretTask.value == .delivered)
    await closeTask.value
    #expect(completedSynchronously(closeCompleted))
  }

  private func makeFoundationSession(
    generation: SSHProcessGeneration,
    secretWriteOperation: @escaping SSHSecretPTYWriter.WriteOperation,
    ordinaryWriteOperation: @escaping SSHSecretPTYWriter.WriteOperation = Darwin.write,
    ordinaryWriteWillAttemptLockForTesting: (() -> Void)? = nil,
    closeWillAttemptLockForTesting: (() -> Void)? = nil
  ) throws -> FoundationHostManagedSSHTerminalSession {
    try FoundationHostManagedSSHTerminalSession(
      request: SSHTerminalLaunchRequest(
        workspaceTabID: "tab-secret-lock",
        paneContentID: "pane-secret-lock",
        paneIndex: 0,
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "example.com"),
        argv: SSHInvocation(executable: "/bin/sleep", arguments: ["10"]),
        generation: generation
      ),
      terminalSession: InMemoryTerminalSession(write: { _ in }, resize: { _ in }),
      outputBridge: BoundedSSHTerminalOutputBridge(deliver: { _ in true }),
      childProcessReaper: SSHChildProcessReaper(),
      onExit: { _ in },
      secretWriteOperation: secretWriteOperation,
      ordinaryWriteOperation: ordinaryWriteOperation,
      ordinaryWriteWillAttemptLockForTesting: ordinaryWriteWillAttemptLockForTesting,
      closeWillAttemptLockForTesting: closeWillAttemptLockForTesting
    )
  }
}

private func waitBounded(_ semaphore: DispatchSemaphore) -> Bool {
  semaphore.wait(timeout: .now() + .seconds(5)) == .success
}

private func waitAsync(_ semaphore: DispatchSemaphore) async -> Bool {
  await withCheckedContinuation { continuation in
    DispatchQueue.global(qos: .userInitiated).async {
      continuation.resume(returning: waitBounded(semaphore))
    }
  }
}

private func runOffCooperativePool<T: Sendable>(
  _ body: @escaping @Sendable () -> T
) -> Task<T, Never> {
  Task {
    await withCheckedContinuation { continuation in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(returning: body())
      }
    }
  }
}

private func completedSynchronously(_ semaphore: DispatchSemaphore) -> Bool {
  semaphore.wait(timeout: .now()) == .success
}

private final class LockedDataBuffer: @unchecked Sendable {
  private let lock = NSLock()
  private var storage = Data()

  var data: Data {
    lock.withLock { storage }
  }

  func append(_ data: Data) {
    lock.withLock { storage.append(data) }
  }

  func removeAll() {
    lock.withLock { storage.removeAll() }
  }
}
