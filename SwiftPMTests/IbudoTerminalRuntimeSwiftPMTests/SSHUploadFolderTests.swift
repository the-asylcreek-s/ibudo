import Foundation
@_spi(SSHCapabilityLifecycle) import IbudoCore
@testable import IbudoTerminalRuntime
import Testing

@Suite struct SSHUploadFolderTests {
  @Test func capturedSessionListsOutsideTerminalCWDAndRejectsEndedSession() async throws {
    let fixture = TransportFixture()
    let primaryIO = ScriptedTransportIO(role: .primary, pid: 801, ingressAvailable: false)
    let io = ScriptedTransportIO(role: .filesystem, pid: 802, responds: false)
    let primary = fixture.transport(.primary, io: primaryIO)
    let filesystem = fixture.transport(.filesystem, io: io)
    await primaryIO.installHello(for: primary, fixture: fixture)
    await io.installHello(for: filesystem, fixture: fixture)
    let process = SSHProcessGeneration()
    let identity = SSHPaneLaunchIdentity.testProfile(address: "example.invalid")
    let store = SSHRemoteCapabilityStore(
      paneContentID: fixture.paneContentID,
      processGeneration: process, generation: fixture.generation, launchIdentity: identity,
      primary: primary, filesystem: filesystem, sessionIdentifier: { "upload-session" })
    try await store.start()
    let connection = try SSHOwnedConnection(
      base: SSHInvocation(executable: "/usr/bin/ssh", arguments: ["example.invalid"]))
    defer { connection.close() }
    let captured = SSHCapturedUploadSession(
      option: .init(
        paneContentID: fixture.paneContentID,
        profileID: UUID(), label: "example.invalid", helperAvailable: true),
      processGeneration: process, launchIdentity: identity, connection: connection,
      generation: fixture.generation, sessionID: "upload-session")
    let task = Task { try await store.listUploadFolder("/outside/cwd", session: captured) }
    while await io.requestIDs.isEmpty { await Task.yield() }
    let id = try #require(await io.requestIDs.first)
    let frame = RemoteCapabilityFrame(
      protocolVersion: 1, channel: .filesystem,
      requestID: .init(rawValue: id), sequence: 1, messageKind: .response,
      payload: Data("{\"entries\":[]}".utf8))
    await io.enqueue(try JSONEncoder().encode(frame) + Data([10]))
    #expect(try await task.value == .list([]))
    await store.end()
    await #expect(throws: SSHFileUploadError.staleSession) {
      try await store.listUploadFolder("/outside/cwd", session: captured)
    }
    #expect(await io.requestIDs.count == 1)
  }
}
