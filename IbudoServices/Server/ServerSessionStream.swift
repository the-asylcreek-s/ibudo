import Foundation
import IbudoCore
import os

/// One long-lived socket carrying NDJSON lines.
public protocol ServerSessionConnection: Sendable {
  /// One line per element, without the newline. Finishing means end of file.
  var frames: AsyncThrowingStream<Data, Error> { get }
  /// One JSON object. The connection terminates the line.
  func send(_ frame: Data) throws
  func close()
}

/// A view on the server's session: a snapshot, then numbered row batches. It reconnects with
/// its cursor and owns that cursor. A consumer that needs a fresh snapshot makes a new stream.
/// With `resumeAfter`, the first subscribe resumes from a sequence the consumer already holds
/// (a `session.read`'s), so no snapshot is sent unless the server cannot replay from it.
public final class ServerSessionStream: Sendable {
  public static let method = "session.subscribe"
  private static let protocolVersion = ServerProtocol.envelopeVersion

  public static func isAvailable(in info: ServerInfo) -> Bool {
    info.methods.contains(method)
  }

  /// 250 ms doubling per attempt, capped at 10 s.
  public static func defaultRetryDelay(_ attempt: Int) -> Duration {
    min(.milliseconds(250 * (1 << min(attempt, 10))), .seconds(10))
  }

  /// Unbounded: a dropped event would break consecutive sequences.
  public let events: AsyncThrowingStream<ServerSessionEvent, Error>
  /// Sends commands on the connection the events come from.
  public let commands: ServerSessionCommands
  private let task: Task<Void, Never>
  private let continuation: AsyncThrowingStream<ServerSessionEvent, Error>.Continuation

  /// With `followsEpochChange`, a restarted server of the same installation is adopted and the
  /// stream starts over from a snapshot. Otherwise the stream is bound to `identity` and ends.
  public init(
    identity: ServerIdentity, followsEpochChange: Bool, resumeAfter: UInt64? = nil,
    connect: @escaping @Sendable () async throws -> any ServerSessionConnection,
    retryDelay: @escaping @Sendable (_ attempt: Int) -> Duration =
      ServerSessionStream.defaultRetryDelay
  ) {
    let (events, continuation) = AsyncThrowingStream<ServerSessionEvent, Error>.makeStream()
    let commands = ServerSessionCommands()
    let task = Task {
      var run = Run(
        identity: identity, followsEpochChange: followsEpochChange, resumeAfter: resumeAfter,
        connect: connect, retryDelay: retryDelay, continuation: continuation, commands: commands)
      await run.start()
      commands.close()
    }
    continuation.onTermination = { _ in task.cancel() }
    self.events = events
    self.commands = commands
    self.task = task
    self.continuation = continuation
  }

  public func stop() {
    continuation.finish()
    task.cancel()
    commands.close()
  }
}

/// Replies are matched to their request by `service.id`.
final class ServiceRoutes: Sendable {
  private let pending = OSAllocatedUnfairLock(
    initialState: [String: AsyncStream<Data>.Continuation]())

  func register(_ id: String) -> AsyncStream<Data> {
    let (replies, continuation) = AsyncStream<Data>.makeStream(bufferingPolicy: .bufferingNewest(1))
    pending.withLock { $0[id] = continuation }
    return replies
  }

  /// Returns false when no request is waiting for `id`.
  func deliver(_ id: String, _ frame: Data) -> Bool {
    guard let continuation = pending.withLock({ $0.removeValue(forKey: id) }) else { return false }
    continuation.yield(frame)
    continuation.finish()
    return true
  }

  /// A request that gave up: its reply, if it still comes, matches nothing.
  func cancel(_ id: String) {
    pending.withLock { $0.removeValue(forKey: id) }?.finish()
  }

  /// The connection ended: every waiter sees its reply stream finish empty.
  func finishAll() {
    let all = pending.withLock { state in
      defer { state.removeAll() }
      return Array(state.values)
    }
    for continuation in all { continuation.finish() }
  }
}

private struct SubscribePayload: Encodable { let afterSequence: UInt64? }

private struct SubscribeRequest: Encodable {
  let version: Int
  let id: String
  let identity: ServerIdentity
  let method: String
  let payload: SubscribePayload
}

private struct SubscribeEnvelope: Encodable {
  let op = "session"
  let service: SubscribeRequest
}

extension ServerSessionStream {
  private enum Retry {
    case afterDelay
    case immediately
  }

  private struct Run {
    var identity: ServerIdentity
    let followsEpochChange: Bool
    let connect: @Sendable () async throws -> any ServerSessionConnection
    let retryDelay: @Sendable (Int) -> Duration
    let continuation: AsyncThrowingStream<ServerSessionEvent, Error>.Continuation
    let commands: ServerSessionCommands
    var cursor: UInt64?
    var attempt = 0
    var lastRequestID = 0

    init(
      identity: ServerIdentity, followsEpochChange: Bool, resumeAfter: UInt64?,
      connect: @escaping @Sendable () async throws -> any ServerSessionConnection,
      retryDelay: @escaping @Sendable (Int) -> Duration,
      continuation: AsyncThrowingStream<ServerSessionEvent, Error>.Continuation,
      commands: ServerSessionCommands
    ) {
      self.identity = identity
      self.followsEpochChange = followsEpochChange
      cursor = resumeAfter
      self.connect = connect
      self.retryDelay = retryDelay
      self.continuation = continuation
      self.commands = commands
    }

    mutating func start() async {
      do {
        try await reconnectLoop()
      } catch is CancellationError {
        continuation.finish()
      } catch {
        continuation.finish(throwing: error)
      }
    }

    private mutating func reconnectLoop() async throws {
      while true {
        try Task.checkCancellation()
        let connection: any ServerSessionConnection
        do {
          connection = try await connect()
        } catch {
          try Task.checkCancellation()
          try await backOff()
          continue
        }
        var retry = Retry.afterDelay
        do {
          retry = try await stream(on: connection)
        } catch ServerServiceError.timeout, ServerServiceError.disconnected,
          ServerServiceError.transport
        {}
        if case .afterDelay = retry { try await backOff() }
      }
    }

    private mutating func backOff() async throws {
      let delay = retryDelay(attempt)
      attempt += 1
      try await Task.sleep(for: delay)
    }

    private mutating func stream(on connection: any ServerSessionConnection) async throws -> Retry {
      defer { connection.close() }
      var frames = connection.frames.makeAsyncIterator()
      let routes = ServiceRoutes()
      lastRequestID += 1
      let id = "s-\(lastRequestID)"
      var replies = routes.register(id).makeAsyncIterator()
      do {
        try connection.send(try subscribeFrame(id: id))
      } catch is EncodingError {
        throw ServerServiceError.invalidResponse
      } catch {
        throw ServerServiceError.disconnected
      }

      guard let first = try await nextFrame(&frames) else { return .afterDelay }
      guard case .service(let replyID) = try ServerSessionStream.decode(first, identity: identity)
      else { throw ServerServiceError.invalidResponse }
      guard routes.deliver(replyID, first), let reply = await replies.next() else {
        throw ServerServiceError.requestMismatch
      }
      if let retry = try acknowledge(reply) { return retry }
      let attachment = commands.attach(connection, routes: routes, identity: identity)
      defer { commands.detach(attachment) }

      while let line = try await nextFrame(&frames) {
        switch try ServerSessionStream.decode(line, identity: identity) {
        case .service(let replyID):
          // A command whose caller gave up has no waiter; its reply is not a failure of the stream.
          if !routes.deliver(replyID, line), !replyID.hasPrefix(ServerSessionCommands.idPrefix),
            let retry = try fail(line)
          { return retry }
        case .event(.snapshot(let snapshot)):
          // The server may restart the mirror below our cursor.
          cursor = snapshot.sequence
          continuation.yield(.snapshot(snapshot))
        case .event(.batch(let batch)):
          guard let current = cursor, batch.sequence <= current + 1 else {
            cursor = nil
            return .afterDelay
          }
          guard batch.sequence > current else { continue }
          cursor = batch.sequence
          continuation.yield(.batch(batch))
        case .event(let event):
          continuation.yield(event)
        case .ignored:
          continue
        }
      }
      return .afterDelay
    }

    private func nextFrame(_ frames: inout AsyncThrowingStream<Data, Error>.Iterator) async throws
      -> Data?
    {
      do {
        return try await frames.next()
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        throw ServerServiceError.disconnected
      }
    }

    private func subscribeFrame(id: String) throws -> Data {
      try JSONEncoder().encode(
        SubscribeEnvelope(
          service: SubscribeRequest(
            version: ServerSessionStream.protocolVersion, id: id, identity: identity,
            method: ServerSessionStream.method,
            payload: SubscribePayload(afterSequence: cursor))))
    }

    /// Validates the subscribe reply as `ServerServiceClient` validates a call reply.
    /// Returns nil when the stream may proceed.
    private mutating func acknowledge(_ reply: Data) throws -> Retry? {
      let response: Response
      do {
        response = try JSONDecoder().decode(Reply.self, from: reply).service
      } catch is DecodingError {
        throw ServerServiceError.invalidResponse
      }
      if let mismatch = ServerWireVersionMismatch(
        viewer: ServerSessionStream.protocolVersion, remote: response.version)
      {
        throw ServerServiceError.versionMismatch(mismatch)
      }
      // A server without host services answers with no identity.
      if response.error?.code == "unavailable" { return .afterDelay }
      guard let replied = response.identity, !replied.serverID.isEmpty, !replied.epoch.isEmpty
      else { throw ServerServiceError.invalidResponse }
      if replied != identity {
        guard followsEpochChange, replied.serverID == identity.serverID,
          response.error?.code == "stale_identity", response.error?.phase == "before_execution"
        else { throw ServerServiceError.staleIdentity }
        identity = replied
        cursor = nil
        return .immediately
      }
      if let error = response.error { return try Self.retry(for: error) }
      guard let mode = response.result?.mode, mode == "snapshot" || mode == "resume" else {
        throw ServerServiceError.invalidResponse
      }
      attempt = 0
      return nil
    }

    /// A reply nobody waits for is the server ending the stream, as for an oversize snapshot.
    private func fail(_ line: Data) throws -> Retry? {
      let failure: Failure
      do {
        failure = try JSONDecoder().decode(Failure.self, from: line)
      } catch is DecodingError {
        throw ServerServiceError.invalidResponse
      }
      return try failure.service.error.map(Self.retry(for:))
    }

    private static func retry(for error: RemoteError) throws -> Retry {
      // Storage that is starting or busy recovers. A schema or ledger failure does not.
      if ["unavailable", "storage_unavailable", "storage_busy"].contains(error.code) {
        return .afterDelay
      }
      if let phase = error.phase {
        throw ServerServiceError.remoteWithPhase(
          code: error.code, message: error.message, phase: phase)
      }
      throw ServerServiceError.remote(code: error.code, message: error.message)
    }
  }
}
