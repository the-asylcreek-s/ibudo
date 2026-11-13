import Darwin
import Foundation
import IbudoCore

public struct LocalPortProcessInvocation: Sendable, Equatable {
  public let executablePath: String
  public let arguments: [String]
  public let timeout: TimeInterval
  public let terminationGraceInterval: TimeInterval
  public let stdoutLimit: Int
  public let stderrLimit: Int

  public init(
    executablePath: String,
    arguments: [String],
    timeout: TimeInterval,
    terminationGraceInterval: TimeInterval = 0.5,
    stdoutLimit: Int,
    stderrLimit: Int
  ) {
    self.executablePath = executablePath
    self.arguments = arguments
    self.timeout = timeout
    self.terminationGraceInterval = terminationGraceInterval
    self.stdoutLimit = stdoutLimit
    self.stderrLimit = stderrLimit
  }
}

public struct LocalPortProcessResult: Sendable, Equatable, Codable {
  public let stdout: Data
  public let stderr: Data
  public let exitCode: Int32
  public let unavailable: Bool
  public let spawnFailed: Bool
  public let timedOut: Bool
  public let cancelled: Bool
  public let stdoutLimitExceeded: Bool
  public let stderrLimitExceeded: Bool

  public init(
    stdout: Data,
    stderr: Data,
    exitCode: Int32,
    unavailable: Bool = false,
    spawnFailed: Bool = false,
    timedOut: Bool = false,
    cancelled: Bool = false,
    stdoutLimitExceeded: Bool = false,
    stderrLimitExceeded: Bool = false
  ) {
    self.stdout = stdout
    self.stderr = stderr
    self.exitCode = exitCode
    self.unavailable = unavailable
    self.spawnFailed = spawnFailed
    self.timedOut = timedOut
    self.cancelled = cancelled
    self.stdoutLimitExceeded = stdoutLimitExceeded
    self.stderrLimitExceeded = stderrLimitExceeded
  }

  public static func success(stdout: Data, stderr: Data = Data()) -> LocalPortProcessResult {
    exit(code: 0, stdout: stdout, stderr: stderr)
  }

  public static func exit(
    code: Int32,
    stdout: Data,
    stderr: Data,
    stdoutLimitExceeded: Bool = false,
    stderrLimitExceeded: Bool = false
  ) -> LocalPortProcessResult {
    LocalPortProcessResult(
      stdout: stdout,
      stderr: stderr,
      exitCode: code,
      stdoutLimitExceeded: stdoutLimitExceeded,
      stderrLimitExceeded: stderrLimitExceeded
    )
  }

  public static func unavailable(message: String) -> LocalPortProcessResult {
    LocalPortProcessResult(
      stdout: Data(),
      stderr: Data(message.utf8),
      exitCode: 127,
      unavailable: true
    )
  }

  public static func spawnFailed(message: String) -> LocalPortProcessResult {
    LocalPortProcessResult(
      stdout: Data(),
      stderr: Data(message.utf8),
      exitCode: 127,
      spawnFailed: true
    )
  }

  public static func timeout(stderr: Data = Data()) -> LocalPortProcessResult {
    LocalPortProcessResult(stdout: Data(), stderr: stderr, exitCode: -1, timedOut: true)
  }

  public static func cancelled(stderr: Data = Data()) -> LocalPortProcessResult {
    LocalPortProcessResult(stdout: Data(), stderr: stderr, exitCode: -1, cancelled: true)
  }
}

public protocol LocalPortProcessRunning: Sendable {
  func run(_ invocation: LocalPortProcessInvocation) async -> LocalPortProcessResult
}

public final class LocalPortFoundationProcessRunner: LocalPortProcessRunning, @unchecked Sendable {
  public init() {}

  public func run(_ invocation: LocalPortProcessInvocation) async -> LocalPortProcessResult {
    let processBox = LocalPortProcessBox()
    return await withTaskCancellationHandler {
      await Task.detached(priority: .utility) {
        Self.runProcess(invocation, processBox: processBox)
      }.value
    } onCancel: {
      processBox.terminate()
    }
  }

  private static func runProcess(
    _ invocation: LocalPortProcessInvocation,
    processBox: LocalPortProcessBox
  ) -> LocalPortProcessResult {
    guard FileManager.default.isExecutableFile(atPath: invocation.executablePath) else {
      return .unavailable(
        message:
          "\(URL(fileURLWithPath: invocation.executablePath).lastPathComponent) executable is unavailable"
      )
    }

    let process = Process()
    process.executableURL = URL(fileURLWithPath: invocation.executablePath)
    process.arguments = invocation.arguments
    process.environment = ProcessInfo.processInfo.environment

    let stdoutPipe = Pipe()
    let stderrPipe = Pipe()
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe

    let stdoutCollector = LocalPortBoundedOutputCollector(limit: invocation.stdoutLimit)
    let stderrCollector = LocalPortBoundedOutputCollector(limit: invocation.stderrLimit)
    let outputDrains = LocalPortOutputDrains(
      stdout: stdoutPipe.fileHandleForReading,
      stderr: stderrPipe.fileHandleForReading,
      stdoutCollector: stdoutCollector,
      stderrCollector: stderrCollector
    )

    do {
      try process.run()
      processBox.set(process)
      outputDrains.start()
    } catch {
      return .spawnFailed(message: "process failed to start")
    }

    let deadline = Date().addingTimeInterval(invocation.timeout)
    while process.isRunning && Date() < deadline && processBox.cancelled == false {
      Thread.sleep(forTimeInterval: 0.01)
    }

    if process.isRunning {
      terminate(process, graceInterval: invocation.terminationGraceInterval)
      let output = outputDrains.finish()
      return LocalPortProcessResult(
        stdout: output.stdout.data,
        stderr: output.stderr.data,
        exitCode: process.terminationStatus,
        timedOut: processBox.cancelled == false,
        cancelled: processBox.cancelled,
        stdoutLimitExceeded: output.stdout.truncated,
        stderrLimitExceeded: output.stderr.truncated
      )
    }

    let output = outputDrains.finish()
    return LocalPortProcessResult(
      stdout: output.stdout.data,
      stderr: output.stderr.data,
      exitCode: process.terminationStatus,
      cancelled: processBox.cancelled,
      stdoutLimitExceeded: output.stdout.truncated,
      stderrLimitExceeded: output.stderr.truncated
    )
  }

  private static func terminate(_ process: Process, graceInterval: TimeInterval) {
    process.terminate()
    waitForExit(process, until: Date().addingTimeInterval(graceInterval))
    if process.isRunning {
      kill(process.processIdentifier, SIGKILL)
      waitForExit(process, until: Date().addingTimeInterval(1))
    }
  }

  private static func waitForExit(_ process: Process, until deadline: Date) {
    while process.isRunning && Date() < deadline {
      Thread.sleep(forTimeInterval: 0.01)
    }
  }
}

private final class LocalPortProcessBox: @unchecked Sendable {
  private let lock = NSLock()
  private var process: Process?
  private var wasCancelled = false

  var cancelled: Bool {
    lock.lock()
    defer { lock.unlock() }
    return wasCancelled
  }

  func set(_ process: Process) {
    lock.lock()
    let shouldTerminate = wasCancelled
    self.process = process
    lock.unlock()
    if shouldTerminate {
      process.terminate()
    }
  }

  func terminate() {
    lock.lock()
    wasCancelled = true
    let process = process
    lock.unlock()
    process?.terminate()
  }
}

private final class LocalPortBoundedOutputCollector: @unchecked Sendable {
  private let limit: Int
  private let lock = NSLock()
  private var data = Data()
  private var isTruncated = false

  init(limit: Int) {
    self.limit = max(0, limit)
  }

  func append(_ chunk: Data) {
    guard !chunk.isEmpty else {
      return
    }

    lock.lock()
    defer { lock.unlock() }

    let remaining = limit - data.count
    if remaining > 0 {
      data.append(chunk.prefix(remaining))
    }
    if chunk.count > max(remaining, 0) {
      isTruncated = true
    }
  }

  func snapshot() -> (data: Data, truncated: Bool) {
    lock.lock()
    defer { lock.unlock() }
    return (data, isTruncated)
  }
}

private final class LocalPortOutputDrains: @unchecked Sendable {
  private let stdout: FileHandle
  private let stderr: FileHandle
  private let stdoutCollector: LocalPortBoundedOutputCollector
  private let stderrCollector: LocalPortBoundedOutputCollector
  private let group = DispatchGroup()
  private let queue = DispatchQueue(label: "ibudo.local-port.output-drain", attributes: .concurrent)

  init(
    stdout: FileHandle,
    stderr: FileHandle,
    stdoutCollector: LocalPortBoundedOutputCollector,
    stderrCollector: LocalPortBoundedOutputCollector
  ) {
    self.stdout = stdout
    self.stderr = stderr
    self.stdoutCollector = stdoutCollector
    self.stderrCollector = stderrCollector
  }

  func start() {
    drain(stdout, into: stdoutCollector)
    drain(stderr, into: stderrCollector)
  }

  func finish() -> (stdout: (data: Data, truncated: Bool), stderr: (data: Data, truncated: Bool)) {
    _ = group.wait(timeout: .now() + 1)
    return (stdoutCollector.snapshot(), stderrCollector.snapshot())
  }

  private func drain(_ handle: FileHandle, into collector: LocalPortBoundedOutputCollector) {
    group.enter()
    queue.async {
      while true {
        let chunk = handle.readData(ofLength: 8_192)
        if chunk.isEmpty {
          break
        }
        collector.append(chunk)
      }
      self.group.leave()
    }
  }
}
