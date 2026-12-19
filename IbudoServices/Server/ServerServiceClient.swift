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
  case tools
  case terminalPolicy
}

public struct ServerToolsWaitTarget: Encodable, Sendable, Equatable {
  public let terminalID: String
  public let after: UInt64

  public init(terminalID: String, after: UInt64) {
    self.terminalID = terminalID
    self.after = after
  }
}

/// Every call opens one independent connection. No terminal attachment or local fallback.
public struct ServerServiceClient: Sendable {
  private static let protocolVersion = ServerProtocol.envelopeVersion
  private let transport: any ServerServiceTransport
  private var localOwner: LocalOwnerEpoch?
  public private(set) var pinnedLocalOwnerMethods: Set<String> = []
  private let boundIdentity: ServerIdentity?
  private let timingTransport: String
  private var handshakeCache = HandshakeCache()
  private let recordFailure: @Sendable (ServerServiceFailure) -> Void

  public init(
    transport: any ServerServiceTransport,
    boundIdentity: ServerIdentity? = nil,
    timingTransport: String = "local",
    recordFailure: @escaping @Sendable (ServerServiceFailure) -> Void =
      ServerServiceDiagnostics.shared.record
  ) {
    self.transport = transport
    self.boundIdentity = boundIdentity
    self.timingTransport = timingTransport
    self.recordFailure = recordFailure
  }

  public func pinLocalOwner(_ handshake: ServerHandshake) throws -> ServerServiceClient {
    guard boundIdentity == nil, handshake.info.directOwnerGUI == true,
      handshake.info.serverOwnedStorage == true
    else { throw ServerServiceError.unsupported }
    var client = self
    // The pin adds checks that an earlier handshake never made.
    client.handshakeCache = HandshakeCache()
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
      transport: transport, boundIdentity: identity, timingTransport: timingTransport,
      recordFailure: recordFailure)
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
    let handshake = ServerHandshake(info: info, cursor: response.cursor)
    handshakeCache.store(handshake)
    return handshake
  }

  /// The cached handshake, if no failure has cleared it since.
  public var cachedHandshake: ServerHandshake? { handshakeCache.value }

  /// Drops the cache after a different server run was observed outside a service call.
  public func invalidateVerifiedHandshake() { handshakeCache.clear() }

  /// The last verified handshake. A server run keeps its identity and capabilities, so repeated
  /// callers skip `server.info` until a call fails in a way that can mean a different run:
  /// a stale identity, a rejected owner epoch, or a lost connection.
  public func verifiedHandshake(expectedServerID: String? = nil) async throws -> ServerHandshake {
    guard let cached = handshakeCache.value else {
      return try await handshake(expectedServerID: expectedServerID)
    }
    if let expectedServerID, cached.cursor.identity.serverID != expectedServerID {
      throw ServerServiceError.staleIdentity
    }
    return cached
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
    try await wait(
      after: cursor, domains: domains, toolsAfter: nil, terminalID: nil, toolsTerminals: nil,
      returning: Empty.self
    ).cursor
  }

  /// Waits for a `tools` change. `toolsAfter` is the `toolsRevision` of the caller's last
  /// `tools.read`. A timeout and a tools change both leave the host revision alone, so the reply's
  /// `toolsRevision` tells them apart: it equals `toolsAfter` on a timeout. It is nil on a server
  /// that does not report it. Only changes in `terminalID` wake the wait.
  public func waitForToolsChange(
    after cursor: ServerChangeCursor, toolsAfter: UInt64, terminalID: String
  ) async throws -> (cursor: ServerChangeCursor, toolsRevision: UInt64?) {
    let response = try await wait(
      after: cursor, domains: [.tools], toolsAfter: toolsAfter, terminalID: terminalID,
      toolsTerminals: nil, returning: ToolsWaitResult.self)
    return (response.cursor, response.result?.toolsRevision)
  }

  /// Waits for a `tools` change in any of `terminals`, each past its own `after` stamp. The reply
  /// names the terminals that changed; it is empty on a timeout and nil on a server that does not
  /// report it.
  public func waitForToolsChange(
    after cursor: ServerChangeCursor, terminals: [ServerToolsWaitTarget]
  ) async throws -> (cursor: ServerChangeCursor, toolsTerminalIDs: [String]?) {
    let response = try await wait(
      after: cursor, domains: [.tools], toolsAfter: nil, terminalID: nil,
      toolsTerminals: terminals, returning: ToolsWaitResult.self)
    return (response.cursor, response.result?.toolsTerminalIDs)
  }

  private func wait<Result: Decodable>(
    after cursor: ServerChangeCursor, domains: [ServerChangeDomain]?, toolsAfter: UInt64?,
    terminalID: String?, toolsTerminals: [ServerToolsWaitTarget]?, returning: Result.Type
  ) async throws -> Response<Result> {
    do {
      return try await call(
        method: "changes.wait", identity: cursor.identity,
        payload: Wait(
          after: cursor.revision, domains: domains, toolsAfter: toolsAfter,
          toolsTerminalID: terminalID, toolsTerminals: toolsTerminals),
        timeout: 30, minimumRevision: cursor.revision)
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

  /// Sends a payload that is already encoded JSON, so a large body is not decoded and encoded again.
  /// The caller owns the payload's validity.
  func execute<Value: Decodable & Sendable>(
    method: String, encodedPayload: Data, identity: ServerIdentity,
    timeout: TimeInterval = 5, returning: Value.Type = Value.self
  ) async throws -> ServerServiceResult<Value> {
    let response: Response<Value> = try await call(
      method: method, identity: identity, payload: EncodedPayload(json: encodedPayload),
      timeout: timeout)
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
      if Self.mayChangeServerRun(error) { handshakeCache.clear() }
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
    let encoder = JSONEncoder()
    // Escaping "/" can inflate base64 beyond the frame cap.
    encoder.outputFormatting = .withoutEscapingSlashes
    let encoded: Data
    if let raw = payload as? EncodedPayload {
      encoded = try Self.splice(
        raw.json, id: id, identity: identity, method: method, encoder: encoder)
    } else {
      encoded = try encoder.encode(
        Envelope(
          service: Request(
            version: Self.protocolVersion, id: id, identity: identity, method: method,
            payload: payload)))
    }
    let limit: Int
    switch method {
    case "files.upload.append", "ssh.upload.append":
      limit = UnixServerServiceTransport.uploadRequestLimit
    case "composer.add": limit = 1_024 * 1_024
    default: limit = 64 * 1_024
    }
    guard encoded.count <= limit else { throw ServerServiceError.tooLarge }
    if method == "github.mutation.begin", let begin = payload as? ServerGitHubBeginPayload,
      case .merge = begin.intent, let operationID = begin.scope.operationID
    {
      GitHubMergeTiming.current?.beginSent(operationID: operationID, requestID: id)
    }
    let started = ContinuousClock.now
    var ok = false
    defer {
      PerfTiming.logRPC(
        method: method, transport: timingTransport, elapsed: ContinuousClock.now - started,
        ok: ok)
    }
    let data = try await transport.exchange(encoded, timeout: timeout)
    try Task.checkCancellation()
    guard data.count <= UnixServerServiceTransport.responseLimit else {
      throw ServerServiceError.tooLarge
    }
    let frame = try JSONDecoder().decode(Frame<Result>.self, from: data)
    ok = true
    if frame.type == "error", frame.message == "attach first" {
      throw ServerServiceError.unsupported
    }
    guard frame.type == "service", let envelope = frame.service else {
      throw ServerServiceError.invalidResponse
    }
    guard envelope.id == id else { throw ServerServiceError.requestMismatch }
    if let mismatch = ServerWireVersionMismatch(
      viewer: Self.protocolVersion, remote: envelope.version)
    {
      throw ServerServiceError.versionMismatch(mismatch)
    }
    let response = try envelope.response.get()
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

  private struct EncodedPayload: Encodable {
    let json: Data
    func encode(to encoder: any Encoder) throws { throw ServerServiceError.invalidResponse }
  }

  private static func splice(
    _ payload: Data, id: String, identity: ServerIdentity?, method: String, encoder: JSONEncoder
  ) throws -> Data {
    var frame = Data(#"{"op":"service","service":{"version":\#(protocolVersion),"id":"#.utf8)
    frame.append(try encoder.encode(id))
    frame.append(contentsOf: #","method":"#.utf8)
    frame.append(try encoder.encode(method))
    if let identity {
      frame.append(contentsOf: #","identity":"#.utf8)
      frame.append(try encoder.encode(identity))
    }
    frame.append(contentsOf: #","payload":"#.utf8)
    frame.append(payload)
    frame.append(contentsOf: "}}".utf8)
    return frame
  }

  private struct Empty: Codable {}
  private struct ToolsWaitResult: Decodable {
    let toolsRevision: UInt64?
    let toolsTerminalIDs: [String]?
  }
  private struct Wait: Encodable {
    let after: UInt64
    let domains: [ServerChangeDomain]?
    let toolsAfter: UInt64?
    let toolsTerminalID: String?
    let toolsTerminals: [ServerToolsWaitTarget]?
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
  /// One parse serves the envelope checks and the typed body. A body that does not decode only
  /// fails after the id and version checks, so a mismatched peer still reports those first.
  private struct Frame<R: Decodable>: Decodable {
    let type: String
    let message: String?
    let service: ReplyEnvelope<R>?
  }
  private struct ReplyEnvelope<R: Decodable>: Decodable {
    private enum Key: String, CodingKey { case version, id }
    let version: Int
    let id: String
    let response: Swift.Result<Response<R>, Error>

    init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: Key.self)
      version = try container.decode(Int.self, forKey: .version)
      id = try container.decode(String.self, forKey: .id)
      let codingPath = decoder.codingPath
      response = Swift.Result {
        do {
          return try Response<R>(from: decoder)
        } catch let error as DecodingError {
          throw error
        } catch {
          // JSONDecoder reports its own failures as DecodingError at the top level.
          throw DecodingError.dataCorrupted(
            .init(codingPath: codingPath, debugDescription: "\(error)", underlyingError: error))
        }
      }
    }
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

extension ServerServiceClient {
  /// A coherent answer from the server proves its run is unchanged. Anything else may not.
  fileprivate static func mayChangeServerRun(_ error: Error) -> Bool {
    switch error {
    case is CancellationError, ServerServiceError.remote, ServerServiceError.remoteWithPhase,
      ServerServiceError.tooLarge:
      return false
    default:
      return true
    }
  }
}

private final class HandshakeCache: Sendable {
  private let state = OSAllocatedUnfairLock<ServerHandshake?>(initialState: nil)
  var value: ServerHandshake? { state.withLock { $0 } }
  func store(_ handshake: ServerHandshake) { state.withLock { $0 = handshake } }
  func clear() { state.withLock { $0 = nil } }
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
