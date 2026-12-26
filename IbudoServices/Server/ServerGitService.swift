import Foundation
import IbudoCore

public final class ServerGitService: @unchecked Sendable {
  let client: ServerServiceClient
  let owner = UUID().uuidString
  let sshConnection: ServerSSHGitConnection?
  /// What an SSH repository's watch leaves out, read for every poll; nil for a local repository.
  let sshWatchNoise: (@Sendable () async -> [String])?
  private let lock = NSLock()
  private var identity: ServerIdentity?
  private let maximumBindings = 4096
  private var repositories: [GitRepositoryID: ServerGitRepositoryBinding] = [:]

  public init(client: ServerServiceClient) {
    self.client = client
    sshConnection = nil
    sshWatchNoise = nil
  }

  init(
    client: ServerServiceClient, sshConnection: ServerSSHGitConnection,
    watchNoise: @escaping @Sendable () async -> [String]
  ) {
    self.client = client
    self.sshConnection = sshConnection
    sshWatchNoise = watchNoise
  }

  func execute<Payload: Encodable & Sendable, Value: Decodable & Sendable>(
    method: String, payload: Payload, identity: ServerIdentity, timeout: TimeInterval = 5,
    returning: Value.Type = Value.self
  ) async throws -> ServerServiceResult<Value> {
    if let sshConnection {
      guard identity == sshConnection.resource.owner else { throw ServerServiceError.staleIdentity }
      return try await client.execute(
        method: "ssh." + method,
        payload: ServerSSHGitRequest(connection: sshConnection, operation: payload),
        identity: identity, timeout: timeout, returning: returning)
    }
    return try await client.execute(
      method: method, payload: payload, identity: identity, timeout: timeout, returning: returning)
  }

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

  /// The app replaced its server. Bindings to the old one must stop looking current
  /// before a refresh sends them, because the new server only rejects them.
  public func forgetServer() {
    lock.withLock {
      identity = nil
      repositories.removeAll()
    }
  }

  func cachedBinding(for repositoryID: GitRepositoryID) -> ServerGitRepositoryBinding? {
    lock.withLock {
      guard let binding = repositories[repositoryID], binding.identity == identity else {
        return nil
      }
      return binding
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
    try await discoverResult(path: path).bindings
  }

  func discoverResponse(path: String) async throws -> GitRemoteResponse {
    try await discoverResult(path: path).response
  }

  private func discoverResult(path: String) async throws -> (
    response: GitRemoteResponse, bindings: [ServerGitRepositoryBinding]
  ) {
    let handshake = try await client.handshake(
      expectedServerID: sshConnection?.resource.owner.serverID)
    if let sshConnection, handshake.cursor.identity != sshConnection.resource.owner {
      throw ServerServiceError.staleIdentity
    }
    guard
      handshake.info.methods.contains(
        sshConnection == nil ? "git.command.start" : "ssh.git.command.start")
    else {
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
    if response.result.code == "missing_git" { throw GitRemoteTransportError.missingGit }
    guard response.result.exitCode == 0 else { throw GitRemoteTransportError.unavailable }
    let bindings = (response.result.repositories ?? []).map {
      ServerGitRepositoryBinding(identity: identity, repository: $0)
    }
    try lock.withLock {
      guard self.identity == identity else { throw GitRemoteTransportError.staleContext }
      let newIDs = Set(bindings.map(\.repositoryID)).subtracting(repositories.keys)
      guard newIDs.count <= maximumBindings - repositories.count else {
        throw GitRemoteTransportError.tooLarge
      }
      for binding in bindings { repositories[binding.repositoryID] = binding }
    }
    return (response, bindings)
  }

  public func performGit(
    _ request: GitRemoteRequest, binding: ServerGitRepositoryBinding, input: Data,
    onStart: @escaping @Sendable () -> Void
  ) async throws -> GitRemoteResponse {
    guard isCurrent(binding), request.repository == binding.repository.token,
      request.root == binding.repository.root
    else { throw GitRemoteTransportError.staleContext }
    guard request.githubContext != nil, ServerGitOperationScope.current == nil else {
      return try await performGit(
        request, identity: binding.identity, input: input, onStart: onStart)
    }
    // The server wants a lease for every command that can use GitHub credentials. It refuses an
    // SSH request that names a purpose.
    let scope = ServerGitOperationScope(
      service: self, binding: binding, operationID: UUID().uuidString,
      purpose: sshConnection == nil ? GitHubEnvironmentScope.LeasePurpose.read.rawValue : nil)
    do {
      let response = try await ServerGitOperationScope.$current.withValue(scope) {
        try await performGit(request, identity: binding.identity, input: input, onStart: onStart)
      }
      await scope.end()
      return response
    } catch {
      await scope.end()
      throw error
    }
  }

  private func performGit(
    _ request: GitRemoteRequest, identity: ServerIdentity, input: Data,
    onStart: @escaping @Sendable () -> Void
  ) async throws -> GitRemoteResponse {
    // The server retains at most 64 MiB per stream, including unlimited caller requests.
    let streamLimit: UInt64 = 64 * 1024 * 1024
    var request = request
    request.stdoutLimit = request.stdoutLimit.map { min($0, streamLimit) }
    request.stderrLimit = request.stderrLimit.map { min($0, streamLimit) }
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
