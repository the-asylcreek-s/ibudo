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

    do {
      try process.run()
    } catch {
      return .failure(.missingExecutable)
    }

    if terminationSignal.wait(timeout: .now() + request.timeout) == .timedOut {
      process.terminate()
      _ = terminationSignal.wait(timeout: .now() + 0.25)
      return .failure(.timeout)
    }

    let stdout =
      String(data: stdoutPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    let stderr =
      String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""

    guard process.terminationStatus == 0 else {
      if stderr.contains("no server running") || stderr.contains("failed to connect") {
        return .failure(.serverMissing)
      }
      if stderr.contains("can't find") || stderr.contains("no such") {
        return .failure(.targetMissing)
      }
      return .failure(.commandFailed(process.terminationStatus))
    }

    return .success(stdout)
  }
}
