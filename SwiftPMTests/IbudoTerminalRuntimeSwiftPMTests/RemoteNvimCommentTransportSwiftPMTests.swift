import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore
@testable import IbudoTerminalRuntime
import Testing

@Suite struct RemoteNvimCommentTransportSwiftPMTests {
  @Test func reverseCommentWaitsForAppWithoutBlockingReader() async throws {
    let fixture = TransportFixture()
    let io = ScriptedTransportIO(role: .primary, pid: 81)
    let transport = fixture.transport(.primary, io: io)
    await io.installHello(for: transport, fixture: fixture)
    _ = try await transport.start()
    let gate = CommentGate()
    let diagnostics = CommentDiagnostics()
    try await transport.configureRemoteTools(
      address: .init(
        remoteCapabilitySessionID: "session", paneContentID: "pane",
        connectionGeneration: "generation"),
      channel: SSHRemoteCWDChannel(), eventHandler: { _ in },
      commentHandler: { _ in await gate.result() },
      commentDiagnosticHandler: diagnostics.record)
    let payload = Data(
      #"{"method":"tool.nvim.comment","address":{"remoteCapabilitySessionID":"session","paneContentID":"pane","connectionGeneration":"generation","toolKind":"nvim","toolInstanceID":"nvim","toolGeneration":1},"registrationID":"registration","registrationGeneration":1,"capabilityID":"capability","sequence":1,"comment":{"comment_id":"comment","path":"/remote/file","start_line":1,"end_line":2,"selected_text":"unsaved","comment_text":"note"}}"#
        .utf8)
    let frame = RemoteCapabilityFrame(
      protocolVersion: 1, channel: .remoteTool,
      requestID: try RemoteCapabilityRequestID("tool-comment-test"), sequence: 0,
      messageKind: .request, payload: payload)
    await io.enqueue(try JSONEncoder().encode(frame) + Data([10]))
    await gate.waitUntilStarted()
    #expect(!(await io.requestIDs).contains("tool-comment-test"))
    let health = try await transport.request(
      channel: .control,
      requestID: try RemoteCapabilityRequestID("health-during-comment"),
      payload: Data(#"{"method":"control.health"}"#.utf8), deadline: .seconds(1))
    #expect(health.messageKind == .response)
    await gate.finish()
    await io.waitForMessageKind(.response)
    #expect((await io.requestIDs).contains("tool-comment-test"))
    for _ in 0..<1000 where diagnostics.events.isEmpty { await Task.yield() }
    #expect(diagnostics.events.count == 1)
    #expect(diagnostics.events.first?.result == .accepted)
    #expect(diagnostics.events.first?.requestID == "tool-comment-test")
    #expect(!String(describing: diagnostics.events).contains("unsaved"))
    #expect(!String(describing: diagnostics.events).contains("/remote/file"))
    await transport.end()
  }


  @Test func rejectedAndMalformedCommentOutcomesAreRecordedOnce() async throws {
    let fixture = TransportFixture()
    let io = ScriptedTransportIO(role: .primary, pid: 82)
    let transport = fixture.transport(.primary, io: io)
    await io.installHello(for: transport, fixture: fixture)
    _ = try await transport.start()
    let diagnostics = CommentDiagnostics()
    try await transport.configureRemoteTools(
      address: .init(remoteCapabilitySessionID: "s", paneContentID: "p", connectionGeneration: "g"),
      channel: SSHRemoteCWDChannel(), eventHandler: { _ in },
      commentHandler: { _ in .rejected("private text must not be logged") },
      commentDiagnosticHandler: diagnostics.record)
    let valid = #"{"method":"tool.nvim.comment","address":{"remoteCapabilitySessionID":"s","paneContentID":"p","connectionGeneration":"g","toolKind":"nvim","toolInstanceID":"i","toolGeneration":1},"registrationID":"r","registrationGeneration":1,"capabilityID":"c","sequence":1,"comment":{"comment_id":"id","path":"/remote/file","start_line":1,"end_line":2,"selected_text":"text","comment_text":"note"}}"#
    for (index, payload) in [valid, "{}"].enumerated() {
      let frame = RemoteCapabilityFrame(
        protocolVersion: 1, channel: .remoteTool,
        requestID: try RemoteCapabilityRequestID("rejected-\(index)"), sequence: 0,
        messageKind: .request, payload: Data(payload.utf8))
      await io.enqueue(try JSONEncoder().encode(frame) + Data([10]))
    }
    for _ in 0..<10000 where diagnostics.events.count < 2 { await Task.yield() }
    #expect(diagnostics.events.count == 2)
    #expect(diagnostics.events.allSatisfy { $0.result == .rejected })
    #expect(Set(diagnostics.events.compactMap(\.reason)) == [.actionRejected, .unsupportedMethod])
    #expect(!String(describing: diagnostics.events).contains("private text"))
    await transport.end()
  }

  @Test func acceptedCommentWithFailedAcknowledgementRecordsOneUncertainOutcome() async throws {
    let fixture = TransportFixture()
    let io = ScriptedTransportIO(role: .primary, pid: 82)
    let transport = fixture.transport(.primary, io: io)
    await io.installHello(for: transport, fixture: fixture)
    _ = try await transport.start()
    let diagnostics = CommentDiagnostics()
    try await transport.configureRemoteTools(
      address: .init(remoteCapabilitySessionID: "s", paneContentID: "p", connectionGeneration: "g"),
      channel: SSHRemoteCWDChannel(), eventHandler: { _ in },
      commentHandler: { _ in .accepted },
      commentDiagnosticHandler: diagnostics.record)
    let valid = #"{"method":"tool.nvim.comment","address":{"remoteCapabilitySessionID":"s","paneContentID":"p","connectionGeneration":"g","toolKind":"nvim","toolInstanceID":"i","toolGeneration":1},"registrationID":"r","registrationGeneration":1,"capabilityID":"c","sequence":1,"comment":{"comment_id":"id","path":"/remote/file","start_line":1,"end_line":2,"selected_text":"text","comment_text":"note"}}"#
    await io.failNextFrameWrite()
    for (index, payload) in [valid].enumerated() {
      let frame = RemoteCapabilityFrame(
        protocolVersion: 1, channel: .remoteTool,
        requestID: try RemoteCapabilityRequestID("rejected-\(index)"), sequence: 0,
        messageKind: .request, payload: Data(payload.utf8))
      await io.enqueue(try JSONEncoder().encode(frame) + Data([10]))
    }
    for _ in 0..<10000 where diagnostics.events.count < 1 { await Task.yield() }
    #expect(diagnostics.events.count == 1)
    #expect(diagnostics.events.allSatisfy { $0.result == .unavailable })
    #expect(Set(diagnostics.events.compactMap(\.reason)) == [.acknowledgementFailed])
    #expect(!String(describing: diagnostics.events).contains("private text"))
    await transport.end()
  }

  @Test func closingWhileAcknowledgementWriteIsSuspendedRecordsOneUncertainOutcome() async throws {
    let fixture = TransportFixture()
    let io = ScriptedTransportIO(role: .primary, pid: 82)
    let transport = fixture.transport(.primary, io: io)
    await io.installHello(for: transport, fixture: fixture)
    _ = try await transport.start()
    let diagnostics = CommentDiagnostics()
    try await transport.configureRemoteTools(
      address: .init(remoteCapabilitySessionID: "s", paneContentID: "p", connectionGeneration: "g"),
      channel: SSHRemoteCWDChannel(), eventHandler: { _ in },
      commentHandler: { _ in .accepted },
      commentDiagnosticHandler: diagnostics.record)
    let valid = #"{"method":"tool.nvim.comment","address":{"remoteCapabilitySessionID":"s","paneContentID":"p","connectionGeneration":"g","toolKind":"nvim","toolInstanceID":"i","toolGeneration":1},"registrationID":"r","registrationGeneration":1,"capabilityID":"c","sequence":1,"comment":{"comment_id":"id","path":"/remote/file","start_line":1,"end_line":2,"selected_text":"text","comment_text":"note"}}"#
    await io.armFrameWriteBlock()
    for (index, payload) in [valid].enumerated() {
      let frame = RemoteCapabilityFrame(
        protocolVersion: 1, channel: .remoteTool,
        requestID: try RemoteCapabilityRequestID("rejected-\(index)"), sequence: 0,
        messageKind: .request, payload: Data(payload.utf8))
      await io.enqueue(try JSONEncoder().encode(frame) + Data([10]))
    }
    await io.waitUntilFrameWriteBlocked()
    #expect(diagnostics.events.isEmpty)
    // Closing cancels IO and releases the suspended write with a successful return.
    await transport.end()
    for _ in 0..<10000 where diagnostics.events.isEmpty { await Task.yield() }
    #expect(diagnostics.events.count == 1)
    #expect(diagnostics.events.allSatisfy { $0.result == .unavailable })
    #expect(Set(diagnostics.events.compactMap(\.reason)) == [.acknowledgementFailed])
    #expect(!String(describing: diagnostics.events).contains("private text"))
    await transport.end()
  }

  @Test(arguments: [true, false])
  func pendingCommentCancellationOrCloseRecordsOneUncertainOutcome(cancel: Bool) async throws {
    let fixture = TransportFixture()
    let io = ScriptedTransportIO(role: .primary, pid: 83)
    let transport = fixture.transport(.primary, io: io)
    await io.installHello(for: transport, fixture: fixture)
    _ = try await transport.start()
    let diagnostics = CommentDiagnostics()
    let gate = CommentGate()
    try await transport.configureRemoteTools(
      address: .init(remoteCapabilitySessionID: "s", paneContentID: "p", connectionGeneration: "g"),
      channel: SSHRemoteCWDChannel(), eventHandler: { _ in },
      commentHandler: { _ in await gate.result() }, commentDiagnosticHandler: diagnostics.record)
    let payload = #"{"method":"tool.nvim.comment","address":{"remoteCapabilitySessionID":"s","paneContentID":"p","connectionGeneration":"g","toolKind":"nvim","toolInstanceID":"i","toolGeneration":1},"registrationID":"r","registrationGeneration":1,"capabilityID":"c","sequence":1,"comment":{"comment_id":"id","path":"/remote/file","start_line":1,"end_line":2,"selected_text":"text","comment_text":"note"}}"#
    let id = try RemoteCapabilityRequestID("pending-comment")
    let request = RemoteCapabilityFrame(
      protocolVersion: 1, channel: .remoteTool, requestID: id, sequence: 0,
      messageKind: .request, payload: Data(payload.utf8))
    await io.enqueue(try JSONEncoder().encode(request) + Data([10]))
    await gate.waitUntilStarted()
    if cancel {
      let cancellation = RemoteCapabilityFrame(
        protocolVersion: 1, channel: .remoteTool, requestID: id, sequence: 1,
        messageKind: .cancellation, payload: Data())
      await io.enqueue(try JSONEncoder().encode(cancellation) + Data([10]))
    } else { await transport.end() }
    for _ in 0..<10000 where diagnostics.events.isEmpty { await Task.yield() }
    #expect(diagnostics.events.count == 1)
    #expect(diagnostics.events.first?.reason == .acknowledgementFailed)
    await gate.finish()
    await transport.end()
    #expect(diagnostics.events.count == 1)
  }

  @Test func wireRejectsUnknownFieldsWrongMethodAndFractionalRanges() throws {
    let valid =
      #"{"method":"tool.nvim.comment","address":{"remoteCapabilitySessionID":"s","paneContentID":"p","connectionGeneration":"g","toolKind":"nvim","toolInstanceID":"i","toolGeneration":1},"registrationID":"r","registrationGeneration":1,"capabilityID":"c","sequence":1,"comment":{"comment_id":"id","path":"/remote/file","start_line":1,"end_line":2,"selected_text":"text","comment_text":"note"}}"#
    #expect(try RemoteNvimCommentRequest.decode(Data(valid.utf8)).comment.selectedText == "text")
    let forwarded = valid.replacingOccurrences(of: #""comment":"#, with: #""cwd":"/remote","comment":"#)
    #expect(try RemoteNvimCommentRequest.decode(Data(forwarded.utf8)).comment.path == "/remote/file")
    for invalid in [
      forwarded.replacingOccurrences(of: #""cwd":"/remote""#, with: #""cwd":true"#),
      valid.replacingOccurrences(of: "tool.nvim.comment", with: "tool.other"),
      valid.replacingOccurrences(of: "\"start_line\":1", with: "\"start_line\":1.5"),
      valid.replacingOccurrences(of: "\"comment_id\":", with: "\"unknown\":true,\"comment_id\":"),
    ] {
      #expect(throws: (any Error).self) { try RemoteNvimCommentRequest.decode(Data(invalid.utf8)) }
    }
  }
}

private actor CommentGate {
  private var started = false
  private var continuation: CheckedContinuation<RemoteNvimCommentResult, Never>?
  func result() async -> RemoteNvimCommentResult {
    started = true
    return await withCheckedContinuation { continuation = $0 }
  }
  func waitUntilStarted() async { while !started { await Task.yield() } }
  func finish() {
    continuation?.resume(returning: .accepted)
    continuation = nil
  }
}

private final class CommentDiagnostics: @unchecked Sendable {
  private let lock = NSLock()
  private var storage: [RemoteToolBridgeDiagnosticEvent] = []
  var events: [RemoteToolBridgeDiagnosticEvent] { lock.withLock { storage } }
  func record(_ event: RemoteToolBridgeDiagnosticEvent) { lock.withLock { storage.append(event) } }
}
