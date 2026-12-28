import Foundation
import GRDB
import IbudoCore
import Testing

@testable import IbudoStorage

@Suite("GitHubCacheStoreSwiftPMTests")
struct GitHubCacheStoreSwiftPMTests {
  private struct Payload: Codable, Equatable, Sendable { let value: String }

  @Test
  func installationsIsolateAllQueryKeysAndReuseThemAfterRestart() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let first = GitHubCacheStore(database: database, installationID: "first", ttl: 60)
    let second = GitHubCacheStore(database: database, installationID: "second", ttl: 60)
    let root = GitRepositoryID(serverCanonicalRoot: "/repo")
    let repo = try repository("one/repo")
    let keys: [GitHubCacheQueryKey] = [
      .binding(localRepositoryID: root),
      .currentBinding(localRepositoryID: root),
      .repository(localRepositoryID: root, repositoryID: repo),
      .current(localRepositoryID: root, identity: try currentIdentity(base: repo, head: repo, local: "a", remote: "b")),
      .list(localRepositoryID: root, repositoryID: repo, selection: .init(filter: .open)),
      .checks(localRepositoryID: root, repositoryID: repo),
    ]
    for key in keys {
      try first.saveQuery("first", for: key)
      #expect(try second.loadQuery(String.self, for: key) == nil)
      try second.saveQuery("second", for: key)
      #expect(try second.loadQuery(String.self, for: key)?.value == "second")
    }

    let restarted = GitHubCacheStore(database: database, installationID: "first", ttl: 60)
    for key in keys {
      #expect(try restarted.loadQuery(String.self, for: key)?.value == "first")
    }
  }

  @Test
  func bindingKeyRoundTripsRepositoryIdentityByCanonicalLocalRoot() throws {
    let store = GitHubCacheStore(
      database: try StorageTestFixture.migratedDatabase(), installationID: "owner", ttl: 60)
    let repositoryID = try repository("one/repo")
    try store.saveQuery(
      repositoryID, for: .binding(localRepositoryRoot: "/repo/./"))

    #expect(
      try store.loadQuery(
        GitHubRepositoryID.self, for: .binding(localRepositoryRoot: "/repo"))?.value
        == repositoryID)
    #expect(
      try store.loadQuery(
        GitHubRepositoryID.self, for: .binding(localRepositoryRoot: "/other")) == nil)
  }

  @Test
  func queryKeysSeparateRepositoryNamespaceAndFilter() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = GitHubCacheStore(
      database: database, installationID: "owner", ttl: 60, clock: { Date(timeIntervalSince1970: 100) })
    let first = try repository("one/repo")
    let second = try repository("two/repo")

    try store.saveQuery(
      Payload(value: "open"),
      for: .list(
        localRepositoryRoot: "/repo", repositoryID: first,
        selection: GitHubPullRequestListSelection(filter: .open)))
    try store.saveQuery(
      Payload(value: "closed"),
      for: .list(
        localRepositoryRoot: "/repo", repositoryID: first,
        selection: GitHubPullRequestListSelection(filter: .closed)))
    try store.saveQuery(
      Payload(value: "other"),
      for: .list(
        localRepositoryRoot: "/repo", repositoryID: second,
        selection: GitHubPullRequestListSelection(filter: .open)))

    #expect(
      try store.loadQuery(
        Payload.self,
        for: .list(
          localRepositoryRoot: "/repo", repositoryID: first,
          selection: GitHubPullRequestListSelection(filter: .open)))?
        .value == Payload(value: "open"))
    #expect(
      try store.loadQuery(
        Payload.self,
        for: .list(
          localRepositoryRoot: "/repo", repositoryID: first,
          selection: GitHubPullRequestListSelection(filter: .closed))
      )?.value == Payload(value: "closed"))
    #expect(
      try store.loadQuery(
        Payload.self,
        for: .list(
          localRepositoryRoot: "/repo", repositoryID: second,
          selection: GitHubPullRequestListSelection(filter: .open)))?
        .value == Payload(value: "other"))
  }

  @Test
  func checksRoundTripAndExpireWithTheirRepository() throws {
    let store = GitHubCacheStore(
      database: try StorageTestFixture.migratedDatabase(), installationID: "owner", ttl: 60)
    let root = GitRepositoryID(serverCanonicalRoot: "/repo")
    let first = try repository("one/repo")
    let second = try repository("two/repo")
    let checks = [
      try GitHubPullRequestID(repositoryID: first, number: 7): GitHubCheckSummary(
        counts: try GitHubCheckCounts(fail: 1),
        headObjectID: try GitObjectID(String(repeating: "a", count: 40)), mergeState: .blocked)
    ]
    let load: (GitHubRepositoryID) throws -> [GitHubPullRequestID: GitHubCheckSummary]? = {
      try store.loadQuery(
        [GitHubPullRequestID: GitHubCheckSummary].self,
        for: .checks(localRepositoryID: root, repositoryID: $0))?.value
    }
    try store.saveQuery(checks, for: .checks(localRepositoryID: root, repositoryID: first))
    try store.saveQuery(checks, for: .checks(localRepositoryID: root, repositoryID: second))
    #expect(try load(first) == checks)

    try store.expirePullRequests(repositoryID: first)
    #expect(try load(first) == nil)
    #expect(try load(second) == checks)
  }

  @Test
  func ttlBoundaryAndZeroTTLAreStaleButRetained() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let key = GitHubCacheQueryKey.repository(
      localRepositoryRoot: "/repo", repositoryID: try repository("one/repo"))
    let store = GitHubCacheStore(
      database: database, installationID: "owner", ttl: 10, clock: { Date(timeIntervalSince1970: 100) })
    try store.saveQuery(Payload(value: "lkg"), for: key)

    let boundary = GitHubCacheStore(
      database: database, installationID: "owner", ttl: 10, clock: { Date(timeIntervalSince1970: 110) })
    #expect(try boundary.loadQuery(Payload.self, for: key)?.freshness == .stale)

    let zero = GitHubCacheStore(
      database: database, installationID: "owner", ttl: 0, clock: { Date(timeIntervalSince1970: 110) })
    try zero.saveQuery(Payload(value: "zero"), for: key)
    #expect(try zero.loadQuery(Payload.self, for: key)?.freshness == .stale)
  }

  @Test
  func corruptOrUnknownQueryEnvelopeBecomesMissAndIsDeleted() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let key = GitHubCacheQueryKey.repository(
      localRepositoryRoot: "/repo", repositoryID: try repository("one/repo"))
    let store = GitHubCacheStore(database: database, installationID: "owner", ttl: 10)
    try database.queue.write { db in
      try db.execute(
        sql: "INSERT INTO github_cache VALUES (?, ?, ?, ?)",
        arguments: [
          key.storageKey(installationID: "owner"), #"{"version":99,"payload":{"value":"bad"}}"#, "9999-12-31T23:59:59.000Z",
          "2026-01-01T00:00:00.000Z",
        ])
    }

    #expect(try store.loadQuery(Payload.self, for: key) == nil)
    let count = try database.queue.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM github_cache")
    }
    #expect(count == 0)
  }

  @Test
  func malformedQueryPayloadBecomesMissAndIsDeleted() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let key = GitHubCacheQueryKey.repository(
      localRepositoryRoot: "/repo", repositoryID: try repository("one/repo"))
    let store = GitHubCacheStore(database: database, installationID: "owner", ttl: 10)
    try database.queue.write { db in
      try db.execute(
        sql: "INSERT INTO github_cache VALUES (?, ?, ?, ?)",
        arguments: [
          key.storageKey(installationID: "owner"), #"{"version":1,"payload":{"unexpected":true}}"#,
          "9999-12-31T23:59:59.000Z", "2026-01-01T00:00:00.000Z",
        ])
    }

    #expect(try store.loadQuery(Payload.self, for: key) == nil)
    let count = try database.queue.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM github_cache")
    }
    #expect(count == 0)
  }

  @Test
  func unresolvedRoundTripReplacementAndDeletionIgnoreTTL() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = GitHubCacheStore(
      database: database, installationID: "owner", ttl: 0, clock: { Date(timeIntervalSince1970: 100) })
    let first = try unresolved(operationID: "first")
    let second = try unresolved(operationID: "second")
    try store.saveUnresolved(first)
    try store.saveUnresolved(second)
    let storedPayload = try database.queue.read { db in
      try String.fetchOne(
        db, sql: "SELECT payload FROM github_cache WHERE cache_key LIKE ?",
        arguments: ["github:unresolved:v1:%"])
    }
    for forbidden in [
      "title", "body", "token", "stdout", "stderr", "rawOutput", "processHandle",
    ] {
      #expect(storedPayload?.contains(forbidden) == false)
    }
    let later = GitHubCacheStore(
      database: database, installationID: "owner", ttl: 0, clock: { Date(timeIntervalSince1970: 1_000_000) })
    #expect(try later.loadUnresolved() == [second])
    try store.deleteUnresolved(repositoryID: second.repositoryID)
    #expect(try store.loadUnresolved().isEmpty)
  }

  @Test
  func unresolvedCacheRoundTripsDeferredQueueMethod() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = GitHubCacheStore(database: database, installationID: "owner", ttl: 0)
    let base = try repository("base/repo")
    let fork = try repository("fork/repo")
    let record = try GitHubDurableUnresolvedMutation(
      operationID: "deferred-squash", kind: .merge,
      target: .merge(
        GitHubPullRequestID(repositoryID: base, number: 4),
        head: GitHubHeadRefIdentity(
          repositoryID: fork, fullRef: "refs/heads/topic",
          objectID: GitObjectID(String(repeating: "a", count: 40)))),
      intendedConsequence: .merge(.deferred(method: .squash)))

    try store.saveUnresolved(record)

    #expect(try store.loadUnresolved() == [record])
  }

  @Test
  func corruptUnresolvedRecordFailsClosedWithoutDeletingIt() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = GitHubCacheStore(database: database, installationID: "owner", ttl: 10)
    try database.queue.write { db in
      try db.execute(
        sql: "INSERT INTO github_cache VALUES (?, ?, ?, ?)",
        arguments: [
          "github:unresolved:v1:github.com/base/repo", "not-json", "9999-12-31T23:59:59.000Z",
          "2026-01-01T00:00:00.000Z",
        ])
    }

    #expect(throws: GitHubCacheStoreError.self) { try store.loadUnresolved() }
    let count = try database.queue.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM github_cache")
    }
    #expect(count == 1)
  }

  @Test
  func unknownVersionUnresolvedRecordFailsClosedWithoutDeletingIt() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = GitHubCacheStore(database: database, installationID: "owner", ttl: 10)
    let record = try unresolved(operationID: "future")
    let payload = try JSONEncoder().encode(VersionedPayload(version: 99, payload: record))
    try database.queue.write { db in
      try db.execute(
        sql: "INSERT INTO github_cache VALUES (?, ?, ?, ?)",
        arguments: [
          "github:unresolved:v1:github.com/base/repo", String(decoding: payload, as: UTF8.self),
          "9999-12-31T23:59:59.000Z", "2026-01-01T00:00:00.000Z",
        ])
    }

    #expect(throws: GitHubCacheStoreError.self) { try store.loadUnresolved() }
    let count = try database.queue.read { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM github_cache")
    }
    #expect(count == 1)
  }

  @Test
  func currentKeysIncludeExactLocalAndRemoteHeadIdentity() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = GitHubCacheStore(database: database, installationID: "owner", ttl: 60)
    let base = try repository("base/repo")
    let fork = try repository("fork/repo")
    let first = try currentIdentity(base: base, head: fork, local: "a", remote: "b")
    let second = try currentIdentity(base: base, head: fork, local: "c", remote: "b")
    let third = try currentIdentity(base: base, head: base, local: "a", remote: "b")

    try store.saveQuery(
      Payload(value: "first"), for: .current(localRepositoryRoot: "/repo", identity: first))
    try store.saveQuery(
      Payload(value: "second"), for: .current(localRepositoryRoot: "/repo", identity: second))
    try store.saveQuery(
      Payload(value: "third"), for: .current(localRepositoryRoot: "/repo", identity: third))

    #expect(
      try store.loadQuery(
        Payload.self, for: .current(localRepositoryRoot: "/repo", identity: first))?.value
        == Payload(value: "first"))
    #expect(
      try store.loadQuery(
        Payload.self, for: .current(localRepositoryRoot: "/repo", identity: second))?.value
        == Payload(value: "second"))
    #expect(
      try store.loadQuery(
        Payload.self, for: .current(localRepositoryRoot: "/repo", identity: third))?.value
        == Payload(value: "third"))
  }

  @Test
  func queryOverwriteAtomicallyReplacesOneRow() throws {
    let database = try StorageTestFixture.migratedDatabase()
    let store = GitHubCacheStore(database: database, installationID: "owner", ttl: 60)
    let key = GitHubCacheQueryKey.repository(
      localRepositoryRoot: "/repo", repositoryID: try repository("base/repo"))
    try store.saveQuery(Payload(value: "old"), for: key)
    try store.saveQuery(Payload(value: "new"), for: key)

    #expect(try store.loadQuery(Payload.self, for: key)?.value == Payload(value: "new"))
    let count = try database.queue.read { db in
      try Int.fetchOne(
        db, sql: "SELECT COUNT(*) FROM github_cache WHERE cache_key = ?",
        arguments: [key.storageKey(installationID: "owner")])
    }
    #expect(count == 1)
  }

  private func repository(_ name: String) throws -> GitHubRepositoryID {
    try GitHubRepositoryID(host: "github.com", nameWithOwner: name)
  }

  private func unresolved(operationID: String) throws -> GitHubDurableUnresolvedMutation {
    let id = try GitHubPullRequestID(repositoryID: repository("base/repo"), number: 4)
    return try GitHubDurableUnresolvedMutation(
      operationID: operationID, kind: .close, target: .pullRequest(id),
      intendedConsequence: .close)
  }

  private func currentIdentity(
    base: GitHubRepositoryID, head: GitHubRepositoryID, local: Character, remote: Character
  ) throws -> GitHubCurrentBranchQueryIdentity {
    try GitHubCurrentBranchQueryIdentity(
      repositoryID: base, localFullRef: "refs/heads/topic",
      localHeadObjectID: GitObjectID(String(repeating: local, count: 40)),
      head: GitHubHeadRefIdentity(
        repositoryID: head, fullRef: "refs/heads/topic",
        objectID: GitObjectID(String(repeating: remote, count: 40))),
      generation: 1)
  }
}

private struct VersionedPayload<Value: Codable>: Codable {
  let version: Int
  let payload: Value
}
