import Darwin
import Foundation
import IbudoCommands
import IbudoCore
import Testing

@Test func localControlRejectsMalformedAndUnsupportedEnvelopesWithStableCodes() throws {
  let invalidJSON = try localControlDecodeError("{")
  expectEqual(invalidJSON.code, .invalidJSON)

  let malformed = try localControlDecodeError(
    """
    { "protocol": "ibudo-control", "schema_version": 1 }
    """)
  expectEqual(malformed.code, .invalidRequest)

  let badProtocol = try localControlDecodeError(
    """
    {
      "protocol": "other",
      "schema_version": 1,
      "request_id": "req_3",
      "source": { "kind": "helper", "tool": "nvim" },
      "intent": { "kind": "app.ping" }
    }
    """)
  expectEqual(badProtocol.code, .unsupportedProtocol)

  let badSchema = try localControlDecodeError(
    """
    {
      "protocol": "ibudo-control",
      "schema_version": 2,
      "request_id": "req_4",
      "source": { "kind": "helper", "tool": "nvim" },
      "intent": { "kind": "app.ping" }
    }
    """)
  expectEqual(badSchema.code, .unsupportedProtocol)
}

@Test func localControlValidatesSourceFieldBounds() throws {
  let longTool = String(repeating: "a", count: LocalControlSource.maxToolLength + 1)
  let error = try localControlDecodeError(
    """
    {
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "req_5",
      "source": { "kind": "helper", "tool": "\(longTool)" },
      "intent": { "kind": "app.ping" }
    }
    """)

  expectEqual(error.code, .unauthorizedSource)
  expectEqual(error.diagnosticCode, "malformed_source")

  let unsupportedSource = try localControlDecodeError(
    """
    {
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "req_6",
      "source": { "kind": "remote", "tool": "nvim" },
      "intent": { "kind": "app.ping" }
    }
    """)
  expectEqual(unsupportedSource.code, .unsupportedSource)
}

@Test func localControlRejectsMalformedAddressHandlesAndSelectors() throws {
  for address in [
    "\"pane\": \"pane:%1\"",
    "\"pane\": \"bonsplit:1\"",
    "\"workspace\": \"workspace:#0\"",
    "\"workspace_tab\": \"tab:#x\"",
  ] {
    let error = try localControlDecodeError(
      """
      {
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "req_address",
        "source": { "kind": "helper", "tool": "nvim" },
        "address": { \(address) },
        "intent": { "kind": "app.ping" }
      }
      """)

    expectEqual(error.code, .invalidSelector)
  }
}

@Test func localControlRejectsOversizedRequestStrings() throws {
  let longAddress = String(repeating: "a", count: LocalControlAddress.maxAddressValueLength + 1)
  let addressError = try localControlDecodeError(
    """
    {
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "req_long_address",
      "source": { "kind": "helper", "tool": "nvim" },
      "address": { "pane": "pane:\(longAddress)" },
      "intent": { "kind": "app.ping" }
    }
    """)
  expectEqual(addressError.code, .invalidSelector)

  let longBootID = String(repeating: "b", count: LocalControlAddress.maxAppBootIDLength + 1)
  let bootError = try localControlDecodeError(
    """
    {
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "req_long_boot",
      "source": { "kind": "helper", "tool": "nvim" },
      "address": { "app_boot_id": "\(longBootID)" },
      "intent": { "kind": "app.ping" }
    }
    """)
  expectEqual(bootError.code, .invalidRequest)

  let longActionID = String(repeating: "c", count: LocalControlIntent.maxActionIDLength + 1)
  let actionError = try localControlDecodeError(
    """
    {
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "req_long_action",
      "source": { "kind": "helper", "tool": "nvim" },
      "intent": { "action_id": "\(longActionID)", "payload": {} }
    }
    """)
  expectEqual(actionError.code, .invalidRequest)

  let longPayloadKey = String(repeating: "d", count: LocalControlIntent.maxPayloadKeyLength + 1)
  let keyError = try localControlDecodeError(
    """
    {
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "req_long_key",
      "source": { "kind": "helper", "tool": "nvim" },
      "intent": { "action_id": "pane.focus_left", "payload": { "\(longPayloadKey)": true } }
    }
    """)
  expectEqual(keyError.code, .invalidRequest)

  let longPayloadString = String(
    repeating: "e", count: LocalControlIntent.maxPayloadStringLength + 1)
  let valueError = try localControlDecodeError(
    """
    {
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "req_long_value",
      "source": { "kind": "helper", "tool": "nvim" },
      "intent": { "action_id": "pane.focus_left", "payload": { "name": "\(longPayloadString)" } }
    }
    """)
  expectEqual(valueError.code, .invalidRequest)
}

@Test func localControlRejectsNestedActionPayloadsWithoutChangingScalarPayloads() throws {
  let scalarRequest = try LocalControlRequest.decode(
    from: requestData(
      """
      {
        "protocol": "ibudo-control",
        "schema_version": 1,
        "request_id": "req_scalar_payload",
        "source": { "kind": "helper", "tool": "nvim" },
        "intent": { "action_id": "pane.focus_left", "payload": { "text": "ok", "count": 1, "flag": true, "empty": null } }
      }
      """))
  expectEqual(
    scalarRequest.intent,
    .action(
      .run,
      ActionRequest(
        id: "pane.focus_left",
        payload: [
          "text": .string("ok"),
          "count": .number(1),
          "flag": .bool(true),
          "empty": .null,
        ])))

  let nestedObjectError = try localControlDecodeError(
    """
    {
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "req_nested_object",
      "source": { "kind": "helper", "tool": "nvim" },
      "intent": { "action_id": "pane.focus_left", "payload": { "nested": { "value": "\(String(repeating: "x", count: LocalControlIntent.maxPayloadStringLength + 1))" } } }
    }
    """)
  expectEqual(nestedObjectError.code, .invalidRequest)

  let nestedArrayError = try localControlDecodeError(
    """
    {
      "protocol": "ibudo-control",
      "schema_version": 1,
      "request_id": "req_nested_array",
      "source": { "kind": "helper", "tool": "nvim" },
      "intent": { "action_id": "pane.focus_left", "payload": { "nested": [true] } }
    }
    """)
  expectEqual(nestedArrayError.code, .invalidRequest)
}

@Test func localControlParsesHandlesAndSelectorsStrictly() throws {
  expectEqual(try LocalControlHandle.parse("window:main"), .window("main"))
  expectEqual(try LocalControlHandle.parse("workspace:base"), .workspace("base"))
  expectEqual(try LocalControlHandle.parse("tab:abc"), .tab("abc"))
  expectEqual(try LocalControlHandle.parse("slot:slot-a"), .slot("slot-a"))
  expectEqual(try LocalControlHandle.parse("pane:pane-a"), .pane("pane-a"))

  expectEqual(try LocalControlSelector.parse("window:main"), .windowMain)
  expectEqual(try LocalControlSelector.parse("workspace:active"), .workspaceActive)
  expectEqual(try LocalControlSelector.parse("workspace:#2"), .workspaceIndex(2))
  expectEqual(try LocalControlSelector.parse("tab:active"), .tabActive)
  expectEqual(try LocalControlSelector.parse("tab:#3"), .tabIndex(3))
  expectEqual(try LocalControlSelector.parse("pane:focused"), .paneFocused)
  expectEqual(try LocalControlSelector.parse("pane:last_terminal"), .paneLastTerminal)
  expectEqual(try LocalControlSelector.parse("pane:#4"), .paneIndex(4))

  for malformed in ["pane:%1", "bonsplit:1", "pane:", "workspace:#0", "workspace:#x"] {
    expectThrowsError(try LocalControlHandle.parse(malformed)) { error in
      expectEqual((error as? LocalControlRequestError)?.code, .invalidSelector)
    }
    expectThrowsError(try LocalControlSelector.parse(malformed)) { error in
      expectEqual((error as? LocalControlRequestError)?.code, .invalidSelector)
    }
  }
}

@Test func localControlRejectsOversizedRawHandlesAndSelectors() {
  let longRaw = "pane:" + String(repeating: "a", count: LocalControlHandle.maxRawLength + 1)

  expectThrowsError(try LocalControlHandle.parse(longRaw)) { error in
    expectEqual((error as? LocalControlRequestError)?.code, .invalidSelector)
  }
  expectThrowsError(try LocalControlSelector.parse(longRaw)) { error in
    expectEqual((error as? LocalControlRequestError)?.code, .invalidSelector)
  }
}

@Test func localControlEncodesStableSuccessAndFailureEnvelopes() throws {
  let success = LocalControlResponse.success(
    requestID: "req_ok",
    data: ["pong": .bool(true), "version": .string("0.1.0")],
    target: ["pane": "pane:pane-1"]
  )
  let successJSON = try decodeJSONObject(success.encoded())
  expectEqual(successJSON["ok"] as? Bool, true)
  expectEqual(successJSON["schema_version"] as? Int, 1)
  expectEqual(successJSON["request_id"] as? String, "req_ok")
  expectNil(successJSON["body"] as Any?)
  let data = try #require(successJSON["data"] as? [String: Any])
  expectEqual(data["pong"] as? Bool, true)
  expectEqual(data["version"] as? String, "0.1.0")
  let target = try #require(successJSON["target"] as? [String: Any])
  expectEqual(target["pane"] as? String, "pane:pane-1")

  let failure = LocalControlResponse.failure(
    requestID: "req_bad",
    code: .invalidSelector,
    diagnosticCode: "bad_pane_selector",
    detail: String(repeating: "x", count: LocalControlErrorDetail.maxDetailLength + 50)
  )
  let failureJSON = try decodeJSONObject(failure.encoded())
  let error = try #require(failureJSON["error"] as? [String: Any])
  expectEqual(failureJSON["ok"] as? Bool, false)
  expectNil(failureJSON["data"] as Any?)
  expectNil(failureJSON["target"] as Any?)
  expectEqual(error["code"] as? String, "invalid_selector")
  expectEqual(error["message"] as? String, "The request contains an invalid handle or selector.")
  expectEqual(error["diagnostic_code"] as? String, "bad_pane_selector")
  expectLessThanOrEqual(
    (error["detail"] as? String ?? "").count, LocalControlErrorDetail.maxDetailLength)
}

@Test func localControlEncodingFailureReturnsProtocolErrorEnvelope() throws {
  let response = LocalControlResponse.success(requestID: "req_nan", data: ["bad": .number(.nan)])
  let json = try decodeJSONObject(response.encoded())
  let error = try #require(json["error"] as? [String: Any])

  expectEqual(json["ok"] as? Bool, false)
  expectEqual(json["schema_version"] as? Int, 1)
  expectEqual(json["request_id"] as? String, "req_nan")
  expectEqual(error["code"] as? String, "internal_error")
}

@Test func localControlHelperDiscoveryProbeUsesPrivateRecordFallback() throws {
  let directory = try temporaryDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let socketPath = directory.appendingPathComponent("c.sock").path
  let descriptor = try boundSocket(at: socketPath)
  defer { close(descriptor) }
  let record = LocalControlDiscoveryRecord(
    protocolName: LocalControlProtocol.name,
    schemaVersion: LocalControlProtocol.schemaVersion,
    appBootID: "boot-1",
    instanceID: "instance-1",
    pid: getpid(),
    bundleID: "dev.asyl.ibudo",
    socketPath: socketPath,
    startedAt: Date(timeIntervalSince1970: 100),
    capabilities: ["app.ping", "action.run"],
    actions: ["pane.focus_left"]
  )
  try JSONEncoder.localControl.encode(record)
    .write(to: directory.appendingPathComponent("endpoint.json"))

  let probe = LocalControlDiscoveryProbe.helperProbe(
    environment: [:],
    currentUserID: Int(getuid()),
    runtimeDirectory: directory,
    connect: { _ in .compatible(record) },
    now: { Date() }
  )

  switch probe.probe(requestID: "helper-record", expectedAppBootID: "boot-1") {
  case .compatible(let endpoint):
    expectEqual(endpoint.socketPath, socketPath)
  case .failure(let response):
    Issue.record(
      "Expected helper probe to use private record, got \(String(data: response.encoded(), encoding: .utf8) ?? "")"
    )
  }
}

@Test func localControlEncodesStableDecodeFailureEnvelopes() throws {
  let expectations: [(LocalControlErrorCode, String)] = [
    (
      .invalidJSON,
      #"{"error":{"code":"invalid_json","message":"The request body is not valid JSON."},"ok":false,"schema_version":1}"#
    ),
    (
      .invalidRequest,
      #"{"error":{"code":"invalid_request","message":"The request envelope is malformed."},"ok":false,"schema_version":1}"#
    ),
    (
      .unsupportedProtocol,
      #"{"error":{"code":"unsupported_protocol","message":"The control protocol or schema version is unsupported."},"ok":false,"schema_version":1}"#
    ),
  ]

  for (code, expected) in expectations {
    let encoded = LocalControlResponse.failure(requestID: nil, code: code).encoded()
    expectEqual(String(data: encoded, encoding: .utf8), expected)
  }
}

@Test func localControlEncodesTaskOnePublicFailureEnvelopeTable() throws {
  let expectations: [(LocalControlErrorCode, String)] = [
    (.invalidJSON, "The request body is not valid JSON."),
    (.invalidRequest, "The request envelope is malformed."),
    (.invalidSelector, "The request contains an invalid handle or selector."),
    (.unsupportedProtocol, "The control protocol or schema version is unsupported."),
    (.unauthorizedSource, "The request source is not authorized."),
    (.unsupportedSource, "The request source is unsupported."),
    (.appUnavailable, "No compatible Ibudo app endpoint is available."),
    (.controlUnavailable, "The Ibudo local control endpoint is unavailable."),
  ]

  for (code, message) in expectations {
    let json = try decodeJSONObject(
      LocalControlResponse.failure(requestID: "req_table", code: code).encoded()
    )
    let error = try #require(json["error"] as? [String: Any])
    expectEqual(json["ok"] as? Bool, false)
    expectEqual(json["schema_version"] as? Int, 1)
    expectEqual(json["request_id"] as? String, "req_table")
    expectEqual(error["code"] as? String, code.rawValue)
    expectEqual(error["message"] as? String, message)
  }
}
