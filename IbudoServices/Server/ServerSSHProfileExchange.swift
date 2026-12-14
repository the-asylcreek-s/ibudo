import CryptoKit
import Foundation
import IbudoCore

/// The operation may have committed. Query its receipt before offering another write.
public enum ServerSSHExchangeError: Error, Sendable {
  case unconfirmed(operationID: String)
}

public struct ServerSSHProfileOperationReceipt: Decodable, Sendable {
  public let id: String
  public let state: String
  public let received: Int
  public let size: Int
  public let revision: UInt64
  public let error: String?
  public let confirmationOperationID: String?
}

struct SSHProfileExchange: Sendable {
  let client: ServerServiceClient
  let identity: ServerIdentity
  var busyRetryTimeout: Duration = .seconds(2)
  var busyRetryDelay: Duration = .milliseconds(50)
  var now: @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
  var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
  private static let chunkSize = 32 * 1_024
  private static let pagePipelineDepth = 4
  private static let pollDelays: [Duration] = [
    .milliseconds(10), .milliseconds(20), .milliseconds(50), .milliseconds(100),
  ]
  private static let requestLimit = SSHProfileEditingLimits.maxEncodedDraftByteCount + 8_192
  private static let resultLimit = 256 * 1_024 * 1_024

  typealias Receipt = ServerSSHProfileOperationReceipt

  func execute<Request: Encodable & Sendable, Value: Decodable & Sendable>(
    method: String, payload: Request, returning: Value.Type
  ) async throws -> ServerServiceResult<Value> {
    let startedAt = Date()
    let receipt = try await submit(method: method, payload: payload)
    if let code = receipt.error, method == "ssh.files.request" || method == "ssh.tools.action" {
      ServerServiceDiagnostics.shared.record(
        ServerServiceFailure(
          method: method, requestID: receipt.id,
          error: ServerServiceError.remote(code: code, message: ""),
          owner: identity, startedAt: startedAt))
    }
    return try await result(receipt, returning: returning, readOnly: isReadOnly(method))
  }

  func executeTransferBegin<Request: Encodable & Sendable, Value: Decodable & Sendable>(
    method: String, payload: Request, returning: Value.Type,
    beforeSubmit: (@Sendable () async throws -> Void)?
  ) async throws -> ServerServiceResult<Value> {
    let staged = try await stage(method: method, payload: payload) { _ in
      try await beforeSubmit?()
    }
    // The admitted job can outlive the caller. Read its receipt so the caller can cancel it.
    return try await Task.detached {
      let receipt = try await submitStaged(method: method, id: staged.id, received: staged.received)
      return try await result(receipt, returning: returning)
    }.value
  }

  func receipt(id: String, waitingForCompletion: Bool = false) async throws -> Receipt {
    guard UUID(uuidString: id) != nil else { throw ServerServiceError.invalidResponse }
    let receipt: Receipt = try await call("status", ID(id: id))
    guard receipt.id == id, ["staging", "running", "completed"].contains(receipt.state),
      receipt.size >= 0, receipt.size <= Self.resultLimit
    else { throw ServerServiceError.invalidResponse }
    if waitingForCompletion, receipt.state == "running" {
      return try await completed(id, received: receipt.received, initial: receipt)
    }
    return receipt
  }

  func result<Value: Decodable & Sendable>(
    _ receipt: Receipt, returning: Value.Type, releaseResult: Bool = true, readOnly: Bool = false
  ) async throws
    -> ServerServiceResult<Value>
  {
    guard receipt.state == "completed" else {
      throw ServerServiceError.remote(
        code: "operation_pending", message: "The SSH operation has not completed.")
    }
    if let code = receipt.error {
      await release(receipt.id)
      throw ServerServiceError.remote(code: code, message: "SSH operation: \(code)")
    }
    do {
      var data = Data()
      try await pages(receipt) { data.append($0) }
      let value = try JSONDecoder().decode(Value.self, from: data)
      if releaseResult { await release(receipt.id) }
      return ServerServiceResult(value: value, cursor: cursor(receipt))
    } catch {
      if readOnly {
        await release(receipt.id)
        throw error
      }
      throw ServerSSHExchangeError.unconfirmed(operationID: receipt.id)
    }
  }

  func profiles() async throws -> ServerServiceResult<[SSHProfileReadResult]> {
    let receipt = try await submit(method: "ssh.profiles.list", payload: Empty())
    if let code = receipt.error {
      await release(receipt.id)
      throw ServerServiceError.remote(code: code, message: "SSH operation: \(code)")
    }
    do {
      var profiles: [SSHProfileReadResult] = []
      var pending = Data()
      try await pages(receipt) { chunk in
        pending.append(chunk)
        while let newline = pending.firstIndex(of: 10) {
          profiles.append(
            try JSONDecoder().decode(SSHProfileReadResult.self, from: pending[..<newline]))
          pending.removeSubrange(...newline)
        }
        // A single bounded profile can exceed the normal service response size.
        guard pending.count <= 32 * 1_024 * 1_024 else { throw ServerServiceError.tooLarge }
      }
      guard pending.isEmpty else { throw ServerServiceError.invalidResponse }
      await release(receipt.id)
      return ServerServiceResult(value: profiles, cursor: cursor(receipt))
    } catch {
      await release(receipt.id)
      throw error
    }
  }

  func submit<Request: Encodable & Sendable>(
    method: String, payload: Request, beforeSubmit: (@Sendable (String) async throws -> Void)? = nil
  ) async throws
    -> Receipt
  {
    let staged = try await stage(method: method, payload: payload, beforeSubmit: beforeSubmit)
    return try await submitStaged(method: method, id: staged.id, received: staged.received)
  }

  private func stage<Request: Encodable & Sendable>(
    method: String, payload: Request, beforeSubmit: (@Sendable (String) async throws -> Void)?
  ) async throws -> (id: String, received: Int) {
    try Task.checkCancellation()
    let encoder = JSONEncoder()
    if method == "github.mutation.begin" { encoder.outputFormatting = .withoutEscapingSlashes }
    let data = try encoder.encode(payload)
    let limit = method == "github.mutation.begin" ? 2 * 1_024 * 1_024 : Self.requestLimit
    guard data.count <= limit else { throw ServerServiceError.tooLarge }
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    let receipt = try await begin(Begin(method: method, size: data.count, digest: digest))
    guard UUID(uuidString: receipt.id) != nil, receipt.state == "staging", receipt.received == 0
    else { throw ServerServiceError.invalidResponse }
    do {
      for offset in stride(from: 0, to: data.count, by: Self.chunkSize) {
        try Task.checkCancellation()
        let end = min(offset + Self.chunkSize, data.count)
        let reply: Receipt = try await call(
          "append", Chunk(id: receipt.id, offset: offset, data: data.subdata(in: offset..<end)))
        guard reply.id == receipt.id, reply.state == "staging", reply.received == end else {
          throw ServerServiceError.invalidResponse
        }
      }
      try Task.checkCancellation()
    } catch {
      await release(receipt.id)
      throw error
    }
    do {
      try await beforeSubmit?(receipt.id)
      try Task.checkCancellation()
    } catch {
      await release(receipt.id)
      throw error
    }
    return (receipt.id, data.count)
  }

  private func submitStaged(method: String, id: String, received: Int) async throws -> Receipt {
    // Once submit is sent, only status is safe. A new submit ID would duplicate
    // an accepted write whose acknowledgement was lost.
    do {
      let initial: Receipt
      do {
        initial = try await call("submit", ID(id: id))
      } catch is RejectedOwnerEpoch {
        throw RejectedExchangeSubmit()
      } catch {
        try Task.checkCancellation()
        initial = try await call("status", ID(id: id))
      }
      return try await completed(id, received: received, initial: initial)
    } catch is RejectedExchangeSubmit {
      await release(id)
      throw RejectedOwnerEpoch()
    } catch {
      guard isReadOnly(method) else {
        throw ServerSSHExchangeError.unconfirmed(operationID: id)
      }
      // Running reads reject release. Wait independently of the cancelled
      // caller, then free the completed spool and exchange slot.
      Task.detached {
        _ = try? await completed(id, received: received)
        await release(id)
      }
      throw error
    }
  }

  private func begin(_ request: Begin) async throws -> Receipt {
    let deadline = now().advanced(by: busyRetryTimeout)
    while true {
      try Task.checkCancellation()
      do {
        // Keep an accepted ID when cancellation arrives with its reply, so the
        // caller can release staging. Only an explicit busy rejection is retried.
        return try await Task.detached {
          let receipt: Receipt = try await call("begin", request)
          return receipt
        }.value
      } catch let ServerServiceError.remote(code, message) where code == "busy" {
        try Task.checkCancellation()
        guard now() < deadline else {
          throw ServerServiceError.remote(code: code, message: message)
        }
        try await sleep(busyRetryDelay)
      }
    }
  }

  private func completed(_ id: String, received: Int, initial: Receipt? = nil) async throws
    -> Receipt
  {
    var current: Receipt
    if let initial { current = initial } else { current = try await call("status", ID(id: id)) }
    let deadline = ContinuousClock.now.advanced(by: .seconds(60))
    var pollAttempt = 0
    while true {
      guard current.id == id, current.received == received,
        current.size >= 0, current.size <= Self.resultLimit
      else { throw ServerServiceError.invalidResponse }
      if current.state == "completed" { return current }
      guard current.state == "running", ContinuousClock.now < deadline else {
        throw ServerServiceError.invalidResponse
      }
      let delay = Self.pollDelays[min(pollAttempt, Self.pollDelays.count - 1)]
      pollAttempt += 1
      try await Task.sleep(for: delay)
      current = try await call("status", ID(id: id))
    }
  }

  private func pages(_ receipt: Receipt, consume: (Data) throws -> Void) async throws {
    guard receipt.size > 0 else { return }
    if receipt.size <= Self.chunkSize {
      let page = try await fetchPage(receipt, offset: 0)
      try consume(page.data)
      return
    }
    var offsets: [Int] = []
    offsets.reserveCapacity((receipt.size + Self.chunkSize - 1) / Self.chunkSize)
    for offset in stride(from: 0, to: receipt.size, by: Self.chunkSize) {
      offsets.append(offset)
    }
    try await withThrowingTaskGroup(of: (Int, Data).self) { group in
      var nextLaunch = 0
      var nextDeliver = 0
      var buffered: [Int: Data] = [:]
      while nextLaunch < min(Self.pagePipelineDepth, offsets.count) {
        let index = nextLaunch
        let offset = offsets[index]
        nextLaunch += 1
        group.addTask {
          let page = try await fetchPage(receipt, offset: offset)
          return (index, page.data)
        }
      }
      while let (index, data) = try await group.next() {
        buffered[index] = data
        while let ready = buffered.removeValue(forKey: nextDeliver) {
          try consume(ready)
          nextDeliver += 1
          if nextLaunch < offsets.count {
            let launchIndex = nextLaunch
            let offset = offsets[launchIndex]
            nextLaunch += 1
            group.addTask {
              let page = try await fetchPage(receipt, offset: offset)
              return (launchIndex, page.data)
            }
          }
        }
      }
      guard nextDeliver == offsets.count else { throw ServerServiceError.invalidResponse }
    }
  }

  private func fetchPage(_ receipt: Receipt, offset: Int) async throws -> Page {
    let page: Page = try await call("page", PageRequest(id: receipt.id, offset: offset))
    guard page.id == receipt.id, page.offset == offset, page.size == receipt.size,
      page.data.count == min(Self.chunkSize, receipt.size - offset)
    else { throw ServerServiceError.invalidResponse }
    return page
  }

  func release(_ id: String) async {
    await Task.detached {
      let _: Receipt? = try? await call("release", ID(id: id))
    }.value
  }

  private func cursor(_ receipt: Receipt) -> ServerChangeCursor {
    ServerChangeCursor(identity: identity, revision: receipt.revision)
  }

  private func isReadOnly(_ method: String) -> Bool {
    [
      "ssh.profiles.list", "ssh.profiles.read", "ssh.profiles.recovery",
      "ssh.profiles.invalidDeletionToken", "ssh.import.preview", "ssh.credentials.profile",
      "ssh.files.request",
    ].contains(method)
  }

  private func call<Request: Encodable & Sendable, Value: Decodable & Sendable>(
    _ operation: String, _ payload: Request
  ) async throws -> Value {
    try Task.checkCancellation()
    return try await client.execute(
      method: "ssh.exchange.\(operation)", payload: payload, identity: identity,
      returning: Value.self
    ).value
  }

  private struct Empty: Encodable, Sendable {}
  private struct ID: Encodable, Sendable { let id: String }
  private struct Begin: Encodable, Sendable {
    let method: String
    let size: Int
    let digest: String
  }
  private struct Chunk: Encodable, Sendable {
    let id: String
    let offset: Int
    let data: Data
  }
  private struct PageRequest: Encodable, Sendable {
    let id: String
    let offset: Int
  }
  private struct Page: Decodable, Sendable {
    let id: String
    let offset: Int
    let data: Data
    let size: Int
  }
}
