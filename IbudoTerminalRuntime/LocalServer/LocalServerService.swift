import Foundation

/// Coalesces pane requests; the helper also serializes startup across app processes.
public actor LocalServerService {
  public static let shared = LocalServerService()
  /// Receives the ID of every server `ensureRunning` reaches, before it returns.
  /// The server gives that ID to the shells it starts.
  @MainActor public static var serverReady: ((String) -> Void)?
  private var pending: [String: Task<String, Error>] = [:]

  public func ensureRunning(socketPath: String) async throws {
    if let task = pending[socketPath] { return try await report(task.value) }
    let executable = Bundle.main.bundleURL
      .appendingPathComponent("Contents/Helpers/terminal-server")
    let task = Task.detached {
      guard FileManager.default.isExecutableFile(atPath: executable.path) else {
        throw ServiceError("The bundled terminal server is missing. Rebuild Ibudo.")
      }
      let process = Process()
      process.executableURL = executable
      process.arguments = ["--ensure", "--socket", socketPath, "--state-dir",
        URL(fileURLWithPath: socketPath).deletingLastPathComponent().path]
      let output = Pipe()
      let errors = Pipe()
      process.standardInput = FileHandle.nullDevice
      process.standardOutput = output
      process.standardError = errors
      try process.run()
      // Each output is at most one short line, so reading them in turn cannot block the helper.
      let id = output.fileHandleForReading.readDataToEndOfFile()
      let data = errors.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      guard process.terminationStatus == 0 else {
        throw ServiceError(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
      }
      return String(decoding: id, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    pending[socketPath] = task
    defer { pending[socketPath] = nil }
    try await report(task.value)
  }

  private func report(_ id: String) async {
    await MainActor.run { Self.serverReady?(id) }
  }

  private struct ServiceError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
  }
}
