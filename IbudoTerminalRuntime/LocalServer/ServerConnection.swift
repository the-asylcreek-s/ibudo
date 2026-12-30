import Foundation
import IbudoCore
import IbudoServices

public enum ForwardedTerminalError: LocalizedError, Equatable, Sendable {
  case updateRequired

  public var errorDescription: String? { "Update ibùdó on the linked server." }
}

/// The endpoint a terminal session uses for its entire lifetime.
public enum ServerConnection: Sendable {
  case local(LocalServerService)
  case forwarded(Forwarded)

  var isLocal: Bool {
    if case .local = self { return true }
    return false
  }

  func openTerminalStream() async throws -> (
    stream: LocalServerConnection, supportsInputAcknowledgements: Bool
  ) {
    switch self {
    case .local(let server):
      // For the local stream, check capability on the attach snapshot.
      return (try LocalServerConnection(path: server.socketPath), true)
    case .forwarded(let endpoint):
      let verified = try await endpoint.openVerifiedStream()
      guard verified.handshake.info.hostDefaults == true else {
        verified.stream.stop()
        throw ForwardedTerminalError.updateRequired
      }
      return (verified.stream, verified.handshake.info.inputAcknowledgements == true)
    }
  }

  /// Opens a raw byte stream to `target`. Nothing may be sent on it before this returns.
  public func openRelay(_ target: RelayTarget) async throws -> RelayStream {
    switch self {
    case .local(let server):
      let stream = try LocalServerConnection(path: server.socketPath)
      return try await Self.openRelayStream(stream, target: target)
    case .forwarded(let forwarded):
      return try await forwarded.openRelay(target)
    }
  }

  fileprivate static func openRelayStream(
    _ stream: LocalServerConnection, target: RelayTarget
  ) async throws -> RelayStream {
    try await withTaskCancellationHandler {
      do {
        let reply = try await stream.readRelayReply(to: target.relayRequest)
        let decoded = try? JSONDecoder().decode(RelayReply.self, from: reply)
        switch decoded?.type {
        case "relay":
          return RelayStream(descriptor: stream.rawDescriptorForRelay(), owner: stream)
        case "error":
          throw ServerServiceError.remote(
            code: decoded?.code ?? "relay_error", message: "relay refused")
        default:
          throw ServerServiceError.invalidResponse
        }
      } catch {
        stream.stop()
        throw error
      }
    } onCancel: {
      stream.stop()
    }
  }

  private struct RelayReply: Decodable {
    let type: String
    let code: String?
  }

  /// A local server may restart under the stream, which then starts over from a snapshot, and a
  /// stopped one is started again so layout edits work without a visible terminal pane.
  /// A forwarded stream is bound to `identity`. `resumeAfter` is the sequence of a read taken under
  /// `identity`; the first subscribe then resumes instead of sending a snapshot.
  public func sessionStream(identity: ServerIdentity, resumeAfter: UInt64? = nil)
    -> ServerSessionStream
  {
    switch self {
    case .local(let server):
      let path = server.socketPath
      return ServerSessionStream(
        identity: identity, followsEpochChange: true, resumeAfter: resumeAfter,
        connect: {
          do {
            return SessionConnection(try LocalServerConnection(path: path))
          } catch {
            // `ensureRunning` ignores cancellation, so quitting must not start a server.
            try Task.checkCancellation()
            try await server.ensureRunning()
            return SessionConnection(try LocalServerConnection(path: path))
          }
        })
    case .forwarded(let endpoint):
      return endpoint.sessionStream(identity: identity, resumeAfter: resumeAfter)
    }
  }

  public func terminateDetached(_ terminalID: String, identity: ServerIdentity) async throws {
    let endpoint: Forwarded
    switch self {
    case .local(let server):
      endpoint = Forwarded(
        socketPath: server.socketPath, pinnedServerID: identity.serverID,
        expectedEpoch: identity.epoch)
    case .forwarded(let forwarded):
      guard forwarded.matches(identity) else { throw ServerServiceError.staleIdentity }
      endpoint = forwarded
    }
    let verified = try await endpoint.openVerifiedStream()
    defer { verified.stream.stop() }
    let data = try await verified.stream.readReply(to: ["op": "terminate", "terminalID": terminalID])
    struct Reply: Decodable {
      let type: String
      let terminalID: String
    }
    let reply = try JSONDecoder().decode(Reply.self, from: data)
    guard reply.terminalID == terminalID, reply.type == "terminated" || reply.type == "missing"
    else { throw ServerServiceError.invalidResponse }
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
    case .forwarded(let endpoint):
      return Task {
        guard let stream = try? await endpoint.openVerifiedStream().stream else { return }
        guard !Task.isCancelled else {
          stream.stop()
          return
        }
        use(stream)
      }
    }
  }

  /// The detached `list` shared by every pane on this server connection.
  var terminalList: DetachedTerminalList {
    switch self {
    case .local(let server): server.terminalList
    case .forwarded(let endpoint): endpoint.terminalList
    }
  }

  @MainActor
  func listTerminals(
    timeout: TimeInterval, deliver: @escaping @MainActor (DetachedTerminalList.Reply) -> Void
  ) -> DetachedListWaiter {
    terminalList.request(via: self, timeout: timeout, deliver: deliver)
  }

  func openDetachedStream() async throws -> LocalServerConnection {
    switch self {
    case .local(let server): try LocalServerConnection(path: server.socketPath)
    case .forwarded(let endpoint): try await endpoint.openVerifiedStream().stream
    }
  }

  public struct Forwarded: Sendable {
    private let transport: UnixServerServiceTransport
    private var socketPath: String { transport.socketPath }
    private let pinnedServerID: String
    private let expectedEpoch: String?
    private let client: ServerServiceClient
    let terminalList = DetachedTerminalList()

    public init(socketPath: String, pinnedServerID: String, expectedEpoch: String? = nil) {
      self.pinnedServerID = pinnedServerID
      self.expectedEpoch = expectedEpoch
      transport = UnixServerServiceTransport(socketPath: socketPath)
      client = ServerServiceClient(transport: transport, timingTransport: "forwarded")
    }

    /// Points every copy of this endpoint at a new socket. The pinned server and epoch stay, and
    /// the new socket has to pass the same checks before anything is sent on it.
    public func redirect(socketPath: String) {
      transport.redirect(socketPath: socketPath)
      client.invalidateVerifiedHandshake()
    }

    func sessionStream(identity: ServerIdentity, resumeAfter: UInt64?) -> ServerSessionStream {
      let path = socketPath
      return ServerSessionStream(
        identity: identity, followsEpochChange: false, resumeAfter: resumeAfter,
        connect: {
          SessionConnection(try LocalServerConnection(path: path, nonblockingConnect: true))
        })
    }

    public func probe() async throws -> ServerHandshake {
      let verified = try await openVerifiedStream()
      verified.stream.stop()
      return verified.handshake
    }

    /// Opens a raw byte stream to `target` on the owner. Nothing may be sent on it before this returns.
    public func openRelay(_ target: RelayTarget) async throws -> RelayStream {
      let verified = try await openVerifiedStream()
      let stream = verified.stream
      guard verified.handshake.info.methods.contains("relay.open") else {
        stream.stop()
        throw ServerServiceError.unsupported
      }
      return try await ServerConnection.openRelayStream(stream, target: target)
    }

    func matches(_ identity: ServerIdentity) -> Bool {
      pinnedServerID == identity.serverID && expectedEpoch == identity.epoch
    }

    public func loadSession(expectedEpoch: String) async throws -> (
      handshake: ServerHandshake, service: ServerSessionService,
      layout: ServerServiceResult<ServerSessionService.ReadResult>
    ) {
      guard self.expectedEpoch == nil || self.expectedEpoch == expectedEpoch else {
        throw ServerServiceError.staleIdentity
      }
      let handshake = try await probe()
      let loaded = try await ServerSessionService.loadForwarded(
        client: client, handshake: handshake, expectedEpoch: expectedEpoch)
      return (handshake, loaded.service, loaded.layout)
    }

    /// `server.info` runs once per server run. Later opens reuse that handshake and still check
    /// the stream's hello against its epoch, so a restarted server is never mistaken for the old one.
    func openVerifiedStream() async throws
      -> (stream: LocalServerConnection, handshake: ServerHandshake)
    {
      // Read once: a redirect during the checks must not move this stream to the new socket.
      let socketPath = socketPath
      let hostCheck: Result<ServerHandshake, ServerServiceError>
      let reusedHandshake: Bool
      if let cached = client.cachedHandshake, cached.cursor.identity.serverID == pinnedServerID,
        expectedEpoch == nil || cached.cursor.identity.epoch == expectedEpoch
      {
        hostCheck = .success(cached)
        reusedHandshake = true
      } else {
        reusedHandshake = false
        do {
          hostCheck = .success(try await freshHandshake())
        } catch ServerServiceError.versionMismatch(let mismatch) {
          // When both versions differ, report the terminal version first, as the Go probe does.
          hostCheck = .failure(.versionMismatch(mismatch))
        }
      }
      try Task.checkCancellation()
      let stream: LocalServerConnection
      do {
        stream = try LocalServerConnection(path: socketPath, nonblockingConnect: true)
      } catch {
        client.invalidateVerifiedHandshake()
        throw error
      }
      return try await withTaskCancellationHandler {
        do {
          let frame = try await stream.readHello()
          try Task.checkCancellation()
          guard let hello = try? JSONDecoder().decode(Hello.self, from: frame),
            hello.type == "hello"
          else { throw ServerServiceError.invalidResponse }
          guard
            let remoteRange = ServerProtocol.peerTerminalRange(
              minimum: hello.minimumProtocolVersion, current: hello.protocolVersion)
          else { throw ServerServiceError.invalidResponse }
          if let mismatch = ServerWireVersionMismatch(
            viewer: ServerProtocol.terminalRange, remote: remoteRange)
          {
            throw ServerServiceError.versionMismatch(mismatch)
          }
          var handshake = try hostCheck.get()
          if hello.serverID != handshake.cursor.identity.epoch {
            // A cached handshake can describe a run that has since been replaced.
            guard reusedHandshake else { throw ServerServiceError.staleIdentity }
            client.invalidateVerifiedHandshake()
            handshake = try await freshHandshake()
          }
          guard hello.serverID == handshake.cursor.identity.epoch else {
            throw ServerServiceError.staleIdentity
          }
          return (stream, handshake)
        } catch {
          stream.stop()
          try Task.checkCancellation()
          // A stream or protocol failure can mean the server run changed.
          client.invalidateVerifiedHandshake()
          throw error
        }
      } onCancel: {
        stream.stop()
      }
    }

    private func freshHandshake() async throws -> ServerHandshake {
      let handshake = try await client.handshake(expectedServerID: pinnedServerID)
      guard expectedEpoch == nil || handshake.cursor.identity.epoch == expectedEpoch else {
        throw ServerServiceError.staleIdentity
      }
      return handshake
    }

    private struct Hello: Decodable {
      let type: String
      let protocolVersion: Int
      let minimumProtocolVersion: Int?
      let serverID: String
    }
  }
}
