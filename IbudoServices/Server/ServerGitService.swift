import Foundation
import IbudoCore

public final class ServerGitService: @unchecked Sendable {
  let client: ServerServiceClient
  let owner = UUID().uuidString
  private let lock = NSLock()
  private var identity: ServerIdentity?
  private var repositories: [GitRepositoryID: ServerGitRepositoryBinding] = [:]

  public init(client: ServerServiceClient) { self.client = client }

  public func isCurrent(_ binding: ServerGitRepositoryBinding) -> Bool {
    lock.withLock { identity == binding.identity && repositories[binding.repositoryID] == binding }
  }

  public func hasCurrentBinding(for repositoryID: GitRepositoryID) -> Bool {
    lock.withLock { repositories[repositoryID]?.identity == identity && identity != nil }
  }

  func invalidate(_ expected: ServerIdentity) {
    lock.withLock {
      if identity == expected {
        identity = nil
        repositories.removeAll()
      }
    }
  }

  public func binding(for repositoryID: GitRepositoryID) async throws -> ServerGitRepositoryBinding
  {
    if let cached = lock.withLock({ repositories[repositoryID] }), isCurrent(cached) {
      return cached
    }
    guard repositoryID.endpoint == .local else { throw GitRemoteTransportError.invalidRepository }
    let discovered = try await discover(path: repositoryID.root)
    guard let binding = discovered.first(where: { $0.repositoryID == repositoryID }) else {
      throw GitRemoteTransportError.invalidRepository
    }
    return binding
  }

  public func discover(path: String) async throws -> [ServerGitRepositoryBinding] {
    let handshake = try await client.handshake()
    guard handshake.info.methods.contains("git.command.start") else {
      throw ServerServiceError.unsupported
    }
    let identity = handshake.cursor.identity
    lock.withLock {
      if self.identity != identity { repositories.removeAll() }
      self.identity = identity
    }
    var request = GitRemoteRequest(method: .discover)
    request.cwd = path
    let response = try await performGit(request, identity: identity, input: Data(), onStart: {})
    guard response.result.exitCode == 0 else { throw GitRemoteTransportError.unavailable }
    let bindings = (response.result.repositories ?? []).map {
      ServerGitRepositoryBinding(identity: identity, repository: $0)
    }
    try lock.withLock {
      guard self.identity == identity else { throw GitRemoteTransportError.staleContext }
      for binding in bindings { repositories[binding.repositoryID] = binding }
    }
    return bindings
  }

  public func performGit(
    _ request: GitRemoteRequest, binding: ServerGitRepositoryBinding, input: Data,
    onStart: @escaping @Sendable () -> Void
  ) async throws -> GitRemoteResponse {
    guard isCurrent(binding), request.repository == binding.repository.token,
      request.root == binding.repository.root
    else { throw GitRemoteTransportError.staleContext }
    return try await performGit(request, identity: binding.identity, input: input, onStart: onStart)
  }

  private func performGit(
    _ request: GitRemoteRequest, identity: ServerIdentity, input: Data,
    onStart: @escaping @Sendable () -> Void
  ) async throws -> GitRemoteResponse {
    let response: CommandOutput<GitRemoteResult> = try await command(
      request, identity: identity, repository: request.repository ?? "", root: request.root ?? "",
      input: input, onStart: onStart)
    var result = response.result
    if !response.data.isEmpty { result.data = response.data }
    return GitRemoteResponse(result: result, stdout: response.stdout, stderr: response.stderr)
  }

  func performGitHub(
    _ request: GitHubRemoteRequest, binding: ServerGitRepositoryBinding, input: Data
  )
    async throws -> GitHubRemoteResponse
  {
    guard isCurrent(binding) else { throw GitRemoteTransportError.staleContext }
    let response: CommandOutput<GitHubRemoteResult> = try await command(
      request, identity: binding.identity, repository: binding.repository.token,
      root: binding.repository.root,
      input: input, onStart: {})
    return GitHubRemoteResponse(result: response.result, body: response.stdout)
  }
}
