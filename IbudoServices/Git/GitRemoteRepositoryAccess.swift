import Foundation
import IbudoCore

public actor GitRemoteRepositoryDiscoveryBackend: GitRepositoryDiscoveryBackend {
  private let receipt: GitRemoteExecutionReceipt
  private let transport: any GitRemoteTransporting
  private var repositories: [GitRemoteRepositoryBinding] = []

  public init(receipt: GitRemoteExecutionReceipt, transport: any GitRemoteTransporting) {
    self.receipt = receipt
    self.transport = transport
  }

  public func binding(for repositoryID: GitRepositoryID) -> GitRemoteRepositoryBinding? {
    guard repositoryID.endpoint == receipt.endpoint else { return nil }
    return repositories.first { $0.root == repositoryID.root }
  }

  public func bindCapturedRepository(_ repositoryID: GitRepositoryID, requestID: GitRequestID) async throws
    -> GitRemoteRepositoryBinding?
  {
    guard repositoryID.endpoint == receipt.endpoint,
      let captured = GitRemoteExecutionReceipt(endpoint: receipt.endpoint,
        terminalTarget: receipt.terminalTarget, repositoryRoot: repositoryID.root)
    else { throw GitRemoteTransportError.staleContext }
    var request = GitRemoteRequest(method: .discover)
    request.cwd = repositoryID.root
    request.correlationID = requestID.rawValue
    let response = try await transport.performGit(request, receipt: captured, input: Data(), onStart: {})
    guard response.result.exitCode == 0 else { throw GitRemoteTransportError.unavailable }
    return response.result.repositories?.first { $0.root == repositoryID.root }
  }

  public func verifiedRepositories(
    in context: GitRepositoryDiscoveryContext, requestID: GitRequestID
  ) async throws -> [GitRepositoryID]? {
    guard context.endpoint == receipt.endpoint, let cwd = receipt.terminalTarget.path,
      context.path == GitRepositoryPath.lexicalRoot(cwd)
    else { throw GitRemoteTransportError.staleContext }
    var request = GitRemoteRequest(method: .discover)
    request.cwd = cwd
    request.correlationID = requestID.rawValue
    let response = try await transport.performGit(request, receipt: receipt, input: Data(), onStart: {})
    guard response.result.exitCode == 0 else { throw GitRemoteTransportError.unavailable }
    repositories = response.result.repositories ?? []
    return repositories.map { GitRepositoryID(root: $0.root, endpoint: receipt.endpoint) }
  }

  public func resolve(
    path: String, endpoint: GitRepositoryEndpoint, requestID: GitRequestID
  ) async -> GitRepositoryResolution {
    guard endpoint == receipt.endpoint else { return unavailable(.remoteGitUnavailable) }
    if let repository = repositories.first(where: { $0.root == path }) {
      return .resolved(root: repository.root, endpoint: endpoint)
    }
    return unavailable(.notARepository)
  }

  public func directChildDirectories(in context: GitRepositoryDiscoveryContext) async throws -> [String] {
    guard context.endpoint == receipt.endpoint,
      context.path == receipt.terminalTarget.path.map(GitRepositoryPath.lexicalRoot)
    else { throw GitRemoteTransportError.staleContext }
    return repositories.map(\.root)
  }

  private func unavailable(_ code: GitErrorCode) -> GitRepositoryResolution {
    .unavailable(error: GitContractError(
      code: code, diagnosticCode: "remote_git_discovery", retrySuitability: .retryable,
      message: "Remote repository discovery unavailable."))
  }
}

public struct GitRemoteRepositoryFiles: Sendable {
  public let repositoryID: GitRepositoryID
  private let receipt: GitRemoteExecutionReceipt
  private let binding: GitRemoteRepositoryBinding
  private let transport: any GitRemoteTransporting

  public init(
    receipt: GitRemoteExecutionReceipt, binding: GitRemoteRepositoryBinding,
    transport: any GitRemoteTransporting
  ) {
    self.receipt = receipt
    self.binding = binding
    self.repositoryID = GitRepositoryID(root: binding.root, endpoint: receipt.endpoint)
    self.transport = transport
  }

  public func stat(path: String) async throws -> GitRemoteResult {
    var request = request(.stat)
    request.path = path
    return try await perform(request)
  }

  public func read(path: String, offset: Int64, maxBytes: Int) async throws -> GitRemoteResult {
    var request = request(.read)
    request.path = path
    request.offset = offset
    request.maxBytes = min(maxBytes, GitRemoteLimits.chunkBytes)
    return try await perform(request)
  }

  public func markerExists(_ marker: GitRemoteAdministrativeMarker) async throws -> Bool {
    var request = request(.markerStat)
    request.marker = marker
    return try await perform(request).kind != "missing"
  }

  private func request(_ method: GitRemoteMethod) -> GitRemoteRequest {
    var request = GitRemoteRequest(method: method)
    request.repository = binding.token
    request.root = binding.root
    return request
  }

  private func perform(_ request: GitRemoteRequest) async throws -> GitRemoteResult {
    let response = try await transport.performGit(request, receipt: receipt, input: Data(), onStart: {})
    guard response.result.exitCode == 0 else { throw GitRemoteTransportError.invalidRepository }
    return response.result
  }
}
