import Foundation
import IbudoCore

struct TmuxCommandRequest: Sendable, Equatable {
  var executableURL: URL
  var argv: [String]
  var timeout: TimeInterval
}

enum TmuxCommandExecutionError: Error, Sendable, Equatable {
  case missingExecutable
  case serverMissing
  case targetMissing
  case timeout
  case commandFailed(Int32)
}

enum TmuxCommandResult: Sendable, Equatable {
  case success(String)
  case failure(TmuxCommandExecutionError)
}

protocol TmuxCommandRunning: Sendable {
  func run(_ request: TmuxCommandRequest) async -> TmuxCommandResult
  @MainActor func observe(
    executableURL: URL, session: TmuxObservationSession,
    onEvents: @escaping @MainActor @Sendable ([TmuxControlEvent]) -> Void
  ) throws -> (any TmuxEventObserving)?
}

final class TmuxProcessCommandRunner: TmuxCommandRunning, @unchecked Sendable {
  func run(_ request: TmuxCommandRequest) async -> TmuxCommandResult {
    await Task.detached(priority: .utility) {
      Self.runProcess(request)
    }.value
  }

  private static func runProcess(_ request: TmuxCommandRequest) -> TmuxCommandResult {
    guard FileManager.default.isExecutableFile(atPath: request.executableURL.path) else {
      return .failure(.missingExecutable)
    }

    let process = Process()
    process.executableURL = request.executableURL
    process.arguments = request.argv
    let stdoutPipe = Pipe()
    let stderrPipe = Pipe()
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe
    let terminationSignal = DispatchSemaphore(value: 0)
    process.terminationHandler = { _ in
      terminationSignal.signal()
    }
    // Drain both pipes while the process runs; a full pipe buffer would otherwise
    // block the child and look like a timeout.
    let stdoutCollector = PipeCollector(stdoutPipe.fileHandleForReading)
    let stderrCollector = PipeCollector(stderrPipe.fileHandleForReading)

    do {
      try process.run()
    } catch {
      stdoutCollector.cancel()
      stderrCollector.cancel()
      return .failure(.missingExecutable)
    }

    if terminationSignal.wait(timeout: .now() + request.timeout) == .timedOut {
      process.terminate()
      _ = terminationSignal.wait(timeout: .now() + 0.25)
      stdoutCollector.cancel()
      stderrCollector.cancel()
      return .failure(.timeout)
    }

    let drainGrace = max(0.25, min(request.timeout, 1.0))
    let stdoutResult = stdoutCollector.finish(timeout: drainGrace)
    let stderrResult = stderrCollector.finish(timeout: 0.25)
    let stderr = String(data: stderrResult.data, encoding: .utf8) ?? ""

    guard process.terminationStatus == 0 else {
      if stderr.contains("no server running") || stderr.contains("failed to connect") {
        return .failure(.serverMissing)
      }
      if stderr.contains("can't find") || stderr.contains("no such") {
        return .failure(.targetMissing)
      }
      return .failure(.commandFailed(process.terminationStatus))
    }

    guard stdoutResult.reachedEOF else {
      return .failure(.timeout)
    }
    let stdout = String(data: stdoutResult.data, encoding: .utf8) ?? ""
    return .success(stdout)
  }
}

/// Reads a pipe to EOF on a background queue so the child never blocks on a full pipe buffer.
private final class PipeCollector: @unchecked Sendable {
  private let handle: FileHandle
  private let lock = NSLock()
  private var data = Data()
  private let reachedEOF = DispatchSemaphore(value: 0)

  init(_ handle: FileHandle) {
    self.handle = handle
    handle.readabilityHandler = { [weak self] handle in
      let chunk = handle.availableData
      guard let self else {
        handle.readabilityHandler = nil
        return
      }
      if chunk.isEmpty {
        handle.readabilityHandler = nil
        self.reachedEOF.signal()
      } else {
        self.lock.lock()
        self.data.append(chunk)
        self.lock.unlock()
      }
    }
  }

  /// Returns everything read once the writer has closed, plus whether EOF was actually observed.
  func finish(timeout: TimeInterval = 0.25) -> (data: Data, reachedEOF: Bool) {
    let sawEOF = reachedEOF.wait(timeout: .now() + timeout) == .success
    cancel()
    lock.lock()
    defer { lock.unlock() }
    return (data, sawEOF)
  }

  func cancel() {
    handle.readabilityHandler = nil
  }
}
