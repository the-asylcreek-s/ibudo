import Foundation
import IbudoCore
import Testing

@Suite("FilePreviewPipelinedReadSwiftPMTests")
struct FilePreviewPipelinedReadSwiftPMTests {
  private struct Boom: Error {}

  /// Holds each read until the test releases it, so completion order is under the test's control.
  private actor Gate {
    private var waiting: [Int: CheckedContinuation<Void, Never>] = [:]
    private(set) var started: [Int] = []
    private(set) var inFlight = 0
    private(set) var peak = 0

    func hold(_ offset: Int) async {
      started.append(offset)
      inFlight += 1
      peak = max(peak, inFlight)
      await withCheckedContinuation { waiting[offset] = $0 }
      inFlight -= 1
    }

    func release(_ offset: Int) {
      waiting.removeValue(forKey: offset)?.resume()
    }

    func isWaiting(_ offset: Int) -> Bool { waiting[offset] != nil }
  }

  private func waitUntil(_ condition: () async -> Bool) async {
    for _ in 0..<2_000 {
      if await condition() { return }
      try? await Task.sleep(for: .milliseconds(2))
    }
  }

  private func bytes(_ range: Range<Int>) -> Data { Data(range.map { UInt8($0 % 251) }) }

  @Test func deliversInOffsetOrderWhenReadsCompleteInReverse() async throws {
    let gate = Gate()
    let source = bytes(0..<40)
    let collected = Collected()
    let run = Task {
      try await readPipelined(
        start: 0, end: 40, chunkSize: 10, depth: 4,
        read: { offset, count in
          await gate.hold(offset)
          return source.subdata(in: offset..<(offset + count))
        },
        consume: { collected.append($0) })
    }
    await waitUntil { await gate.isWaiting(30) }
    for offset in [30, 20, 10, 0] { await gate.release(offset) }
    try await run.value

    #expect(collected.data == source)
  }

  @Test func neverHasMoreThanDepthReadsInFlight() async throws {
    let gate = Gate()
    let run = Task {
      try await readPipelined(
        start: 0, end: 100, chunkSize: 10, depth: 4,
        read: { offset, count in
          await gate.hold(offset)
          return Data(repeating: 1, count: count)
        },
        consume: { _ in })
    }
    await waitUntil { await gate.isWaiting(30) }
    for offset in stride(from: 0, to: 100, by: 10) {
      await waitUntil { await gate.isWaiting(offset) }
      await gate.release(offset)
    }
    try await run.value

    #expect(await gate.peak == 4)
  }

  @Test func shortChunkFallsBackToSequentialWithoutGapsOrDuplicates() async throws {
    let source = bytes(0..<50)
    let collected = Collected()
    try await readPipelined(
      start: 0, end: 50, chunkSize: 10, depth: 4,
      read: { offset, count in
        let available = min(count, offset == 10 ? 4 : count)
        return source.subdata(in: offset..<(offset + available))
      },
      consume: { collected.append($0) })

    #expect(collected.data == source)
  }

  @Test func errorCancelsTheReadsStillInFlight() async throws {
    let gate = Gate()
    let cancelled = Collected()
    let run = Task {
      try await readPipelined(
        start: 0, end: 40, chunkSize: 10, depth: 4,
        read: { offset, count in
          if offset == 0 {
            await waitForSiblings(gate)
            throw Boom()
          }
          await gate.hold(offset)
          if Task.isCancelled { cancelled.append(Data([UInt8(offset)])) }
          return Data(repeating: 1, count: count)
        },
        consume: { _ in })
    }
    await #expect(throws: Boom.self) { try await run.value }
    for offset in [10, 20, 30] { await gate.release(offset) }
    await waitUntil { cancelled.data.count == 3 }

    #expect(cancelled.data.count == 3)
  }

  private func waitForSiblings(_ gate: Gate) async {
    await waitUntil { await gate.isWaiting(30) }
  }
}

private final class Collected: @unchecked Sendable {
  private let lock = NSLock()
  private var storage = Data()
  var data: Data { lock.withLock { storage } }
  func append(_ chunk: Data) { lock.withLock { storage.append(chunk) } }
}
