import Foundation

/// Coalesces pane requests; the helper also serializes startup across app processes.
public actor LocalServerService {
  public static let shared = LocalServerService()
  private var pending: [String: Task<Void, Error>] = [:]

  public func ensureRunning(socketPath: String) async throws {
    if let task = pending[socketPath] { return try await task.value }
    let executable = Bundle.main.bundleURL
      .appendingPathComponent("Contents/Helpers/terminal-server")
    let task = Task.detached {
      guard FileManager.default.isExecutableFile(atPath: executable.path) else {
        throw ServiceError("The bundled terminal server is missing. Rebuild Ibudo Server Lab.")
      }
      let process = Process()
      process.executableURL = executable
      process.arguments = ["--ensure", "--socket", socketPath, "--state-dir",
        URL(fileURLWithPath: socketPath).deletingLastPathComponent().path]
      let errors = Pipe()
      process.standardInput = FileHandle.nullDevice
      process.standardOutput = FileHandle.nullDevice
      process.standardError = errors
      try process.run()
      let data = errors.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      guard process.terminationStatus == 0 else {
        throw ServiceError(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
      }
    }
    pending[socketPath] = task
    defer { pending[socketPath] = nil }
    try await task.value
  }

  private struct ServiceError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
  }
}
