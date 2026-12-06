import Foundation
import IbudoCore
import IbudoServices

/// Lets the session stream read and write a server socket.
final class SessionConnection: ServerSessionConnection {
  let frames: AsyncThrowingStream<Data, Error>
  private let connection: LocalServerConnection

  init(_ connection: LocalServerConnection) {
    self.connection = connection
    // Unbounded: the read loop must never wait on the consumer.
    let (frames, continuation) = AsyncThrowingStream<Data, Error>.makeStream()
    self.frames = frames
    continuation.onTermination = { _ in connection.stop() }
    connection.start(
      receive: { continuation.yield($0) }, ended: { continuation.finish() })
  }

  func send(_ frame: Data) throws {
    guard case .queued = connection.sendFrame(frame) else { throw ServerServiceError.disconnected }
  }

  func close() {
    connection.stop()
  }
}
