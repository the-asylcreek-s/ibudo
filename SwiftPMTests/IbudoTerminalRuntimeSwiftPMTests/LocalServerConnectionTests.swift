import Darwin
import Foundation
import Testing

@testable import IbudoTerminalRuntime

struct LocalServerConnectionTests {
  /// The server drops a viewer whose single event write takes longer than five seconds.
  @Test(.timeLimit(.minutes(1))) func largeSnapshotLineArrivesWithinServerWriteDeadline() async throws {
    let peer = try PrivateSocketPeer()
    let connection = try LocalServerConnection(path: peer.path)
    defer { connection.stop() }
    let accepted = accept(peer.listener, nil, nil)
    try #require(accepted >= 0)
    defer { Darwin.close(accepted) }

    let line = Data(repeating: UInt8(ascii: "a"), count: 6 * 1024 * 1024) + Data("\nbc\n".utf8)
    let received = AsyncStream<Int>.makeStream()
    let started = ContinuousClock.now
    connection.start(receive: { received.continuation.yield($0.count) }, ended: { received.continuation.finish() })
    Thread.detachNewThread {
      line.withUnsafeBytes { raw in
        var written = 0
        while written < raw.count {
          let count = Darwin.write(accepted, raw.baseAddress!.advanced(by: written), raw.count - written)
          guard count > 0 else { return }
          written += count
        }
      }
      // EOF ends the stream, so a framing regression fails instead of waiting forever.
      shutdown(accepted, SHUT_WR)
    }
    var iterator = received.stream.makeAsyncIterator()
    #expect(await iterator.next() == 6 * 1024 * 1024)
    #expect(started.duration(to: .now) < .seconds(5))
    #expect(await iterator.next() == 2)
  }
}
