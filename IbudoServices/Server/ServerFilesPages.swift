import Foundation
import IbudoCore

/// Maps `inputs` with at most `limit` transforms in flight. Results keep input order.
func boundedOrderedMap<Input: Sendable, Output: Sendable>(
  _ inputs: [Input], limit: Int, _ transform: @escaping @Sendable (Input) async throws -> Output
) async throws -> [Output] {
  try await withThrowingTaskGroup(of: (Int, Output).self) { group in
    var results = [Output?](repeating: nil, count: inputs.count)
    for (index, input) in inputs.enumerated() {
      try Task.checkCancellation()
      if index >= limit, let (done, value) = try await group.next() { results[done] = value }
      group.addTask { (index, try await transform(input)) }
    }
    while let (done, value) = try await group.next() { results[done] = value }
    return results.map { $0! }
  }
}

extension ServerFilesService {
  private static let pagesInFlight = 4

  struct PageRequest: Encodable, Sendable {
    let token: String
    let page: Int
    let root: String
  }

  /// Fetches the stored pages of a `files.list` or `files.search` reply, in page order.
  /// The server releases the token when it serves the last page, so that one goes last.
  /// `beforeEach` runs before each page request and may throw to abort the rest.
  func fetchPages<Value: Decodable & Sendable>(
    token: String, pages: Int, root: String, owner: ServerIdentity, as: Value.Type = Value.self,
    beforeEach: @escaping @Sendable () async throws -> Void
  ) async throws -> [Value] {
    guard pages > 0 else { return [] }
    let client = client
    let fetch: @Sendable (Int) async throws -> Value = { page in
      try await beforeEach()
      return try await client.execute(
        method: "files.page", payload: PageRequest(token: token, page: page, root: root),
        identity: owner, returning: Value.self
      ).value
    }
    var values = try await boundedOrderedMap(
      Array(0..<(pages - 1)), limit: Self.pagesInFlight, fetch)
    values.append(try await fetch(pages - 1))
    return values
  }
}
