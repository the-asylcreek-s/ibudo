import Foundation
import IbudoCore

public actor ServerGitOperationScope {
  @TaskLocal public static var current: ServerGitOperationScope?
  /// Set for work with a Cancel action. Any other change is cancelled only when its viewer goes
  /// away, and the git command it is running then finishes on the server.
  @TaskLocal public static var stopsWhenCancelled = false
  let service: ServerGitService
  let binding: ServerGitRepositoryBinding
  private let operationID: String
  private let purpose: String?
  private var token: String?
  private var acquisition: Task<String, Error>?
  private var releasing: Task<Void, Never>?
  private var renewal: Task<Void, Never>?
  private var lost = false

  init(
    service: ServerGitService, binding: ServerGitRepositoryBinding, operationID: String,
    purpose: String? = nil
  ) {
    self.service = service
    self.binding = binding
    self.operationID = operationID
    self.purpose = purpose
  }

  func check(identity: ServerIdentity, repository: String) throws {
    guard !lost, binding.identity == identity, binding.repository.token == repository,
      service.isCurrent(binding)
    else { throw GitRemoteTransportError.staleContext }
  }

  func lease() async throws -> String {
    while let releasing { await releasing.value }
    try check(identity: binding.identity, repository: binding.repository.token)
    if let token { return token }
    if let acquisition { return try await acquisition.value }
    let task = Task { try await self.acquire() }
    acquisition = task
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }

  private func acquire() async throws -> String {
    defer { acquisition = nil }
    let deadline = ContinuousClock.now.advanced(by: .seconds(60))
    while true {
      try Task.checkCancellation()
      do {
        // Cancelling the request would not stop the server from granting the lease, and one that
        // nobody releases keeps the repository busy for 45 seconds.
        let request = Task {
          try await service.execute(
            method: "git.lease.acquire",
            payload: payload(purpose: purpose), identity: binding.identity, returning: Lease.self
          ).value
        }
        let result = try await request.value
        guard !lost, !Task.isCancelled else {
          await release(result.lease)
          throw lost ? GitRemoteTransportError.staleContext : CancellationError()
        }
        token = result.lease
        renewal = Task { [weak self] in
          while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            guard let self else { return }
            await self.renew()
          }
        }
        return result.lease
      } catch ServerServiceError.remote(let code, _)
        where code == "busy" && ContinuousClock.now < deadline
      {
        try await Task.sleep(for: .milliseconds(100))
      } catch let error as ServerServiceError where ContinuousClock.now < deadline {
        // The server may hold a lease whose reply was lost. Asking again for the
        // same operation returns that lease instead of leaving the repository busy.
        switch error {
        case .timeout, .disconnected, .transport: try await Task.sleep(for: .milliseconds(100))
        default: throw error
        }
      }
    }
  }

  func lose() { lost = true }

  func end() async {
    lost = true
    acquisition?.cancel()
    await releaseLease()
  }

  func releaseLease() async {
    _ = try? await acquisition?.value
    if let releasing {
      await releasing.value
      return
    }
    renewal?.cancel()
    renewal = nil
    guard let token else { return }
    self.token = nil
    let task = Task {
      await release(token)
      releasing = nil
    }
    releasing = task
    await task.value
  }

  private struct Lease: Decodable, Sendable { let lease: String }
  private struct Payload: Encodable, Sendable {
    let owner: String
    let operationID: String
    let repository: String
    let root: String
    var lease: String?
    let purpose: String?
  }
  private func payload(purpose: String? = nil) -> Payload {
    Payload(
      owner: service.owner, operationID: operationID, repository: binding.repository.token,
      root: binding.repository.root, lease: token, purpose: purpose)
  }
  func renew() async {
    guard !Task.isCancelled, !lost, let token else { return }
    do {
      let _: ServerServiceResult<Lease> = try await service.execute(
        method: "git.lease.renew", payload: payload(), identity: binding.identity)
    } catch ServerServiceError.timeout, ServerServiceError.disconnected,
      ServerServiceError.transport
    {
      // The server may never have seen this renewal. It keeps the lease for
      // 45 seconds, so the next attempts can still save the workflow.
    } catch {
      if self.token == token { lost = true }
    }
  }
  private func release(_ token: String) async {
    var payload = payload()
    payload.lease = token
    let service = service
    let identity = binding.identity
    _ = await Task.detached { [payload] in
      try? await service.execute(
        method: "git.lease.release", payload: payload,
        identity: identity, returning: ServerGitService.Empty.self)
    }.value
  }
}

extension ServerGitService {
  public func operation(
    _ context: GitOperationContext, execute: @escaping GitOperationQueue.Operation
  ) async throws -> GitOperationCompletion {
    guard context.request.repositoryID.endpoint == .local else { return try await execute(context) }
    if ServerGitOperationScope.current != nil { return try await execute(context) }
    let binding = try await binding(for: context.request.repositoryID)
    let scope = ServerGitOperationScope(
      service: self, binding: binding,
      operationID: context.request.operationID.rawValue,
      purpose: "git.queue.\(context.request.family.rawValue)")
    do {
      let result = try await ServerGitOperationScope.$current.withValue(scope) {
        try await execute(context)
      }
      await scope.end()
      return result
    } catch {
      await scope.end()
      throw error
    }
  }
}
