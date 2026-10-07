import Foundation
import IbudoCore
import XCTest

extension LocalControlEndpointTests {
  func testNvimUnchangedUpdateRefreshesFreshnessWithoutInvalidatingCapturedGeneration() async throws
  {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    try await Self.registerGenerationTestProvider(fixture, endpoint)
    var previous = fixture.nvimProvider(for: "pane-one-a-1", surfaceIdentity: .local)
    previous.lastSeenAt = fixture.now.addingTimeInterval(-5)
    previous.staleAfter = fixture.now.addingTimeInterval(10).timeIntervalSince1970
    fixture.recordNvimProvider(previous, for: "pane-one-a-1")
    let generation = fixture.identity.contextGeneration
    let capturedAddress = fixture.validPaneAddress()

    for _ in 0..<2 {
      let response = try await fixture.responseAsync(
        from: endpoint,
        request: Self.nvimRequest(
          fixture: fixture, address: capturedAddress, kind: "tool_context.nvim.update",
          payload: Self.generationTestPayload, requestID: "same-context"))
      XCTAssertTrue(response.ok, "\(String(describing: response.error))")
      XCTAssertEqual(fixture.identity.contextGeneration, generation)
      let refreshed = fixture.nvimProvider(for: "pane-one-a-1", surfaceIdentity: .local)
      XCTAssertEqual(refreshed.lastSeenAt, fixture.now)
      XCTAssertEqual(refreshed.staleAfter, fixture.now.addingTimeInterval(15).timeIntervalSince1970)
    }
  }

  func testNvimChangedContextAndReplacementOwnerInvalidateCapturedGeneration() async throws {
    let changes: [[String: Any]] = [
      ["current_file": "/workspace/project/other.swift"],
      ["cwd": "/workspace/other"],
      ["buffers": ["/workspace/project/other.swift"]],
      ["rpc_address": "/tmp/other-nvim.sock"],
    ]
    for change in changes {
      let fixture = LocalControlEndpointFixture()
      let endpoint = fixture.endpoint()
      try await Self.registerGenerationTestProvider(fixture, endpoint)
      let capturedAddress = fixture.validPaneAddress()
      let generation = fixture.identity.contextGeneration
      let payload = Self.generationTestPayload.merging(change) { _, updated in updated }
      let updated = try await fixture.responseAsync(
        from: endpoint,
        request: Self.nvimRequest(
          fixture: fixture, kind: "tool_context.nvim.update", payload: payload,
          requestID: "changed-context"))
      XCTAssertTrue(updated.ok)
      XCTAssertEqual(fixture.identity.contextGeneration, generation + 1)
      let stale = try await fixture.responseAsync(
        from: endpoint,
        request: Self.nvimRequest(
          fixture: fixture, address: capturedAddress, kind: "tool_context.nvim.update",
          payload: payload, requestID: "stale-context"))
      XCTAssertEqual(stale.error?.diagnosticCode, "context_generation_mismatch")
    }

    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    try await Self.registerGenerationTestProvider(fixture, endpoint)
    let capturedAddress = fixture.validPaneAddress()
    let generation = fixture.identity.contextGeneration
    let replacement = try await fixture.responseAsync(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture,
        source: ["kind": "helper", "tool": "nvim", "instance_id": "replacement"],
        kind: "tool_context.nvim.register", payload: Self.generationTestPayload,
        requestID: "replacement"))
    XCTAssertTrue(replacement.ok)
    XCTAssertEqual(fixture.identity.contextGeneration, generation + 1)
    for address in [capturedAddress, fixture.validPaneAddress()] {
      let rejected = try await fixture.responseAsync(
        from: endpoint,
        request: Self.nvimRequest(
          fixture: fixture, address: address, kind: "tool_context.nvim.update",
          payload: Self.generationTestPayload, requestID: "old-owner"))
      XCTAssertFalse(rejected.ok)
    }
  }

  func testNvimExpiredUnchangedUpdateStillAdvancesGenerationOnRevival() async throws {
    let fixture = LocalControlEndpointFixture()
    let endpoint = fixture.endpoint()
    try await Self.registerGenerationTestProvider(fixture, endpoint)
    var expired = fixture.nvimProvider(for: "pane-one-a-1", surfaceIdentity: .local)
    expired.lastSeenAt = fixture.now.addingTimeInterval(-16)
    expired.staleAfter = fixture.now.addingTimeInterval(-1).timeIntervalSince1970
    fixture.recordNvimProvider(expired, for: "pane-one-a-1")
    let generation = fixture.identity.contextGeneration
    let revived = try await fixture.responseAsync(
      from: endpoint,
      request: Self.nvimRequest(
        fixture: fixture, kind: "tool_context.nvim.update", payload: Self.generationTestPayload,
        requestID: "revive"))
    XCTAssertTrue(revived.ok)
    XCTAssertEqual(fixture.identity.contextGeneration, generation + 1)
    XCTAssertEqual(fixture.nvimProvider(for: "pane-one-a-1").status, .available)
  }

  private static var generationTestPayload: [String: Any] {
    [
      "cwd": "/workspace/project", "current_file": "/workspace/project/source.swift",
      "buffers": ["/workspace/project/source.swift"], "rpc_address": "/tmp/nvim.sock",
    ]
  }

  private static func registerGenerationTestProvider(
    _ fixture: LocalControlEndpointFixture, _ endpoint: LocalControlEndpoint
  ) async throws {
    let response = try await fixture.responseAsync(
      from: endpoint,
      request: nvimRequest(
        fixture: fixture, kind: "tool_context.nvim.register", payload: generationTestPayload,
        requestID: "register"))
    XCTAssertTrue(response.ok)
  }
}
