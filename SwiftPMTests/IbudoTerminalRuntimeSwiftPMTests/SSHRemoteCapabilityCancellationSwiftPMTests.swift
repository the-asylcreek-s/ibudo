import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore
import Testing

@testable import IbudoTerminalRuntime

@Suite struct SSHRemoteCapabilityCancellationSwiftPMTests {
  @Test(arguments: [RemoteCapabilityMessageKind.response, .error])
  func cancelledFilesystemRequestDiscardsOneLateTerminalFrame(
    kind: RemoteCapabilityMessageKind
  ) async throws {
    let (transport, io) = try await cancelledFilesystemRequest()
    let next = Task {
      try await transport.request(
        channel: .filesystem,
        requestID: RemoteCapabilityRequestID(rawValue: "next"),
        payload: Data()
      )
    }
    await io.waitForRequestCount(3)
    try await enqueueLateFrame(io, kind: kind)
    try await io.enqueueResponse(id: "next", channel: .filesystem, sequence: 1)

    #expect(try await next.value.requestID.rawValue == "next")
    #expect(!(await io.wasCancelled))

    // The exemption is consumed once. A second terminal frame remains corruption.
    try await enqueueLateFrame(io, kind: kind)
    #expect(await transport.waitUntilClosed() == .malformedFrame)
  }

  @Test(arguments: ["channel", "sequence", "version", "kind", "unknown"])
  func cancellationDoesNotExemptInvalidFrames(invalidField: String) async throws {
    let (transport, io) = try await cancelledFilesystemRequest()
    try await enqueueLateFrame(
      io,
      protocolVersion: invalidField == "version" ? 2 : 1,
      channel: invalidField == "channel" ? .control : .filesystem,
      id: invalidField == "unknown" ? "unknown" : "cancel-me",
      sequence: invalidField == "sequence" ? 2 : 1,
      kind: invalidField == "kind" ? .request : .response
    )

    await io.waitUntilCancelled()
    #expect(await io.wasCancelled)
    await transport.end()
  }

  private func cancelledFilesystemRequest() async throws -> (
    SSHRemoteCapabilityProtocolTransport, ScriptedTransportIO
  ) {
    let fixture = TransportFixture()
    let io = ScriptedTransportIO(role: .filesystem, pid: 808, responds: false)
    let transport = fixture.transport(.filesystem, io: io)
    await io.installHello(for: transport, fixture: fixture)
    try await transport.start()
    let request = Task {
      try await transport.request(
        channel: .filesystem,
        requestID: RemoteCapabilityRequestID(rawValue: "cancel-me"),
        payload: Data()
      )
    }
    await io.waitForRequestCount(1)
    request.cancel()
    await #expect(throws: CancellationError.self) { try await request.value }
    await io.waitForMessageKind(.cancellation)
    return (transport, io)
  }

  private func enqueueLateFrame(
    _ io: ScriptedTransportIO,
    protocolVersion: UInt16 = 1,
    channel: RemoteCapabilityChannel = .filesystem,
    id: String = "cancel-me",
    sequence: UInt64 = 1,
    kind: RemoteCapabilityMessageKind = .response
  ) async throws {
    let frame = RemoteCapabilityFrame(
      protocolVersion: protocolVersion,
      channel: channel,
      requestID: RemoteCapabilityRequestID(rawValue: id),
      sequence: sequence,
      messageKind: kind,
      payload: Data()
    )
    await io.enqueue((try JSONEncoder().encode(frame)) + Data([0x0A]))
  }
}
