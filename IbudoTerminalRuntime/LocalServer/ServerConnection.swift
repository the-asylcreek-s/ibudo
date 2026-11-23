import Foundation
import IbudoCore
import IbudoServices

/// The endpoint a terminal session uses for its entire lifetime.
public enum ServerConnection: Sendable {
  case local(LocalServerService)
  case forwarded(Forwarded)

  var isLocal: Bool {
    if case .local = self { return true }
    return false
  }

  func openTerminalStream() async throws -> LocalServerConnection {
    switch self {
    case .local(let server): try LocalServerConnection(path: server.socketPath)
    case .forwarded(let endpoint): try await endpoint.openVerifiedStream().stream
    }
  }

  /// Local close keeps its synchronous enqueue. A forward must verify before enqueuing anything.
  @MainActor
  @discardableResult
  func withDetachedTerminalStream(_ use: @escaping @MainActor (LocalServerConnection) -> Void)
    -> Task<Void, Never>?
  {
    switch self {
    case .local(let server):
      if let stream = try? LocalServerConnection(path: server.socketPath) { use(stream) }
      return nil
    case .forwarded:
      return Task {
        guard let stream = try? await openTerminalStream() else { return }
        guard !Task.isCancelled else {
          stream.stop()
          return
        }
        use(stream)
      }
    }
  }

  public struct Forwarded: Sendable {
    private let socketPath: String
    private let pinnedServerID: String
    private let client: ServerServiceClient

    public init(socketPath: String, pinnedServerID: String) {
      self.socketPath = socketPath
      self.pinnedServerID = pinnedServerID
      client = ServerServiceClient(transport: UnixServerServiceTransport(socketPath: socketPath))
    }

    public func probe() async throws -> ServerHandshake {
      let verified = try await openVerifiedStream()
      verified.stream.stop()
      return verified.handshake
    }

    fileprivate func openVerifiedStream() async throws
      -> (stream: LocalServerConnection, handshake: ServerHandshake)
    {
      let handshake = try await client.handshake(expectedServerID: pinnedServerID)
      try Task.checkCancellation()
      let stream = try LocalServerConnection(path: socketPath, nonblockingConnect: true)
      return try await withTaskCancellationHandler {
        do {
          let frame = try await stream.readHello()
          try Task.checkCancellation()
          guard let hello = try? JSONDecoder().decode(Hello.self, from: frame),
            hello.type == "hello" else { throw ServerServiceError.invalidResponse }
          guard hello.protocolVersion == 3 else { throw ServerServiceError.unsupported }
          guard hello.serverID == handshake.cursor.identity.epoch else {
            throw ServerServiceError.staleIdentity
          }
          return (stream, handshake)
        } catch {
          stream.stop()
          try Task.checkCancellation()
          throw error
        }
      } onCancel: {
        stream.stop()
      }
    }

    private struct Hello: Decodable {
      let type: String
      let protocolVersion: Int
      let serverID: String
    }
  }
}
