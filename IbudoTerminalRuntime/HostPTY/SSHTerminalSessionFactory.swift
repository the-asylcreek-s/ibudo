import Darwin
import Foundation
import GhosttyTerminal

@MainActor
protocol SSHTerminalSessionFactory: AnyObject {
  func startSession(
    for request: SSHTerminalLaunchRequest,
    terminalSession: InMemoryTerminalSession,
    outputBridge: SSHTerminalOutputReceiving,
    onExit: @escaping @MainActor (TerminalProcessExitReport) -> Void
  ) throws -> HostManagedSSHTerminalSession
}

protocol SSHTerminalOutputReceiving: AnyObject, Sendable {
  func receive(_ data: Data)
  func flushIfSurfaceAvailable()
}

protocol HostManagedSSHTerminalSession: AnyObject {
  func write(_ data: Data)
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
        guard terminalSession.readViewportText() != nil else {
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
  func startSession(
    for request: SSHTerminalLaunchRequest,
    terminalSession: InMemoryTerminalSession,
    outputBridge: SSHTerminalOutputReceiving,
    onExit: @escaping @MainActor (TerminalProcessExitReport) -> Void
  ) throws -> HostManagedSSHTerminalSession {
    try FoundationHostManagedSSHTerminalSession(
      request: request,
      terminalSession: terminalSession,
      outputBridge: outputBridge,
      onExit: onExit
    )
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
  private let lock = NSLock()
  private var didClose = false
  private var didReportExit = false

  init(
    request: SSHTerminalLaunchRequest,
    terminalSession: InMemoryTerminalSession,
    outputBridge: SSHTerminalOutputReceiving,
    onExit: @escaping @MainActor (TerminalProcessExitReport) -> Void
  ) throws {
    var masterFD: Int32 = -1
    let argv = [request.argv.executable] + request.argv.arguments
    let environment = Self.launchEnvironment(overrides: request.environment)
    let childPID = try Self.spawn(
      executable: request.argv.executable,
      argv: argv,
      environment: environment,
      masterFD: &masterFD
    )
    guard masterFD >= 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    let masterHandle = FileHandle(fileDescriptor: masterFD, closeOnDealloc: true)
    self.masterHandle = masterHandle
    self.childPID = childPID
    self.terminalSession = terminalSession
    self.outputBridge = outputBridge
    self.onExit = onExit

    masterHandle.readabilityHandler = { [weak self] handle in
      let data = handle.availableData
      guard !data.isEmpty else { return }
      self?.outputBridge.receive(data)
    }

    DispatchQueue.global(qos: .utility).async {
      self.waitForChild()
    }
  }

  func write(_ data: Data) {
    lock.lock()
    let closed = didClose
    lock.unlock()
    guard !closed else { return }
    do {
      try masterHandle.write(contentsOf: data)
    } catch {
      close()
    }
  }

  func resize(_ viewport: InMemoryTerminalViewport) {
    lock.lock()
    let closed = didClose
    lock.unlock()
    guard !closed else { return }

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
    lock.lock()
    shouldClose = !didClose
    didClose = true
    lock.unlock()
    guard shouldClose else { return }

    masterHandle.readabilityHandler = nil
    _ = kill(childPID, SIGTERM)
    try? masterHandle.close()
  }

  private static func spawn(
    executable: String,
    argv: [String],
    environment: [String: String],
    masterFD: inout Int32
  ) throws -> pid_t {
    var execErrorPipe: [Int32] = [-1, -1]
    guard pipe(&execErrorPipe) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }

    guard fcntl(execErrorPipe[1], F_SETFD, FD_CLOEXEC) == 0 else {
      let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      Darwin.close(execErrorPipe[0])
      Darwin.close(execErrorPipe[1])
      throw error
    }

    let environmentPairs = environment
      .sorted { lhs, rhs in lhs.key < rhs.key }
      .map { "\($0.key)=\($0.value)" }
    let pid = argv.withCStringArray { argvPointers in
      environmentPairs.withCStringArray { environmentPointers in
        executable.withCString { executablePointer in
          forkpty(&masterFD, nil, nil, nil).withChildExec {
            Darwin.close(execErrorPipe[0])
            execve(executablePointer, argvPointers, environmentPointers)
            var execError = errno
            withUnsafeBytes(of: &execError) { buffer in
              _ = Darwin.write(execErrorPipe[1], buffer.baseAddress, buffer.count)
            }
            _exit(127)
          }
        }
      }
    }
    Darwin.close(execErrorPipe[1])
    guard pid >= 0 else {
      let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      Darwin.close(execErrorPipe[0])
      throw error
    }

    do {
      try throwIfChildReportedExecFailure(
        pid: pid,
        masterFD: &masterFD,
        execErrorReadFD: execErrorPipe[0]
      )
    } catch {
      throw error
    }

    return pid
  }

  private static func throwIfChildReportedExecFailure(
    pid: pid_t,
    masterFD: inout Int32,
    execErrorReadFD: Int32
  ) throws {
    var execError: Int32 = 0
    var readErrno: Int32 = 0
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
        if result == -1 {
          readErrno = errno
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
      throw POSIXError(POSIXErrorCode(rawValue: readErrno) ?? .EIO)
    }

    guard bytesRead > 0 else {
      return
    }

    if masterFD >= 0 {
      Darwin.close(masterFD)
      masterFD = -1
    }
    var status: Int32 = 0
    while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
    throw POSIXError(POSIXErrorCode(rawValue: execError) ?? .EIO)
  }

  static func launchEnvironment(
    processEnvironment: [String: String] = ProcessInfo.processInfo.environment,
    overrides: [String: String]
  ) -> [String: String] {
    var environment = processEnvironment.merging(overrides) { _, override in override }
    environment["TERM"] = environment["TERM"] ?? "xterm-256color"
    environment["COLORTERM"] = environment["COLORTERM"] ?? "truecolor"
    environment["TERM_PROGRAM"] = environment["TERM_PROGRAM"] ?? "ghostty"
    return environment
  }

  private func waitForChild() {
    var status: Int32 = 0
    var waitResult: pid_t
    repeat {
      waitResult = waitpid(childPID, &status, 0)
    } while waitResult == -1 && errno == EINTR

    guard waitResult == childPID else {
      reportExit(.unknown)
      return
    }

    reportExit(Self.exitStatus(from: status))
  }

  private static func exitStatus(from status: Int32) -> TerminalProcessExitStatus {
    let waitStatus = status & 0x7f
    if waitStatus == 0 {
      return .exited(code: (status >> 8) & 0xff)
    }
    if waitStatus != 0x7f {
      return .signaled(signal: waitStatus)
    }
    return .unknown
  }

  private func reportExit(_ status: TerminalProcessExitStatus) {
    let shouldReport: Bool
    lock.lock()
    shouldReport = !didReportExit
    didReportExit = true
    didClose = true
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

private extension Int32 {
  func withChildExec(_ exec: () -> Never) -> pid_t {
    if self == 0 {
      exec()
    }
    return self
  }
}

private extension Array where Element == String {
  func withCStringArray<R>(_ body: ([UnsafeMutablePointer<CChar>?]) -> R) -> R {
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
