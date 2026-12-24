import Foundation
import IbudoCore

extension ServerSSHService {
  public func connections() async throws -> ServerServiceResult<[ServerSSHConnectionSnapshot]> {
    struct Empty: Encodable, Sendable {}
    struct Reply: Decodable, Sendable { let connections: [ServerSSHConnectionSnapshot] }
    func read(_ owner: ServerIdentity) async throws -> ServerServiceResult<[ServerSSHConnectionSnapshot]> {
      let result = try await client.execute(
        method: "ssh.connections.list", payload: Empty(), identity: owner, returning: Reply.self)
      guard result.value.connections.allSatisfy({ $0.resource.owner.serverID == owner.serverID })
      else { throw ServerServiceError.invalidResponse }
      return ServerServiceResult(value: result.value.connections, cursor: result.cursor)
    }
    let owner = try await identity()
    do {
      return try await read(owner)
    } catch ServerServiceError.staleIdentity {
      let refreshed = try await identity()
      guard refreshed != owner else { throw ServerServiceError.staleIdentity }
      return try await read(refreshed)
    }
  }

  public func connection(_ resource: ServerSSHConnectionResource) async throws
    -> ServerSSHConnectionSnapshot
  {
    try await requireOwner(resource)
    let result = try await client.execute(
      method: "ssh.connections.read", payload: SSHConnectionReference(resource),
      identity: resource.owner, returning: ServerSSHConnectionSnapshot.self)
    return try validateConnection(result.value, resource: resource)
  }

  public func retryRemoteHelper(_ resource: ServerSSHConnectionResource) async throws {
    try await requireOwner(resource)
    let result = try await client.execute(
      method: "ssh.retry_remote_helper", payload: SSHConnectionReference(resource),
      identity: resource.owner, returning: ServerSSHConnectionSnapshot.self)
    _ = try validateConnection(result.value, resource: resource)
  }

  public func closeConnection(_ resource: ServerSSHConnectionResource) async throws
    -> ServerSSHConnectionSnapshot
  {
    try await requireOwner(resource)
    return try await closeConnectionWithVerifiedOwner(resource)
  }

  private func closeConnectionWithVerifiedOwner(_ resource: ServerSSHConnectionResource)
    async throws -> ServerSSHConnectionSnapshot
  {
    let result = try await SSHProfileExchange(client: client, identity: resource.owner).execute(
      method: "ssh.close", payload: SSHConnectionReference(resource),
      returning: ServerSSHConnectionSnapshot.self)
    let snapshot = try validateConnection(result.value, resource: resource)
    guard snapshot.closed else { throw ServerServiceError.invalidResponse }
    return snapshot
  }

  /// Closing a restored pane may reconcile a retired run of the same installation.
  /// This does not authorize attachment or mutations against an old resource.
  public func closeConnectionForRemoval(_ resource: ServerSSHConnectionResource) async throws {
    let owner = try await identity()
    guard owner.serverID == resource.owner.serverID else { throw ServerServiceError.staleIdentity }
    if owner == resource.owner {
      _ = try await closeConnectionWithVerifiedOwner(resource)
      return
    }
    do {
      let result = try await client.execute(
        method: "ssh.connections.read", payload: SSHConnectionReference(resource),
        identity: owner, returning: ServerSSHConnectionSnapshot.self)
      let snapshot = try validateConnection(result.value, resource: resource)
      if snapshot.closed { return }
      guard [.lost, .disconnected, .failed].contains(snapshot.state) else {
        throw ServerServiceError.staleIdentity
      }
      // The server drops only closed records when it starts, so an ended record
      // left open would stay in its ledger for good.
      let closed = try await SSHProfileExchange(client: client, identity: owner).execute(
        method: "ssh.close", payload: SSHConnectionReference(resource),
        returning: ServerSSHConnectionSnapshot.self)
      guard try validateConnection(closed.value, resource: resource).closed else {
        throw ServerServiceError.invalidResponse
      }
    } catch ServerServiceError.remote(let code, _) where code == "missing_connection" {
      // A record closed before an earlier restart is already gone.
    }
  }

  public func filesRequest(
    _ payload: Data, resource: ServerSSHConnectionResource, sessionID: String
  ) async throws
    -> RemoteCapabilityFrame
  {
    do {
      try await requireOwner(resource)
      return try await SSHProfileExchange(client: client, identity: resource.owner).execute(
        method: "ssh.files.request",
        payload: SSHFilesRequest(
          connectionID: resource.connectionID, generation: resource.generation,
          sessionID: sessionID,
          payload: payload),
        returning: RemoteCapabilityFrame.self
      ).value
    } catch ServerServiceError.staleIdentity {
      throw SSHRemoteFilesError.staleContext
    } catch ServerServiceError.remote(let code, _)
      where
      code == "stale_generation" || code == "stale_session"
    {
      throw SSHRemoteFilesError.staleContext
    } catch ServerServiceError.remote("helper_unavailable", _) {
      throw SSHRemoteFilesError.unavailable
    }
  }

  /// One request for a remote folder's file index. These are direct owner methods, not exchange
  /// entries: an open can wait a few seconds on the helper's scan, and a page is read right after.
  public func indexRequest(
    _ request: SSHFileIndexRequest, resource: ServerSSHConnectionResource, sessionID: String
  ) async throws -> SSHFileIndexResponse {
    let route = SSHFileIndexRoute(
      connectionID: resource.connectionID, generation: resource.generation, sessionID: sessionID,
      request: request)
    do {
      try await requireOwner(resource)
      switch request {
      case .open:
        return .opened(
          try await client.execute(
            method: "ssh.files.index.open", payload: route, identity: resource.owner,
            timeout: 30, returning: SSHFileIndexOpened.self
          ).value)
      case .page:
        return .page(
          try await client.execute(
            method: "ssh.files.index.page", payload: route, identity: resource.owner,
            timeout: 15, returning: [SSHFileIndexRecord].self
          ).value)
      case .refresh:
        return .refreshed(
          try await client.execute(
            method: "ssh.files.index.refresh", payload: route, identity: resource.owner,
            timeout: 30, returning: SSHFileIndexChanges.self
          ).value)
      case .changes:
        // The helper waits up to 20 s for a change; the owner relays it, within the longest deadline the transport takes.
        return .refreshed(
          try await client.execute(
            method: "ssh.files.index.changes", payload: route, identity: resource.owner,
            timeout: UnixServerServiceTransport.maxTimeout, returning: SSHFileIndexChanges.self
          ).value)
      case .watch, .watchPaths:
        // Same long poll, same deadline: the helper's 20 s wait must end before the transport's.
        return .watched(
          try await client.execute(
            method: "ssh.files.watch", payload: route, identity: resource.owner,
            timeout: UnixServerServiceTransport.maxTimeout, returning: SSHFileWatchChanges.self
          ).value)
      }
    } catch ServerServiceError.staleIdentity {
      throw SSHRemoteFilesError.staleContext
    } catch ServerServiceError.remote(let code, _) {
      switch code {
      case "stale_generation", "stale_session": throw SSHRemoteFilesError.staleContext
      case "helper_unavailable", "unsupported_method", "invalid_request":
        // An owner or helper that predates the index methods; a reconnect installs the current one.
        throw SSHRemoteFilesError.unavailable
      case "cancelled": throw SSHRemoteFilesError.cancelled
      case "timeout": throw SSHRemoteFilesError.deadline
      default: throw SSHRemoteFilesError.readFailure(SSHRemoteFilesReadError(rawValue: code) ?? .internalError)
      }
    }
  }

  func requireOwner(_ resource: ServerSSHConnectionResource) async throws {
    guard try await identity() == resource.owner else { throw ServerServiceError.staleIdentity }
  }

  private func validateConnection(
    _ snapshot: ServerSSHConnectionSnapshot, resource: ServerSSHConnectionResource
  ) throws -> ServerSSHConnectionSnapshot {
    guard snapshot.resource == resource else { throw ServerServiceError.invalidResponse }
    return snapshot
  }
}

struct SSHConnectionReference: Encodable, Sendable {
  let connectionID: String
  let generation: String

  init(_ resource: ServerSSHConnectionResource) {
    connectionID = resource.connectionID
    generation = resource.generation
  }
}

/// The fields of one `ssh.files.index.*` or `ssh.files.watch` call; only those the method uses are sent.
private struct SSHFileIndexRoute: Encodable, Sendable {
  let connectionID: String
  let generation: String
  let sessionID: String
  let root: String
  var token: String?
  var page: Int?
  var indexGeneration: String?
  var cursor: UInt64?
  var after: UInt64?
  var view: String?
  var noise: [String]?

  init(connectionID: String, generation: String, sessionID: String, request: SSHFileIndexRequest) {
    self.connectionID = connectionID
    self.generation = generation
    self.sessionID = sessionID
    root = request.root
    switch request {
    case .open(_, let noise):
      self.noise = noise
    case .page(_, let token, let page):
      self.token = token
      self.page = page
    case .refresh(_, let indexGeneration, let cursor), .changes(_, let indexGeneration, let cursor):
      self.indexGeneration = indexGeneration
      self.cursor = cursor
    case .watch(_, let after, let noise):
      self.after = after
      self.noise = noise
    case .watchPaths(_, let after, let noise):
      self.after = after
      view = "paths"
      self.noise = noise
    }
  }
}

private struct SSHFilesRequest: Encodable, Sendable {
  let connectionID: String
  let generation: String
  let sessionID: String
  let payload: Data
}
