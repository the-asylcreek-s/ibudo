import Foundation
import IbudoCore

public struct GitHubRemoteBackend: Sendable {
  public let transport: any GitHubRemoteTransporting
  public let receipt: GitRemoteExecutionReceipt
  public let binding: GitRemoteRepositoryBinding
  public var repositoryID: GitRepositoryID {
    GitRepositoryID(root: binding.root, endpoint: receipt.endpoint)
  }

  public init(
    transport: any GitHubRemoteTransporting, receipt: GitRemoteExecutionReceipt,
    binding: GitRemoteRepositoryBinding
  ) {
    self.transport = transport
    self.receipt = receipt
    self.binding = binding
  }

  public func isAvailable() async -> Bool { await transport.supportsGitHub(receipt: receipt) }

  func perform(_ request: GitHubRemoteRequest, input: Data = Data()) async throws
    -> GitHubRemoteResponse
  {
    var request = request
    request.repository = binding.token
    request.root = binding.root
    return try await transport.performGitHub(request, receipt: receipt, input: input)
  }
}

public struct GitHubRoutingHTTPExecutor: GitHubHTTPExecuting {
  private let local: any GitHubHTTPExecuting
  public init(local: any GitHubHTTPExecuting = GitHubLocalHTTPExecutor()) { self.local = local }

  public func execute(_ request: GitHubHTTPRequest) async -> GitHubHTTPResult {
    guard let scope = GitHubEnvironmentScope.current else {
      return .init(outcome: .notDispatched, failure: .environmentUnavailable)
    }
    guard scope.repositoryID.endpoint != .local else { return await local.execute(request) }
    do {
      _ = try request.destination()
      let context = try await scope.remoteContext()
      guard let backend = scope.remoteBackend else {
        throw GitHubHTTPFailure.environmentUnavailable
      }
      var wire = GitHubRemoteRequest(method: request.avatarURL == nil ? .http : .avatar)
      wire.context = context
      wire.correlationID = request.correlationID.uuidString
      wire.host = request.host
      wire.path = request.avatarURL?.absoluteString ?? request.path
      wire.httpMethod = request.method.rawValue
      wire.semantics = request.semantics == .read ? "read" : "mutation"
      wire.inputBytes = request.body?.count ?? 0
      wire.timeoutMS = Int(request.timeout * 1000)
      wire.responseLimit = request.responseLimit
      let response = try await backend.perform(wire, input: request.body ?? Data())
      guard let rawOutcome = response.result.outcome,
        let outcome = GitHubHTTPOutcome(rawValue: rawOutcome),
        response.result.failure == nil
          || GitHubHTTPFailure(rawValue: response.result.failure!) != nil,
        response.body.count <= request.responseLimit
      else { return .init(outcome: .uncertain, failure: .transport) }
      return .init(
        body: response.body, statusCode: response.result.statusCode,
        headers: response.result.headers ?? [:], outcome: outcome,
        failure: response.result.failure.flatMap(GitHubHTTPFailure.init(rawValue:)))
    } catch GitRemoteTransportError.interrupted(_, let dispatched) {
      return .init(outcome: dispatched ? .uncertain : .notDispatched, failure: .transport)
    } catch let failure as GitHubHTTPFailure {
      return .init(outcome: .notDispatched, failure: failure)
    } catch is CancellationError {
      return .init(outcome: .notDispatched, failure: .cancelled)
    } catch { return .init(outcome: .notDispatched, failure: .transport) }
  }
}

public struct GitHubRoutingGitRunner: GitCommandRunning {
  public var boundRepositoryID: GitRepositoryID? { GitHubEnvironmentScope.current?.repositoryID }
  private let local: any GitCommandRunning
  public init(local: any GitCommandRunning = GitProcessCommandRunner()) { self.local = local }

  public func run(_ request: GitCommandRequest) async -> GitCommandResult {
    await run(request, onStart: {})
  }

  public func run(_ request: GitCommandRequest, onStart: @escaping @Sendable () -> Void) async
    -> GitCommandResult
  {
    if let scope = GitHubEnvironmentScope.current, scope.repositoryID != request.repositoryID {
      return .init(
        stdout: Data(), stderr: Data(), exitCode: 126, commandSummary: "git", didStart: false)
    }
    guard request.repositoryID.endpoint != .local else {
      return await local.run(request, onStart: onStart)
    }
    guard let scope = GitHubEnvironmentScope.current, scope.repositoryID == request.repositoryID,
      let backend = scope.remoteBackend,
      let transport = backend.transport as? any GitRemoteTransporting
    else {
      return .init(
        stdout: Data(), stderr: Data(), exitCode: 126, commandSummary: "remote git", didStart: false
      )
    }
    return await GitRemoteCommandRunner(
      transport: transport, receipt: backend.receipt, binding: backend.binding
    )
    .run(request, onStart: onStart)
  }
}
