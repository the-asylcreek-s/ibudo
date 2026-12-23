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
    /// Asks the server to return a finished small read in this reply. Older servers ignore it.
    let inline: Bool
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
    // Present only when the server completed and released the command inline.
    let inline: Bool?
    let stdout: Data?
    let stderr: Data?
    let data: Data?
  }
  private static var pipelineDepth: Int { 4 }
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
      // The first chunk creates the server's input buffer; the rest may arrive in any order.
      let offsets = Array(stride(from: 0, to: input.count, by: GitRemoteLimits.chunkBytes))
      if let first = offsets.first {
        try await sendInput(input, at: first, reference: reference, identity: identity)
        _ = try await boundedOrderedMap(Array(offsets.dropFirst()), limit: Self.pipelineDepth) {
          [self] offset in
          try await sendInput(input, at: offset, reference: reference, identity: identity)
        }
      }
      try Task.checkCancellation()
      try await scope?.check(identity: identity, repository: repository)
      let lease = try await scope?.lease()
      dispatched = true
      let status: Status<Result>
      do {
        status = try await execute(
          method: "git.command.start",
          payload: Start(
            owner: owner, id: reference.id, lease: lease, request: request, inline: lease == nil),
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
      if status.inline == true, status.state == "completed", let result = status.result {
        let stdout = status.stdout ?? Data()
        let stderr = status.stderr ?? Data()
        let data = status.data ?? Data()
        if stdout.count == status.stdoutBytes, stderr.count == status.stderrBytes,
          data.count == status.dataBytes
        {
          if status.didStart { onStart() }
          return CommandOutput(result: result, stdout: stdout, stderr: stderr, data: data)
        }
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
      let streams = try await pages(
        reference, identity: identity,
        counts: [
          "stdout": current.stdoutBytes, "stderr": current.stderrBytes, "data": current.dataBytes,
        ])
      _ = try? await execute(
        method: "git.command.ack", payload: reference,
        identity: identity, returning: Empty.self)
      return CommandOutput(
        result: result, stdout: streams["stdout"] ?? Data(), stderr: streams["stderr"] ?? Data(),
        data: streams["data"] ?? Data())
    } catch {
      if dispatched {
        // The command finishes on the server when its viewer goes away. Tasks for repository changes
        // are cancelled only by that; a pull request checkout, which has a Cancel action, is the exception.
        let viewerLeft = scope != nil && GitHubEnvironmentScope.current == nil
        let stop = Task.isCancelled ? !viewerLeft : !Self.isConnectionLoss(error)
        if stop {
          let service = self
          _ = await Task.detached {
            try? await service.execute(
              method: "git.command.cancel", payload: reference,
              identity: identity, returning: Empty.self)
          }.value
        }
        await scope?.lose()
      }
      if case ServerServiceError.staleIdentity = error { invalidate(identity) }
      if case ServerServiceError.remote(let code, _) = error, code == "stale_identity" {
        invalidate(identity)
      }
      throw GitRemoteTransportError.interrupted(didStart: didStart, dispatched: dispatched)
    }
  }

  private static func isConnectionLoss(_ error: Error) -> Bool {
    switch error as? ServerServiceError {
    case .timeout, .disconnected, .transport: true
    default: false
    }
  }

  private func sendInput(
    _ input: Data, at offset: Int, reference: Reference, identity: ServerIdentity
  ) async throws {
    var chunk = reference
    chunk.offset = offset
    chunk.data = input.subdata(in: offset..<min(input.count, offset + GitRemoteLimits.chunkBytes))
    _ = try await execute(
      method: "git.command.input", payload: chunk, identity: identity, returning: Empty.self)
  }

  /// Fetches every stream's pages with a bounded number in flight; offsets are known up front.
  private func pages(_ reference: Reference, identity: ServerIdentity, counts: [String: Int])
    async throws -> [String: Data]
  {
    let pageBytes = 512 * 1024
    var requests: [(stream: String, page: Int, length: Int)] = []
    for (stream, count) in counts.sorted(by: { $0.key < $1.key }) {
      guard (0...64 * 1024 * 1024).contains(count) else { throw GitRemoteTransportError.tooLarge }
      for offset in stride(from: 0, to: count, by: pageBytes) {
        requests.append((stream, offset / pageBytes, min(pageBytes, count - offset)))
      }
    }
    let fetched = try await boundedOrderedMap(requests, limit: Self.pipelineDepth) {
      [self] request in
      var payload = reference
      payload.stream = request.stream
      payload.page = request.page
      let page = try await execute(
        method: "git.command.page", payload: payload, identity: identity, returning: Page.self
      ).value
      guard page.data.count == request.length else { throw ServerServiceError.invalidResponse }
      return page.data
    }
    var output: [String: Data] = [:]
    for (request, data) in zip(requests, fetched) { output[request.stream, default: Data()].append(data) }
    return output
  }
}
