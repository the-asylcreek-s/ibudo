import Darwin
import Foundation
import IbudoCore

public final class SSHCapabilityStreamingProcess: @unchecked Sendable {
  public let identity: SSHCapabilityProcessIdentity
  public let processID: pid_t
  public let processGroupID: pid_t

  private let state: SSHCapabilityStreamingProcessState

  init(
    identity: SSHCapabilityProcessIdentity,
    spawned: SpawnedProcess,
    terminationGrace: Duration,
    handshakeDeadline: Duration,
    stderrLimit: Int,
    ownership: ProcessOwnership,
    onGroupRelinquished: @escaping @Sendable () -> Void,
    onHandshakeDeadlineDecision: @escaping @Sendable () -> Void,
    beforeRead: @escaping @Sendable () async throws -> Void = {}
  ) {
    self.identity = identity
    processID = spawned.pid
    processGroupID = spawned.pid
    state = SSHCapabilityStreamingProcessState(
      identity: identity,
      spawned: spawned,
      terminationGrace: terminationGrace,
      handshakeDeadline: handshakeDeadline,
      stderrLimit: stderrLimit,
      ownership: ownership,
      onGroupRelinquished: onGroupRelinquished,
      onHandshakeDeadlineDecision: onHandshakeDeadlineDecision,
      beforeRead: beforeRead
    )
  }

  deinit { state.cancel() }

  func startMonitoring() { state.startMonitoring() }

  @discardableResult
  public func acceptHandshake() -> Bool { state.acceptHandshake() }

  public func write(_ data: Data) async throws { try await state.write(data) }

  public func write(_ data: Data, progress: @escaping @Sendable (Int) -> Void) async throws {
    try await state.write(data, progress: progress)
  }

  public func read(maxBytes: Int) async throws -> Data? {
    try await state.read(maxBytes: maxBytes)
  }

  public func closeStdin() async { await state.closeStdin() }

  public func waitUntilExit(before deadline: ContinuousClock.Instant) async -> Bool {
    await state.waitUntilExit(before: deadline)
  }

  public func cancel() { state.cancel() }

  public func wait() async -> SSHCapabilityProcessResult { await state.wait() }

  #if DEBUG
    var stdoutCloseSucceededForTesting: Bool { state.stdoutCloseSucceededForTesting }
    var stdoutReadCallCountForTesting: Int { state.stdoutReadCallCountForTesting }
  #endif
}

private final class SSHCapabilityStreamingProcessState: @unchecked Sendable {
  private let identity: SSHCapabilityProcessIdentity
  private let spawned: SpawnedProcess
  private let terminationGrace: Duration
  private let handshakeDeadline: ContinuousClock.Instant
  private let stderrCollector: BoundedCollector
  private let ownership: ProcessOwnership
  private let onGroupRelinquished: @Sendable () -> Void
  private let onHandshakeDeadlineDecision: @Sendable () -> Void
  private let stdin: SSHCapabilityStreamingStdin
  private let stdout: SSHCapabilityStreamingStdout
  private let stderrControl = IOControl()
  private let stderrGroup = DispatchGroup()
  private let lock = NSLock()
  private var handshakeAccepted = false
  private var handshakeDeadlineExpired = false
  private var cancelled = false
  private var result: SSHCapabilityProcessResult?

  #if DEBUG
    var stdoutCloseSucceededForTesting: Bool { stdout.closeSucceeded }
    var stdoutReadCallCountForTesting: Int { stdout.readCallCount }
  #endif

  init(
    identity: SSHCapabilityProcessIdentity,
    spawned: SpawnedProcess,
    terminationGrace: Duration,
    handshakeDeadline: Duration,
    stderrLimit: Int,
    ownership: ProcessOwnership,
    onGroupRelinquished: @escaping @Sendable () -> Void,
    onHandshakeDeadlineDecision: @escaping @Sendable () -> Void,
    beforeRead: @escaping @Sendable () async throws -> Void
  ) {
    self.identity = identity
    self.spawned = spawned
    self.terminationGrace = terminationGrace
    self.handshakeDeadline = ContinuousClock.now.advanced(by: handshakeDeadline)
    stderrCollector = BoundedCollector(limit: stderrLimit)
    self.ownership = ownership
    self.onGroupRelinquished = onGroupRelinquished
    self.onHandshakeDeadlineDecision = onHandshakeDeadlineDecision
    stdin = SSHCapabilityStreamingStdin(descriptor: spawned.stdinWrite)
    stdout = SSHCapabilityStreamingStdout(descriptor: spawned.stdoutRead, beforeRead: beforeRead)
    SSHCapabilityProcessAdapter.drain(
      spawned.stderrRead,
      into: stderrCollector,
      control: stderrControl,
      group: stderrGroup
    )
  }

  deinit { stdout.closeAtTerminal() }

  func startMonitoring() {
    DispatchQueue.global(qos: .utility).async { [self] in monitor() }
  }

  func acceptHandshake() -> Bool {
    lock.lock()
    let accepted: Bool
    if result != nil || cancelled || handshakeDeadlineExpired {
      accepted = false
    } else if ContinuousClock.now >= handshakeDeadline {
      handshakeDeadlineExpired = true
      onHandshakeDeadlineDecision()
      ownership.cancel()
      accepted = false
    } else {
      handshakeAccepted = true
      accepted = true
    }
    lock.unlock()
    return accepted
  }

  func write(_ data: Data, progress: @escaping @Sendable (Int) -> Void = { _ in }) async throws {
    guard lock.withLock({ result == nil && !cancelled }) else {
      throw SSHCapabilityStreamingProcessError.stdinClosed
    }
    try await stdin.write(data, progress: progress)
  }

  func read(maxBytes: Int) async throws -> Data? {
    try await stdout.read(maxBytes: maxBytes)
  }

  func closeStdin() async { await stdin.close() }

  func cancel() {
    let shouldSignal = lock.withLock {
      let shouldSignal = result == nil && !cancelled && !handshakeDeadlineExpired
      if shouldSignal { cancelled = true }
      return shouldSignal
    }
    if shouldSignal { ownership.cancel() }
  }

  func wait() async -> SSHCapabilityProcessResult {
    while true {
      if let result = lock.withLock({ self.result }) { return result }
      try? await Task.sleep(for: .milliseconds(10))
    }
  }

  func waitUntilExit(before deadline: ContinuousClock.Instant) async -> Bool {
    while ContinuousClock.now < deadline {
      if lock.withLock({ result != nil }) { return true }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return lock.withLock { result != nil }
  }

  private func monitor() {
    var status: Int32 = 0
    var reaped = false
    var didTimeOut = false
    while !reaped {
      let waited = waitpid(spawned.pid, &status, WNOHANG)
      if waited == spawned.pid {
        reaped = true
        break
      }
      if waited == -1, errno != EINTR { break }
      let shouldStop: Bool = lock.withLock {
        if cancelled { return true }
        if handshakeDeadlineExpired {
          didTimeOut = true
          return true
        }
        guard !handshakeAccepted, result == nil, ContinuousClock.now >= handshakeDeadline else {
          return false
        }
        handshakeDeadlineExpired = true
        onHandshakeDeadlineDecision()
        ownership.cancel()
        didTimeOut = true
        return true
      }
      if shouldStop { break }
      usleep(10_000)
    }
    let groupTerminated = SSHCapabilityProcessAdapter.terminateOwnedGroup(
      spawned.pid,
      grace: terminationGrace,
      status: &status,
      reaped: &reaped,
      ownership: ownership
    )
    if groupTerminated { onGroupRelinquished() }
    stdin.closeSynchronously()
    stdout.closeAtTerminal()
    if stderrGroup.wait(timeout: .now() + 0.25) == .timedOut {
      stderrControl.stop()
      close(spawned.stderrRead)
      _ = stderrGroup.wait(timeout: .now() + 0.75)
    } else {
      close(spawned.stderrRead)
    }
    let stderr = stderrCollector.result
    lock.withLock {
      if result == nil {
        result = SSHCapabilityProcessResult(
          identity: identity,
          stdout: Data(),
          stderr: stderr.data,
          exitCode: SSHCapabilityProcessAdapter.exitCode(status, reaped: reaped),
          timedOut: didTimeOut,
          cancelled: cancelled,
          stdoutTruncated: false,
          stderrTruncated: stderr.truncated,
          processID: spawned.pid,
          processGroupID: spawned.pid,
          wasReaped: reaped,
          processGroupTerminated: groupTerminated
        )
      }
    }
  }
}

private final class SSHCapabilityStreamingStdout: @unchecked Sendable {
  private let beforeRead: @Sendable () async throws -> Void
  private let condition = NSCondition()
  private var descriptor: Int32?
  private var activeReads = 0
  private var terminalCloseRequested = false
  private var closeResult: Int32?
  private var readCalls = 0

  var closeSucceeded: Bool {
    condition.lock()
    defer { condition.unlock() }
    return closeResult == 0
  }

  var readCallCount: Int {
    condition.lock()
    defer { condition.unlock() }
    return readCalls
  }

  init(descriptor: Int32, beforeRead: @escaping @Sendable () async throws -> Void) {
    self.descriptor = descriptor
    self.beforeRead = beforeRead
  }

  deinit { closeAtTerminal() }

  func read(maxBytes: Int) async throws -> Data? {
    precondition(maxBytes > 0)
    guard let descriptor = beginRead() else { return nil }
    defer { finishRead() }

    var buffer = [UInt8](repeating: 0, count: maxBytes)
    while true {
      try Task.checkCancellation()
      try await beforeRead()
      try Task.checkCancellation()
      recordReadCall()
      let count = Darwin.read(descriptor, &buffer, buffer.count)
      if count > 0 { return Data(buffer.prefix(count)) }
      if count == 0 { return nil }
      if errno == EINTR { continue }
      if errno == EAGAIN || errno == EWOULDBLOCK {
        try await Task.sleep(for: .milliseconds(5))
        continue
      }
      throw SSHCapabilityStreamingProcessError.processEnded
    }
  }

  private func beginRead() -> Int32? {
    condition.lock()
    defer { condition.unlock() }
    guard !terminalCloseRequested, let descriptor else { return nil }
    activeReads += 1
    return descriptor
  }

  func closeAtTerminal() {
    condition.lock()
    terminalCloseRequested = true
    while activeReads > 0 { condition.wait() }
    let descriptor = descriptor
    self.descriptor = nil
    condition.unlock()
    guard let descriptor else { return }
    let result = Darwin.close(descriptor)
    condition.lock()
    closeResult = result
    condition.broadcast()
    condition.unlock()
  }

  private func finishRead() {
    condition.lock()
    activeReads -= 1
    condition.broadcast()
    condition.unlock()
  }

  private func recordReadCall() {
    condition.lock()
    readCalls += 1
    condition.unlock()
  }
}

private final class SSHCapabilityStreamingStdin: @unchecked Sendable {
  private let queue = DispatchQueue(label: "com.ibudo.ssh-capability.streaming-stdin")
  private var descriptor: Int32?

  init(descriptor: Int32) { self.descriptor = descriptor }

  deinit { closeSynchronously() }

  func write(_ data: Data, progress: @escaping @Sendable (Int) -> Void = { _ in }) async throws {
    try Task.checkCancellation()
    try await withCheckedThrowingContinuation { continuation in
      queue.async { continuation.resume(with: Result { try self.writeSynchronously(data, progress: progress) }) }
    }
  }

  func close() async {
    await withCheckedContinuation { continuation in
      queue.async {
        self.closeDescriptor()
        continuation.resume()
      }
    }
  }

  func closeSynchronously() { queue.sync { closeDescriptor() } }

  private func writeSynchronously(_ data: Data, progress: @Sendable (Int) -> Void) throws {
    guard let descriptor else { throw SSHCapabilityStreamingProcessError.stdinClosed }
    var offset = 0
    while offset < data.count {
      let written = data.withUnsafeBytes { buffer in
        Darwin.write(descriptor, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
      }
      if written > 0 {
        offset += written
        progress(offset)
      } else if written < 0, errno == EINTR {
        continue
      } else if written < 0, errno == EAGAIN || errno == EWOULDBLOCK {
        SSHCapabilityProcessAdapter.waitUntilWritable(descriptor)
      } else {
        throw SSHCapabilityStreamingProcessError.processEnded
      }
    }
  }

  private func closeDescriptor() {
    guard let descriptor else { return }
    self.descriptor = nil
    Darwin.close(descriptor)
  }
}
