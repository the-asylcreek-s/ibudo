import Foundation
import IbudoCore
import Testing
import os

@testable import IbudoServices

struct ServerSessionCommandSwiftPMTests {
  private let identity = ServerIdentity(serverID: "owner", epoch: "e1")
  private struct Args: Encodable, Sendable { let paneID = "p1" }

  @Test(.timeLimit(.minutes(1)))
  func repliesReturnToTheirCallerWhenInterleavedAndOutOfOrder() async throws {
    let connection = FakeConnection([Frames.ack("s-1"), Frames.snapshot(1)])
    let held = OSAllocatedUnfairLock(initialState: [(id: String, commandID: String)]())
    connection.respond { id, commandID in
      let first = held.withLock { held -> (id: String, commandID: String)? in
        guard held.isEmpty else { return held[0] }
        held.append((id, commandID ?? ""))
        return nil
      }
      guard let first else { return [] }
      // The second reply and an event come before the first reply.
      return [
        Frames.commandReply(id, commandID: commandID ?? "", sequence: 3), Frames.batch(2),
        Frames.commandReply(first.id, commandID: first.commandID, sequence: 2),
      ]
    }
    let stream = makeStream(FakeConnector([.connection(connection)]))
    defer { stream.stop() }

    async let a = stream.commands.command("pane.rename", arguments: Args(), commandID: "A")
    async let b = stream.commands.command("pane.rename", arguments: Args(), commandID: "B")
    let (first, second) = try await (a, b)
    #expect(first.commandID == "A")
    #expect(second.commandID == "B")
    #expect(Set([first.sequence, second.sequence]) == [2, 3])
    // The event between the replies still reaches the follower.
    #expect(try await labels(stream, count: 2) == ["snapshot 1", "batch 2"])
  }

  @Test(.timeLimit(.minutes(1)))
  func errorReplyBecomesRemoteAndTheStreamStaysAlive() async throws {
    let connection = FakeConnection([Frames.ack("s-1"), Frames.snapshot(1)])
    connection.respond { id, commandID in
      id == "c-1"
        ? [Frames.commandError(id, "pane_not_found")]
        : [Frames.commandReply(id, commandID: commandID ?? "")]
    }
    let connector = FakeConnector([.connection(connection)])
    let stream = makeStream(connector)
    defer { stream.stop() }

    await #expect(
      throws: ServerServiceError.remote(
        code: "pane_not_found", message: "Session command: pane_not_found")
    ) {
      _ = try await stream.commands.command("pane.rename", arguments: Args())
    }
    _ = try await stream.commands.command("pane.rename", arguments: Args())
    #expect(connector.connectCount == 1)
  }

  @Test(.timeLimit(.minutes(1)))
  func lateErrorReplyNobodyWaitsForLeavesTheStreamAlive() async throws {
    let connection = FakeConnection([Frames.ack("s-1"), Frames.snapshot(1)])
    let stream = makeStream(FakeConnector([.connection(connection)]))
    defer { stream.stop() }

    await #expect(throws: ServerServiceError.timeout) {
      _ = try await stream.commands.command(
        "pane.rename", arguments: Args(), timeout: .milliseconds(50))
    }
    connection.feed(Frames.commandError("c-1", "link_timeout"))
    connection.feed(Frames.batch(2))
    #expect(try await labels(stream, count: 2) == ["snapshot 1", "batch 2"])
  }

  @Test(.timeLimit(.minutes(1)))
  func emptyIDFailureStillEndsTheStream() async throws {
    let connection = FakeConnection([Frames.ack("s-1"), Frames.snapshot(1)])
    let stream = makeStream(FakeConnector([.connection(connection)]))
    defer { stream.stop() }
    connection.feed(Frames.failure("", "snapshot_too_large"))
    await #expect(throws: ServerServiceError.remote(code: "snapshot_too_large", message: "m")) {
      for try await _ in stream.events {}
    }
  }

  @Test(.timeLimit(.minutes(1)))
  func alreadyDetachedTimesOutAfterFiveSecondsWithoutSending() async {
    let start = ContinuousClock.now
    let elapsed = OSAllocatedUnfairLock(initialState: Duration.zero)
    let commands = ServerSessionCommands(
      now: { start + elapsed.withLock { $0 } },
      waitForAttachmentPoll: { interval in elapsed.withLock { $0 += interval } })
    defer { commands.close() }

    let first = FakeConnection([])
    commands.detach(commands.attach(first, routes: ServiceRoutes(), identity: identity))
    await #expect(throws: ServerServiceError.timeout) {
      _ = try await commands.command("pane.rename", arguments: Args())
    }
    #expect(elapsed.withLock { $0 } == .seconds(5))
    let later = FakeConnection([])
    _ = commands.attach(later, routes: ServiceRoutes(), identity: identity)
    #expect(first.commands.isEmpty)
    #expect(later.commands.isEmpty)
  }

  @Test(.timeLimit(.minutes(1)))
  func commandsThatWaitedOutAReconnectAreSentInTheOrderIssued() async throws {
    let gates = OSAllocatedUnfairLock(initialState: [CheckedContinuation<Void, Never>]())
    let (polls, pollStarted) = AsyncStream<Void>.makeStream()
    let commands = ServerSessionCommands(
      waitForAttachmentPoll: { _ in
        await withCheckedContinuation { gate in
          gates.withLock { $0.append(gate) }
          pollStarted.yield(())
        }
      })
    defer { commands.close() }
    var polled = polls.makeAsyncIterator()

    async let first = commands.command("pane.rename", arguments: Args(), commandID: "first")
    _ = await polled.next()
    async let second = commands.command("pane.rename", arguments: Args(), commandID: "second")
    _ = await polled.next()

    let connection = FakeConnection([])
    let routes = ServiceRoutes()
    connection.respond { id, commandID in
      _ = routes.deliver(
        id, Data(Frames.commandReply(id, commandID: commandID ?? "", sequence: 1).utf8))
      return []
    }
    _ = commands.attach(connection, routes: routes, identity: identity)
    // The later command notices the reconnect first and still waits for its turn.
    gates.withLock { $0[1] }.resume()
    _ = await polled.next()
    gates.withLock { $0[0] }.resume()
    _ = try await first
    gates.withLock { $0[2] }.resume()
    _ = try await second
    #expect(connection.commands.map(\.commandID) == ["first", "second"])
  }

  @Test(.timeLimit(.minutes(1)))
  func dropBeforeTheReplyResendsTheSameCommandOnce() async throws {
    let start = ContinuousClock.now
    let elapsed = OSAllocatedUnfairLock(initialState: Duration.zero)
    let (waiting, waitStarted) = AsyncStream<Void>.makeStream()
    let (reattached, resume) = AsyncStream<Void>.makeStream()
    let commands = ServerSessionCommands(
      now: { start + elapsed.withLock { $0 } },
      waitForAttachmentPoll: { _ in
        waitStarted.yield(())
        var next = reattached.makeAsyncIterator()
        _ = await next.next()
      })
    defer { commands.close() }

    let first = FakeConnection([])
    let firstRoutes = ServiceRoutes()
    let attachment = commands.attach(first, routes: firstRoutes, identity: identity)
    first.respond { _, _ in
      firstRoutes.finishAll()
      return []
    }
    let second = FakeConnection([])
    let secondRoutes = ServiceRoutes()
    second.respond { id, commandID in
      _ = secondRoutes.deliver(
        id, Data(Frames.commandReply(id, commandID: commandID ?? "", sequence: 9).utf8))
      return []
    }

    async let pending = commands.command("pane.rename", arguments: Args(), commandID: "once")
    var startedWaiting = waiting.makeAsyncIterator()
    _ = await startedWaiting.next()
    commands.detach(attachment)
    // The initial attachment grace has passed, but a sent command has its original deadline.
    elapsed.withLock { $0 = .seconds(6) }
    _ = commands.attach(second, routes: secondRoutes, identity: identity)
    resume.yield(())
    let reply = try await pending
    #expect(reply.commandID == "once")
    #expect(reply.sequence == 9)
    #expect(first.commands.map(\.commandID) == ["once"])
    #expect(second.commands.map(\.commandID) == ["once"])
    #expect(first.commands.map(\.requestID) == ["c-1"])
    #expect(second.commands.map(\.requestID) == ["c-2"])
  }

  @Test(.timeLimit(.minutes(1)))
  func aSecondDropThrowsDisconnected() async throws {
    let first = FakeConnection([Frames.ack("s-1"), Frames.snapshot(1)])
    first.respond { _, _ in
      first.drop()
      return []
    }
    let second = FakeConnection([Frames.ack("s-2", mode: "resume")])
    second.respond { _, _ in
      second.drop()
      return []
    }
    let third = FakeConnection([Frames.ack("s-3", mode: "resume")])
    let stream = makeStream(
      FakeConnector([.connection(first), .connection(second), .connection(third)]))
    defer { stream.stop() }

    await #expect(throws: ServerServiceError.disconnected) {
      _ = try await stream.commands.command("pane.rename", arguments: Args())
    }
    #expect(first.commands.count == 1)
    #expect(second.commands.count == 1)
    #expect(third.commands.isEmpty)
  }

  @Test(.timeLimit(.minutes(1)))
  func aChangedIdentityBetweenAttemptsThrowsStaleIdentityWithoutResending() async throws {
    let first = FakeConnection([Frames.ack("s-1"), Frames.snapshot(1)])
    first.respond { _, _ in
      first.drop()
      return []
    }
    let stale = FakeConnection([Frames.failure("s-2", "stale_identity", epoch: "e2")])
    let restarted = FakeConnection([Frames.ack("s-3", epoch: "e2"), Frames.snapshot(1)])
    let stream = makeStream(
      FakeConnector([.connection(first), .connection(stale), .connection(restarted)]))
    defer { stream.stop() }

    await #expect(throws: ServerServiceError.staleIdentity) {
      _ = try await stream.commands.command("pane.rename", arguments: Args())
    }
    #expect(first.commands.count == 1)
    #expect(restarted.commands.isEmpty)
  }

  @Test(.timeLimit(.minutes(1)))
  func aCommandAfterTheStreamStoppedThrowsDisconnected() async throws {
    let stream = makeStream(
      FakeConnector([.connection(FakeConnection([Frames.ack("s-1"), Frames.snapshot(1)]))]))
    stream.stop()
    await #expect(throws: ServerServiceError.disconnected) {
      _ = try await stream.commands.command("pane.rename", arguments: Args())
    }
  }

  @Test(.timeLimit(.minutes(1)))
  func goReplyFramesDecode() async throws {
    let connection = FakeConnection([Frames.ack("s-1"), Frames.snapshot(1)])
    // The fixtures are the first and second command of a fresh stream: `c-1` and `c-2`.
    let fixtures = OSAllocatedUnfairLock(initialState: [try line("command-reply"), try line("command-error")])
    connection.respond { _, _ in
      fixtures.withLock { $0.isEmpty ? [] : [$0.removeFirst()] }
    }
    let stream = makeStream(FakeConnector([.connection(connection)]))
    defer { stream.stop() }

    let opened = try await stream.commands.openLink(
      tabID: "t1", sourcePaneID: "p1", text: "a.txt:12")
    guard case .preview(let paneID, let slotID, let reused, let line) = opened else {
      Issue.record("Expected a preview")
      return
    }
    #expect(!paneID.isEmpty)
    #expect(slotID == "s1")
    #expect(!reused)
    #expect(line == 12)
    await #expect(
      throws: ServerServiceError.remote(
        code: "link_not_found", message: "Session command: link_not_found")
    ) {
      _ = try await stream.commands.openLink(
        tabID: "t1", sourcePaneID: "p1", text: "nowhere.txt")
    }
  }

  @Test(.timeLimit(.minutes(1)))
  func aFolderReplyNamesThePathAndNoPane() async throws {
    let connection = FakeConnection([Frames.ack("s-1"), Frames.snapshot(1)])
    connection.respond { id, commandID in
      [
        Frames.commandReply(
          id, commandID: commandID ?? "", created: #","created":{"outcome":"folder","path":"/repo/src"}"#
        )
      ]
    }
    let stream = makeStream(FakeConnector([.connection(connection)]))
    defer { stream.stop() }

    let opened = try await stream.commands.openLink(tabID: "t1", sourcePaneID: "p1", text: "src")

    #expect(opened == .folder(path: "/repo/src"))
  }

  @Test(.timeLimit(.minutes(1)))
  func linkOpenRequestCarriesOnlyItsArguments() async throws {
    let connection = FakeConnection([Frames.ack("s-1"), Frames.snapshot(1)])
    connection.respond { id, commandID in
      [Frames.commandReply(id, commandID: commandID ?? "")]
    }
    let stream = makeStream(FakeConnector([.connection(connection)]))
    defer { stream.stop() }
    _ = try? await stream.commands.openLink(tabID: "t1", sourcePaneID: "p1", text: "a.txt")

    let service = try #require(connection.sent.last?["service"] as? [String: Any])
    #expect(service["method"] as? String == "session.command")
    #expect(service["identity"] as? [String: String] == ["serverID": "owner", "epoch": "e1"])
    let payload = try #require(service["payload"] as? [String: Any])
    #expect(payload["operation"] as? String == "link.open")
    let arguments = try #require(payload["arguments"] as? [String: String])
    #expect(arguments == ["workspaceTabID": "t1", "sourcePaneID": "p1", "text": "a.txt"])
  }

  @Test(.timeLimit(.minutes(1)))
  func titleAndOrderCommandsCarryOnlyTheirArguments() async throws {
    let connection = FakeConnection([Frames.ack("s-1"), Frames.snapshot(1)])
    connection.respond { id, commandID in
      [Frames.commandReply(id, commandID: commandID ?? "")]
    }
    let stream = makeStream(FakeConnector([.connection(connection)]))
    defer { stream.stop() }
    let commands = stream.commands
    try await commands.renameTab("t1", title: "Build")
    try await commands.clearTabTitle("t1")
    try await commands.reorderTab("t1", before: "t2")
    try await commands.reorderTab("t1", before: nil)
    try await commands.renameWorkspace("w1", name: "Work")

    let sent = try connection.sent.suffix(5).map { frame -> [String: Any] in
      let service = try #require(frame["service"] as? [String: Any])
      return try #require(service["payload"] as? [String: Any])
    }
    func shape(_ payload: [String: Any]) -> [String: String] {
      var shape = payload["arguments"] as? [String: String] ?? [:]
      shape["operation"] = payload["operation"] as? String
      return shape
    }
    #expect(
      sent.map(shape) == [
        ["operation": "tab.rename", "workspaceTabID": "t1", "title": "Build"],
        ["operation": "tab.clear_title", "workspaceTabID": "t1"],
        ["operation": "tab.reorder", "workspaceTabID": "t1", "beforeWorkspaceTabID": "t2"],
        ["operation": "tab.reorder", "workspaceTabID": "t1"],
        ["operation": "workspace.rename", "workspaceID": "w1", "name": "Work"],
      ])
  }

  @Test(.timeLimit(.minutes(1)))
  func reconnectSSHWithNilGenerationEncodesExplicitNull() async throws {
    let connection = FakeConnection([Frames.ack("s-1"), Frames.snapshot(1)])
    connection.respond { id, commandID in
      [Frames.commandReply(id, commandID: commandID ?? "")]
    }
    let stream = makeStream(FakeConnector([.connection(connection)]))
    defer { stream.stop() }
    try await stream.commands.reconnectSSH(paneID: "p1", expectedGeneration: nil)

    let service = try #require(connection.sent.last?["service"] as? [String: Any])
    let payload = try #require(service["payload"] as? [String: Any])
    #expect(payload["operation"] as? String == "ssh.reconnect")
    let arguments = try #require(payload["arguments"] as? [String: Any])
    #expect(arguments["paneID"] as? String == "p1")
    #expect(arguments["expectedGeneration"] is NSNull)
  }

  @Test(
    .timeLimit(.minutes(1)),
    arguments: [
      (PaneCreatePlacement.sameSlot, "sameSlot"), (.splitRight, "splitRight"),
      (.splitBelow, "splitBelow"),
    ])
  func createPaneRequestsATerminalAndReturnsTheNewPane(
    placement: PaneCreatePlacement, wire: String
  ) async throws {
    let connection = FakeConnection([Frames.ack("s-1"), Frames.snapshot(1)])
    connection.respond { id, commandID in
      [
        Frames.commandReply(
          id, commandID: commandID ?? "",
          created: #","created":{"paneID":"p2","slotID":"s2","outcome":"created"}"#)
      ]
    }
    let stream = makeStream(FakeConnector([.connection(connection)]))
    defer { stream.stop() }
    let paneID = try await stream.commands.createPane(
      tabID: "t1", sourcePaneID: "p1", placement: placement)

    #expect(paneID == "p2")
    let service = try #require(connection.sent.last?["service"] as? [String: Any])
    let payload = try #require(service["payload"] as? [String: Any])
    #expect(payload["operation"] as? String == "pane.create")
    let arguments = try #require(payload["arguments"] as? [String: String])
    #expect(
      arguments == [
        "workspaceTabID": "t1", "sourcePaneID": "p1", "placement": wire, "kind": "terminal",
      ])
  }

  @Test(.timeLimit(.minutes(1)))
  func terminalAndSSHPanesCarryTheFolderOnlyWhenGiven() async throws {
    let connection = FakeConnection([Frames.ack("s-1"), Frames.snapshot(1)])
    connection.respond { id, commandID in
      [
        Frames.commandReply(
          id, commandID: commandID ?? "",
          created: #","created":{"paneID":"p2","slotID":"s2","outcome":"created"}"#)
      ]
    }
    let stream = makeStream(FakeConnector([.connection(connection)]))
    defer { stream.stop() }
    let profile = UUID()
    _ = try await stream.commands.createPane(
      tabID: "t1", sourcePaneID: "p1", placement: .sameSlot, cwd: "/work/app")
    for cwd in ["/work/app", nil] {
      _ = try await stream.commands.connectSSHProfile(
        tabID: "t1", sourcePaneID: "p1", profileID: profile, expectedRevision: nil, cwd: cwd)
    }

    let arguments = try connection.sent.suffix(3).map { frame -> [String: String] in
      let service = try #require(frame["service"] as? [String: Any])
      let payload = try #require(service["payload"] as? [String: Any])
      return try #require(payload["arguments"] as? [String: String])
    }
    #expect(arguments.map { $0["cwd"] } == ["/work/app", "/work/app", nil])
    #expect(
      arguments.last == [
        "workspaceTabID": "t1", "sourcePaneID": "p1", "placement": "sameSlot",
        "profileID": profile.uuidString,
      ])
  }

  @Test(.timeLimit(.minutes(1)))
  func programPanesAndTabsNameTheProgramAndNoFolder() async throws {
    let connection = FakeConnection([Frames.ack("s-1"), Frames.snapshot(1)])
    connection.respond { id, commandID in
      [
        Frames.commandReply(
          id, commandID: commandID ?? "",
          created: #","created":{"tabID":"t2","paneID":"p2","slotID":"s2","outcome":"created"}"#)
      ]
    }
    let stream = makeStream(FakeConnector([.connection(connection)]))
    defer { stream.stop() }
    _ = try await stream.commands.createPane(
      tabID: "t1", sourcePaneID: "p1", placement: .splitRight, program: "lazygit")
    _ = try await stream.commands.createTab(sourcePaneID: "p1", program: "lazygit")

    let arguments = try connection.sent.suffix(2).map { frame -> [String: String] in
      let service = try #require(frame["service"] as? [String: Any])
      let payload = try #require(service["payload"] as? [String: Any])
      return try #require(payload["arguments"] as? [String: String])
    }
    #expect(
      arguments == [
        [
          "workspaceTabID": "t1", "sourcePaneID": "p1", "placement": "splitRight",
          "kind": "terminal", "program": "lazygit",
        ],
        ["sourcePaneID": "p1", "program": "lazygit"],
      ])
  }

  @Test(.timeLimit(.minutes(1)))
  func createPaneWithoutACreatedPaneIsAnInvalidResponse() async throws {
    let connection = FakeConnection([Frames.ack("s-1"), Frames.snapshot(1)])
    connection.respond { id, commandID in [Frames.commandReply(id, commandID: commandID ?? "")] }
    let stream = makeStream(FakeConnector([.connection(connection)]))
    defer { stream.stop() }
    await #expect(throws: ServerServiceError.invalidResponse) {
      _ = try await stream.commands.createPane(
        tabID: "t1", sourcePaneID: "p1", placement: .splitRight)
    }
  }

  @Test(.timeLimit(.minutes(1)), arguments: [true, false])
  func closeRequestsCarryOnlyTheirArguments(acknowledged: Bool) async throws {
    let connection = FakeConnection([Frames.ack("s-1"), Frames.snapshot(1)])
    connection.respond { id, commandID in
      [Frames.commandReply(id, commandID: commandID ?? "")]
    }
    let stream = makeStream(FakeConnector([.connection(connection)]))
    defer { stream.stop() }
    try await stream.commands.closePane(paneID: "p1", acknowledged: acknowledged)
    try await stream.commands.closeTab(tabID: "t1", acknowledged: acknowledged)

    let payloads = try connection.sent.suffix(2).map { frame -> [String: Any] in
      let service = try #require(frame["service"] as? [String: Any])
      #expect(service["method"] as? String == "session.command")
      return try #require(service["payload"] as? [String: Any])
    }
    #expect(payloads.map { $0["operation"] as? String } == ["pane.close", "tab.close"])
    let paneArguments = try #require(payloads[0]["arguments"] as? [String: Any])
    #expect(paneArguments["paneID"] as? String == "p1")
    #expect(paneArguments["acknowledged"] as? Bool == acknowledged)
    #expect(paneArguments.count == 2)
    let tabArguments = try #require(payloads[1]["arguments"] as? [String: Any])
    #expect(tabArguments["workspaceTabID"] as? String == "t1")
    #expect(tabArguments["acknowledged"] as? Bool == acknowledged)
    #expect(tabArguments.count == 2)
  }

  @Test(.timeLimit(.minutes(1)))
  func closeRefusalSurfacesAsRemoteError() async throws {
    let connection = FakeConnection([Frames.ack("s-1"), Frames.snapshot(1)])
    connection.respond { id, _ in [Frames.commandError(id, "requires_confirmation")] }
    let stream = makeStream(FakeConnector([.connection(connection)]))
    defer { stream.stop() }
    await #expect(
      throws: ServerServiceError.remote(
        code: "requires_confirmation", message: "Session command: requires_confirmation")
    ) {
      try await stream.commands.closePane(paneID: "p1", acknowledged: false)
    }
  }

  private func makeStream(_ connector: FakeConnector) -> ServerSessionStream {
    ServerSessionStream(
      identity: identity, followsEpochChange: true,
      connect: { try await connector.connect() }, retryDelay: { _ in .zero })
  }

  private func labels(_ stream: ServerSessionStream, count: Int) async throws -> [String] {
    var events = stream.events.makeAsyncIterator()
    var seen: [String] = []
    while seen.count < count, let event = try await events.next() {
      switch event {
      case .snapshot(let snapshot): seen.append("snapshot \(snapshot.sequence)")
      case .batch(let batch): seen.append("batch \(batch.sequence)")
      case .metadata: seen.append("metadata")
      }
    }
    return seen
  }

  private func line(_ name: String) throws -> String {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let url = root.appendingPathComponent("TerminalServer/testdata/session-stream/\(name).json")
    return String(decoding: try Data(contentsOf: url), as: UTF8.self)
      .trimmingCharacters(in: .newlines)
  }
}

extension FakeConnection {
  /// The commands sent on this connection, by request id and `commandId`.
  fileprivate var commands: [(requestID: String, commandID: String)] {
    sent.compactMap { object in
      guard let service = object["service"] as? [String: Any], let id = service["id"] as? String,
        id.hasPrefix("c-"),
        let commandID = (service["payload"] as? [String: Any])?["commandId"] as? String
      else { return nil }
      return (id, commandID)
    }
  }
}

extension Frames {
  fileprivate static func commandReply(
    _ id: String, commandID: String, sequence: Int = 5, epoch: String = "e1", created: String = ""
  ) -> String {
    #"{"type":"service","service":{"version":1,"id":"\#(id)","#
      + #""identity":{"serverID":"owner","epoch":"\#(epoch)"},"revision":7,"#
      + #""result":{"commandId":"\#(commandID)","sequence":\#(sequence)\#(created)}}}"#
  }

  fileprivate static func commandError(_ id: String, _ code: String) -> String {
    #"{"type":"service","service":{"version":1,"id":"\#(id)","#
      + #""identity":{"serverID":"owner","epoch":"e1"},"revision":7,"#
      + #""error":{"code":"\#(code)","message":"Session command: \#(code)"}}}"#
  }
}
