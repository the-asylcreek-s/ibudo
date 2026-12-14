import CryptoKit
import Foundation
import IbudoCore
import os

/// Each envelope is bounded. Anonymous server spools preserve existing records
/// larger than the envelope without imposing a fixed total size.
struct ServerExchange: Sendable {
  struct Unconfirmed: Error { let id: String }

  let namespace: String
  let client: ServerServiceClient
  let identity: ServerIdentity
  private static let chunkSize = 32 * 1_024
  private static let maximumPageSize = 256 * 1_024

  struct Receipt: Decodable, Sendable {
    let id: String
    let state: String
    let received: Int
    let size: Int
    let revision: UInt64
    let error: String?
    let pageLimit: Int?
    let result: Data?
  }

  func execute<Request: Encodable & Sendable, Value: Decodable & Sendable>(
    _ method: String, payload: Request, mutation: Bool, returning: Value.Type
  ) async throws -> ServerServiceResult<Value> {
    let submitted = try await submit(method, payload: payload, mutation: mutation)
    return try await result(submitted, returning: returning, mutation: mutation)
  }

  func recover<Value: Decodable & Sendable>(_ id: String, returning: Value.Type) async throws
    -> ServerServiceResult<Value>
  {
    let receipt = try await completed(id)
    return try await result(Submitted(receipt: receipt), returning: returning, mutation: true)
  }

  func listSnippets() async throws -> ServerServiceResult<[Snippet]> {
    struct Empty: Encodable, Sendable {}
    let submitted = try await submit("list", payload: Empty(), mutation: false)
    let receipt = submitted.receipt
    do {
      try checkError(receipt)
      var pending = Data()
      var snippets: [Snippet] = []
      let consume: (Data) throws -> Void = { chunk in
        pending.append(chunk)
        while let newline = pending.firstIndex(of: 10) {
          let record = try JSONDecoder().decode(ServerSnippetRecord.self, from: pending[..<newline])
          snippets.append(try record.snippet())
          pending.removeSubrange(...newline)
        }
      }
      if let inline = submitted.inline {
        try consume(inline)
      } else {
        try await pages(receipt, consume: consume)
        releaseInBackground(receipt.id)
      }
      guard pending.isEmpty else { throw ServerServiceError.invalidResponse }
      return ServerServiceResult(value: snippets, cursor: cursor(receipt))
    } catch {
      if submitted.inline == nil { await release(receipt.id) }
      throw error
    }
  }

  private func result<Value: Decodable & Sendable>(
    _ submitted: Submitted, returning: Value.Type, mutation: Bool
  ) async throws -> ServerServiceResult<Value> {
    let receipt = submitted.receipt
    if let inline = submitted.inline {
      return ServerServiceResult(
        value: try JSONDecoder().decode(Value.self, from: inline), cursor: cursor(receipt))
    }
    do { try checkError(receipt) } catch {
      await release(receipt.id)
      throw error
    }
    do {
      var data = Data()
      try await pages(receipt) { data.append($0) }
      let value = try JSONDecoder().decode(Value.self, from: data)
      releaseInBackground(receipt.id)
      return ServerServiceResult(value: value, cursor: cursor(receipt))
    } catch {
      if mutation { throw Unconfirmed(id: receipt.id) }
      await release(receipt.id)
      throw error
    }
  }

  /// A completed receipt, or the whole result when the server answered a begin inline.
  private struct Submitted {
    var receipt: Receipt
    var inline: Data?
  }

  private static let inlineUnsupported = OSAllocatedUnfairLock(initialState: Set<String>())

  /// Reads that fit one request carry their payload in `begin`. A server that predates this refuses
  /// the field once, and its identity is remembered so the next read stages directly.
  private func submit<Request: Encodable & Sendable>(_ method: String, payload: Request, mutation: Bool)
    async throws -> Submitted
  {
    try Task.checkCancellation()
    let data = try JSONEncoder().encode(payload)
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    let key = "\(identity.serverID)/\(identity.epoch)/\(namespace)"
    let tryInline =
      !mutation && data.count <= Self.chunkSize
      && !Self.inlineUnsupported.withLock { $0.contains(key) }
    // Retain an accepted begin receipt even if the caller cancels while its
    // reply is arriving. The staging cleanup below must still know its ID.
    let receipt = try await Task.detached {
      if tryInline {
        do {
          let receipt: Receipt = try await call(
            "begin", Begin(method: method, size: data.count, digest: digest, data: data))
          return receipt
        } catch ServerServiceError.remote(_, let message)
          where message.contains("\"data\" is not allowed on begin")
        {
          _ = Self.inlineUnsupported.withLock { $0.insert(key) }
        }
      }
      let receipt: Receipt = try await call(
        "begin", Begin(method: method, size: data.count, digest: digest, data: nil))
      return receipt
    }.value
    guard UUID(uuidString: receipt.id) != nil else { throw ServerServiceError.invalidResponse }
    // A server that ignores the inline data answers like a plain begin, and the payload is staged.
    let inline = receipt.state != "staging"
    if inline {
      guard tryInline, receipt.received == data.count else { throw ServerServiceError.invalidResponse }
    } else {
      guard receipt.received == 0 else { throw ServerServiceError.invalidResponse }
    }
    if !inline {
      do {
        try await stage(receipt.id, data: data)
      } catch {
        await release(receipt.id)
        throw error
      }
    }
    if inline, receipt.state == "completed", receipt.error == nil, let result = receipt.result {
      // The server released the exchange with the reply.
      return Submitted(receipt: receipt, inline: result)
    }
    // No submit retry: status on the same ID resolves a lost acknowledgement.
    do {
      let initial: Receipt
      if inline {
        initial = receipt
      } else {
        do {
          initial = try await call("submit", ID(id: receipt.id))
        } catch is RejectedOwnerEpoch {
          throw RejectedExchangeSubmit()
        } catch {
          try Task.checkCancellation()
          initial = try await call("status", ID(id: receipt.id))
        }
      }
      return Submitted(receipt: try await completed(receipt.id, initial: initial))
    } catch is RejectedExchangeSubmit {
      await release(receipt.id)
      throw RejectedOwnerEpoch()
    } catch {
      if mutation { throw Unconfirmed(id: receipt.id) }
      // Running reads cannot be released yet. Finish cleanup independently of
      // the cancelled caller, then free the server spool and exchange slot.
      Task.detached {
        _ = try? await completed(receipt.id)
        await release(receipt.id)
      }
      throw error
    }
  }

  private func stage(_ id: String, data: Data) async throws {
    for offset in stride(from: 0, to: data.count, by: Self.chunkSize) {
      try Task.checkCancellation()
      let end = min(offset + Self.chunkSize, data.count)
      let reply: Receipt = try await call(
        "append", Chunk(id: id, offset: offset, data: data.subdata(in: offset..<end)))
      guard reply.id == id, reply.state == "staging", reply.received == end else {
        throw ServerServiceError.invalidResponse
      }
    }
    try Task.checkCancellation()
  }

  private func completed(_ id: String, initial: Receipt? = nil) async throws -> Receipt {
    guard UUID(uuidString: id) != nil else { throw ServerServiceError.invalidResponse }
    var receipt: Receipt
    if let initial { receipt = initial } else { receipt = try await call("status", ID(id: id)) }
    let deadline = ContinuousClock.now.advanced(by: .seconds(300))
    while true {
      guard receipt.id == id, receipt.size >= 0, receipt.received >= 0 else {
        throw ServerServiceError.invalidResponse
      }
      if receipt.state == "completed" { return receipt }
      guard receipt.state == "running", ContinuousClock.now < deadline else {
        throw ServerServiceError.invalidResponse
      }
      try await Task.sleep(for: .milliseconds(50))
      receipt = try await call("status", ID(id: id))
    }
  }

  /// A server that advertises `pageLimit` is asked for pages of that size. Older servers send 32 KiB
  /// pages and refuse the field, so any page up to the requested size is accepted.
  private func pages(_ receipt: Receipt, consume: (Data) throws -> Void) async throws {
    let pageSize = receipt.pageLimit.map { min(max($0, 1), Self.maximumPageSize) }
    var offset = 0
    while offset < receipt.size {
      try Task.checkCancellation()
      let page: Page = try await call(
        "page", PageRequest(id: receipt.id, offset: offset, pageSize: pageSize))
      guard page.id == receipt.id, page.offset == offset, page.size == receipt.size,
        !page.data.isEmpty, page.data.count <= min(pageSize ?? Self.chunkSize, receipt.size - offset)
      else { throw ServerServiceError.invalidResponse }
      try consume(page.data)
      offset += page.data.count
    }
  }

  private func checkError(_ receipt: Receipt) throws {
    if let code = receipt.error {
      throw ServerServiceError.remote(code: code, message: "\(namespace.capitalized) operation: \(code)")
    }
  }

  /// Nothing depends on a release after a result was read, and the server expires it regardless.
  private func releaseInBackground(_ id: String) {
    Task.detached { await release(id) }
  }

  private func release(_ id: String) async {
    await Task.detached {
      let _: Receipt? = try? await call("release", ID(id: id))
    }.value
  }

  private func cursor(_ receipt: Receipt) -> ServerChangeCursor {
    ServerChangeCursor(identity: identity, revision: receipt.revision)
  }
  private func call<Request: Encodable & Sendable, Value: Decodable & Sendable>(
    _ method: String, _ payload: Request
  ) async throws -> Value {
    try Task.checkCancellation()
    return try await client.execute(
      method: "\(namespace).exchange.\(method)", payload: payload, identity: identity,
      returning: Value.self
    ).value
  }

  private struct ID: Encodable, Sendable { let id: String }
  private struct Begin: Encodable, Sendable {
    let method: String
    let size: Int
    let digest: String
    let data: Data?
  }
  private struct Chunk: Encodable, Sendable {
    let id: String
    let offset: Int
    let data: Data
  }
  private struct PageRequest: Encodable, Sendable {
    let id: String
    let offset: Int
    let pageSize: Int?
  }
  private struct Page: Decodable, Sendable {
    let id: String
    let offset: Int
    let data: Data
    let size: Int
  }
}
