import Foundation
import IbudoCore

public struct GitRemoteCommandRunner: GitCommandRunning {
  private let perform:
    @Sendable (GitRemoteRequest, Data, @escaping @Sendable () -> Void) async throws ->
      GitRemoteResponse
  private let binding: GitRemoteRepositoryBinding
  public let usesServerRepositoryPaths: Bool
  public let repositoryID: GitRepositoryID
  public var boundRepositoryID: GitRepositoryID? { repositoryID }

  public init(
    transport: any GitRemoteTransporting, receipt: GitRemoteExecutionReceipt,
    binding: GitRemoteRepositoryBinding
  ) {
    usesServerRepositoryPaths = false
    self.perform = { request, input, onStart in
      try await transport.performGit(request, receipt: receipt, input: input, onStart: onStart)
    }
    self.binding = binding
    repositoryID = GitRepositoryID(root: binding.root, endpoint: receipt.endpoint)
  }

  public init(server: ServerGitService, binding: ServerGitRepositoryBinding) {
    usesServerRepositoryPaths = true
    self.binding = binding.repository
    repositoryID = binding.repositoryID
    perform = { request, input, onStart in
      try await server.performGit(request, binding: binding, input: input, onStart: onStart)
    }
  }

  public func run(_ request: GitCommandRequest) async -> GitCommandResult {
    await run(request, onStart: {})
  }

  public func run(
    _ request: GitCommandRequest, onStart: @escaping @Sendable () -> Void
  ) async -> GitCommandResult {
    guard request.repositoryID == repositoryID, request.timeout.isFinite,
      request.timeout > 0, request.timeout <= 3600,
      request.stdoutLimit >= 0, request.stderrLimit >= 0,
      request.environmentOverrides.allSatisfy({ key, value in
        ["GIT_NO_LAZY_FETCH", "GIT_TERMINAL_PROMPT", "LC_ALL"].contains(key)
          && value.utf8.count <= 256 && !value.contains("\0")
      })
    else { return failure() }
    if let scope = GitHubEnvironmentScope.current, scope.repositoryID != repositoryID {
      return failure()
    }
    var wire = GitRemoteRequest(method: .run)
    wire.repository = binding.token
    wire.root = binding.root
    wire.correlationID = request.requestID.rawValue
    wire.arguments = request.arguments
    wire.environment = request.environmentOverrides
    wire.timeoutMS = max(1, Int(request.timeout * 1000))
    wire.stdoutLimit = UInt64(request.stdoutLimit)
    wire.stderrLimit = UInt64(request.stderrLimit)
    // Full environment snapshots are local-only. Never serialize credential-bearing state.
    guard request.environmentSnapshot == nil else { return failure() }
    if let scope = GitHubEnvironmentScope.current, scope.repositoryID == repositoryID,
      scope.remoteBackend?.forwardedGitHub == nil
    {
      do { wire.githubContext = try await scope.remoteContext() } catch { return failure() }
      wire.githubFetchRepositories = GitHubEnvironmentScope.allowedFetchRepositories
    }
    let input: Data
    if case .data(let data) = request.standardInput { input = data } else { input = Data() }
    wire.inputBytes = input.count
    do {
      let response = try await perform(wire, input, onStart)
      let result = response.result
      return GitCommandResult(
        stdout: response.stdout, stderr: response.stderr, exitCode: result.exitCode,
        commandSummary: "remote git", stdoutTruncated: result.stdoutTruncated,
        stderrTruncated: result.stderrTruncated, timedOut: result.timedOut,
        cancelled: result.cancelled, didStart: result.didStart,
        stdoutPreview: GitDiagnosticText.commandPreview(
          String(decoding: response.stdout, as: UTF8.self)),
        stderrPreview: GitDiagnosticText.commandPreview(
          String(decoding: response.stderr, as: UTF8.self)))
    } catch GitRemoteTransportError.interrupted(let didStart, let dispatched) {
      return failure(didStart: didStart, uncertain: dispatched)
    } catch {
      return failure()
    }
  }

  private func failure(didStart: Bool = false, uncertain: Bool = false) -> GitCommandResult {
    GitCommandResult(
      stdout: Data(), stderr: Data(), exitCode: 126, commandSummary: "remote git",
      cancelled: Task.isCancelled, didStart: didStart, outcomeUncertain: uncertain)
  }
}
