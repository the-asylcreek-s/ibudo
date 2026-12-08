/// Maps `items` with at most `limit` transforms in flight, returning results in the input order.
/// The first thrown error cancels the transforms still running and is rethrown.
func boundedConcurrentMap<Item: Sendable, Result: Sendable>(
  _ items: [Item], limit: Int,
  _ transform: @escaping @Sendable (Int, Item) async throws -> Result
) async throws -> [Result] {
  var results = [Result?](repeating: nil, count: items.count)
  try await withThrowingTaskGroup(of: (Int, Result).self) { group in
    var next = 0
    func addNext() {
      guard next < items.count else { return }
      let index = next
      next += 1
      group.addTask { (index, try await transform(index, items[index])) }
    }
    for _ in 0..<max(1, limit) { addNext() }
    while let (index, result) = try await group.next() {
      results[index] = result
      addNext()
    }
  }
  return results.compactMap { $0 }
}
