import Foundation
import IbudoCore

/// The viewer keeps only repository aliases and receipts. The server owns Git and authentication.
public actor ServerSSHGitTransport: GitRemoteTransporting, GitHubRemoteTransporting,
  GitRepositoryWatchStarting
{
  private let service: ServerSSHService
  private let git: ServerGitService
  private let connection: ServerSSHGitConnection
  private let receipt: GitRemoteExecutionReceipt
  /// A context that only reads has no scope: each of its git commands takes the lease by itself.
  private var githubScopes: [String: (ServerGitRepositoryBinding, ServerGitOperationScope?)] = [:]
  private var uncertain = false
  /// Reads in a burst (status, diff, ls-files) trust one connection check for this long. The
  /// server still rejects a replaced helper session, and any failure forces a fresh check.
  private let validationFreshness: Duration
  private var lastValidated: ContinuousClock.Instant?
  /// Negotiation cannot change inside one helper session, so a positive answer is kept until the
  /// capture is invalidated.
  private var gitHubSupported = false

  public init(
    service: ServerSSHService, connection: ServerSSHGitConnection,
    receipt: GitRemoteExecutionReceipt, validationFreshness: Duration = .seconds(2),
    watchNoise: @escaping @Sendable () async -> [String]
  ) {
    self.validationFreshness = validationFreshness
    self.service = service
    self.connection = connection
    self.receipt = receipt
    git = ServerGitService(
      client: service.client, sshConnection: connection, watchNoise: watchNoise)
  }

  public func performGit(
    _ request: GitRemoteRequest, receipt: GitRemoteExecutionReceipt,
    input: Data, onStart: @escaping @Sendable () -> Void
  ) async throws -> GitRemoteResponse {
    let readOnly = isReadOnly(request)
    try await validate(receipt, allowFresh: readOnly && request.method != .discover)
    guard input.count == (request.inputBytes ?? 0) else { throw GitRemoteTransportError.tooLarge }
    if request.method == .discover {
      guard input.isEmpty, request.cwd == (receipt.repositoryRoot ?? receipt.terminalTarget.path)
      else { throw GitRemoteTransportError.staleContext }
      let response = try await git.discoverResponse(path: request.cwd ?? "/")
      try await validate(receipt)
      return response
    }
    let binding = try await binding(
      repository: request.repository, root: request.root, receipt: receipt)
    let scope: ServerGitOperationScope?
    let retained: Bool
    if let context = request.githubContext {
      guard let existing = githubScopes[context], existing.0 == binding else {
        throw GitRemoteTransportError.staleContext
      }
      scope = existing.1
      retained = true
    } else if isReadOnly(request) {
      // Owner-approved reads can run while a checkout holds its workflow lease.
      scope = nil
      retained = false
    } else {
      scope = ServerGitOperationScope(
        service: git, binding: binding, operationID: UUID().uuidString)
      retained = false
    }
    do {
      let response = try await ServerGitOperationScope.$current.withValue(scope) {
        try await git.performGit(request, binding: binding, input: input, onStart: onStart)
      }
      if response.result.code == "interrupted" {
        throw GitRemoteTransportError.interrupted(
          didStart: response.result.didStart, dispatched: true)
      }
      if !retained { await scope?.end() }
      // Reads were checked before dispatch and the server rejects stale sessions itself.
      if !readOnly {
        do { try await validate(receipt) } catch {
          throw GitRemoteTransportError.interrupted(
            didStart: response.result.didStart, dispatched: true)
        }
      }
      return response
    } catch {
      if !readOnly {
        await recordUncertainty(error)
      } else {
        // Re-check the connection: a lost helper must still poison the capture.
        lastValidated = nil
        _ = try? await validate(receipt)
      }
      if !retained { await scope?.end() }
      throw error
    }
  }

  /// Follows the repository on its host through the owner's helper, with the signals a local watch gives. The
  /// owner rejects a replaced helper session itself, and a host that cannot watch ends the start as unsupported.
  public func startWatching(
    _ repositoryID: GitRepositoryID, scope: GitRepositoryWatchScope
  ) async -> any GitRepositoryWatchSubscription {
    // The owner's bindings are keyed by the canonical root, not the coordinator's endpoint.
    guard !uncertain, case .ssh = repositoryID.endpoint else {
      return FailedGitRepositoryWatchSubscription(diagnosticCode: gitWatchUnavailableCode)
    }
    return await git.startWatching(GitRepositoryID(serverCanonicalRoot: repositoryID.root), scope: scope)
  }

  public func supportsGitHub(receipt: GitRemoteExecutionReceipt) async -> Bool {
    do {
      return try await gitHubCapability(receipt: receipt)
    } catch { return false }
  }

  private func gitHubCapability(receipt: GitRemoteExecutionReceipt) async throws -> Bool {
    try await validate(receipt, allowFresh: gitHubSupported)
    if gitHubSupported { return true }
    let response = try await service.client.execute(
      method: "ssh.git.capabilities",
      payload: ServerSSHGitRequest(connection: connection, operation: EmptyGitOperation()),
      identity: connection.resource.owner, timeout: 30, returning: ServerSSHGitCapabilities.self)
    try await validate(receipt)
    gitHubSupported = response.value.capabilities.contains("github.http")
    return gitHubSupported
  }

  public func performGitHub(
    _ request: GitHubRemoteRequest, receipt: GitRemoteExecutionReceipt, input: Data
  ) async throws -> GitHubRemoteResponse {
    guard try await gitHubCapability(receipt: receipt) else {
      throw GitRemoteTransportError.unavailable
    }
    guard input.count <= 1_048_576, input.count == (request.inputBytes ?? 0),
      (request.responseLimit ?? 0) >= 0, (request.responseLimit ?? 0) <= 8_388_608
    else { throw GitRemoteTransportError.tooLarge }
    let binding = try await binding(
      repository: request.repository, root: request.root, receipt: receipt)
    let scope: ServerGitOperationScope?
    if request.method == .begin {
      scope =
        GitHubEnvironmentScope.current?.isRead == true
        ? nil
        : ServerGitOperationScope(
          service: git, binding: binding, operationID: UUID().uuidString)
    } else {
      guard let context = request.context, let existing = githubScopes[context],
        existing.0 == binding
      else { throw GitRemoteTransportError.staleContext }
      scope = existing.1
    }
    do {
      let response = try await ServerGitOperationScope.$current.withValue(scope) {
        try await git.performGitHub(request, binding: binding, input: input)
      }
      if response.result.outcome == "uncertain" {
        throw GitRemoteTransportError.interrupted(didStart: false, dispatched: true)
      }
      do { try await validate(receipt) } catch {
        throw GitRemoteTransportError.interrupted(didStart: false, dispatched: true)
      }
      if request.method == .begin {
        if let context = response.result.context {
          githubScopes[context] = (binding, scope)
        } else {
          await scope?.end()
        }
      } else if request.method == .end, let context = request.context {
        githubScopes[context] = nil
        await scope?.end()
      }
      return response
    } catch {
      if !isReadOnly(request) {
        await recordUncertainty(error)
      }
      if request.method == .begin { await scope?.end() }
      if request.method == .end, let context = request.context {
        githubScopes[context] = nil
        await scope?.end()
      }
      throw error
    }
  }

  private func validate(_ candidate: GitRemoteExecutionReceipt, allowFresh: Bool = false)
    async throws
  {
    do {
      guard !uncertain, receipt.hasSameConnection(as: candidate),
        candidate.terminalTarget.remoteCapabilitySessionID == connection.sessionID
      else { throw GitRemoteTransportError.staleContext }
      if allowFresh, let lastValidated,
        lastValidated.duration(to: .now) < validationFreshness
      {
        return
      }
      let snapshot = try await service.connection(connection.resource)
      guard !uncertain, snapshot.state == .connected, !snapshot.closed,
        snapshot.helper?.state == "ready", snapshot.helper?.sessionID == connection.sessionID
      else { throw GitRemoteTransportError.staleContext }
      lastValidated = .now
    } catch {
      if error is CancellationError { throw error }
      if let serviceError = error as? ServerServiceError {
        switch serviceError {
        case .timeout, .disconnected, .transport:
          // A failed preflight read does not change the captured connection.
          throw error
        default: break
        }
      }
      poison()
      await endScopes()
      throw error
    }
  }

  private func poison() {
    uncertain = true
    lastValidated = nil
    gitHubSupported = false
  }

  private func binding(
    repository: String?, root: String?, receipt: GitRemoteExecutionReceipt
  ) async throws -> ServerGitRepositoryBinding {
    guard let repository, let root, receipt.repositoryRoot == nil || receipt.repositoryRoot == root
    else {
      throw GitRemoteTransportError.invalidRepository
    }
    guard let binding = git.cachedBinding(for: GitRepositoryID(serverCanonicalRoot: root)),
      binding.repository.token == repository, binding.repository.root == root
    else {
      throw GitRemoteTransportError.invalidRepository
    }
    return binding
  }

  private func recordUncertainty(_ error: Error) async {
    if case GitRemoteTransportError.interrupted(_, dispatched: true) = error {
      poison()
      await endScopes()
    }
  }

  private func isReadOnly(_ request: GitRemoteRequest) -> Bool {
    switch request.method {
    case .discover, .read, .stat, .markerStat, .conflictRead: return true
    case .replace, .conflictStage: return false
    case .run:
      var arguments = request.arguments ?? []
      if arguments.first == "--literal-pathspecs" { arguments.removeFirst() }
      guard let command = arguments.first else { return false }
      // Match the owner's known read commands; unknown shapes retain mutation uncertainty.
      switch command {
      case "ls-files", "check-attr", "rev-parse", "status", "for-each-ref", "rev-list", "log",
        "diff", "cat-file", "show-ref", "check-ref-format", "merge-base", "ls-remote":
        return true
      case "config":
        return arguments.count == 3 && arguments[1] == "--get"
          && arguments[2].hasPrefix("remote.") && arguments[2].hasSuffix(".gh-resolved")
      case "remote":
        return arguments.count == 1 || arguments == ["remote", "-v"]
          || arguments.dropFirst().first == "get-url"
      case "stash":
        return arguments.dropFirst().first == "list" || arguments.dropFirst().first == "show"
      case "symbolic-ref":
        return arguments.count >= 2 && arguments.last?.hasPrefix("-") == false
          && arguments.dropFirst().dropLast().allSatisfy {
            ["--quiet", "-q", "--short"].contains($0)
          }
      default: return false
      }
    }
  }

  private func isReadOnly(_ request: GitHubRemoteRequest) -> Bool {
    switch request.method {
    case .begin, .end, .inspect, .avatar: return true
    case .http: return request.semantics == "read"
    }
  }

  private func endScopes() async {
    let scopes = githubScopes.values.compactMap { $0.1 }
    githubScopes.removeAll()
    for scope in scopes { await scope.end() }
  }
}
