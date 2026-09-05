import Foundation
import IbudoCore

protocol TmuxEventObserving: AnyObject {
  var isRunning: Bool { get }
  func stop()
}

extension TmuxCommandRunning {
  @MainActor func observe(
    executableURL: URL, session: TmuxObservationSession,
    onEvents: @escaping @MainActor @Sendable ([TmuxControlEvent]) -> Void
  ) throws -> (any TmuxEventObserving)? { nil }
}

extension TmuxProcessCommandRunner {
  @MainActor func observe(
    executableURL: URL, session: TmuxObservationSession,
    onEvents: @escaping @MainActor @Sendable ([TmuxControlEvent]) -> Void
  ) throws -> (any TmuxEventObserving)? {
    try TmuxEventObserver(executableURL: executableURL, session: session, onEvents: onEvents)
  }
}

struct TmuxObservationSession: Hashable, Sendable {
  let socketPath: String
  let serverPID: Int
  let sessionID: String
}

final class TmuxEventObserver: TmuxEventObserving {
  private let process: Process
  private let input: FileHandle

  var isRunning: Bool { process.isRunning }

  init(
    executableURL: URL,
    session: TmuxObservationSession,
    onEvents: @escaping @MainActor @Sendable ([TmuxControlEvent]) -> Void
  ) throws {
    let process = Process()
    let stdinPipe = Pipe()
    let stdoutPipe = Pipe()
    process.executableURL = executableURL
    process.arguments = [
      "-S", session.socketPath, "-C", "attach-session", "-E", "-f", "ignore-size",
      "-t", session.sessionID,
    ]
    var environment = ProcessInfo.processInfo.environment
    environment.removeValue(forKey: "TMUX")
    environment.removeValue(forKey: "TMUX_PANE")
    process.environment = environment
    process.standardInput = stdinPipe
    process.standardOutput = stdoutPipe
    process.standardError = FileHandle.nullDevice
    self.process = process
    self.input = stdinPipe.fileHandleForWriting
    try process.run()
    try? stdoutPipe.fileHandleForWriting.close()
    let output = stdoutPipe.fileHandleForReading
    DispatchQueue(label: "com.ibudo.tmux.events", qos: .utility).async {
      defer { try? output.close() }
      var parser = TmuxControlEventParser()
      while true {
        let data = output.availableData
        guard !data.isEmpty else { break }
        let events = parser.consume(data, nowNanoseconds: DispatchTime.now().uptimeNanoseconds)
        if !events.isEmpty {
          Task { @MainActor in onEvents(events) }
        }
      }
    }
  }

  func stop() {
    try? input.close()
    if process.isRunning { process.terminate() }
  }

  deinit { stop() }
}
