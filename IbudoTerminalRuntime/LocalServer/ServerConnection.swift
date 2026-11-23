/// The endpoint a terminal session uses for its entire lifetime.
public enum ServerConnection: Sendable {
  case local(LocalServerService)

  func ensureAvailable() async throws {
    switch self {
    case .local(let server): try await server.ensureRunning()
    }
  }

  func openTerminalStream() throws -> LocalServerConnection {
    switch self {
    case .local(let server): try LocalServerConnection(path: server.socketPath)
    }
  }
}
