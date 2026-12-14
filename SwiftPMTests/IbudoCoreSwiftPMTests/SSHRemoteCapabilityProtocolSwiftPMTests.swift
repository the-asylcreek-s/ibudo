import Foundation
import IbudoCore
import Testing

@Suite("SSHRemoteCapabilityProtocolSwiftPMTests")
struct SSHRemoteCapabilityProtocolSwiftPMTests {
  @Test
  func protocolLimitsAreExact() {
    #expect(SSHRemoteCapabilityProtocolLimits.maximumFrameBytes == 1 * 1_024 * 1_024)
    #expect(SSHRemoteCapabilityProtocolLimits.maximumTextFieldBytes == 256)
  }

  @Test
  func frameCodableUsesStableWireValues() throws {
    let frame = RemoteCapabilityFrame(
      protocolVersion: 1,
      channel: .remoteTool,
      requestID: try RemoteCapabilityRequestID("request-1"),
      sequence: 0,
      messageKind: .event,
      payload: Data("ready".utf8)
    )
    let data = try JSONEncoder().encode(frame)
    let json = String(decoding: data, as: UTF8.self)

    #expect(json.contains("\"remote_tool\""))
    #expect(try JSONDecoder().decode(RemoteCapabilityFrame.self, from: data) == frame)
  }

  @Test
  func sharedProtocolV1GoldenFixturesMatchSwiftCodable() throws {
    let fixtures = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("RemoteHelpers/ibudo-remote/testdata/protocol-v1")
    let decoder = JSONDecoder()
    let validURL = fixtures.appendingPathComponent("valid-frame.jsonl")
    let validData = try Data(contentsOf: validURL)
    let frame = try decoder.decode(RemoteCapabilityFrame.self, from: validData)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    var encoded = try encoder.encode(frame)
    encoded.append(0x0A)
    #expect(encoded == validData)

    let rejected = try Data(contentsOf: fixtures.appendingPathComponent("rejected-frame.jsonl"))
    #expect(throws: DecodingError.self) {
      try decoder.decode(RemoteCapabilityFrame.self, from: rejected)
    }
  }
}
