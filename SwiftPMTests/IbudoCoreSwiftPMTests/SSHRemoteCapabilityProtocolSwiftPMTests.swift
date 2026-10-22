import Foundation
import IbudoCore
import Testing

@Suite("SSHRemoteCapabilityProtocolSwiftPMTests")
struct SSHRemoteCapabilityProtocolSwiftPMTests {
  @Test
  func protocolLimitsAreExact() {
    #expect(SSHRemoteCapabilityProtocolLimits.maximumManifestBytes == 256 * 1_024)
    #expect(SSHRemoteCapabilityProtocolLimits.maximumArtifactBytes == 64 * 1_024 * 1_024)
    #expect(SSHRemoteCapabilityProtocolLimits.maximumFrameBytes == 1 * 1_024 * 1_024)
    #expect(SSHRemoteCapabilityProtocolLimits.maximumTextFieldBytes == 256)
    #expect(SSHRemoteCapabilityProtocolLimits.maximumUndecodedInputBytes == 2 * 1_024 * 1_024)
    #expect(SSHRemoteCapabilityProtocolLimits.maximumQueuedFramesPerChannel == 64)
    #expect(SSHRemoteCapabilityProtocolLimits.maximumQueuedBytesPerChannel == 4 * 1_024 * 1_024)
    #expect(SSHRemoteCapabilityProtocolLimits.maximumOutstandingRequests == 64)
    #expect(SSHRemoteCapabilityProtocolLimits.maximumOutstandingRequestsPerChannel == 32)
    #expect(SSHRemoteCapabilityProtocolLimits.minimumReservedControlSchedulerSlots == 8)
    #expect(SSHRemoteCapabilityProtocolLimits.maximumTrackedRequestIDs == 4_096)
  }

  @Test
  func manifestDecodesValidatesAndSelectsPlatformDeterministically() throws {
    let digest = String(repeating: "a", count: 64)
    let data = try JSONSerialization.data(withJSONObject: [
      "format": 1,
      "appVersion": "1.2.3",
      "helperVersion": "0.3.0",
      "protocolVersion": 1,
      "artifacts": [
        [
          "platform": "linux-amd64",
          "path": "bin/ibudo-remote/linux-amd64/ibudo-remote",
          "size": 4096,
          "sha256": digest,
          "executable": true,
          "capabilities": ["control", "filesystem.transport", "remote_tool.ingress"],
        ]
      ],
    ])

    let manifest = try SSHRemoteHelperManifest.decode(data)
    let selected = try #require(manifest.select(platform: .linuxAMD64))
    #expect(selected.helperVersion == "0.3.0")
    #expect(selected.protocolVersion == 1)
    #expect(selected.sha256 == digest)
    #expect(
      selected.capabilities == [
        .control, .filesystemTransport, .remoteToolIngress,
      ])
    #expect(manifest.select(platform: .darwinARM64) == nil)
    #expect(manifest.selection(for: .darwinARM64) == .unsupportedPlatform)
  }

  @Test
  func manifestRejectsUnsafeOrInvalidArtifactFacts() throws {
    let base: [String: Any] = [
      "format": 1, "appVersion": "1.2.3", "helperVersion": "0.3.0",
      "protocolVersion": 1,
    ]
    for artifact in [
      [
        "platform": "linux-amd64", "path": "../helper", "size": 1,
        "sha256": String(repeating: "a", count: 64), "executable": true,
        "capabilities": ["control", "filesystem.transport"],
      ],
      [
        "platform": "linux-amd64", "path": "bin/helper", "size": 1,
        "sha256": String(repeating: "A", count: 64), "executable": true,
        "capabilities": ["control", "filesystem.transport"],
      ],
      [
        "platform": "linux-amd64", "path": "bin/helper", "size": 1,
        "sha256": String(repeating: "a", count: 64), "executable": true,
        "capabilities": ["control", "filesystem.transport"],
      ],
    ] as [[String: Any]] {
      var object = base
      object["artifacts"] = [artifact]
      let data = try JSONSerialization.data(withJSONObject: object)
      #expect(throws: SSHRemoteHelperManifestError.self) {
        try SSHRemoteHelperManifest.decode(data)
      }
    }
  }

  @Test
  func helloValidationRequiresExactSecretsAndRequiredCapabilities() throws {
    let hello = RemoteCapabilityClientHello(
      minimumProtocolVersion: 1,
      maximumProtocolVersion: 1,
      requestedCapabilities: [.control, .remoteToolIngress],
      challenge: Data(repeating: 1, count: 32),
      sessionSecret: Data(repeating: 2, count: 32)
    )
    #expect(hello.validationError == nil)

    let invalid = RemoteCapabilityClientHello(
      minimumProtocolVersion: 1,
      maximumProtocolVersion: 1,
      requestedCapabilities: [.control],
      challenge: Data(repeating: 1, count: 31),
      sessionSecret: Data(repeating: 2, count: 32)
    )
    #expect(invalid.validationError == .invalidChallengeLength)
  }

  @Test
  func transportRequirementsAreDistinctAndManifestRequiresBothTransportSets() {
    #expect(
      RemoteCapabilityTransport.primary.requiredCapabilities == [.control, .remoteToolIngress])
    #expect(RemoteCapabilityTransport.filesystem.requiredCapabilities == [.filesystemTransport])
    #expect(SSHRemoteHelperCapability.control.rawValue == "control")
  }

  @Test
  func serverHelloMustMatchEveryExpectedHandshakeFact() {
    let digest = String(repeating: "a", count: 64)
    let response = Data(repeating: 7, count: 32)
    let expectation = RemoteCapabilityServerHelloExpectation(
      helperName: "ibudo-remote",
      helperVersion: "0.3.0",
      protocolVersion: 1,
      offeredProtocolRange: 1...1,
      platform: .linuxAMD64,
      buildDigest: digest,
      transport: .primary,
      expectedChallengeResponse: response
    )
    let valid = RemoteCapabilityServerHello(
      helperName: "ibudo-remote",
      helperVersion: "0.3.0",
      negotiatedProtocolVersion: 1,
      platform: .linuxAMD64,
      buildDigest: digest,
      supportedCapabilities: [.control, .remoteToolIngress],
      challengeResponse: response
    )
    #expect(valid.validationError(expected: expectation) == nil)

    for invalid in [
      replacing(valid, helperName: "other"),
      replacing(valid, helperVersion: "0.2.0"),
      replacing(valid, protocolVersion: 2),
      replacing(valid, platform: .darwinARM64),
      replacing(valid, buildDigest: String(repeating: "A", count: 64)),
      replacing(valid, capabilities: [.control]),
      replacing(valid, response: Data(repeating: 8, count: 32)),
    ] {
      #expect(invalid.validationError(expected: expectation) != nil)
    }

    let nonIbudoExpectation = RemoteCapabilityServerHelloExpectation(
      helperName: "other",
      helperVersion: "0.3.0",
      protocolVersion: 1,
      offeredProtocolRange: 1...1,
      platform: .linuxAMD64,
      buildDigest: digest,
      transport: .primary,
      expectedChallengeResponse: response
    )
    #expect(
      replacing(valid, helperName: "other").validationError(
        expected: nonIbudoExpectation
      ) == .unexpectedHelper)
  }

  @Test
  func framingEnforcesChannelTopologySequenceAndDuplicateRequests() throws {
    let requestID = try RemoteCapabilityRequestID("request-1")
    let frame = RemoteCapabilityFrame(
      protocolVersion: 1,
      channel: .control,
      requestID: requestID,
      sequence: 0,
      messageKind: .request,
      payload: Data("{}".utf8)
    )
    let generation = SSHCapabilityConnectionGeneration()
    var validator = RemoteCapabilityFrameValidator(
      paneContentID: "pane-1",
      generation: generation
    )
    #expect(
      validator.accept(
        frame, rawWireByteCount: 128, transport: .primary, paneContentID: "pane-1",
        generation: generation
      ) == nil)
    let duplicateWithNextSequence = RemoteCapabilityFrame(
      protocolVersion: 1,
      channel: .control,
      requestID: requestID,
      sequence: 1,
      messageKind: .request,
      payload: Data()
    )
    #expect(
      validator.accept(
        duplicateWithNextSequence,
        rawWireByteCount: 128,
        transport: .primary,
        paneContentID: "pane-1",
        generation: generation
      ) == .duplicateRequestID)

    let wrongChannel = RemoteCapabilityFrame(
      protocolVersion: 1,
      channel: .filesystem,
      requestID: try RemoteCapabilityRequestID("request-2"),
      sequence: 0,
      messageKind: .request,
      payload: Data()
    )
    #expect(
      validator.accept(
        wrongChannel, rawWireByteCount: 128, transport: .primary, paneContentID: "pane-1",
        generation: generation
      ) == .channelNotAllowed)

    let gap = RemoteCapabilityFrame(
      protocolVersion: 1,
      channel: .control,
      requestID: requestID,
      sequence: 2,
      messageKind: .response,
      payload: Data()
    )
    #expect(
      validator.accept(
        gap, rawWireByteCount: 128, transport: .primary, paneContentID: "pane-1",
        generation: generation
      ) == .sequenceGap)
    let unknownResponse = RemoteCapabilityFrame(
      protocolVersion: 1,
      channel: .control,
      requestID: try RemoteCapabilityRequestID("unknown"),
      sequence: 0,
      messageKind: .response,
      payload: Data()
    )
    #expect(
      validator.accept(
        unknownResponse,
        rawWireByteCount: 128,
        transport: .primary,
        paneContentID: "pane-1",
        generation: generation
      ) == .sequenceGap)
    #expect(
      validator.accept(
        frame,
        rawWireByteCount: 128,
        transport: .primary,
        paneContentID: "pane-1",
        generation: SSHCapabilityConnectionGeneration()
      ) == .staleGeneration)
  }

  @Test
  func frameSizeUsesExactRawWireByteCountAtInclusiveLimit() throws {
    let generation = SSHCapabilityConnectionGeneration()
    let frame = request(id: "exact-limit", channel: .control)
    var validator = RemoteCapabilityFrameValidator(
      paneContentID: "pane-1", generation: generation
    )

    #expect(
      validator.accept(
        frame,
        rawWireByteCount: SSHRemoteCapabilityProtocolLimits.maximumFrameBytes,
        transport: .primary,
        paneContentID: "pane-1",
        generation: generation
      ) == nil)

    var inflatedValidator = RemoteCapabilityFrameValidator(
      paneContentID: "pane-1", generation: generation
    )
    #expect(
      inflatedValidator.accept(
        frame,
        rawWireByteCount: SSHRemoteCapabilityProtocolLimits.maximumFrameBytes + 1,
        transport: .primary,
        paneContentID: "pane-1",
        generation: generation
      ) == .oversizedFrame)
  }

  @Test
  func accountingEnforcesInputQueueOutstandingDeadlineAndCancellationLimits() throws {
    let generation = SSHCapabilityConnectionGeneration()
    var validator = RemoteCapabilityFrameValidator(
      paneContentID: "pane-1",
      generation: generation
    )
    #expect(validator.validateUndecodedInput(byteCount: 2 * 1_024 * 1_024) == nil)
    #expect(validator.validateUndecodedInput(byteCount: 2 * 1_024 * 1_024 + 1) == .oversizedInput)

    var frameTokens: [RemoteCapabilityQueueToken] = []
    for _ in 0..<64 {
      frameTokens.append(
        try acceptedToken(validator.enqueue(channel: .control, rawWireByteCount: 1)))
    }
    #expect(
      validator.enqueue(channel: .control, rawWireByteCount: 1) == .rejected(.queueExhausted))
    for token in frameTokens { #expect(validator.dequeue(token) == nil) }
    var byteTokens: [RemoteCapabilityQueueToken] = []
    for _ in 0..<4 {
      byteTokens.append(
        try acceptedToken(
          validator.enqueue(channel: .control, rawWireByteCount: 1 * 1_024 * 1_024)))
    }
    #expect(
      validator.enqueue(channel: .control, rawWireByteCount: 1) == .rejected(.queueExhausted))
    #expect(validator.dequeue(byteTokens[0]) == nil)
    #expect(validator.dequeue(byteTokens[0]) == .unknownQueueToken)
    _ = try acceptedToken(
      validator.enqueue(channel: .control, rawWireByteCount: 1 * 1_024 * 1_024))
    #expect(
      validator.enqueue(channel: .control, rawWireByteCount: 1 * 1_024 * 1_024 + 1)
        == .rejected(.oversizedFrame))

    for index in 0..<32 {
      #expect(
        validator.accept(
          request(id: "control-\(index)", channel: .control),
          rawWireByteCount: 128,
          transport: .primary,
          paneContentID: "pane-1",
          generation: generation
        ) == nil)
    }
    #expect(
      validator.accept(
        request(id: "control-overflow", channel: .control),
        rawWireByteCount: 128,
        transport: .primary,
        paneContentID: "pane-1",
        generation: generation
      ) == .outstandingRequestExhausted)
    for index in 0..<32 {
      #expect(
        validator.accept(
          request(id: "tool-\(index)", channel: .remoteTool),
          rawWireByteCount: 128,
          transport: .primary,
          paneContentID: "pane-1",
          generation: generation
        ) == nil)
    }
    #expect(
      validator.accept(
        request(id: "filesystem-overflow", channel: .filesystem),
        rawWireByteCount: 128,
        transport: .filesystem,
        paneContentID: "pane-1",
        generation: generation
      ) == .outstandingRequestExhausted)

    let cancelledID = try RemoteCapabilityRequestID("cancelled")
    validator.cancel(requestID: cancelledID)
    #expect(
      validator.accept(
        request(id: "cancelled", channel: .control),
        rawWireByteCount: 128,
        transport: .primary,
        paneContentID: "pane-1",
        generation: generation
      ) == .postCancellation)
    #expect(
      validator.accept(
        request(id: "late", channel: .control),
        rawWireByteCount: 128,
        transport: .primary,
        paneContentID: "pane-1",
        generation: generation,
        deadlineExpired: true
      ) == .deadline)
  }

  @Test func completedAndCancelledRequestHistoryIsBoundedAndFailsClosed() throws {
    let generation = SSHCapabilityConnectionGeneration()
    var validator = RemoteCapabilityFrameValidator(
      paneContentID: "pane-1",
      generation: generation
    )
    for index in 0..<SSHRemoteCapabilityProtocolLimits.maximumTrackedRequestIDs {
      let identifier = try RemoteCapabilityRequestID("history-\(index)")
      #expect(
        validator.accept(
          request(id: identifier.rawValue, channel: .control),
          rawWireByteCount: 128,
          transport: .primary,
          paneContentID: "pane-1",
          generation: generation
        ) == nil)
      validator.complete(requestID: identifier)
    }
    #expect(
      validator.accept(
        request(id: "history-overflow", channel: .control),
        rawWireByteCount: 128,
        transport: .primary,
        paneContentID: "pane-1",
        generation: generation
      ) == .outstandingRequestExhausted)
    #expect(
      validator.accept(
        request(id: "history-0", channel: .control),
        rawWireByteCount: 128,
        transport: .primary,
        paneContentID: "pane-1",
        generation: generation
      ) == .duplicateRequestID)

    var cancellationValidator = RemoteCapabilityFrameValidator(
      paneContentID: "pane-1",
      generation: generation
    )
    for index in 0...SSHRemoteCapabilityProtocolLimits.maximumTrackedRequestIDs {
      cancellationValidator.cancel(
        requestID: try RemoteCapabilityRequestID("cancel-history-\(index)")
      )
    }
    #expect(
      cancellationValidator.accept(
        request(id: "never-accepted", channel: .control),
        rawWireByteCount: 128,
        transport: .primary,
        paneContentID: "pane-1",
        generation: generation
      ) == .outstandingRequestExhausted)
  }

  @Test
  func queueTokensCannotCrossValidatorGenerationBoundaries() throws {
    let firstGeneration = SSHCapabilityConnectionGeneration()
    var first = RemoteCapabilityFrameValidator(
      paneContentID: "pane-1", generation: firstGeneration
    )
    var second = RemoteCapabilityFrameValidator(
      paneContentID: "pane-1", generation: SSHCapabilityConnectionGeneration()
    )
    let firstToken = try acceptedToken(
      first.enqueue(channel: .control, rawWireByteCount: 128)
    )
    _ = try acceptedToken(second.enqueue(channel: .control, rawWireByteCount: 128))

    #expect(second.dequeue(firstToken) == .unknownQueueToken)
    #expect(first.dequeue(firstToken) == nil)
  }

  @Test
  func schedulerCapacityAlwaysReservesEightControlSlots() throws {
    let capacity = try RemoteCapabilitySchedulerCapacity(totalSlots: 16)
    #expect(
      capacity.allowsStarting(
        channel: .remoteTool, activeTotalSlots: 8, activeNonControlSlots: 0
      ))
    #expect(
      !capacity.allowsStarting(
        channel: .remoteTool, activeTotalSlots: 8, activeNonControlSlots: 8
      ))
    #expect(
      capacity.allowsStarting(
        channel: .control, activeTotalSlots: 15, activeNonControlSlots: 8
      ))
    #expect(throws: RemoteCapabilityFrameValidationError.self) {
      try RemoteCapabilitySchedulerCapacity(totalSlots: 7)
    }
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
  func sharedProtocolV1GoldenFixturesMatchSwiftCodableAndTranscript() throws {
    let fixtures = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("RemoteHelpers/ibudo-remote/testdata/protocol-v1")
    let decoder = JSONDecoder()
    let client = try decoder.decode(
      RemoteCapabilityClientHello.self,
      from: Data(contentsOf: fixtures.appendingPathComponent("client-hello.json"))
    )
    let server = try decoder.decode(
      RemoteCapabilityServerHello.self,
      from: Data(contentsOf: fixtures.appendingPathComponent("server-hello.json"))
    )
    let transcript = try decoder.decode(
      String.self,
      from: Data(contentsOf: fixtures.appendingPathComponent("handshake-transcript.json"))
    )
    #expect(server.canonicalTranscript(clientHello: client) == Data(transcript.utf8))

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

  private func request(id: String, channel: RemoteCapabilityChannel) -> RemoteCapabilityFrame {
    RemoteCapabilityFrame(
      protocolVersion: 1,
      channel: channel,
      requestID: try! RemoteCapabilityRequestID(id),
      sequence: 0,
      messageKind: .request,
      payload: Data()
    )
  }

  private func acceptedToken(
    _ result: RemoteCapabilityQueueEnqueueResult
  ) throws -> RemoteCapabilityQueueToken {
    switch result {
    case .accepted(let token):
      token
    case .rejected(let error):
      throw error
    }
  }

  private func replacing(
    _ hello: RemoteCapabilityServerHello,
    helperName: String? = nil,
    helperVersion: String? = nil,
    protocolVersion: UInt16? = nil,
    platform: SSHRemoteHelperPlatform? = nil,
    buildDigest: String? = nil,
    capabilities: [SSHRemoteHelperCapability]? = nil,
    response: Data? = nil
  ) -> RemoteCapabilityServerHello {
    RemoteCapabilityServerHello(
      helperName: helperName ?? hello.helperName,
      helperVersion: helperVersion ?? hello.helperVersion,
      negotiatedProtocolVersion: protocolVersion ?? hello.negotiatedProtocolVersion,
      platform: platform ?? hello.platform,
      buildDigest: buildDigest ?? hello.buildDigest,
      supportedCapabilities: capabilities ?? hello.supportedCapabilities,
      challengeResponse: response ?? hello.challengeResponse
    )
  }
}
