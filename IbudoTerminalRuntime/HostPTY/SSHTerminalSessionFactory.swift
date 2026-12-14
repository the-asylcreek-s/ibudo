import Darwin
import Foundation
import GhosttyTerminal
import IbudoCore

@MainActor
protocol SSHTerminalSessionFactory: AnyObject {
  func startSession(
    for request: SSHTerminalLaunchRequest,
    terminalSession: InMemoryTerminalSession,
    outputBridge: SSHTerminalOutputReceiving,
    onExec: @escaping @MainActor () -> Void,
    onExit: @escaping @MainActor (TerminalProcessExitReport) -> Void
  ) throws -> HostManagedSSHTerminalSession
}

struct SSHSessionLaunchError: Error, Equatable {
  let code: SSHProcessLaunchFailureCode
}

enum SSHExecErrorPipeWriter {
  typealias WriteOperation = (Int32, UnsafeRawPointer?, Int) -> Int

  static func write(
    _ execError: Int32,
    to fileDescriptor: Int32,
    using writeOperation: WriteOperation = Darwin.write
  ) -> Bool {
    var execError = execError
    return withUnsafePointer(to: &execError) { pointer in
      let bytes = UnsafeRawPointer(pointer)
      let byteCount = MemoryLayout<Int32>.size
      var writtenByteCount = 0

      while writtenByteCount < byteCount {
        let result = writeOperation(
          fileDescriptor,
          bytes.advanced(by: writtenByteCount),
          byteCount - writtenByteCount
        )
        if result > 0 {
          writtenByteCount += result
          continue
        }
        if result == -1 && errno == EINTR {
          continue
        }
        return false
      }
      return true
    }
  }
}

final class SSHChildProcessReaper: @unchecked Sendable {
  private let queue: DispatchQueue
  private let waitForChild: @Sendable (pid_t) -> TerminalProcessExitStatus

  init(
    queue: DispatchQueue = DispatchQueue.global(qos: .utility),
    waitForChild: @escaping @Sendable (pid_t) -> TerminalProcessExitStatus =
      SSHChildProcessReaper.waitUsingWaitPID
  ) {
    self.queue = queue
    self.waitForChild = waitForChild
  }

  func reap(
    _ pid: pid_t,
    completion: @escaping @Sendable (TerminalProcessExitStatus) -> Void = { _ in }
  ) {
    queue.async {
      completion(self.waitForChild(pid))
    }
  }

  static func waitUsingWaitPID(_ pid: pid_t) -> TerminalProcessExitStatus {
    var status: Int32 = 0
    var waitResult: pid_t
    repeat {
      waitResult = waitpid(pid, &status, 0)
    } while waitResult == -1 && errno == EINTR

    guard waitResult == pid else {
      return .unknown
    }

    let waitStatus = status & 0x7f
    if waitStatus == 0 {
      return .exited(code: (status >> 8) & 0xff)
    }
    if waitStatus != 0x7f {
      return .signaled(signal: waitStatus)
    }
    return .unknown
  }
}

protocol SSHTerminalOutputReceiving: AnyObject, Sendable {
  func receive(_ data: Data)
  func flushIfSurfaceAvailable()
}

protocol HostManagedSSHTerminalSession: AnyObject {
  var generation: SSHProcessGeneration { get }
  var isClosed: Bool { get }
  func write(_ data: Data)
  func writeSecret(
    _ data: Data,
    expectedGeneration: SSHProcessGeneration
  ) -> SSHSecretDeliveryResult
  func resize(_ viewport: InMemoryTerminalViewport)
  func close()
}

final class BoundedSSHTerminalOutputBridge: SSHTerminalOutputReceiving, @unchecked Sendable {
  private let maximumBufferedBytes: Int
  private let deliverOutput: @Sendable (Data) -> Bool
  private let lock = NSLock()
  private var bufferedOutput = Data()

  init(
    maximumBufferedBytes: Int = 1_048_576,
    deliver: @escaping @Sendable (Data) -> Bool
  ) {
    self.maximumBufferedBytes = max(0, maximumBufferedBytes)
    deliverOutput = deliver
  }

  convenience init(terminalSession: InMemoryTerminalSession) {
    self.init(
      deliver: {
        guard terminalSession.hasAttachedSurface else {
          return false
        }
        terminalSession.receive($0)
        return true
      }
    )
  }

  func receive(_ data: Data) {
    guard !data.isEmpty else {
      return
    }

    lock.lock()
    bufferedOutput.append(data)
    trimBufferToLimit()
    deliverBufferedOutputIfPossible()
    lock.unlock()
  }

  func flushIfSurfaceAvailable() {
    lock.lock()
    deliverBufferedOutputIfPossible()
    lock.unlock()
  }

  private func deliverBufferedOutputIfPossible() {
    guard !bufferedOutput.isEmpty, deliverOutput(bufferedOutput) else {
      return
    }
    bufferedOutput.removeAll(keepingCapacity: true)
  }

  private func trimBufferToLimit() {
    guard bufferedOutput.count > maximumBufferedBytes else {
      return
    }
    bufferedOutput.removeFirst(bufferedOutput.count - maximumBufferedBytes)
  }
}

@MainActor
final class FoundationSSHTerminalSessionFactory: SSHTerminalSessionFactory {
  private let childProcessReaper: SSHChildProcessReaper

  init(childProcessReaper: SSHChildProcessReaper = SSHChildProcessReaper()) {
    self.childProcessReaper = childProcessReaper
  }

  func startSession(
    for request: SSHTerminalLaunchRequest,
    terminalSession: InMemoryTerminalSession,
    outputBridge: SSHTerminalOutputReceiving,
    onExec: @escaping @MainActor () -> Void,
    onExit: @escaping @MainActor (TerminalProcessExitReport) -> Void
  ) throws -> HostManagedSSHTerminalSession {
    let session = try FoundationHostManagedSSHTerminalSession(
      request: request,
      terminalSession: terminalSession,
      outputBridge: outputBridge,
      childProcessReaper: childProcessReaper,
      onExit: onExit
    )
    onExec()
    return session
  }
}

final class FoundationHostManagedSSHTerminalSession: HostManagedSSHTerminalSession,
  @unchecked Sendable
{
  private let masterHandle: FileHandle
  private let childPID: pid_t
  private let startedAt = DispatchTime.now()
  private let terminalSession: InMemoryTerminalSession
  private let outputBridge: SSHTerminalOutputReceiving
  private let onExit: @MainActor (TerminalProcessExitReport) -> Void
  private let secretWriteOperation: SSHSecretPTYWriter.WriteOperation
  private let ordinaryWriteOperation: SSHSecretPTYWriter.WriteOperation
  private let maximumPendingInputBytes: Int
  private let inputQueue = DispatchQueue(label: "com.ibudo.ssh-input", qos: .userInitiated)
  private var pendingInput = Data()
  private var inputDrainScheduled = false
  private let ordinaryWriteWillAttemptLockForTesting: (() -> Void)?
  private let closeWillAttemptLockForTesting: (() -> Void)?
  private let lock = NSLock()
  private var didClose = false
  private var didReportExit = false
  /// Guarded by `lock`; reused so each PTY read does not allocate 64 KiB.
  private var readBuffer = [UInt8](repeating: 0, count: 65_536)
  let generation: SSHProcessGeneration

  init(
    request: SSHTerminalLaunchRequest,
    terminalSession: InMemoryTerminalSession,
    outputBridge: SSHTerminalOutputReceiving,
    childProcessReaper: SSHChildProcessReaper,
    onExit: @escaping @MainActor (TerminalProcessExitReport) -> Void,
    secretWriteOperation: @escaping SSHSecretPTYWriter.WriteOperation = Darwin.write,
    ordinaryWriteOperation: @escaping SSHSecretPTYWriter.WriteOperation = Darwin.write,
    maximumPendingInputBytes: Int = 4 * 1_024 * 1_024,
    ordinaryWriteWillAttemptLockForTesting: (() -> Void)? = nil,
    closeWillAttemptLockForTesting: (() -> Void)? = nil
  ) throws {
    guard !request.argv.executable.isEmpty else {
      throw SSHSessionLaunchError(code: .invalidInvocation)
    }
    var masterFD: Int32 = -1
    let argv = [request.argv.executable] + request.argv.arguments
    let environment = Self.launchEnvironment(overrides: request.childEnvironment)
    let childPID = try Self.spawn(
      executable: request.argv.executable,
      argv: argv,
      environment: environment,
      masterFD: &masterFD,
      childProcessReaper: childProcessReaper
    )
    guard masterFD >= 0 else {
      throw SSHSessionLaunchError(code: .spawnFailed)
    }

    let flags = fcntl(masterFD, F_GETFL)
    guard flags >= 0, fcntl(masterFD, F_SETFL, flags | O_NONBLOCK) == 0 else {
      Darwin.close(masterFD)
      _ = kill(childPID, SIGTERM)
      childProcessReaper.reap(childPID)
      throw SSHSessionLaunchError(code: .factorySetupFailed)
    }

    let masterHandle = FileHandle(fileDescriptor: masterFD, closeOnDealloc: true)
    self.masterHandle = masterHandle
    self.childPID = childPID
    self.terminalSession = terminalSession
    self.outputBridge = outputBridge
    self.onExit = onExit
    self.secretWriteOperation = secretWriteOperation
    self.ordinaryWriteOperation = ordinaryWriteOperation
    self.maximumPendingInputBytes = max(0, maximumPendingInputBytes)
    self.ordinaryWriteWillAttemptLockForTesting = ordinaryWriteWillAttemptLockForTesting
    self.closeWillAttemptLockForTesting = closeWillAttemptLockForTesting
    generation = request.generation

    masterHandle.readabilityHandler = { [weak self] _ in
      self?.readOutput()
    }

    childProcessReaper.reap(childPID) { [self] status in
      reportExit(status)
    }
  }

  func write(_ data: Data) {
    guard !data.isEmpty else { return }
    ordinaryWriteWillAttemptLockForTesting?()
    lock.lock()
    guard !didClose else {
      lock.unlock()
      return
    }
    guard data.count <= maximumPendingInputBytes - pendingInput.count else {
      didClose = true
      pendingInput.removeAll()
      lock.unlock()
      finishClose()
      return
    }
    pendingInput.append(data)
    if !inputDrainScheduled {
      inputDrainScheduled = true
      scheduleInputDrain()
    }
    lock.unlock()
  }

  private func scheduleInputDrain(after delay: DispatchTimeInterval = .nanoseconds(0)) {
    inputQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
      self?.drainInput()
    }
  }

  private func drainInput() {
    lock.lock()
    guard !didClose, !pendingInput.isEmpty else {
      inputDrainScheduled = false
      lock.unlock()
      return
    }
    let result = pendingInput.withUnsafeBytes { bytes in
      ordinaryWriteOperation(
        masterHandle.fileDescriptor, bytes.baseAddress, min(bytes.count, 16_384))
    }
    let writeError = errno
    if result > 0 {
      pendingInput.removeFirst(result)
    } else if result != -1
      || (writeError != EINTR && writeError != EAGAIN && writeError != EWOULDBLOCK)
    {
      didClose = true
      pendingInput.removeAll()
      inputDrainScheduled = false
      lock.unlock()
      finishClose()
      return
    }
    if pendingInput.isEmpty {
      inputDrainScheduled = false
    } else {
      let wouldBlock = result == -1 && (writeError == EAGAIN || writeError == EWOULDBLOCK)
      scheduleInputDrain(after: wouldBlock ? .milliseconds(10) : .nanoseconds(0))
    }
    lock.unlock()
  }

  private func readOutput() {
    lock.lock()
    guard !didClose else {
      lock.unlock()
      return
    }
    let count = readBuffer.withUnsafeMutableBytes { bytes in
      Darwin.read(masterHandle.fileDescriptor, bytes.baseAddress, bytes.count)
    }
    let data = count > 0 ? Data(readBuffer[0..<count]) : Data()
    lock.unlock()
    guard count > 0 else { return }
    outputBridge.receive(data)
  }

  var isClosed: Bool {
    lock.lock()
    defer { lock.unlock() }
    return didClose
  }

  func writeSecret(
    _ data: Data,
    expectedGeneration: SSHProcessGeneration
  ) -> SSHSecretDeliveryResult {
    lock.lock()
    defer { lock.unlock() }
    guard !didClose, generation == expectedGeneration else {
      return .unavailable
    }
    guard pendingInput.isEmpty else {
      return .failedBeforeDelivery
    }
    return SSHSecretPTYWriter.write(
      data,
      to: masterHandle.fileDescriptor,
      using: secretWriteOperation
    )
  }

  func resize(_ viewport: InMemoryTerminalViewport) {
    lock.lock()
    defer { lock.unlock() }
    guard !didClose else { return }

    var size = winsize(
      ws_row: UInt16(clamping: viewport.rows),
      ws_col: UInt16(clamping: viewport.columns),
      ws_xpixel: UInt16(clamping: viewport.widthPixels),
      ws_ypixel: UInt16(clamping: viewport.heightPixels)
    )
    _ = ioctl(masterHandle.fileDescriptor, TIOCSWINSZ, &size)
  }

  func close() {
    let shouldClose: Bool
    closeWillAttemptLockForTesting?()
    lock.lock()
    shouldClose = !didClose
    didClose = true
    pendingInput.removeAll()
    lock.unlock()
    guard shouldClose else { return }

    finishClose()
  }

  private func finishClose() {
    masterHandle.readabilityHandler = nil
    _ = kill(childPID, SIGTERM)
    try? masterHandle.close()
  }

  private static func spawn(
    executable: String,
    argv: [String],
    environment: [String: String],
    masterFD: inout Int32,
    childProcessReaper: SSHChildProcessReaper
  ) throws -> pid_t {
    var execErrorPipe: [Int32] = [-1, -1]
    guard pipe(&execErrorPipe) == 0 else {
      throw SSHSessionLaunchError(code: .factorySetupFailed)
    }

    guard fcntl(execErrorPipe[1], F_SETFD, FD_CLOEXEC) == 0 else {
      Darwin.close(execErrorPipe[0])
      Darwin.close(execErrorPipe[1])
      throw SSHSessionLaunchError(code: .factorySetupFailed)
    }

    let environmentPairs =
      environment
      .sorted { lhs, rhs in lhs.key < rhs.key }
      .map { "\($0.key)=\($0.value)" }
    let pid = argv.withCStringArray { argvPointers in
      environmentPairs.withCStringArray { environmentPointers in
        executable.withCString { executablePointer in
          NativeDescriptorInheritance.withCreationOrFork {
            forkpty(&masterFD, nil, nil, nil).withChildExec {
              Darwin.close(execErrorPipe[0])
              execve(executablePointer, argvPointers, environmentPointers)
              let execError = errno
              _ = SSHExecErrorPipeWriter.write(execError, to: execErrorPipe[1])
              _exit(127)
            }
          }
        }
      }
    }
    Darwin.close(execErrorPipe[1])
    guard pid >= 0 else {
      Darwin.close(execErrorPipe[0])
      throw SSHSessionLaunchError(code: .spawnFailed)
    }

    do {
      try throwIfChildReportedExecFailure(
        pid: pid,
        masterFD: &masterFD,
        execErrorReadFD: execErrorPipe[0],
        childProcessReaper: childProcessReaper
      )
    } catch {
      throw error
    }

    return pid
  }

  private static func throwIfChildReportedExecFailure(
    pid: pid_t,
    masterFD: inout Int32,
    execErrorReadFD: Int32,
    childProcessReaper: SSHChildProcessReaper
  ) throws {
    var execError: Int32 = 0
    let bytesRead = withUnsafeMutableBytes(of: &execError) { buffer in
      var total = 0
      while total < buffer.count {
        let result = Darwin.read(
          execErrorReadFD,
          buffer.baseAddress?.advanced(by: total),
          buffer.count - total
        )
        if result > 0 {
          total += result
          continue
        }
        if result == -1 && errno == EINTR {
          continue
        }
        return result == 0 ? total : -1
      }
      return total
    }
    Darwin.close(execErrorReadFD)

    guard bytesRead >= 0 else {
      if masterFD >= 0 {
        Darwin.close(masterFD)
        masterFD = -1
      }
      childProcessReaper.reap(pid)
      throw SSHSessionLaunchError(code: .factorySetupFailed)
    }

    guard bytesRead > 0 else {
      return
    }

    if masterFD >= 0 {
      Darwin.close(masterFD)
      masterFD = -1
    }
    childProcessReaper.reap(pid)
    throw SSHSessionLaunchError(
      code: execError == ENOENT ? .executableUnavailable : .execFailed
    )
  }

  static func launchEnvironment(
    processEnvironment: [String: String] = ProcessInfo.processInfo.environment,
    overrides: [String: String]
  ) -> [String: String] {
    var environment = processEnvironment.merging(overrides) { _, override in override }
    environment["LC_CTYPE"] =
      [environment["LC_CTYPE"], environment["LC_ALL"], environment["LANG"]]
      .compactMap { $0 }
      .first { !$0.isEmpty }
      ?? "C.UTF-8"
    let terminalType = environment["TERM"] ?? ""
    environment["TERM"] = terminalType.isEmpty ? "xterm-256color" : terminalType
    environment["COLORTERM"] = environment["COLORTERM"] ?? "truecolor"
    environment["TERM_PROGRAM"] = environment["TERM_PROGRAM"] ?? "ghostty"
    return environment
  }

  private func reportExit(_ status: TerminalProcessExitStatus) {
    let shouldReport: Bool
    lock.lock()
    shouldReport = !didReportExit
    didReportExit = true
    didClose = true
    pendingInput.removeAll()
    lock.unlock()
    guard shouldReport else { return }

    masterHandle.readabilityHandler = nil
    try? masterHandle.close()

    let runtimeNanos = DispatchTime.now().uptimeNanoseconds - startedAt.uptimeNanoseconds
    let report = TerminalProcessExitReport(
      status: status,
      runtimeDurationNanos: runtimeNanos,
      source: .runtimeStatusOnly
    )
    Task { @MainActor in
      let exitCode: UInt32
      switch status {
      case .exited(let code):
        exitCode = UInt32(bitPattern: code)
      case .signaled(let signal):
        exitCode = 128 + UInt32(bitPattern: signal)
      case .unknown:
        exitCode = UInt32.max
      }
      terminalSession.finish(exitCode: exitCode, runtimeMilliseconds: runtimeNanos / 1_000_000)
      onExit(report)
    }
  }
}

extension Int32 {
  fileprivate func withChildExec(_ exec: () -> Never) -> pid_t {
    if self == 0 {
      exec()
    }
    return self
  }
}

extension Array where Element == String {
  fileprivate func withCStringArray<R>(_ body: ([UnsafeMutablePointer<CChar>?]) -> R) -> R {
    var cStrings = map { strdup($0) }
    cStrings.append(nil)
    defer {
      for pointer in cStrings {
        free(pointer)
      }
    }
    return body(cStrings)
  }
}
