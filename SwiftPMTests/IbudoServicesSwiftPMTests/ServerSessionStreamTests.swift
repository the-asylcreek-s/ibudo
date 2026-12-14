import Foundation
import IbudoCore
import Testing
import os

@testable import IbudoServices

struct ServerSessionStreamTests {
  private let identity = ServerIdentity(serverID: "owner", epoch: "e1")

  @Test(.timeLimit(.minutes(1)))
  func snapshotThenBatchesInOrder() async throws {
    let connection = FakeConnection([
      Frames.ack("s-1"), Frames.snapshot(12),
      Frames.batch(
        13,
        upserts: #"{"paneTabs":[{"id":"p1","workspaceTabID":"t1","position":0,"kind":"terminal","#
          + #""payload":"{}","updatedAt":"t0"}]}"#,
        deletes: #"[{"table":"layouts","id":"t1"}]"#),
      Frames.batch(14),
    ])
    let stream = makeStream(FakeConnector([.connection(connection)]))
    defer { stream.stop() }
    var events = stream.events.makeAsyncIterator()

    guard case .snapshot(let snapshot)? = try await events.next() else {
      Issue.record("expected a snapshot")
      return
    }
    #expect(snapshot.identity == identity)
    #expect(snapshot.sequence == 12)
    #expect(snapshot.cause == "subscribe")
    guard case .batch(let batch)? = try await events.next() else {
      Issue.record("expected a batch")
      return
    }
    #expect(batch.sequence == 13)
    #expect(batch.upserts.paneTabs.map(\.id) == ["p1"])
    #expect(batch.upserts.windows.isEmpty)
    #expect(batch.upserts.layoutSnapshots.isEmpty)
    #expect(batch.deletes.map(\.table) == [.layouts])
    #expect(batch.deletes.map(\.id) == ["t1"])
    #expect(try await events.next()?.label == "batch 14")

    let subscribe = try #require(connection.sent.first)
    #expect(subscribe["op"] as? String == "session")
    let service = try #require(subscribe["service"] as? [String: Any])
    #expect(service["version"] as? Int == 1)
    #expect(service["id"] as? String == "s-1")
    #expect(service["method"] as? String == "session.subscribe")
    #expect(service["identity"] as? [String: String] == ["serverID": "owner", "epoch": "e1"])
    #expect((service["payload"] as? [String: Any])?.isEmpty == true)
  }

  @Test(.timeLimit(.minutes(1)))
  func aBatchWithARevealAndNoRowsDecodesAndKeepsTheSequence() async throws {
    let empty =
      #"{"windows":[],"workspaces":[],"workspaceTabs":[],"paneTabs":[],"layoutSnapshots":[]}"#
    let connection = FakeConnection([
      Frames.ack("s-1"), Frames.snapshot(12),
      Frames.batch(13, upserts: empty, reveal: #"{"paneID":"preview","sourcePaneID":"p1"}"#),
      Frames.batch(14),
    ])
    let stream = makeStream(FakeConnector([.connection(connection)]))
    defer { stream.stop() }
    var events = stream.events.makeAsyncIterator()

    _ = try await events.next()
    guard case .batch(let revealed)? = try await events.next() else {
      Issue.record("expected a batch")
      return
    }
    #expect(revealed.sequence == 13)
    #expect(revealed.reveal == ServerSessionEvent.Reveal(paneID: "preview", sourcePaneID: "p1"))
    #expect(revealed.upserts.paneTabs.isEmpty)
    #expect(revealed.deletes.isEmpty)
    guard case .batch(let plain)? = try await events.next() else {
      Issue.record("expected a batch")
      return
    }
    #expect(plain.sequence == 14)
    #expect(plain.reveal == nil)
  }

  @Test(.timeLimit(.minutes(1)))
  func batchesAtOrBelowLastSequenceAreDropped() async throws {
    let connection = FakeConnection([
      Frames.ack("s-1"), Frames.snapshot(12), Frames.batch(13), Frames.batch(13),
      Frames.batch(12), Frames.batch(14),
    ])
    let stream = makeStream(FakeConnector([.connection(connection)]))
    defer { stream.stop() }
    #expect(
      try await labels(stream, count: 3) == ["snapshot 12", "batch 13", "batch 14"])
  }

  @Test(.timeLimit(.minutes(1)))
  func gapClearsCursorAndResubscribes() async throws {
    let gapped = FakeConnection([Frames.ack("s-1"), Frames.snapshot(12), Frames.batch(15)])
    let fresh = FakeConnection([Frames.ack("s-2"), Frames.snapshot(20)])
    let stream = makeStream(FakeConnector([.connection(gapped), .connection(fresh)]))
    defer { stream.stop() }
    #expect(try await labels(stream, count: 2) == ["snapshot 12", "snapshot 20"])
    for await _ in gapped.closed {}
    #expect(fresh.afterSequences == [nil])
  }

  @Test(.timeLimit(.minutes(1)))
  func dropResumesFromLastSequence() async throws {
    let first = FakeConnection(
      [Frames.ack("s-1"), Frames.snapshot(12), Frames.batch(13)], finishes: true)
    let second = FakeConnection(
      [Frames.ack("s-2", mode: "resume"), Frames.batch(14), Frames.batch(15)])
    let stream = makeStream(FakeConnector([.connection(first), .connection(second)]))
    defer { stream.stop() }
    #expect(
      try await labels(stream, count: 4)
        == ["snapshot 12", "batch 13", "batch 14", "batch 15"])
    #expect(first.afterSequences == [nil])
    #expect(second.afterSequences == [13])
  }

  @Test(.timeLimit(.minutes(1)))
  func firstSubscribeCarriesTheSeededSequence() async throws {
    let connection = FakeConnection([Frames.ack("s-1", mode: "resume"), Frames.batch(42)])
    let stream = makeStream(FakeConnector([.connection(connection)]), resumeAfter: 41)
    defer { stream.stop() }
    #expect(try await labels(stream, count: 1) == ["batch 42"])
    #expect(connection.afterSequences == [41])
  }

  @Test(.timeLimit(.minutes(1)))
  func seededCursorYieldsToAnEpochChange() async throws {
    let stale = FakeConnection([Frames.failure("s-1", "stale_identity", epoch: "e2")])
    let restarted = FakeConnection([Frames.ack("s-2", epoch: "e2"), Frames.snapshot(3)])
    let stream = makeStream(
      FakeConnector([.connection(stale), .connection(restarted)]), resumeAfter: 41)
    defer { stream.stop() }
    #expect(try await labels(stream, count: 1) == ["snapshot 3"])
    #expect(stale.afterSequences == [41])
    #expect(restarted.afterSequences == [nil])
  }

  @Test(.timeLimit(.minutes(1)))
  func connectFailuresBackOffAndReset() async throws {
    let connection = FakeConnection([Frames.ack("s-1"), Frames.snapshot(1)], finishes: true)
    let (attempts, record) = AsyncStream<Int>.makeStream()
    let stream = makeStream(
      FakeConnector([.failure, .failure, .connection(connection)]),
      retryDelay: { record.yield($0); return .zero })
    defer { stream.stop() }
    var seen: [Int] = []
    for await attempt in attempts {
      seen.append(attempt)
      if seen.count == 3 { break }
    }
    // Two failures grow the delay. A good reply resets it before the connection drops.
    #expect(seen == [0, 1, 0])
  }

  @Test(.timeLimit(.minutes(1)))
  func epochChangeRestartsFromSnapshot() async throws {
    let first = FakeConnection(
      [Frames.ack("s-1"), Frames.snapshot(50)], finishes: true)
    let stale = FakeConnection([Frames.failure("s-2", "stale_identity", epoch: "e2")])
    let restarted = FakeConnection([Frames.ack("s-3", epoch: "e2"), Frames.snapshot(3)])
    let delays = OSAllocatedUnfairLock(initialState: [Int]())
    let stream = makeStream(
      FakeConnector([.connection(first), .connection(stale), .connection(restarted)]),
      retryDelay: { attempt in
        delays.withLock { $0.append(attempt) }
        return .zero
      })
    defer { stream.stop() }
    var events = stream.events.makeAsyncIterator()
    #expect(try await events.next()?.label == "snapshot 50")
    guard case .snapshot(let snapshot)? = try await events.next() else {
      Issue.record("expected a snapshot")
      return
    }
    // A lower sequence is a new epoch's counter, not a stale frame.
    #expect(snapshot.sequence == 3)
    #expect(snapshot.identity == ServerIdentity(serverID: "owner", epoch: "e2"))
    #expect(stale.afterSequences == [50])
    #expect(stale.subscribeIdentities == [identity])
    #expect(restarted.afterSequences == [nil])
    #expect(restarted.subscribeIdentities == [ServerIdentity(serverID: "owner", epoch: "e2")])
    // Only the dropped first connection waited. The epoch change reconnected at once.
    #expect(delays.withLock { $0 } == [0])
  }

  @Test(.timeLimit(.minutes(1)), arguments: [
    (follows: false, serverID: "owner", epoch: "e2"),
    (follows: true, serverID: "other", epoch: "e1"),
  ])
  func epochChangeFinishesWhenNotFollowed(follows: Bool, serverID: String, epoch: String)
    async throws
  {
    let stale = FakeConnection([
      Frames.failure("s-1", "stale_identity", epoch: epoch, serverID: serverID)
    ])
    let connector = FakeConnector([.connection(stale)])
    let stream = makeStream(connector, follows: follows)
    defer { stream.stop() }
    await #expect(throws: ServerServiceError.staleIdentity) {
      for try await _ in stream.events {}
    }
    #expect(connector.connectCount == 1)
  }

  @Test(.timeLimit(.minutes(1)), arguments: ["storage_unavailable", "storage_busy", "unavailable"])
  func retryableErrorCodesReconnect(code: String) async throws {
    let refused =
      code == "unavailable"
      ? FakeConnection([Frames.failure("s-1", code, epoch: "", serverID: "")])
      : FakeConnection([Frames.failure("s-1", code)])
    let ready = FakeConnection([Frames.ack("s-2"), Frames.snapshot(1)])
    let stream = makeStream(FakeConnector([.connection(refused), .connection(ready)]))
    defer { stream.stop() }
    #expect(try await labels(stream, count: 1) == ["snapshot 1"])
  }

  @Test(
    .timeLimit(.minutes(1)),
    arguments: [
      "incompatible", "invalid_request", "snapshot_too_large", "unsupported_method",
      "storage_schema_too_new",
    ])
  func fatalErrorCodesFinish(code: String) async throws {
    let connector = FakeConnector([
      .connection(FakeConnection([Frames.failure("s-1", code)])),
      .connection(FakeConnection([Frames.ack("s-2"), Frames.snapshot(1)])),
    ])
    let stream = makeStream(connector)
    defer { stream.stop() }
    await #expect(throws: ServerServiceError.remote(code: code, message: "m")) {
      for try await _ in stream.events {}
    }
    #expect(connector.connectCount == 1)
  }

  @Test(.timeLimit(.minutes(1)))
  func midStreamSnapshotTooLargeFinishes() async throws {
    let connection = FakeConnection([
      Frames.ack("s-1"), Frames.snapshot(1), Frames.failure("", "snapshot_too_large"),
    ])
    let stream = makeStream(FakeConnector([.connection(connection)]))
    defer { stream.stop() }
    var events = stream.events.makeAsyncIterator()
    #expect(try await events.next()?.label == "snapshot 1")
    await #expect(throws: ServerServiceError.remote(code: "snapshot_too_large", message: "m")) {
      _ = try await events.next()
    }
  }

  @Test(.timeLimit(.minutes(1)))
  func versionMismatchFinishes() async throws {
    let connection = FakeConnection([Frames.ack("s-1", version: 2)])
    let stream = makeStream(FakeConnector([.connection(connection)]))
    defer { stream.stop() }
    await #expect(throws: ServerServiceError.versionMismatch(.viewerLower)) {
      for try await _ in stream.events {}
    }
  }

  @Test(.timeLimit(.minutes(1)))
  func undecodableKnownFrameFinishesAndUnknownIsIgnored() async throws {
    let connection = FakeConnection([
      Frames.ack("s-1"), #"{"type":"session.future","anything":true}"#, Frames.snapshot(1),
      #"{"type":"session.batch","sequence":"two"}"#,
    ])
    let stream = makeStream(FakeConnector([.connection(connection)]))
    defer { stream.stop() }
    var events = stream.events.makeAsyncIterator()
    #expect(try await events.next()?.label == "snapshot 1")
    await #expect(throws: ServerServiceError.invalidResponse) { _ = try await events.next() }
  }

  @Test(.timeLimit(.minutes(1)))
  func stopClosesConnectionAndFinishes() async throws {
    let connection = FakeConnection([Frames.ack("s-1"), Frames.snapshot(1)])
    let stream = makeStream(FakeConnector([.connection(connection)]))
    var events = stream.events.makeAsyncIterator()
    #expect(try await events.next()?.label == "snapshot 1")
    stream.stop()
    #expect(try await events.next() == nil)
    for await _ in connection.closed {}
  }

  @Test(.timeLimit(.minutes(1)))
  func batchBeforeAnySnapshotResubscribesFresh() async throws {
    let early = FakeConnection([Frames.ack("s-1"), Frames.batch(5)])
    let ready = FakeConnection([Frames.ack("s-2"), Frames.snapshot(9)])
    let stream = makeStream(FakeConnector([.connection(early), .connection(ready)]))
    defer { stream.stop() }
    #expect(try await labels(stream, count: 1) == ["snapshot 9"])
    #expect(ready.afterSequences == [nil])
  }

  @Test(.timeLimit(.minutes(1)))
  func cancellingTheConsumerClosesTheConnection() async throws {
    let connection = FakeConnection([Frames.ack("s-1"), Frames.snapshot(1)])
    let stream = makeStream(FakeConnector([.connection(connection)]))
    let (started, signal) = AsyncStream<Void>.makeStream()
    let consumer = Task {
      var events = stream.events.makeAsyncIterator()
      _ = try await events.next()
      signal.finish()
      _ = try await events.next()
    }
    for await _ in started {}
    consumer.cancel()
    for await _ in connection.closed {}
  }

  private func makeStream(
    _ connector: FakeConnector, follows: Bool = true, resumeAfter: UInt64? = nil,
    retryDelay: @escaping @Sendable (Int) -> Duration = { _ in .zero }
  ) -> ServerSessionStream {
    ServerSessionStream(
      identity: identity, followsEpochChange: follows, resumeAfter: resumeAfter,
      connect: { try await connector.connect() }, retryDelay: retryDelay)
  }

  private func labels(_ stream: ServerSessionStream, count: Int) async throws -> [String] {
    var events = stream.events.makeAsyncIterator()
    var seen: [String] = []
    while seen.count < count, let event = try await events.next() { seen.append(event.label) }
    return seen
  }
}

extension ServerSessionEvent {
  fileprivate var label: String {
    switch self {
    case .snapshot(let snapshot): "snapshot \(snapshot.sequence)"
    case .batch(let batch): "batch \(batch.sequence)"
    case .metadata: "metadata"
    }
  }
}

enum Frames {
  static func ack(_ id: String, mode: String = "snapshot", epoch: String = "e1", version: Int = 1)
    -> String
  {
    #"{"type":"service","service":{"version":\#(version),"id":"\#(id)","#
      + #""identity":{"serverID":"owner","epoch":"\#(epoch)"},"revision":7,"#
      + #""result":{"mode":"\#(mode)"}}}"#
  }

  static func failure(
    _ id: String, _ code: String, epoch: String = "e1", serverID: String = "owner"
  ) -> String {
    let phase = code == "stale_identity" ? #","phase":"before_execution""# : ""
    return #"{"type":"service","service":{"version":1,"id":"\#(id)","#
      + #""identity":{"serverID":"\#(serverID)","epoch":"\#(epoch)"},"revision":7,"#
      + #""error":{"code":"\#(code)","message":"m"\#(phase)}}}"#
  }

  static func snapshot(_ sequence: Int) -> String {
    #"{"type":"session.snapshot","cause":"subscribe","sequence":\#(sequence),"#
      + #""sessionRevision":"r","lineage":{"databaseGeneration":"g","resetCounter":0},"#
      + #""snapshot":{"windows":[],"workspaces":[],"workspaceTabs":[],"paneTabs":[],"#
      + #""layoutSnapshots":[]},"resetTerminals":[]}"#
  }

  static func batch(
    _ sequence: Int, upserts: String = "{}", deletes: String = "[]", reveal: String? = nil
  ) -> String {
    #"{"type":"session.batch","sequence":\#(sequence),"sessionRevision":"r","#
      + #""upserts":\#(upserts),"deletes":\#(deletes)"#
      + (reveal.map { #","reveal":\#($0)"# } ?? "") + "}"
  }
}

final class FakeConnection: ServerSessionConnection {
  typealias Responder = @Sendable (_ requestID: String, _ commandID: String?) -> [String]

  let frames: AsyncThrowingStream<Data, Error>
  let closed: AsyncStream<Void>
  private let feeder: AsyncThrowingStream<Data, Error>.Continuation
  private let closeSignal: AsyncStream<Void>.Continuation
  private let sentFrames = OSAllocatedUnfairLock(initialState: [Data]())
  private let responder = OSAllocatedUnfairLock<Responder?>(initialState: nil)

  /// The script is queued up front, so reply ids are the ones the stream will ask for.
  init(_ script: [String], finishes: Bool = false) {
    let (frames, feed) = AsyncThrowingStream<Data, Error>.makeStream()
    for line in script { feed.yield(Data(line.utf8)) }
    if finishes { feed.finish() }
    self.frames = frames
    feeder = feed
    (closed, closeSignal) = AsyncStream<Void>.makeStream()
  }

  /// Sends a frame to the stream after it was written.
  func feed(_ line: String) { feeder.yield(Data(line.utf8)) }

  /// The server hangs up.
  func drop() { feeder.finish() }

  /// Answers each frame the stream sends after the subscribe with the lines it returns.
  func respond(_ handler: @escaping Responder) { responder.withLock { $0 = handler } }

  func send(_ frame: Data) throws {
    sentFrames.withLock { $0.append(frame) }
    guard let handler = responder.withLock({ $0 }),
      let object = try? JSONSerialization.jsonObject(with: frame) as? [String: Any],
      let service = object["service"] as? [String: Any], let id = service["id"] as? String,
      id.hasPrefix("c-")
    else { return }
    let commandID = (service["payload"] as? [String: Any])?["commandId"] as? String
    for line in handler(id, commandID) { feed(line) }
  }

  func close() { closeSignal.finish() }

  var sent: [[String: Any]] {
    sentFrames.withLock { $0 }.compactMap {
      try? JSONSerialization.jsonObject(with: $0) as? [String: Any]
    }
  }

  private var payloads: [[String: Any]] {
    sent.compactMap { ($0["service"] as? [String: Any])?["payload"] as? [String: Any] }
  }

  var afterSequences: [Int?] { payloads.map { $0["afterSequence"] as? Int } }

  var subscribeIdentities: [ServerIdentity] {
    sent.compactMap {
      let identity = ($0["service"] as? [String: Any])?["identity"] as? [String: String]
      return identity.flatMap { fields in
        fields["serverID"].flatMap { id in
          fields["epoch"].map { ServerIdentity(serverID: id, epoch: $0) }
        }
      }
    }
  }
}

final class FakeConnector: Sendable {
  enum Step { case connection(FakeConnection), failure }
  private struct State {
    var steps: [Step]
    var connects = 0
  }
  private let state: OSAllocatedUnfairLock<State>

  init(_ steps: [Step]) { state = OSAllocatedUnfairLock(initialState: State(steps: steps)) }

  var connectCount: Int { state.withLock { $0.connects } }

  func connect() async throws -> any ServerSessionConnection {
    let step = state.withLock { state -> Step? in
      state.connects += 1
      return state.steps.isEmpty ? nil : state.steps.removeFirst()
    }
    switch step {
    case .connection(let connection): return connection
    case .failure: throw POSIXError(.ECONNREFUSED)
    // Nothing left to script: wait to be stopped.
    case nil:
      try await Task.sleep(for: .seconds(3600))
      throw CancellationError()
    }
  }
}
