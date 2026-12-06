import Foundation
import IbudoCore
import os

public struct SessionCommandReply: Sendable {
  public let commandID: String
  /// The sequence of the batch the command recorded. That batch was on the wire before the reply.
  public let sequence: UInt64
  public let created: [String: String]
}

/// Sends `session.command` requests on the connection the session stream reads, and matches each
/// reply to its caller by request id. It is attached while the stream is subscribed.
public final class ServerSessionCommands: Sendable {
  static let idPrefix = "c-"
  private static let method = "session.command"
  private static let protocolVersion = 1
  /// Time left for a reconnect and a resend after the reply wait.
  private static let reconnectGrace: Duration = .seconds(5)
  private static let attachmentPoll: Duration = .milliseconds(25)

  struct Attachment: Sendable {
    let generation: Int
    let identity: ServerIdentity
    let connection: any ServerSessionConnection
    let routes: ServiceRoutes
  }

  private struct State {
    var attachment: Attachment?
    var generation = 0
    var lastRequestID = 0
    var closed = false
    /// Commands whose first write has not gone out yet, by arrival. The lowest goes first.
    var lastTurn = 0
    var turns: Set<Int> = []
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  private let now: @Sendable () -> ContinuousClock.Instant
  private let waitForAttachmentPoll: @Sendable (Duration) async throws -> Void

  init(
    now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
    waitForAttachmentPoll: @escaping @Sendable (Duration) async throws -> Void = {
      try await Task.sleep(for: $0)
    }
  ) {
    self.now = now
    self.waitForAttachmentPoll = waitForAttachmentPoll
  }

  func attach(
    _ connection: any ServerSessionConnection, routes: ServiceRoutes, identity: ServerIdentity
  ) -> Attachment {
    state.withLock { state in
      state.generation += 1
      let attachment = Attachment(
        generation: state.generation, identity: identity, connection: connection, routes: routes)
      state.attachment = attachment
      return attachment
    }
  }

  /// Pending callers see a disconnect.
  func detach(_ attachment: Attachment) {
    state.withLock { state in
      if state.attachment?.generation == attachment.generation { state.attachment = nil }
    }
    attachment.routes.finishAll()
  }

  /// The stream is over.
  func close() {
    let attachment = state.withLock { state -> Attachment? in
      state.closed = true
      defer { state.attachment = nil }
      return state.attachment
    }
    attachment?.routes.finishAll()
  }

  /// Sends one command and returns its reply. A refusal throws `ServerServiceError.remote` with
  /// the server's code. A connection that drops before the reply is awaited once, and the command
  /// is sent again with the same `commandID`, so the server runs it once.
  public func command<Arguments: Encodable & Sendable>(
    _ operation: String, arguments: Arguments, commandID: String = UUID().uuidString,
    timeout: Duration = .seconds(15)
  ) async throws -> SessionCommandReply {
    let entry = state.withLock { state -> (attached: Bool, turn: Int)? in
      guard !state.closed else { return nil }
      state.lastTurn += 1
      state.turns.insert(state.lastTurn)
      return (state.attachment != nil, state.lastTurn)
    }
    guard let (attached, turn) = entry else { throw ServerServiceError.disconnected }
    defer { leave(turn) }
    let started = now()
    let deadline = started + timeout + Self.reconnectGrace
    let firstDeadline = attached ? deadline : min(deadline, started + Self.reconnectGrace)
    var sentOn: Attachment?
    for attempt in 0..<2 {
      let attachment = try await attachment(
        after: sentOn?.generation, until: attempt == 0 ? firstDeadline : deadline,
        turn: attempt == 0 ? turn : nil)
      if let sentOn, sentOn.identity != attachment.identity { throw ServerServiceError.staleIdentity }
      sentOn = attachment
      let remaining = min(timeout, deadline - now())
      do {
        let line = try await send(
          operation, arguments: arguments, commandID: commandID, on: attachment, turn: turn,
          timeout: remaining)
        return try Self.reply(from: line)
      } catch ServerServiceError.disconnected {
        if attempt == 1 { throw ServerServiceError.disconnected }
      }
    }
    throw ServerServiceError.disconnected
  }

  /// Polls: a command waits for a reconnect only while the stream is between connections. With a
  /// `turn` it also waits for the commands issued before it, so several that waited out the same
  /// reconnect reach the server in the order the user made them. A resend has no turn.
  private func attachment(
    after generation: Int?, until deadline: ContinuousClock.Instant, turn: Int?
  ) async throws -> Attachment {
    while true {
      try Task.checkCancellation()
      let (current, closed, isNext) = state.withLock {
        ($0.attachment, $0.closed, turn == nil || $0.turns.min() == turn)
      }
      if closed { throw ServerServiceError.disconnected }
      let remaining = deadline - now()
      if remaining <= .zero { throw ServerServiceError.timeout }
      if let current, current.generation > (generation ?? 0), isNext { return current }
      try await waitForAttachmentPoll(min(Self.attachmentPoll, remaining))
    }
  }

  private func leave(_ turn: Int) {
    state.withLock { _ = $0.turns.remove(turn) }
  }

  /// Gives up `turn` once the request is written, or could not be.
  private func send<Arguments: Encodable & Sendable>(
    _ operation: String, arguments: Arguments, commandID: String, on attachment: Attachment,
    turn: Int, timeout: Duration
  ) async throws -> Data {
    let id = state.withLock { state in
      state.lastRequestID += 1
      return "\(Self.idPrefix)\(state.lastRequestID)"
    }
    let replies = attachment.routes.register(id)
    // Registered first, so a detach from here on finishes this reply. One before it did not.
    guard state.withLock({ $0.attachment?.generation == attachment.generation }) else {
      attachment.routes.cancel(id)
      leave(turn)
      throw ServerServiceError.disconnected
    }
    do {
      defer { leave(turn) }
      try attachment.connection.send(
        try JSONEncoder().encode(
          Envelope(
            service: Request(
              version: Self.protocolVersion, id: id, identity: attachment.identity,
              method: Self.method,
              payload: Payload(
                commandId: commandID, operation: operation, arguments: arguments)))))
    } catch is EncodingError {
      attachment.routes.cancel(id)
      throw ServerServiceError.invalidResponse
    } catch {
      attachment.routes.cancel(id)
      throw ServerServiceError.disconnected
    }
    do {
      let line = try await withThrowingTaskGroup(of: Data?.self) { group in
        group.addTask {
          var iterator = replies.makeAsyncIterator()
          return await iterator.next()
        }
        group.addTask {
          try await Task.sleep(for: timeout)
          throw ServerServiceError.timeout
        }
        defer { group.cancelAll() }
        return try await group.next() ?? nil
      }
      try Task.checkCancellation()
      guard let line else { throw ServerServiceError.disconnected }
      return line
    } catch {
      attachment.routes.cancel(id)
      throw error
    }
  }

  private static func reply(from line: Data) throws -> SessionCommandReply {
    let frame: Reply
    do {
      frame = try JSONDecoder().decode(Reply.self, from: line)
    } catch is DecodingError {
      throw ServerServiceError.invalidResponse
    }
    if let error = frame.service.error {
      if error.code == "stale_identity" { throw ServerServiceError.staleIdentity }
      throw ServerServiceError.remote(code: error.code, message: error.message)
    }
    guard let result = frame.service.result else { throw ServerServiceError.invalidResponse }
    return SessionCommandReply(
      commandID: result.commandId, sequence: result.sequence, created: result.created ?? [:])
  }

  private struct Payload<Arguments: Encodable & Sendable>: Encodable {
    let commandId: String
    let operation: String
    let arguments: Arguments
  }

  private struct Request<Arguments: Encodable & Sendable>: Encodable {
    let version: Int
    let id: String
    let identity: ServerIdentity
    let method: String
    let payload: Payload<Arguments>
  }

  private struct Envelope<Arguments: Encodable & Sendable>: Encodable {
    let op = "session"
    let service: Request<Arguments>
  }

  private struct Reply: Decodable {
    struct Result: Decodable {
      let commandId: String
      let sequence: UInt64
      let created: [String: String]?
    }
    struct Service: Decodable {
      let result: Result?
      let error: ServerSessionStream.RemoteError?
    }
    let service: Service
  }
}
