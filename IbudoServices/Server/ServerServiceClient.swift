import Foundation
import IbudoCore
import os

public protocol ServerServiceTransport: Sendable {
  func exchange(_ request: Data, timeout: TimeInterval) async throws -> Data
}

public enum ServerChangeDomain: String, Encodable, Sendable {
  case session
  case composer
  case snippets
  case sshProfiles
  case sshConnections
  case servers
  case activity
  case github
  case storage
}

/// Every call opens one independent connection. No terminal attachment or local fallback.
public struct ServerServiceClient: Sendable {
  private static let protocolVersion = 1
  private let transport: any ServerServiceTransport
  private var localOwner: LocalOwnerEpoch?
  public private(set) var pinnedLocalOwnerMethods: Set<String> = []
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

  public func pinLocalOwner(_ handshake: ServerHandshake) throws -> ServerServiceClient {
    guard boundIdentity == nil, handshake.info.directOwnerGUI == true,
      handshake.info.serverOwnedStorage == true
    else { throw ServerServiceError.unsupported }
    var client = self
    client.localOwner = LocalOwnerEpoch(handshake.cursor.identity)
    client.pinnedLocalOwnerMethods = Set(handshake.info.methods)
    return client
  }

  func withLocalOwnerEpoch<Value: Sendable>(
    _ initial: ServerIdentity, isolation: isolated (any Actor)? = #isolation,
    perform: (ServerIdentity) async throws -> Value
  ) async throws -> Value {
    guard let localOwner else { return try await perform(initial) }
    guard initial.serverID == localOwner.serverID else { throw ServerServiceError.staleIdentity }
    let identity = localOwner.identity
    do {
      return try await perform(identity)
    } catch is RejectedOwnerEpoch {
      let refreshed = try await handshake(expectedServerID: identity.serverID).cursor.identity
      guard refreshed.epoch != identity.epoch else { throw ServerServiceError.staleIdentity }
      localOwner.update(refreshed, replacing: identity)
      do {
        return try await perform(refreshed)
      } catch is RejectedOwnerEpoch {
        throw ServerServiceError.staleIdentity
      }
    }
  }

  func reconnectLocalOwner(after identity: ServerIdentity) async throws -> ServerIdentity? {
    guard let localOwner, localOwner.serverID == identity.serverID else { return nil }
    if localOwner.identity != identity { return localOwner.identity }
    let refreshed = try await handshake(expectedServerID: identity.serverID).cursor.identity
    guard refreshed != identity else { return nil }
    localOwner.update(refreshed, replacing: identity)
    return localOwner.identity
  }

  func executeForLocalOwner<Payload: Encodable & Sendable, Value: Decodable & Sendable>(
    method: String, payload: Payload, identity: ServerIdentity,
    returning: Value.Type = Value.self
  ) async throws -> ServerServiceResult<Value> {
    try await withLocalOwnerEpoch(identity) { epoch in
      try await execute(method: method, payload: payload, identity: epoch, returning: returning)
    }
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
    let info = response.result!
    if let localOwner {
      guard response.identity.serverID == localOwner.serverID, info.directOwnerGUI == true,
        info.serverOwnedStorage == true
      else { throw ServerServiceError.staleIdentity }
    }
    return ServerHandshake(info: info, cursor: response.cursor)
  }

  public var pinnedLocalOwnerIdentity: ServerIdentity? { localOwner?.identity }
  public var hasPinnedLocalOwner: Bool { localOwner != nil }

  public func supportsLargeFileChunks(for identity: ServerIdentity) async throws -> Bool {
    let server = try await handshake(expectedServerID: identity.serverID)
    guard server.cursor.identity == identity else { throw ServerServiceError.staleIdentity }
    return server.info.largeFileChunks == true
  }

  public func waitForChanges(
    after cursor: ServerChangeCursor, domains: [ServerChangeDomain]? = nil
  ) async throws -> ServerChangeCursor {
    do {
      let response: Response<Empty> = try await call(
        method: "changes.wait", identity: cursor.identity,
        payload: Wait(after: cursor.revision, domains: domains), timeout: 30,
        minimumRevision: cursor.revision)
      return response.cursor
    } catch is RejectedOwnerEpoch {
      throw ServerServiceError.staleIdentity
    }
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
    // Escaping "/" can inflate base64 beyond the frame cap.
    encoder.outputFormatting = .withoutEscapingSlashes
    let encoded = try encoder.encode(request)
    let limit: Int
    switch method {
    case "files.upload.append": limit = UnixServerServiceTransport.uploadRequestLimit
    case "composer.add": limit = 1_024 * 1_024
    default: limit = 64 * 1_024
    }
    guard encoded.count <= limit else { throw ServerServiceError.tooLarge }
    if method == "github.mutation.begin", let begin = payload as? ServerGitHubBeginPayload,
      case .merge = begin.intent, let operationID = begin.scope.operationID
    {
      GitHubMergeTiming.current?.beginSent(operationID: operationID, requestID: id)
    }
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
    if let identity, response.identity != identity {
      if localOwner != nil, response.identity.serverID == identity.serverID,
        response.error?.code == "stale_identity", response.error?.phase == "before_execution"
      {
        throw RejectedOwnerEpoch()
      }
      throw ServerServiceError.staleIdentity
    }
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
  private struct Wait: Encodable {
    let after: UInt64
    let domains: [ServerChangeDomain]?
  }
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

struct RejectedOwnerEpoch: Error {}
struct RejectedExchangeSubmit: Error {}

private final class LocalOwnerEpoch: Sendable {
  let serverID: String
  private let value: OSAllocatedUnfairLock<ServerIdentity>

  init(_ identity: ServerIdentity) {
    value = OSAllocatedUnfairLock(initialState: identity)
    serverID = identity.serverID
  }

  var identity: ServerIdentity { value.withLock { $0 } }

  func update(_ identity: ServerIdentity, replacing attempted: ServerIdentity) {
    value.withLock {
      if $0 == attempted { $0 = identity }
    }
  }
}
