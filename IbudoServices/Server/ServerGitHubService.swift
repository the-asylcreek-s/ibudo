import Foundation
import IbudoCore

public struct ServerGitHubService: Sendable {
  public enum Failure: Error, Equatable, Sendable {
    case upgradeRequired
    case unconfirmed(owner: ServerIdentity, operationID: String)
  }

  public static let listMethods: Set<String> = [
    "github.pr.repository", "github.pr.list", "github.pr.current",
    "github.pr.detail", "github.pr.checks", "github.pr.head",
  ]

  public static let journalMethods: Set<String> = [
    "github.mutation.begin", "github.mutation.progress", "github.mutation.complete",
    "github.mutation.listUnfinished", "github.mutation.recover",
  ]
  public static let recoveryMethods: Set<String> = [
    "github.mutation.listUnfinished", "github.mutation.recover",
  ]
  public static let mutationMethods = journalMethods.subtracting(["github.mutation.recover"])
  private let client: ServerServiceClient
  private let methods: Set<String>
  private let isForwarded: Bool
  private let binding: ServerGitRepositoryBinding
  private let rebind: @Sendable (ServerIdentity) async throws -> ServerGitRepositoryBinding

  init(
    client: ServerServiceClient, handshake: ServerHandshake, binding: ServerGitRepositoryBinding,
    isForwarded: Bool = false, rebind: @escaping @Sendable (ServerIdentity) async throws -> ServerGitRepositoryBinding
  ) {
    self.client = client
    self.methods = Set(handshake.info.methods)
    self.isForwarded = isForwarded
    self.binding = binding
    self.rebind = rebind
  }

  public static func local(
    git: ServerGitService, repositoryID: GitRepositoryID
  ) async throws -> Self {
    let initial = try await git.binding(for: repositoryID)
    let handshake = try await git.client.handshake(expectedServerID: initial.identity.serverID)
    let pinned = try git.client.pinLocalOwner(handshake)
    let discovery = ServerGitService(client: pinned)
    return Self(client: pinned, handshake: handshake, binding: initial) { epoch in
      if let cached = discovery.cachedBinding(for: repositoryID), cached.identity == epoch {
        return cached
      }
      let bindings = try await discovery.discover(path: repositoryID.root)
      guard let current = bindings.first(where: { $0.repositoryID == repositoryID }) else {
        throw GitRemoteTransportError.invalidRepository
      }
      return current
    }
  }

  public static func forwarded(
    client: ServerServiceClient, handshake: ServerHandshake, binding: ServerGitRepositoryBinding
  ) throws -> Self {
    guard binding.identity == handshake.cursor.identity else {
      throw ServerServiceError.staleIdentity
    }
    return Self(
      client: try client.bound(to: binding.identity), handshake: handshake, binding: binding,
      isForwarded: true,
      rebind: { _ in throw ServerServiceError.staleIdentity })
  }

  var ownerIdentity: ServerIdentity { client.pinnedLocalOwnerIdentity ?? binding.identity }

  public func requireJournal() throws {
    let required = isForwarded ? Self.mutationMethods : Self.journalMethods
    guard required.isSubset(of: methods) else { throw Failure.upgradeRequired }
  }

  public func read<Value: Decodable & Sendable>(
    _ read: ServerGitHubRead, returning: Value.Type = Value.self
  ) async throws -> ServerGitHubReadResult<Value> {
    let method = "github.pr." + read.method
    guard methods.contains(method) else { throw ServerServiceError.unsupported }
    return try await withBinding { scope, identity in
      try await client.execute(
        method: method, payload: ServerGitHubReadPayload(scope: scope, read: read),
        identity: identity, timeout: 30
      ).value
    }
  }

  public func begin(
    _ intent: ServerGitHubMutation, repository: GitHubRepositoryID, operationID: String
  ) async throws -> ServerGitHubMutationStatus {
    try requireJournal()
    let method = "github.mutation.begin"
    do {
      return try await withBinding(operationID: operationID) { scope, identity in
        let payload = ServerGitHubBeginPayload(scope: scope, repository: repository, intent: intent)
        let status: ServerGitHubMutationStatus
        do {
          status = try await client.execute(
            method: method, payload: payload, identity: identity, timeout: 30
          ).value
        } catch ServerServiceError.tooLarge {
          guard case .create = intent else { throw ServerServiceError.tooLarge }
          status = try await SSHProfileExchange(client: client, identity: identity)
            .execute(method: method, payload: payload, returning: ServerGitHubMutationStatus.self)
            .value
        }
        return try status.validating(operationID)
      }
    } catch ServerServiceError.remote(let code, _) where code == "unsupported_method" {
      throw Failure.upgradeRequired
    } catch ServerServiceError.remote(let code, let message) where code != "storage_unavailable" {
      throw ServerServiceError.remote(code: code, message: message)
    } catch ServerServiceError.tooLarge {
      throw ServerServiceError.tooLarge
    } catch {
      // The worker owns the operation once admitted. Check the same receipt even
      // when the submission task was cancelled while receiving its reply.
      if let receipt = await Task.detached(operation: {
        try? await complete(operationID)
      }).value {
        return receipt
      }
      throw Failure.unconfirmed(owner: ownerIdentity, operationID: operationID)
    }
  }

  public func progress(_ operationID: String) async throws -> ServerGitHubMutationStatus {
    try await status("progress", operationID: operationID)
  }

  public func complete(_ operationID: String) async throws -> ServerGitHubMutationStatus {
    try await status("complete", operationID: operationID)
  }

  public func recover(_ operationID: String) async throws -> ServerGitHubMutationStatus {
    try await status("recover", operationID: operationID)
  }

  public func listUnfinished() async throws -> [ServerGitHubMutationStatus] {
    try requireJournalMethod("github.mutation.listUnfinished")
    return try await withBinding { scope, identity in
      let result: ServerServiceResult<Unfinished> = try await client.execute(
        method: "github.mutation.listUnfinished", payload: scope, identity: identity, timeout: 30)
      return result.value.operations
    }
  }

  private struct Unfinished: Decodable, Sendable {
    let operations: [ServerGitHubMutationStatus]
  }

  private func status(_ method: String, operationID: String) async throws
    -> ServerGitHubMutationStatus
  {
    try requireJournalMethod("github.mutation." + method)
    return try await withBinding(operationID: operationID) { scope, identity in
      let result: ServerServiceResult<ServerGitHubMutationStatus> = try await client.execute(
        method: "github.mutation." + method, payload: scope, identity: identity, timeout: 30)
      return try result.value.validating(operationID)
    }
  }

  private func requireJournalMethod(_ method: String) throws {
    if isForwarded {
      guard methods.contains(method) else { throw Failure.upgradeRequired }
    } else {
      try requireJournal()
    }
  }

  private func withBinding<Value: Sendable>(
    operationID: String? = nil,
    perform: (ServerGitHubScope, ServerIdentity) async throws -> Value
  ) async throws -> Value {
    try await client.withLocalOwnerEpoch(binding.identity) { identity in
      let current = identity == binding.identity ? binding : try await rebind(identity)
      guard current.identity == identity, current.repositoryID == binding.repositoryID else {
        throw ServerServiceError.staleIdentity
      }
      return try await perform(
        ServerGitHubScope(
          root: current.repository.root, repository: current.repository.token,
          operationID: operationID),
        identity)
    }
  }
}
