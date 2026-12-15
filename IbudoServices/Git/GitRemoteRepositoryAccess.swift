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

  public func bindCapturedRepository(_ repositoryID: GitRepositoryID, requestID: GitRequestID)
    async throws
    -> GitRemoteRepositoryBinding?
  {
    guard repositoryID.endpoint == receipt.endpoint,
      let captured = GitRemoteExecutionReceipt(
        endpoint: receipt.endpoint,
        terminalTarget: receipt.terminalTarget, repositoryRoot: repositoryID.root)
    else { throw GitRemoteTransportError.staleContext }
    var request = GitRemoteRequest(method: .discover)
    request.cwd = repositoryID.root
    request.correlationID = requestID.rawValue
    let response = try await transport.performGit(
      request, receipt: captured, input: Data(), onStart: {})
    if response.result.code == "missing_git" { throw GitRemoteTransportError.missingGit }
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
    let response = try await transport.performGit(
      request, receipt: receipt, input: Data(), onStart: {})
    if response.result.code == "missing_git" { throw GitRemoteTransportError.missingGit }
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

  public func directChildDirectories(in context: GitRepositoryDiscoveryContext) async throws
    -> [String]
  {
    guard context.endpoint == receipt.endpoint,
      context.path == receipt.terminalTarget.path.map(GitRepositoryPath.lexicalRoot)
    else { throw GitRemoteTransportError.staleContext }
    return repositories.map(\.root)
  }

  private func unavailable(_ code: GitErrorCode) -> GitRepositoryResolution {
    .unavailable(
      error: GitContractError(
        code: code, diagnosticCode: "remote_git_discovery", retrySuitability: .retryable,
        message: "Remote repository discovery unavailable."))
  }
}

public struct GitRemoteRepositoryFiles: Sendable {
  public let repositoryID: GitRepositoryID
  private let execute: @Sendable (GitRemoteRequest, Data) async throws -> GitRemoteResponse
  private let binding: GitRemoteRepositoryBinding

  public init(
    receipt: GitRemoteExecutionReceipt, binding: GitRemoteRepositoryBinding,
    transport: any GitRemoteTransporting
  ) {
    self.execute = { request, input in
      try await transport.performGit(request, receipt: receipt, input: input, onStart: {})
    }
    self.binding = binding
    self.repositoryID = GitRepositoryID(root: binding.root, endpoint: receipt.endpoint)
  }

  public init(server: ServerGitService, binding: ServerGitRepositoryBinding) {
    self.binding = binding.repository
    repositoryID = binding.repositoryID
    execute = { request, input in
      try await server.performGit(request, binding: binding, input: input, onStart: {})
    }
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
    let response = try await execute(request, Data())
    guard response.result.exitCode == 0 else { throw GitRemoteTransportError.invalidRepository }
    return response.result
  }
}

extension GitRemoteRepositoryFiles: GitConflictFileAccess {
  func capture(repositoryID: GitRepositoryID, path: String) async throws -> GitConflictFileCapture {
    guard repositoryID == self.repositoryID else { throw GitConflictServiceError.contextChanged }
    let response = try await conflictRequest(method: .conflictRead, path: path)
    return try decodeConflictCapture(response.stdout)
  }

  func replace(
    repositoryID: GitRepositoryID, path: String, expected: GitConflictFileCapture,
    data: Data, contextMatches: @escaping @Sendable () async -> Bool = { true }
  ) async throws -> GitConflictFileCapture {
    guard repositoryID == self.repositoryID else { throw GitConflictServiceError.contextChanged }
    let input = try JSONEncoder().encode(GitConflictWriteRequest(expected: expected, data: data))
    guard await contextMatches() else { throw GitConflictServiceError.contextChanged }
    let response = try await conflictRequest(method: .replace, path: path, input: input)
    do {
      let capture = try decodeConflictCapture(response.stdout)
      guard capture.data == data, capture.indexState == expected.indexState,
        capture.operationIdentity == expected.operationIdentity,
        capture.markerWidth == expected.markerWidth
      else {
        throw GitConflictServiceError.outcomeUncertain
      }
      return capture
    } catch { throw GitConflictServiceError.outcomeUncertain }
  }

  func stage(
    repositoryID: GitRepositoryID, path: String, expected: GitConflictFileCapture,
    contextMatches: @escaping @Sendable () async -> Bool = { true }
  ) async throws {
    guard repositoryID == self.repositoryID else { throw GitConflictServiceError.contextChanged }
    let input = try JSONEncoder().encode(GitConflictWriteRequest(expected: expected))
    guard await contextMatches() else { throw GitConflictServiceError.contextChanged }
    _ = try await conflictRequest(method: .conflictStage, path: path, input: input)
  }

  private func decodeConflictCapture(_ data: Data) throws -> GitConflictFileCapture {
    let capture = try JSONDecoder().decode(GitConflictFileCapture.self, from: data)
    guard capture.data.count <= GitConflictFileCapture.byteLimit,
      (1...1024).contains(capture.markerWidth)
    else {
      throw GitConflictServiceError.unsupported(
        "The remote conflict exceeds the supported text or marker-size limit.")
    }
    return capture
  }

  private func conflictRequest(method: GitRemoteMethod, path: String, input: Data = Data())
    async throws -> GitRemoteResponse
  {
    var request = request(method)
    request.path = path
    request.inputBytes = input.count
    request.timeoutMS = 30_000
    request.stdoutLimit = 16 * 1024 * 1024
    request.stderrLimit = 65_536
    let mutating = method != .conflictRead
    let response: GitRemoteResponse
    do {
      response = try await execute(request, input)
    } catch GitRemoteTransportError.interrupted(let started, let dispatched) {
      if mutating && (started || dispatched) { throw GitConflictServiceError.outcomeUncertain }
      throw GitConflictServiceError.unavailable(
        "The remote connection was interrupted. Reconnect and refresh.")
    } catch GitRemoteTransportError.staleContext {
      throw GitConflictServiceError.contextChanged
    } catch {
      if mutating { throw GitConflictServiceError.outcomeUncertain }
      throw GitConflictServiceError.unavailable(
        "Remote conflict resolution is unavailable. Reconnect and refresh.")
    }
    if response.result.timedOut || response.result.cancelled || response.result.stdoutTruncated {
      if mutating { throw GitConflictServiceError.outcomeUncertain }
      throw GitConflictServiceError.unavailable("The remote conflict could not be read completely.")
    }
    guard response.result.exitCode == 0 else {
      switch response.result.code {
      case "conflict_stale": throw GitConflictServiceError.staleSnapshot
      case "conflict_uncertain": throw GitConflictServiceError.outcomeUncertain
      case "conflict_unsupported":
        throw GitConflictServiceError.unsupported(
          "This conflict type or file metadata is unsupported. Resolve it with Git or an editor.")
      default:
        if mutating && response.result.didStart { throw GitConflictServiceError.outcomeUncertain }
        throw GitConflictServiceError.unavailable(
          "Remote Git could not safely process this conflict. Refresh and try again.")
      }
    }
    return response
  }
}
