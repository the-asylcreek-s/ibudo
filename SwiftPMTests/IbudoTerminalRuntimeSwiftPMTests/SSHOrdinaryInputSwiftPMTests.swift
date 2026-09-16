import Darwin
import Foundation
import GhosttyTerminal
import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@MainActor
struct SSHOrdinaryInputSwiftPMTests {
  @Test func stalledReaderDoesNotBlockInputAndEventuallyReceivesOrderedBytes() async throws {
    let received = SSHInputTestOutput()
    let first = Data(repeating: 97, count: 131_072)
    let second = Data("|last|".utf8)
    let session = try makeSession(
      script:
        "stty raw -echo; printf '|ready|'; sleep 1; head -c \(first.count + second.count); sleep 1",
      received: received
    )
    defer { session.close() }
    try await waitForReady(received)
    received.clear()

    let completed = DispatchSemaphore(value: 0)
    let writing = Task.detached {
      session.write(first)
      session.write(second)
      completed.signal()
    }
    #expect(await Task.detached { inputCompletedPromptly(completed) }.value)
    await writing.value
    for _ in 0..<400 where received.data.count < first.count + second.count {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(received.data == first + second)
  }

  @Test func closeDoesNotWaitForAStalledReader() async throws {
    let received = SSHInputTestOutput()
    let session = try makeSession(
      script: "stty raw -echo; printf '|ready|'; sleep 1; head -c 131072; sleep 1",
      received: received
    )
    defer { session.close() }
    try await waitForReady(received)
    let writing = Task.detached { session.write(Data(repeating: 97, count: 131_072)) }
    try await Task.sleep(for: .milliseconds(50))
    let completed = DispatchSemaphore(value: 0)
    let closing = Task.detached {
      session.close()
      completed.signal()
    }
    #expect(await Task.detached { inputCompletedPromptly(completed) }.value)
    await writing.value
    await closing.value
    #expect(session.isClosed)
  }

  @Test func ordinaryBackpressurePreservesSuffixAndRefusesSecretOvertaking() async throws {
    let writer = SSHInputTestWriter()
    let session = try makeSession(
      script: "sleep 10",
      received: SSHInputTestOutput(),
      ordinaryWriteOperation: writer.write
    )
    defer { session.close() }
    session.write(Data("first".utf8))
    session.write(Data("second".utf8))
    #expect(
      session.writeSecret(Data("secret".utf8), expectedGeneration: session.generation)
        == .failedBeforeDelivery
    )
    writer.startAccepting()
    for _ in 0..<200 where writer.data.count < 11 {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(writer.data == Data("firstsecond".utf8))
    #expect(!session.isClosed)
    #expect(
      session.writeSecret(Data("secret".utf8), expectedGeneration: session.generation) == .delivered
    )
  }

  @Test func inputOverflowClosesInsteadOfSilentlyDroppingBytes() throws {
    let session = try makeSession(
      script: "sleep 10",
      received: SSHInputTestOutput(),
      ordinaryWriteOperation: { _, _, _ in
        errno = EAGAIN
        return -1
      },
      maximumPendingInputBytes: 8
    )
    defer { session.close() }
    session.write(Data("12345678".utf8))
    #expect(!session.isClosed)
    session.write(Data("9".utf8))
    #expect(session.isClosed)
    #expect(
      session.writeSecret(Data("secret".utf8), expectedGeneration: session.generation)
        == .unavailable)
  }

  @Test func hardInputFailureClosesSession() async throws {
    let session = try makeSession(
      script: "sleep 10",
      received: SSHInputTestOutput(),
      ordinaryWriteOperation: { _, _, _ in
        errno = EIO
        return -1
      }
    )
    defer { session.close() }
    session.write(Data("input".utf8))
    for _ in 0..<200 where !session.isClosed {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(session.isClosed)
  }

  private func waitForReady(_ received: SSHInputTestOutput) async throws {
    for _ in 0..<200 where !received.data.contains(Data("|ready|".utf8)) {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(received.data == Data("|ready|".utf8))
  }

  private func makeSession(
    script: String,
    received: SSHInputTestOutput,
    ordinaryWriteOperation: @escaping SSHSecretPTYWriter.WriteOperation = Darwin.write,
    maximumPendingInputBytes: Int = 4 * 1_024 * 1_024
  ) throws -> FoundationHostManagedSSHTerminalSession {
    try FoundationHostManagedSSHTerminalSession(
      request: SSHTerminalLaunchRequest(
        workspaceTabID: "tab-input-pty",
        paneContentID: "pane-input-pty",
        paneIndex: 0,
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "example.com"),
        argv: SSHInvocation(executable: "/bin/sh", arguments: ["-c", script]),
        generation: SSHProcessGeneration()
      ),
      terminalSession: InMemoryTerminalSession(write: { _ in }, resize: { _ in }),
      outputBridge: BoundedSSHTerminalOutputBridge(deliver: {
        received.append($0)
        return true
      }),
      childProcessReaper: SSHChildProcessReaper(),
      onExit: { _ in },
      ordinaryWriteOperation: ordinaryWriteOperation,
      maximumPendingInputBytes: maximumPendingInputBytes
    )
  }
}

private final class SSHInputTestOutput: @unchecked Sendable {
  private let lock = NSLock()
  private var bytes = Data()
  var data: Data { lock.withLock { bytes } }
  func append(_ data: Data) { lock.withLock { bytes.append(data) } }
  func clear() { lock.withLock { bytes.removeAll() } }
}

private func inputCompletedPromptly(_ semaphore: DispatchSemaphore) -> Bool {
  semaphore.wait(timeout: .now() + .milliseconds(200)) == .success
}

private final class SSHInputTestWriter: @unchecked Sendable {
  private let lock = NSLock()
  private var accepting = false
  private var attempts = 0
  private var bytes = Data()
  var data: Data { lock.withLock { bytes } }
  func startAccepting() { lock.withLock { accepting = true } }

  func write(_ descriptor: Int32, _ pointer: UnsafeRawPointer?, _ count: Int) -> Int {
    lock.withLock {
      guard accepting else {
        errno = EAGAIN
        return -1
      }
      attempts += 1
      if attempts == 1 {
        errno = EINTR
        return -1
      }
      if attempts == 3 {
        errno = EAGAIN
        return -1
      }
      let written = min(count, 2)
      if let pointer { bytes.append(pointer.assumingMemoryBound(to: UInt8.self), count: written) }
      return written
    }
  }
}
