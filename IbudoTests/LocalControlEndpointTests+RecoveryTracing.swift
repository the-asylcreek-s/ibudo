import Foundation
import IbudoCore
import XCTest

extension LocalControlEndpointTests {
  func testRecoveryRegistrationRejectsUntrustedReasonValuesWithoutTracingThem() async throws {
    let fixture = LocalControlEndpointFixture()
    fixture.setExistingTmuxPanes(["%3"])
    let endpoint = fixture.endpoint()
    try await Self.registerTmuxRoute(fixture: fixture, endpoint: endpoint)

    for (index, reason) in [
      "/tmp/socket",
      "token_ghp_0123456789",
      "uid=501(asyl) gid=20(staff)",
    ].enumerated() {
      let response = try await fixture.responseAsync(
        from: endpoint,
        request: Self.nvimRequest(
          fixture: fixture,
          source: ["kind": "helper", "tool": "nvim", "instance_id": "same-process"],
          kind: "tool_context.nvim.register",
          payload: [
            "cwd": "/workspace/recovered",
            "tmux_identity": Self.tmuxIdentityPayload(pane: "%3"),
            "recovery": [
              "reason": reason,
              "attempt": 1,
              "binding_epoch": String(repeating: "a", count: 64),
            ],
          ],
          requestID: "nvim-untrusted-recovery-\(index)"
        )
      )

      XCTAssertFalse(response.ok)
      XCTAssertFalse(fixture.traceLines.lines.joined().contains(reason))
      XCTAssertFalse(
        fixture.traceLines.lines.contains {
          $0.contains(#""name":"terminal.context.nvim.rebound""#)
            && $0.contains(#""request.id":"nvim-untrusted-recovery-\#(index)""#)
        }
      )
    }
  }

  func testNvimRecoveryRegistrationRecordsAcceptedAndRejectedRealTransitions() async throws {
    let fixture = LocalControlEndpointFixture()
    fixture.setExistingTmuxPanes(["%3"])
    let endpoint = fixture.endpoint()
    try await Self.registerTmuxRoute(fixture: fixture, endpoint: endpoint)
    let epoch = "abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789"
    let recovery: [String: Any] = [
      "reason": "app_boot_id_mismatch",
      "attempt": 2,
      "binding_epoch": epoch,
    ]
    let accepted = try await fixture.responseAsync(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "nvim", "instance_id": "same-process"],
        kind: "tool_context.nvim.register",
        payload: [
          "cwd": "/workspace/recovered",
          "tmux_identity": Self.tmuxIdentityPayload(pane: "%3"),
          "recovery": recovery,
        ],
        requestID: "nvim-recovery-current"
      )
    )

    XCTAssertTrue(accepted.ok)

    let rejected = try await fixture.responseAsync(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "nvim", "instance_id": "same-process"],
        kind: "tool_context.nvim.register",
        payload: [
          "cwd": "/workspace/rejected",
          "tmux_identity": Self.tmuxIdentityPayload(pane: "%7"),
          "recovery": recovery,
        ],
        requestID: "nvim-recovery-rejected"
      )
    )

    XCTAssertFalse(rejected.ok)
    let failed = try await fixture.responseAsync(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "nvim", "instance_id": "same-process"],
        kind: "tool_context.nvim.register",
        payload: [
          "cwd": "/workspace/recovered",
          "tmux_identity": Self.tmuxIdentityPayload(pane: "%3"),
          "recovery": recovery,
        ],
        requestID: "nvim-recovery-failed"
      )
    )
    XCTAssertFalse(failed.ok)
    XCTAssertFalse(fixture.traceLines.lines.joined().contains("/private/tmp/tmux-501/default"))
  }
}
