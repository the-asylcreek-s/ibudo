import Foundation

/// Reads `start..<end` in `chunkSize` pieces with up to `depth` reads in flight, delivering bytes in
/// offset order. A short chunk invalidates the reads queued behind it, so the rest is read
/// sequentially from the bytes actually received.
public func readPipelined(
  start: Int, end: Int, chunkSize: Int, depth: Int = 4,
  read: @escaping @Sendable (_ offset: Int, _ count: Int) async throws -> Data,
  consume: (Data) throws -> Void
) async throws {
  var offset = start
  var nextLaunch = start
  var inFlight: [(count: Int, task: Task<Data, Error>)] = []
  defer { inFlight.forEach { $0.task.cancel() } }

  while offset < end {
    try Task.checkCancellation()
    while inFlight.count < depth, nextLaunch < end {
      let launchOffset = nextLaunch
      let count = min(chunkSize, end - launchOffset)
      inFlight.append((count, Task { try await read(launchOffset, count) }))
      nextLaunch += count
    }
    let head = inFlight.removeFirst()
    let data = try await head.task.value
    try consume(data)
    offset += data.count
    if data.count < head.count { break }
  }

  inFlight.forEach { $0.task.cancel() }
  inFlight = []
  while offset < end {
    try Task.checkCancellation()
    let data = try await read(offset, min(chunkSize, end - offset))
    guard !data.isEmpty else { throw URLError(.zeroByteResource) }
    try consume(data)
    offset += data.count
  }
}
