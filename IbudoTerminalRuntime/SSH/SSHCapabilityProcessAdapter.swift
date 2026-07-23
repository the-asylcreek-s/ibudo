import Darwin
import Foundation
import IbudoCore

private struct SSHCapabilityProcessInvocation: @unchecked Sendable {
  let executablePath: String
  let arguments: [String]
  let environment: [String: String]
  let identity: SSHCapabilityProcessIdentity
  let deadline: Duration
  let stdoutLimit: Int
  let stderrLimit: Int
  let stdin: Data?
  let snapshotLease: SSHManualConfigGraphLease?

}

private struct SSHCapabilityStreamingProcessInvocation: @unchecked Sendable {
  let executablePath: String
  let arguments: [String]
  let environment: [String: String]
  let identity: SSHCapabilityProcessIdentity
  let handshakeDeadline: Duration
  let stderrLimit: Int
  let snapshotLease: SSHManualConfigGraphLease?

}

public struct SSHCapabilityProcessResult: Sendable, Equatable {
  public let identity: SSHCapabilityProcessIdentity
  public let stdout: Data
  public let stderr: Data
  public let exitCode: Int32
  public let timedOut: Bool
  public let cancelled: Bool
  public let stdoutTruncated: Bool
  public let stderrTruncated: Bool
  public let processID: pid_t?
  public let processGroupID: pid_t?
  public let wasReaped: Bool
  public let processGroupTerminated: Bool
}

public enum SSHCapabilityStreamingProcessError: Error, Sendable, Equatable {
  case invalidRole
  case spawnFailed
  case stdinClosed
  case processEnded
}

public struct SSHCapabilityProcessAdapter: Sendable {
  private let terminationGrace: Duration
  private let onGroupRelinquished: @Sendable () -> Void
  private let signalObserver: @Sendable (pid_t, Int32) -> Void
  private let onHandshakeDeadlineDecision: @Sendable () -> Void
  private let onDescriptorCreationBoundary: @Sendable () -> Void
  private let beforeStreamingRead: @Sendable (SSHCapabilityProcessRole) async throws -> Void

  public init(terminationGrace: Duration = .milliseconds(250)) {
    self.terminationGrace = terminationGrace
    onGroupRelinquished = {}
    signalObserver = { _, _ in }
    onHandshakeDeadlineDecision = {}
    onDescriptorCreationBoundary = {}
    beforeStreamingRead = { _ in }
  }

  #if DEBUG
    init(
      terminationGrace: Duration,
      onGroupRelinquished: @escaping @Sendable () -> Void,
      signalObserver: @escaping @Sendable (pid_t, Int32) -> Void,
      onHandshakeDeadlineDecision: @escaping @Sendable () -> Void = {},
      onDescriptorCreationBoundary: @escaping @Sendable () -> Void = {},
      beforeStreamingRead: @escaping @Sendable (SSHCapabilityProcessRole) async throws -> Void = {
        _ in
      }
    ) {
      self.terminationGrace = terminationGrace
      self.onGroupRelinquished = onGroupRelinquished
      self.signalObserver = signalObserver
      self.onHandshakeDeadlineDecision = onHandshakeDeadlineDecision
      self.onDescriptorCreationBoundary = onDescriptorCreationBoundary
      self.beforeStreamingRead = beforeStreamingRead
    }
  #endif

  public func run(
    _ prepared: SSHCapabilityPreparedDestination,
    stdin: Data? = nil
  ) async throws -> SSHCapabilityProcessResult {
    let ownership = ProcessOwnership(signalObserver: signalObserver)
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .utility).async {
          do {
            let lease = try prepared.authorization.consume()
            let invocation = SSHCapabilityProcessInvocation(
              executablePath: prepared.executablePath,
              arguments: prepared.arguments,
              environment: prepared.environment,
              identity: prepared.identity,
              deadline: prepared.deadline,
              stdoutLimit: prepared.stdoutLimit,
              stderrLimit: prepared.stderrLimit,
              stdin: stdin,
              snapshotLease: lease
            )
            defer { invocation.snapshotLease?.release() }
            let result = try Self.runBlocking(
              invocation,
              terminationGrace: terminationGrace,
              ownership: ownership,
              onGroupRelinquished: onGroupRelinquished,
              onDescriptorCreationBoundary: onDescriptorCreationBoundary
            )
            invocation.snapshotLease?.release()
            continuation.resume(
              returning: result)
          } catch {
            continuation.resume(throwing: error)
          }
        }
      }
    } onCancel: {
      ownership.cancel()
    }
  }

  #if DEBUG
    func runForTesting(
      executablePath: String,
      arguments: [String],
      environment: [String: String],
      identity: SSHCapabilityProcessIdentity,
      deadline: Duration,
      stdoutLimit: Int = 64 * 1024,
      stderrLimit: Int = 64 * 1024,
      stdin: Data? = nil
    ) async -> SSHCapabilityProcessResult {
      await run(
        SSHCapabilityProcessInvocation(
          executablePath: executablePath,
          arguments: arguments,
          environment: environment,
          identity: identity,
          deadline: deadline,
          stdoutLimit: stdoutLimit,
          stderrLimit: stderrLimit,
          stdin: stdin,
          snapshotLease: nil
        ))
    }

    func startStreamingForTesting(
      executablePath: String,
      arguments: [String],
      environment: [String: String],
      identity: SSHCapabilityProcessIdentity,
      handshakeDeadline: Duration = .seconds(10),
      stderrLimit: Int = 64 * 1024
    ) async throws -> SSHCapabilityStreamingProcess {
      try await startStreaming(
        SSHCapabilityStreamingProcessInvocation(
          executablePath: executablePath,
          arguments: arguments,
          environment: environment,
          identity: identity,
          handshakeDeadline: handshakeDeadline,
          stderrLimit: stderrLimit,
          snapshotLease: nil
        ))
    }
  #endif

  private func run(_ invocation: SSHCapabilityProcessInvocation) async -> SSHCapabilityProcessResult
  {
    defer { invocation.snapshotLease?.release() }
    let ownership = ProcessOwnership(signalObserver: signalObserver)
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        DispatchQueue.global(qos: .utility).async {
          let result = try? Self.runBlocking(
            invocation,
            terminationGrace: terminationGrace,
            ownership: ownership,
            onGroupRelinquished: onGroupRelinquished,
            onDescriptorCreationBoundary: onDescriptorCreationBoundary
          )
          continuation.resume(
            returning: result ?? Self.failure(invocation, cancelled: ownership.isCancelled))
        }
      }
    } onCancel: {
      ownership.cancel()
    }
  }

  private func startStreaming(
    _ invocation: SSHCapabilityStreamingProcessInvocation
  ) async throws -> SSHCapabilityStreamingProcess {
    try Task.checkCancellation()
    let ownership = ProcessOwnership(signalObserver: signalObserver)
    return try await withTaskCancellationHandler {
      try Task.checkCancellation()
      return try startStreamingNow(invocation, ownership: ownership)
    } onCancel: {
      ownership.cancel()
    }
  }

  public func startStreaming(
    _ prepared: SSHCapabilityPreparedDestination
  ) async throws -> SSHCapabilityStreamingProcess {
    try Task.checkCancellation()
    let ownership = ProcessOwnership(signalObserver: signalObserver)
    return try await withTaskCancellationHandler {
      try Task.checkCancellation()
      guard prepared.identity.role == .primary || prepared.identity.role == .filesystem else {
        throw SSHCapabilityStreamingProcessError.invalidRole
      }
      let lease = try prepared.authorization.consume()
      let invocation = SSHCapabilityStreamingProcessInvocation(
        executablePath: prepared.executablePath,
        arguments: prepared.arguments,
        environment: prepared.environment,
        identity: prepared.identity,
        handshakeDeadline: SSHCapabilityProcessDeadline.streamingHandshake(
          for: prepared.identity.role),
        stderrLimit: prepared.stderrLimit,
        snapshotLease: lease
      )
      do {
        return try startStreamingNow(invocation, ownership: ownership)
      } catch {
        invocation.snapshotLease?.release()
        throw error
      }
    } onCancel: {
      ownership.cancel()
    }
  }

  private func startStreamingNow(
    _ invocation: SSHCapabilityStreamingProcessInvocation,
    ownership: ProcessOwnership
  ) throws -> SSHCapabilityStreamingProcess {
    guard invocation.identity.role == .primary || invocation.identity.role == .filesystem else {
      throw SSHCapabilityStreamingProcessError.invalidRole
    }
    let spawned = try Self.spawn(
      executablePath: invocation.executablePath,
      arguments: invocation.arguments,
      environment: invocation.environment,
      onDescriptorCreationBoundary: onDescriptorCreationBoundary
    )
    ownership.register(spawned.pid)
    if ownership.isCancelled {
      var status: Int32 = 0
      var reaped = false
      _ = Self.terminateOwnedGroup(
        spawned.pid,
        grace: terminationGrace,
        status: &status,
        reaped: &reaped,
        ownership: ownership
      )
      Self.closePipe([spawned.stdinWrite, spawned.stdoutRead, spawned.stderrRead])
      invocation.snapshotLease?.release()
      throw CancellationError()
    }
    let process = SSHCapabilityStreamingProcess(
      identity: invocation.identity,
      spawned: spawned,
      terminationGrace: terminationGrace,
      handshakeDeadline: invocation.handshakeDeadline,
      stderrLimit: invocation.stderrLimit,
      snapshotLease: invocation.snapshotLease,
      ownership: ownership,
      onGroupRelinquished: onGroupRelinquished,
      onHandshakeDeadlineDecision: onHandshakeDeadlineDecision,
      beforeRead: { try await beforeStreamingRead(invocation.identity.role) }
    )
    process.startMonitoring()
    return process
  }

  private static func runBlocking(
    _ invocation: SSHCapabilityProcessInvocation,
    terminationGrace: Duration,
    ownership: ProcessOwnership,
    onGroupRelinquished: @Sendable () -> Void,
    onDescriptorCreationBoundary: @Sendable () -> Void
  ) throws -> SSHCapabilityProcessResult {
    let spawned = try spawn(
      executablePath: invocation.executablePath,
      arguments: invocation.arguments,
      environment: invocation.environment,
      onDescriptorCreationBoundary: onDescriptorCreationBoundary
    )
    ownership.register(spawned.pid)

    let stdoutCollector = BoundedCollector(limit: invocation.stdoutLimit)
    let stderrCollector = BoundedCollector(limit: invocation.stderrLimit)
    let ioControl = IOControl()
    let ioGroup = DispatchGroup()
    drain(spawned.stdoutRead, into: stdoutCollector, control: ioControl, group: ioGroup)
    drain(spawned.stderrRead, into: stderrCollector, control: ioControl, group: ioGroup)
    streamInput(invocation.stdin, to: spawned.stdinWrite, control: ioControl, group: ioGroup)

    let deadline = ContinuousClock.now.advanced(by: invocation.deadline)
    var status: Int32 = 0
    var reaped = false
    var timedOut = false
    while !reaped {
      let waited = waitpid(spawned.pid, &status, WNOHANG)
      if waited == spawned.pid {
        reaped = true
        break
      }
      if waited == -1, errno != EINTR { break }
      if ownership.isCancelled || ContinuousClock.now >= deadline {
        timedOut = !ownership.isCancelled
        break
      }
      usleep(10_000)
    }
    let groupTerminated = terminateOwnedGroup(
      spawned.pid,
      grace: terminationGrace,
      status: &status,
      reaped: &reaped,
      ownership: ownership
    )
    if groupTerminated { onGroupRelinquished() }
    if ioGroup.wait(timeout: .now() + 0.25) == .timedOut {
      ioControl.stop()
      close(spawned.stdoutRead)
      close(spawned.stderrRead)
      _ = ioGroup.wait(timeout: .now() + 0.75)
    } else {
      close(spawned.stdoutRead)
      close(spawned.stderrRead)
    }
    let stdout = stdoutCollector.result
    let stderr = stderrCollector.result
    return SSHCapabilityProcessResult(
      identity: invocation.identity,
      stdout: stdout.data,
      stderr: stderr.data,
      exitCode: exitCode(status, reaped: reaped),
      timedOut: timedOut,
      cancelled: ownership.isCancelled,
      stdoutTruncated: stdout.truncated,
      stderrTruncated: stderr.truncated,
      processID: spawned.pid,
      processGroupID: spawned.pid,
      wasReaped: reaped,
      processGroupTerminated: groupTerminated
    )
  }

  fileprivate static func spawn(
    executablePath: String,
    arguments: [String],
    environment: [String: String],
    onDescriptorCreationBoundary: @Sendable () -> Void
  ) throws -> SpawnedProcess {
    var stdinPipe = [Int32](repeating: -1, count: 2)
    var stdoutPipe = [Int32](repeating: -1, count: 2)
    var stderrPipe = [Int32](repeating: -1, count: 2)
    guard makeAtomicCloseOnExecPipe(&stdinPipe, observer: onDescriptorCreationBoundary),
      makeAtomicCloseOnExecPipe(&stdoutPipe, observer: onDescriptorCreationBoundary),
      makeAtomicCloseOnExecPipe(&stderrPipe, observer: onDescriptorCreationBoundary)
    else {
      closePipe(stdinPipe + stdoutPipe + stderrPipe)
      throw SSHCapabilityStreamingProcessError.spawnFailed
    }
    var actions: posix_spawn_file_actions_t?
    var attributes: posix_spawnattr_t?
    guard posix_spawn_file_actions_init(&actions) == 0, posix_spawnattr_init(&attributes) == 0
    else {
      closePipe(stdinPipe + stdoutPipe + stderrPipe)
      throw SSHCapabilityStreamingProcessError.spawnFailed
    }
    defer {
      posix_spawn_file_actions_destroy(&actions)
      posix_spawnattr_destroy(&attributes)
    }
    guard
      posix_spawn_file_actions_adddup2(&actions, stdinPipe[0], STDIN_FILENO) == 0,
      posix_spawn_file_actions_adddup2(&actions, stdoutPipe[1], STDOUT_FILENO) == 0,
      posix_spawn_file_actions_adddup2(&actions, stderrPipe[1], STDERR_FILENO) == 0,
      posix_spawnattr_setflags(
        &attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT)) == 0,
      posix_spawnattr_setpgroup(&attributes, 0) == 0
    else {
      closePipe(stdinPipe + stdoutPipe + stderrPipe)
      throw SSHCapabilityStreamingProcessError.spawnFailed
    }
    for descriptor in stdinPipe + stdoutPipe + stderrPipe {
      guard posix_spawn_file_actions_addclose(&actions, descriptor) == 0 else {
        closePipe(stdinPipe + stdoutPipe + stderrPipe)
        throw SSHCapabilityStreamingProcessError.spawnFailed
      }
    }
    var pid: pid_t = 0
    let argv = CStringArray([executablePath] + arguments)
    let env = CStringArray(environment.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" })
    let spawnResult = posix_spawn(
      &pid, executablePath, &actions, &attributes, argv.pointer, env.pointer)
    close(stdinPipe[0])
    close(stdoutPipe[1])
    close(stderrPipe[1])
    guard spawnResult == 0 else {
      closePipe([stdinPipe[1], stdoutPipe[0], stderrPipe[0]])
      throw SSHCapabilityStreamingProcessError.spawnFailed
    }
    setNonBlocking(stdinPipe[1])
    setNonBlocking(stdoutPipe[0])
    setNonBlocking(stderrPipe[0])
    _ = fcntl(stdinPipe[1], F_SETNOSIGPIPE, 1)
    return SpawnedProcess(
      pid: pid,
      stdinWrite: stdinPipe[1],
      stdoutRead: stdoutPipe[0],
      stderrRead: stderrPipe[0]
    )
  }

  static func terminateOwnedGroup(
    _ pid: pid_t,
    grace: Duration,
    status: inout Int32,
    reaped: inout Bool,
    ownership: ProcessOwnership
  ) -> Bool {
    if groupExists(pid) { ownership.signal(SIGTERM) }
    let graceDeadline = ContinuousClock.now.advanced(by: grace)
    while ContinuousClock.now < graceDeadline {
      reapLeader(pid, status: &status, reaped: &reaped)
      if !groupExists(pid) { break }
      usleep(10_000)
    }
    if groupExists(pid) { ownership.signal(SIGKILL) }
    if !reaped {
      while true {
        let waited = waitpid(pid, &status, 0)
        if waited == pid {
          reaped = true
          break
        }
        if waited == -1, errno != EINTR { break }
      }
    }
    let absenceDeadline = ContinuousClock.now.advanced(by: .seconds(1))
    while groupExists(pid), ContinuousClock.now < absenceDeadline { usleep(10_000) }
    return ownership.relinquishIfGroupAbsent(pid) { !groupExists(pid) }
  }

  static func exitCode(_ status: Int32, reaped: Bool) -> Int32 {
    guard reaped else { return -1 }
    let termination = status & 0x7f
    if termination == 0 { return (status >> 8) & 0xff }
    if termination != 0x7f { return 128 + termination }
    return -1
  }

  static func drain(
    _ descriptor: Int32,
    into collector: BoundedCollector,
    control: IOControl,
    group: DispatchGroup
  ) {
    group.enter()
    DispatchQueue.global(qos: .utility).async {
      defer { group.leave() }
      var buffer = [UInt8](repeating: 0, count: 16 * 1024)
      while !control.isStopped {
        let count = Darwin.read(descriptor, &buffer, buffer.count)
        if count > 0 {
          collector.append(buffer, count: count)
        } else if count == 0 {
          return
        } else if errno == EINTR {
          continue
        } else if errno == EAGAIN || errno == EWOULDBLOCK {
          usleep(5_000)
        } else {
          return
        }
      }
    }
  }

  private static func streamInput(
    _ data: Data?,
    to descriptor: Int32,
    control: IOControl,
    group: DispatchGroup
  ) {
    guard let data else {
      close(descriptor)
      return
    }
    group.enter()
    DispatchQueue.global(qos: .utility).async {
      defer {
        close(descriptor)
        group.leave()
      }
      data.withUnsafeBytes { buffer in
        guard var pointer = buffer.baseAddress else { return }
        var remaining = buffer.count
        while remaining > 0, !control.isStopped {
          let count = Darwin.write(descriptor, pointer, remaining)
          if count > 0 {
            pointer = pointer.advanced(by: count)
            remaining -= count
          } else if count < 0, errno == EINTR {
            continue
          } else if count < 0, errno == EAGAIN || errno == EWOULDBLOCK {
            usleep(5_000)
          } else {
            return
          }
        }
      }
    }
  }

  private static func reapLeader(
    _ pid: pid_t,
    status: inout Int32,
    reaped: inout Bool
  ) {
    guard !reaped else { return }
    let waited = waitpid(pid, &status, WNOHANG)
    if waited == pid || waited == -1 && errno == ECHILD { reaped = true }
  }

  private static func groupExists(_ pid: pid_t) -> Bool {
    kill(-pid, 0) == 0 || errno == EPERM
  }

  private static func makeAtomicCloseOnExecPipe(
    _ descriptors: inout [Int32], observer: @Sendable () -> Void
  ) -> Bool {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      ".ibudo-ssh-pipe-\(UUID().uuidString)")
    guard mkfifo(url.path, 0o600) == 0 else { return false }
    defer { unlink(url.path) }
    observer()
    let readDescriptor = open(url.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
    guard readDescriptor >= 0 else { return false }
    let writeDescriptor = open(url.path, O_WRONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
    guard writeDescriptor >= 0 else {
      close(readDescriptor)
      return false
    }
    guard validateFIFO(readDescriptor, writeDescriptor), setBlocking(readDescriptor),
      setBlocking(writeDescriptor)
    else {
      close(readDescriptor)
      close(writeDescriptor)
      return false
    }
    descriptors = [readDescriptor, writeDescriptor]
    return true
  }

  private static func validateFIFO(_ readDescriptor: Int32, _ writeDescriptor: Int32) -> Bool {
    var readInfo = stat()
    var writeInfo = stat()
    return fstat(readDescriptor, &readInfo) == 0 && fstat(writeDescriptor, &writeInfo) == 0
      && readInfo.st_uid == getuid() && readInfo.st_mode & S_IFMT == S_IFIFO
      && readInfo.st_dev == writeInfo.st_dev && readInfo.st_ino == writeInfo.st_ino
  }

  private static func setBlocking(_ descriptor: Int32) -> Bool {
    let flags = fcntl(descriptor, F_GETFL)
    return flags >= 0 && fcntl(descriptor, F_SETFL, flags & ~O_NONBLOCK) == 0
  }

  private static func closePipe(_ descriptors: [Int32]) {
    for descriptor in descriptors where descriptor >= 0 { close(descriptor) }
  }

  private static func setNonBlocking(_ descriptor: Int32) {
    let flags = fcntl(descriptor, F_GETFL)
    if flags >= 0 { _ = fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) }
  }

  private static func failure(
    _ invocation: SSHCapabilityProcessInvocation,
    cancelled: Bool
  ) -> SSHCapabilityProcessResult {
    SSHCapabilityProcessResult(
      identity: invocation.identity,
      stdout: Data(),
      stderr: Data(),
      exitCode: 127,
      timedOut: false,
      cancelled: cancelled,
      stdoutTruncated: false,
      stderrTruncated: false,
      processID: nil,
      processGroupID: nil,
      wasReaped: false,
      processGroupTerminated: true
    )
  }
}

public enum SSHCapabilityProcessDeadline {
  static func streamingHandshake(for role: SSHCapabilityProcessRole) -> Duration {
    precondition(role == .primary || role == .filesystem)
    return .seconds(10)
  }

  public static func value(for role: SSHCapabilityProcessRole) -> Duration {
    switch role {
    case .evaluation: .seconds(5)
    case .probe: .seconds(15)
    case .upload: .seconds(120)
    case .bootstrap: .seconds(20)
    case .primary, .filesystem: .seconds(10)
    case .cleanup: .seconds(10)
    }
  }
}

struct SpawnedProcess {
  let pid: pid_t
  let stdinWrite: Int32
  let stdoutRead: Int32
  let stderrRead: Int32
}

final class ProcessOwnership: @unchecked Sendable {
  private let lock = NSLock()
  private let signalObserver: @Sendable (pid_t, Int32) -> Void
  private var pid: pid_t?
  private var cancelled = false

  init(signalObserver: @escaping @Sendable (pid_t, Int32) -> Void) {
    self.signalObserver = signalObserver
  }

  var isCancelled: Bool {
    lock.lock()
    defer { lock.unlock() }
    return cancelled
  }

  func register(_ pid: pid_t) {
    lock.lock()
    self.pid = pid
    let shouldTerminate = cancelled
    lock.unlock()
    if shouldTerminate { signal(SIGTERM) }
  }

  func relinquishIfGroupAbsent(_ pid: pid_t, check: () -> Bool) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard self.pid == pid else { return true }
    guard check() else { return false }
    self.pid = nil
    return true
  }

  func cancel() {
    lock.lock()
    cancelled = true
    if let pid {
      signalObserver(pid, SIGTERM)
      _ = kill(-pid, SIGTERM)
    }
    lock.unlock()
  }

  func signal(_ signal: Int32) {
    lock.lock()
    if let pid {
      signalObserver(pid, signal)
      _ = kill(-pid, signal)
    }
    lock.unlock()
  }
}

final class IOControl: @unchecked Sendable {
  private let lock = NSLock()
  private var stopped = false

  var isStopped: Bool {
    lock.lock()
    defer { lock.unlock() }
    return stopped
  }

  func stop() {
    lock.lock()
    stopped = true
    lock.unlock()
  }
}

final class BoundedCollector: @unchecked Sendable {
  private let limit: Int
  private let lock = NSLock()
  private var data = Data()
  private var truncated = false

  init(limit: Int) { self.limit = max(0, limit) }

  func append(_ bytes: [UInt8], count: Int) {
    lock.lock()
    let chunk = Data(bytes.prefix(count))
    if chunk.count >= limit {
      data = Data(chunk.suffix(limit))
      truncated = truncated || chunk.count > limit
    } else {
      data.append(chunk)
      if data.count > limit {
        data.removeFirst(data.count - limit)
        truncated = true
      }
    }
    lock.unlock()
  }

  var result: (data: Data, truncated: Bool) {
    lock.lock()
    defer { lock.unlock() }
    return (data, truncated)
  }
}

private final class CStringArray {
  let pointer: UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>
  private let count: Int

  init(_ strings: [String]) {
    count = strings.count
    pointer = .allocate(capacity: strings.count + 1)
    for (index, string) in strings.enumerated() { pointer[index] = strdup(string) }
    pointer[strings.count] = nil
  }

  deinit {
    for index in 0..<count { free(pointer[index]) }
    pointer.deallocate()
  }
}
