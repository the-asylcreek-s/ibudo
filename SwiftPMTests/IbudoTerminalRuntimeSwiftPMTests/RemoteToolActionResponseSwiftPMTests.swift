import Foundation
import IbudoCore
@testable import IbudoTerminalRuntime
import Testing

struct RemoteToolActionResponseSwiftPMTests {
  @Test func preservesOnlyAllowlistedHelperFailureCodesInDiagnostics() throws {
    for code in RemoteToolHelperFailureCode.allCases {
      let payload = try JSONSerialization.data(withJSONObject: [
        "code": code.rawValue, "detail": "/PRIVATE_PATH PRIVATE_TOKEN PRIVATE_ID"
      ])
      do {
        try RemoteToolActionResponse.validate(kind: .error, payload: payload)
        Issue.record("Helper error accepted as success")
      } catch {
        #expect(error as? RemoteToolBridgeError == .helperRejected(code))
        let reason = RemoteToolDiagnosticLifecycle.reason(for: error)
        let event = RemoteToolBridgeDiagnosticEvent(operation: .selectTmux,
          result: .rejected, reason: reason)
        #expect(event.attributes["diagnostic.code"] == code.rawValue)
        #expect(!event.attributes.values.joined(separator: " ").contains("PRIVATE"))
      }
    }
  }

  @Test func unknownMalformedAndOversizedErrorsRemainGeneric() throws {
    for payload in [
      Data(#"{"code":"PRIVATE_TOKEN /PRIVATE_PATH"}"#.utf8),
      Data(#"{"status":"ok"}"#.utf8), Data("malformed".utf8),
      Data(repeating: 65, count: 1_025),
    ] {
      #expect(throws: RemoteToolBridgeError.rejected) {
        try RemoteToolActionResponse.validate(kind: .error, payload: payload)
      }
    }
    try RemoteToolActionResponse.validate(kind: .response, payload: Data(#"{"status":"ok"}"#.utf8))
  }
}
