import CryptoKit
import Foundation
import IbudoCore

/// Each envelope is bounded. Anonymous server spools preserve existing records
/// larger than the envelope without imposing a fixed total size.
struct ServerExchange: Sendable {
  struct Unconfirmed: Error { let id: String }

  let namespace: String
  let client: ServerServiceClient
  let identity: ServerIdentity
  private static let chunkSize = 32 * 1_024

  struct Receipt: Decodable, Sendable {
    let id: String
    let state: String
    let received: Int
    let size: Int
    let revision: UInt64
    let error: String?
  }

  func execute<Request: Encodable & Sendable, Value: Decodable & Sendable>(
    _ method: String, payload: Request, mutation: Bool, returning: Value.Type
  ) async throws -> ServerServiceResult<Value> {
    let receipt = try await submit(method, payload: payload, mutation: mutation)
    return try await result(receipt, returning: returning, mutation: mutation)
  }

  func recover<Value: Decodable & Sendable>(_ id: String, returning: Value.Type) async throws
    -> ServerServiceResult<Value>
  {
    let receipt = try await completed(id)
    return try await result(receipt, returning: returning, mutation: true)
  }

  func listSnippets() async throws -> ServerServiceResult<[Snippet]> {
    struct Empty: Encodable, Sendable {}
    let receipt = try await submit("list", payload: Empty(), mutation: false)
    do {
      try checkError(receipt)
      var pending = Data()
      var snippets: [Snippet] = []
      try await pages(receipt) { chunk in
        pending.append(chunk)
        while let newline = pending.firstIndex(of: 10) {
          let record = try JSONDecoder().decode(ServerSnippetRecord.self, from: pending[..<newline])
          snippets.append(try record.snippet())
          pending.removeSubrange(...newline)
        }
      }
      guard pending.isEmpty else { throw ServerServiceError.invalidResponse }
      await release(receipt.id)
      return ServerServiceResult(value: snippets, cursor: cursor(receipt))
    } catch {
      await release(receipt.id)
      throw error
    }
  }

  private func result<Value: Decodable & Sendable>(
    _ receipt: Receipt, returning: Value.Type, mutation: Bool
  ) async throws -> ServerServiceResult<Value> {
    do { try checkError(receipt) } catch {
      await release(receipt.id)
      throw error
    }
    do {
      var data = Data()
      try await pages(receipt) { data.append($0) }
      let value = try JSONDecoder().decode(Value.self, from: data)
      await release(receipt.id)
      return ServerServiceResult(value: value, cursor: cursor(receipt))
    } catch {
      if mutation { throw Unconfirmed(id: receipt.id) }
      await release(receipt.id)
      throw error
    }
  }

  private func submit<Request: Encodable & Sendable>(_ method: String, payload: Request, mutation: Bool)
    async throws -> Receipt
  {
    try Task.checkCancellation()
    let data = try JSONEncoder().encode(payload)
    let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    // Retain an accepted begin receipt even if the caller cancels while its
    // reply is arriving. The staging cleanup below must still know its ID.
    let receipt = try await Task.detached {
      let receipt: Receipt = try await call(
        "begin", Begin(method: method, size: data.count, digest: digest))
      return receipt
    }.value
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
    // No submit retry: status on the same ID resolves a lost acknowledgement.
    do {
      let initial: Receipt
      do {
        initial = try await call("submit", ID(id: receipt.id))
      } catch is RejectedOwnerEpoch {
        throw RejectedExchangeSubmit()
      } catch {
        try Task.checkCancellation()
        initial = try await call("status", ID(id: receipt.id))
      }
      return try await completed(receipt.id, initial: initial)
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

  private func pages(_ receipt: Receipt, consume: (Data) throws -> Void) async throws {
    var offset = 0
    while offset < receipt.size {
      try Task.checkCancellation()
      let page: Page = try await call("page", PageRequest(id: receipt.id, offset: offset))
      guard page.id == receipt.id, page.offset == offset, page.size == receipt.size,
        page.data.count == min(Self.chunkSize, receipt.size - offset)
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
