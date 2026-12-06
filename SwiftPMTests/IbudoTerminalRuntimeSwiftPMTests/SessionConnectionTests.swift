import Darwin
import Foundation
import Testing

@testable import IbudoTerminalRuntime

struct SessionConnectionTests {
  @Test(.timeLimit(.minutes(1))) func framesEndWhenThePeerCloses() async throws {
    let peer = try PrivateSocketPeer()
    let connection = SessionConnection(try LocalServerConnection(path: peer.path))
    defer { connection.close() }
    let accepted = await peer.acceptConnection()
    try #require(accepted >= 0)

    let written = Array("one\ntwo\n".utf8)
    try #require(Darwin.write(accepted, written, written.count) == written.count)
    Darwin.close(accepted)

    var lines: [String] = []
    for try await frame in connection.frames { lines.append(String(decoding: frame, as: UTF8.self)) }
    #expect(lines == ["one", "two"])
  }

  @Test(.timeLimit(.minutes(1))) func closeEndsTheReadLoopAndTheSocket() async throws {
    let peer = try PrivateSocketPeer()
    let connection = SessionConnection(try LocalServerConnection(path: peer.path))
    let accepted = await peer.acceptConnection()
    try #require(accepted >= 0)
    defer { Darwin.close(accepted) }

    connection.close()

    for try await _ in connection.frames {}
    var byte: UInt8 = 0
    #expect(Darwin.read(accepted, &byte, 1) == 0)
  }
}
