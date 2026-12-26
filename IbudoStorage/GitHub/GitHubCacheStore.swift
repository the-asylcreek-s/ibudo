import Foundation
import GRDB
import IbudoCore

public enum GitHubCacheStoreError: Error, Equatable, Sendable {
  case corruptUnresolvedRecord(String)
}

public enum GitHubCacheQueryKey: Equatable, Hashable, Sendable {
  case binding(localRepositoryID: GitRepositoryID)
  case currentBinding(localRepositoryID: GitRepositoryID)
  case repository(localRepositoryID: GitRepositoryID, repositoryID: GitHubRepositoryID)
  case current(localRepositoryID: GitRepositoryID, identity: GitHubCurrentBranchQueryIdentity)
  case list(
    localRepositoryID: GitRepositoryID, repositoryID: GitHubRepositoryID,
    selection: GitHubPullRequestListSelection)
  case checks(localRepositoryID: GitRepositoryID, repositoryID: GitHubRepositoryID)

  public static func binding(localRepositoryRoot: String) -> Self {
    .binding(localRepositoryID: GitRepositoryID(serverCanonicalRoot: localRepositoryRoot))
  }
  public static func currentBinding(localRepositoryRoot: String) -> Self {
    .currentBinding(localRepositoryID: GitRepositoryID(serverCanonicalRoot: localRepositoryRoot))
  }
  public static func repository(localRepositoryRoot: String, repositoryID: GitHubRepositoryID) -> Self {
    .repository(
      localRepositoryID: GitRepositoryID(serverCanonicalRoot: localRepositoryRoot),
      repositoryID: repositoryID)
  }
  public static func current(localRepositoryRoot: String, identity: GitHubCurrentBranchQueryIdentity) -> Self {
    .current(localRepositoryID: GitRepositoryID(serverCanonicalRoot: localRepositoryRoot), identity: identity)
  }
  public static func list(localRepositoryRoot: String, repositoryID: GitHubRepositoryID,
    selection: GitHubPullRequestListSelection) -> Self {
    .list(
      localRepositoryID: GitRepositoryID(serverCanonicalRoot: localRepositoryRoot),
      repositoryID: repositoryID, selection: selection)
  }

  private static func repositoryKey(_ repositoryID: GitRepositoryID) -> String {
    guard repositoryID.endpoint != .local else { return repositoryID.root }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    // Keep the existing local namespace readable while remote identities include the full profile snapshot.
    return "ssh:" + (try! encoder.encode(repositoryID)).base64EncodedString()
  }

  fileprivate static func encodedComponents(_ components: [String]) -> String {
    components.map { Data($0.utf8).base64EncodedString() }.joined(separator: ":")
  }

  fileprivate static func storagePrefix(_ namespace: String, installationID: String) -> String {
    "github:query:v2:\(namespace):\(encodedComponents([installationID])):"
  }

  func storageKey(installationID: String) -> String {
    func join(_ namespace: String, _ components: [String]) -> String {
      Self.storagePrefix(namespace, installationID: installationID) + Self.encodedComponents(components)
    }

    switch self {
    case .binding(let root):
      return join("binding", [Self.repositoryKey(root)])
    case .currentBinding(let root):
      return join("current-binding", [Self.repositoryKey(root)])
    case .repository(let root, let repositoryID):
      return join("repository", [Self.repositoryKey(root), repositoryID.host, repositoryID.nameWithOwner])
    case .current(let root, let identity):
      return join("current", [
        Self.repositoryKey(root), identity.repositoryID.host,
        identity.repositoryID.nameWithOwner,
        identity.localFullRef, identity.localHeadObjectID.rawValue, identity.head.repositoryID.host,
        identity.head.repositoryID.nameWithOwner, identity.head.fullRef,
        identity.head.objectID?.rawValue ?? "missing",
      ])
    case .list(let root, let repositoryID, let selection):
      var components = [
        Self.repositoryKey(root), repositoryID.host,
        repositoryID.nameWithOwner, selection.filter.rawValue,
      ]
      if let currentBranch = selection.currentBranch {
        components += [
          "current-branch", currentBranch.localFullRef, currentBranch.remoteName,
          currentBranch.headFullRef,
        ]
      }
      return join("list", components)
    case .checks(let root, let repositoryID):
      // Expiry matches `host:name:*`, so the key needs a component after the name.
      return join(
        "checks", [Self.repositoryKey(root), repositoryID.host, repositoryID.nameWithOwner, "all"])
    }
  }
}

public struct GitHubCachedQuery<Value: Sendable>: Sendable {
  public let value: Value
  public let freshness: GitHubDataFreshness
  public let updatedAt: Date
  public let expiresAt: Date

  public init(
    value: Value, freshness: GitHubDataFreshness, updatedAt: Date, expiresAt: Date
  ) {
    self.value = value
    self.freshness = freshness
    self.updatedAt = updatedAt
    self.expiresAt = expiresAt
  }
}

public struct GitHubCacheStore: Sendable {
  public typealias Clock = @Sendable () -> Date

  private static let queryVersion = 1
  private static let unresolvedVersion = 1
  private static let unresolvedPrefix = "github:unresolved:v1:"
  private static let unresolvedExpiration = "9999-12-31T23:59:59.000Z"

  private let database: AppDatabase
  private let installationID: String?
  private let ttl: TimeInterval
  private let clock: Clock

  /// Without a verified installation, only the legacy unresolved-mutation rows are available.
  public init(
    database: AppDatabase, installationID: String?, ttl: TimeInterval,
    clock: @escaping Clock = { Date() }
  ) {
    self.database = database
    self.installationID = installationID
    self.ttl = max(0, ttl)
    self.clock = clock
  }

  public func saveQuery<Value: Codable & Sendable>(
    _ value: Value, for key: GitHubCacheQueryKey
  ) throws {
    guard let installationID else { return }
    let now = clock()
    let payload = try Self.encoder().encode(Envelope(version: Self.queryVersion, payload: value))
    try write(
      key: key.storageKey(installationID: installationID), payload: payload,
      expiresAt: Self.timestamp(now.addingTimeInterval(ttl)), updatedAt: Self.timestamp(now))
  }

  public func loadQuery<Value: Codable & Sendable>(
    _ type: Value.Type, for key: GitHubCacheQueryKey
  ) throws -> GitHubCachedQuery<Value>? {
    guard let installationID else { return nil }
    let storageKey = key.storageKey(installationID: installationID)
    guard let row = try row(key: storageKey) else { return nil }
    do {
      let envelope = try Self.decoder().decode(Envelope<Value>.self, from: row.payload)
      guard envelope.version == Self.queryVersion else { throw InvalidEnvelope.version }
      let expiresAt = try Self.date(row.expiresAt)
      let updatedAt = try Self.date(row.updatedAt)
      return GitHubCachedQuery(
        value: envelope.payload, freshness: expiresAt <= clock() ? .stale : .fresh,
        updatedAt: updatedAt, expiresAt: expiresAt)
    } catch {
      try delete(key: storageKey)
      return nil
    }
  }

  public func expirePullRequests(repositoryID: GitHubRepositoryID) throws {
    guard let installationID else { return }
    let repositoryPrefix = GitHubCacheQueryKey.encodedComponents(
      [repositoryID.host, repositoryID.nameWithOwner]) + ":"
    try database.queue.write { db in
      for namespace in ["list", "current", "checks"] {
        let prefix = GitHubCacheQueryKey.storagePrefix(namespace, installationID: installationID)
        // Skip the checkout component so the receipt invalidates every checkout of this repository.
        try db.execute(
          sql: """
            DELETE FROM github_cache
            WHERE cache_key GLOB ?
              AND substr(cache_key, ? + instr(substr(cache_key, ?), ':')) GLOB ?
            """,
          arguments: [prefix + "*", prefix.count + 1, prefix.count + 1, repositoryPrefix + "*"])
      }
    }
  }

  public func saveUnresolved(_ record: GitHubDurableUnresolvedMutation) throws {
    let now = clock()
    let payload = try Self.encoder().encode(
      Envelope(version: Self.unresolvedVersion, payload: record))
    try write(
      key: Self.unresolvedKey(record.repositoryID), payload: payload,
      expiresAt: Self.unresolvedExpiration, updatedAt: Self.timestamp(now))
  }

  public func loadUnresolved() throws -> [GitHubDurableUnresolvedMutation] {
    let rows: [StoredRow] = try database.queue.read { db in
      try Row.fetchAll(
        db,
        sql: """
          SELECT cache_key, payload, expires_at, updated_at
          FROM github_cache
          WHERE cache_key LIKE ?
          ORDER BY cache_key ASC
          """,
        arguments: ["\(Self.unresolvedPrefix)%"]
      ).map(Self.storedRow)
    }
    return try rows.map { row in
      do {
        let envelope = try Self.decoder().decode(
          Envelope<GitHubDurableUnresolvedMutation>.self, from: row.payload)
        guard envelope.version == Self.unresolvedVersion,
          row.cacheKey == Self.unresolvedKey(envelope.payload.repositoryID)
        else { throw InvalidEnvelope.version }
        return envelope.payload
      } catch {
        throw GitHubCacheStoreError.corruptUnresolvedRecord(row.cacheKey)
      }
    }
  }

  public func deleteUnresolved(repositoryID: GitHubRepositoryID) throws {
    try delete(key: Self.unresolvedKey(repositoryID))
  }

  private func row(key: String) throws -> StoredRow? {
    try database.queue.read { db in
      try Row.fetchOne(
        db,
        sql: """
          SELECT cache_key, payload, expires_at, updated_at
          FROM github_cache WHERE cache_key = ?
          """,
        arguments: [key]
      ).map(Self.storedRow)
    }
  }

  private func write(key: String, payload: Data, expiresAt: String, updatedAt: String) throws {
    guard let payload = String(data: payload, encoding: .utf8) else {
      throw InvalidEnvelope.encoding
    }
    try database.queue.write { db in
      try db.execute(
        sql: """
          INSERT INTO github_cache (cache_key, payload, expires_at, updated_at)
          VALUES (?, ?, ?, ?)
          ON CONFLICT(cache_key) DO UPDATE SET
            payload = excluded.payload,
            expires_at = excluded.expires_at,
            updated_at = excluded.updated_at
          """,
        arguments: [key, payload, expiresAt, updatedAt])
    }
  }

  private func delete(key: String) throws {
    try database.queue.write { db in
      try db.execute(sql: "DELETE FROM github_cache WHERE cache_key = ?", arguments: [key])
    }
  }

  private static func unresolvedKey(_ repositoryID: GitHubRepositoryID) -> String {
    "\(unresolvedPrefix)\(repositoryID.repositorySelector)"
  }

  private static func storedRow(_ row: Row) -> StoredRow {
    StoredRow(
      cacheKey: row["cache_key"], payload: Data((row["payload"] as String).utf8),
      expiresAt: row["expires_at"], updatedAt: row["updated_at"])
  }

  private static func timestamp(_ date: Date) -> String { ISO8601Timestamp.string(from: date) }

  private static func date(_ value: String) throws -> Date {
    guard let value = ISO8601Timestamp.date(from: value) else { throw InvalidEnvelope.timestamp }
    return value
  }

  private static func encoder() -> JSONEncoder { JSONEncoder() }
  private static func decoder() -> JSONDecoder { JSONDecoder() }
}

private struct Envelope<Value: Codable>: Codable {
  let version: Int
  let payload: Value
}

private struct StoredRow {
  let cacheKey: String
  let payload: Data
  let expiresAt: String
  let updatedAt: String
}

private enum InvalidEnvelope: Error {
  case version
  case encoding
  case timestamp
}
