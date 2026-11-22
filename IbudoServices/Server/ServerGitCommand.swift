import Foundation
import IbudoCore

extension ServerGitService {
  struct CommandOutput<Result: Decodable & Sendable>: Sendable {
    let result: Result
    let stdout: Data
    let stderr: Data
    let data: Data
  }
  private struct Start<Request: Encodable & Sendable>: Encodable, Sendable {
    let owner: String
    let id: String
    let lease: String?
    let request: Request
  }
  struct Reference: Encodable, Sendable {
    let owner: String
    let id: String
    let repository: String
    let root: String
    var offset: Int?
    var data: Data?
    var stream: String?
    var page: Int?
  }
  private struct Status<Result: Decodable & Sendable>: Decodable, Sendable {
    let state: String
    let didStart: Bool
    let result: Result?
    let stdoutBytes: Int
    let stderrBytes: Int
    let dataBytes: Int
  }
  struct Empty: Codable, Sendable {}
  private struct Page: Decodable, Sendable { let data: Data }

  func command<Request: Encodable & Sendable, Result: Decodable & Sendable>(
    _ request: Request, identity: ServerIdentity, repository: String, root: String,
    input: Data, onStart: @escaping @Sendable () -> Void
  ) async throws -> CommandOutput<Result> {
    guard input.count <= GitRemoteLimits.maximumInputBytes else {
      throw GitRemoteTransportError.tooLarge
    }
    let scope = repository.isEmpty ? nil : ServerGitOperationScope.current
    try await scope?.check(identity: identity, repository: repository)
    let reference = Reference(
      owner: owner, id: UUID().uuidString, repository: repository, root: root)
    var dispatched = false
    var didStart = false
    do {
      for offset in stride(from: 0, to: input.count, by: GitRemoteLimits.chunkBytes) {
        var chunk = reference
        chunk.offset = offset
        chunk.data = input.subdata(
          in: offset..<min(input.count, offset + GitRemoteLimits.chunkBytes))
        let _: ServerServiceResult<Empty> = try await execute(
          method: "git.command.input", payload: chunk, identity: identity)
      }
      try Task.checkCancellation()
      try await scope?.check(identity: identity, repository: repository)
      let lease = try await scope?.lease()
      dispatched = true
      let status: Status<Result>
      do {
        status = try await execute(
          method: "git.command.start",
          payload: Start(owner: owner, id: reference.id, lease: lease, request: request),
          identity: identity, returning: Status<Result>.self
        ).value
      } catch ServerServiceError.remote(let code, _) where code == "busy" {
        // Admission failed before creating a receipt or dispatching Git. Do not
        // turn capacity pressure into an uncertain mutation or lose its scope.
        dispatched = false
        throw GitRemoteTransportError.unavailable
      } catch {
        // The server may have accepted the command. Query its receipt; never submit again.
        status = try await execute(
          method: "git.command.status", payload: reference,
          identity: identity, returning: Status<Result>.self
        ).value
      }
      var current = status
      while true {
        if current.didStart && !didStart {
          didStart = true
          onStart()
        }
        if current.state == "completed" { break }
        guard current.state == "queued" || current.state == "running" else {
          throw ServerServiceError.invalidResponse
        }
        try Task.checkCancellation()
        current = try await execute(
          method: "git.command.status", payload: reference,
          identity: identity, returning: Status<Result>.self
        ).value
      }
      guard let result = current.result else { throw ServerServiceError.invalidResponse }
      let stdout = try await pages(
        reference, identity: identity, stream: "stdout", count: current.stdoutBytes)
      let stderr = try await pages(
        reference, identity: identity, stream: "stderr", count: current.stderrBytes)
      let data = try await pages(
        reference, identity: identity, stream: "data", count: current.dataBytes)
      _ = try? await execute(
        method: "git.command.ack", payload: reference,
        identity: identity, returning: Empty.self)
      return CommandOutput(result: result, stdout: stdout, stderr: stderr, data: data)
    } catch {
      if dispatched {
        let service = self
        _ = await Task.detached {
          try? await service.execute(
            method: "git.command.cancel", payload: reference,
            identity: identity, returning: Empty.self)
        }.value
        await scope?.lose()
      }
      if case ServerServiceError.staleIdentity = error { invalidate(identity) }
      if case ServerServiceError.remote(let code, _) = error, code == "stale_identity" {
        invalidate(identity)
      }
      throw GitRemoteTransportError.interrupted(didStart: didStart, dispatched: dispatched)
    }
  }

  private func pages(_ reference: Reference, identity: ServerIdentity, stream: String, count: Int)
    async throws -> Data
  {
    guard (0...64 * 1024 * 1024).contains(count) else { throw GitRemoteTransportError.tooLarge }
    var output = Data()
    for offset in stride(from: 0, to: count, by: 512 * 1024) {
      var request = reference
      request.stream = stream
      request.page = offset / (512 * 1024)
      let page = try await execute(
        method: "git.command.page", payload: request,
        identity: identity, returning: Page.self
      ).value
      guard page.data.count == min(512 * 1024, count - offset) else {
        throw ServerServiceError.invalidResponse
      }
      output.append(page.data)
    }
    return output
  }
}
