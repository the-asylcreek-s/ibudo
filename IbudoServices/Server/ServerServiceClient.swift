import Foundation
import IbudoCore

public protocol ServerServiceTransport: Sendable {
  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data
}

/// Every call opens one independent connection. No terminal attachment or local fallback.
public struct ServerServiceClient: Sendable {
  private static let protocolVersion = 1
  private let transport: any ServerServiceTransport
  private let boundIdentity: ServerIdentity?
  private let recordFailure: @Sendable (ServerServiceFailure) -> Void

  public init(
    transport: any ServerServiceTransport,
    boundIdentity: ServerIdentity? = nil,
    recordFailure: @escaping @Sendable (ServerServiceFailure) -> Void =
      ServerServiceDiagnostics.shared.record
  ) {
    self.transport = transport
    self.boundIdentity = boundIdentity
    self.recordFailure = recordFailure
  }

  func bound(to identity: ServerIdentity) throws -> ServerServiceClient {
    guard boundIdentity == nil || boundIdentity == identity else {
      throw ServerServiceError.staleIdentity
    }
    return ServerServiceClient(
      transport: transport, boundIdentity: identity, recordFailure: recordFailure)
  }

  public func handshake(expectedServerID: String? = nil) async throws -> ServerHandshake {
    let response: Response<ServerInfo> = try await call(
      method: "server.info", identity: nil, payload: Empty(), timeout: 5,
      expectedServerID: expectedServerID)
    return ServerHandshake(info: response.result!, cursor: response.cursor)
  }

  public func waitForChanges(after cursor: ServerChangeCursor) async throws -> ServerChangeCursor {
    let response: Response<Empty> = try await call(
      method: "changes.wait", identity: cursor.identity,
      payload: Wait(after: cursor.revision), timeout: 30, minimumRevision: cursor.revision)
    return response.cursor
  }

  /// Domain adapters share envelope validation and never retry operations automatically.
  public func execute<Payload: Encodable & Sendable, Value: Decodable & Sendable>(
    method: String, payload: Payload, identity: ServerIdentity,
    timeout: TimeInterval = 5, returning: Value.Type = Value.self
  ) async throws -> ServerServiceResult<Value> {
    let response: Response<Value> = try await call(
      method: method, identity: identity, payload: payload, timeout: timeout)
    return ServerServiceResult(value: response.result!, cursor: response.cursor)
  }

  private func call<Payload: Encodable, Result: Decodable>(
    method: String, identity: ServerIdentity?, payload: Payload, timeout: TimeInterval,
    expectedServerID: String? = nil, minimumRevision: UInt64? = nil
  ) async throws -> Response<Result> {
    let id = UUID().uuidString
    let startedAt = Date()
    do {
      if let boundIdentity {
        guard identity == nil || identity == boundIdentity,
          expectedServerID == nil || expectedServerID == boundIdentity.serverID
        else { throw ServerServiceError.staleIdentity }
        // Each exchange opens a fresh socket. Probe before sending domain data and
        // keep the identity in the domain envelope in case the peer changes again.
        if method != "server.info" { _ = try await handshake() }
      }
      try Task.checkCancellation()
      let response: Response<Result> = try await performCall(
        id: id, method: method, identity: boundIdentity ?? identity, payload: payload,
        timeout: timeout)
      if let expectedServerID, response.identity.serverID != expectedServerID {
        throw ServerServiceError.staleIdentity
      }
      if let minimumRevision, response.revision < minimumRevision {
        throw ServerServiceError.invalidResponse
      }
      return response
    } catch {
      recordFailure(
        ServerServiceFailure(
          method: method, requestID: id, error: error, owner: boundIdentity ?? identity,
          startedAt: startedAt))
      throw error
    }
  }

  private func performCall<Payload: Encodable, Result: Decodable>(
    id: String, method: String, identity: ServerIdentity?, payload: Payload, timeout: TimeInterval
  ) async throws -> Response<Result> {
    let request = Envelope(
      service: Request(
        version: Self.protocolVersion, id: id, identity: identity, method: method, payload: payload)
    )
    let encoder = JSONEncoder()
    // A 32 KiB base64 chunk can otherwise exceed the frame cap when "/" is escaped.
    encoder.outputFormatting = .withoutEscapingSlashes
    let encoded = try encoder.encode(request)
    guard encoded.count <= 64 * 1024 else { throw ServerServiceError.tooLarge }
    let data = try await transport.exchange(encoded, timeout: timeout)
    try Task.checkCancellation()
    guard data.count <= UnixServerServiceTransport.responseLimit else {
      throw ServerServiceError.tooLarge
    }
    let decoder = JSONDecoder()
    let header = try decoder.decode(Header.self, from: data)
    if header.type == "error", header.message == "attach first" {
      throw ServerServiceError.unsupported
    }
    guard header.type == "service", let envelope = header.service else {
      throw ServerServiceError.invalidResponse
    }
    guard envelope.id == id else { throw ServerServiceError.requestMismatch }
    if let mismatch = ServerWireVersionMismatch(
      viewer: Self.protocolVersion, remote: envelope.version)
    {
      throw ServerServiceError.versionMismatch(mismatch)
    }
    let response = try decoder.decode(Reply<Result>.self, from: data).service
    guard !response.identity.serverID.isEmpty, !response.identity.epoch.isEmpty else {
      throw ServerServiceError.invalidResponse
    }
    if let identity, response.identity != identity { throw ServerServiceError.staleIdentity }
    if let error = response.error {
      if let phase = error.phase {
        throw ServerServiceError.remoteWithPhase(
          code: error.code, message: error.message, phase: phase)
      }
      throw ServerServiceError.remote(code: error.code, message: error.message)
    }
    guard response.result != nil else { throw ServerServiceError.invalidResponse }
    return response
  }

  private struct Empty: Codable {}
  private struct Wait: Encodable { let after: UInt64 }
  private struct Envelope<P: Encodable>: Encodable {
    let op = "service"
    let service: Request<P>
  }
  private struct Request<P: Encodable>: Encodable {
    let version: Int
    let id: String
    let identity: ServerIdentity?
    let method: String
    let payload: P
  }
  private struct Header: Decodable {
    let type: String
    let message: String?
    let service: ReplyHeader?
  }
  private struct Reply<R: Decodable>: Decodable { let service: Response<R> }
  private struct ReplyHeader: Decodable {
    let version: Int
    let id: String
  }
  private struct RemoteError: Decodable {
    let code: String
    let message: String
    let phase: String?
  }
  private struct Response<R: Decodable>: Decodable {
    let identity: ServerIdentity
    let revision: UInt64
    let result: R?
    let error: RemoteError?
    var cursor: ServerChangeCursor { ServerChangeCursor(identity: identity, revision: revision) }
  }
}
