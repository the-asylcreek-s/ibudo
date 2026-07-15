import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import XCTest

extension RuntimeLaunchBootstrapNvimTests {
  func testTryMoveNvimSplitSendsRegisteredNavigationRPCWithoutMutatingPanes() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fakeRPC = RecordingNvimRPCClient(navigationResult: .success(.handled))
    let runtime = try Self.runtime(fakeRPC: fakeRPC)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    registerProvider(
      runtime: runtime,
      paneID: paneID,
      directory: directory,
      nvimCapabilities: [.tryMove]
    )
    let stateBefore = Self.state(runtime)

    let result = await runtime.moveNvimSplit(
      paneID: paneID,
      direction: .right,
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .handledMovement)
    XCTAssertEqual(
      fakeRPC.navigationRequests,
      [
        NvimRPCNavigationRequest(
          kind: .tryMove,
          rpcAddress: "/tmp/ibudo-nvim.sock",
          paneID: paneID,
          instanceID: "nvim-1",
          direction: .right
        )
      ]
    )
    let stateAfter = Self.state(runtime)
    XCTAssertEqual(stateAfter.focusedPaneID, stateBefore.focusedPaneID)
    XCTAssertEqual(stateAfter.paneKinds, stateBefore.paneKinds)
  }

  func testTryMoveNvimSplitMapsEdgeUnavailableStaleAndFailedWithoutMutation() async throws {
    try await assertNvimNavigationResult(
      kind: .tryMove,
      rpcResult: .success(.edge),
      expectedResult: .toolEdge
    )
    try await assertNvimNavigationResult(
      kind: .tryMove,
      rpcResult: .success(.unavailable),
      expectedResult: .unavailableEndpoint
    )
    try await assertNvimNavigationResult(
      kind: .tryMove,
      rpcResult: .failure(.unavailable),
      expectedResult: .unavailableEndpoint
    )
    try await assertNvimNavigationResult(
      kind: .tryMove,
      rpcResult: .failure(.timeout),
      expectedResult: .failedToolAction
    )
    try await assertNvimNavigationResult(
      kind: .tryMove,
      rpcResult: .failure(.rejected("mismatch")),
      expectedResult: .sourceMismatch
    )
  }

  func testTryMoveNvimSplitRejectsMissingCapabilityAndStaleProviderBeforeRPC() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fakeRPC = RecordingNvimRPCClient(navigationResult: .success(.handled))
    let runtime = try Self.runtime(fakeRPC: fakeRPC)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    registerProvider(runtime: runtime, paneID: paneID, directory: directory)
    let unsupportedState = Self.state(runtime)

    let unsupported = await runtime.moveNvimSplit(
      paneID: paneID,
      direction: .left,
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(unsupported, .unavailableHelper)
    XCTAssertEqual(fakeRPC.navigationRequests, [])
    XCTAssertEqual(Self.state(runtime), unsupportedState)

    registerProvider(
      runtime: runtime,
      paneID: paneID,
      directory: directory,
      lastSeenAt: Date(timeIntervalSince1970: 1),
      staleAfter: 1,
      nvimCapabilities: [.tryMove]
    )
    let staleState = Self.state(runtime)

    let stale = await runtime.moveNvimSplit(
      paneID: paneID,
      direction: .left,
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(stale, .staleRequest)
    XCTAssertEqual(fakeRPC.navigationRequests, [])
    XCTAssertEqual(Self.state(runtime), staleState)
  }

  func testTryMoveNvimSplitRejectsSourceMismatchBeforeRPC() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fakeRPC = RecordingNvimRPCClient(navigationResult: .success(.handled))
    let runtime = try Self.runtime(fakeRPC: fakeRPC)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    registerProvider(
      runtime: runtime,
      paneID: paneID,
      directory: directory,
      nvimCapabilities: [.tryMove]
    )
    let staleContext = runtime.currentActionContext()
    runtime.recordNvimTerminalContextProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: directory.path,
        instanceID: "nvim-2",
        bufferFilePaths: [directory.appendingPathComponent("buffer.swift").path],
        rpcAddress: "/tmp/ibudo-nvim.sock",
        supportedOpenModes: [.currentWindow, .verticalSplit, .horizontalSplit],
        nvimCapabilities: [.tryMove],
        lastSeenAt: Date(),
        staleAfter: Date().addingTimeInterval(60).timeIntervalSince1970
      ),
      for: paneID
    )
    let stateBefore = Self.state(runtime)

    let result = await runtime.moveNvimSplit(
      paneID: paneID,
      direction: .right,
      context: staleContext
    )

    XCTAssertEqual(result, .sourceMismatch)
    XCTAssertEqual(fakeRPC.navigationRequests, [])
    XCTAssertEqual(Self.state(runtime), stateBefore)
  }

  func testFocusNvimEdgeSendsRegisteredNavigationRPC() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fakeRPC = RecordingNvimRPCClient(navigationResult: .success(.handled))
    let runtime = try Self.runtime(fakeRPC: fakeRPC)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    registerProvider(
      runtime: runtime,
      paneID: paneID,
      directory: directory,
      nvimCapabilities: [.focusEdge]
    )

    let result = await runtime.focusNvimEdge(
      paneID: paneID,
      incomingEdge: .left,
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .handledMovement)
    XCTAssertEqual(
      fakeRPC.navigationRequests,
      [
        NvimRPCNavigationRequest(
          kind: .focusEdge,
          rpcAddress: "/tmp/ibudo-nvim.sock",
          paneID: paneID,
          instanceID: "nvim-1",
          direction: .left
        )
      ]
    )
  }

  func testFocusNvimEdgeMapsEdgeUnavailableAndFailedWithoutMutation() async throws {
    try await assertNvimNavigationResult(
      kind: .focusEdge,
      rpcResult: .success(.edge),
      expectedResult: .toolEdge
    )
    try await assertNvimNavigationResult(
      kind: .focusEdge,
      rpcResult: .success(.unavailable),
      expectedResult: .unavailableEndpoint
    )
    try await assertNvimNavigationResult(
      kind: .focusEdge,
      rpcResult: .failure(.unavailable),
      expectedResult: .unavailableEndpoint
    )
    try await assertNvimNavigationResult(
      kind: .focusEdge,
      rpcResult: .failure(.timeout),
      expectedResult: .failedToolAction
    )
    try await assertNvimNavigationResult(
      kind: .focusEdge,
      rpcResult: .failure(.rejected("identity mismatch")),
      expectedResult: .sourceMismatch
    )
  }

  func testFocusNvimEdgeRejectsStaleProviderBeforeRPC() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fakeRPC = RecordingNvimRPCClient(navigationResult: .success(.handled))
    let runtime = try Self.runtime(fakeRPC: fakeRPC)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    registerProvider(
      runtime: runtime,
      paneID: paneID,
      directory: directory,
      lastSeenAt: Date(timeIntervalSince1970: 1),
      staleAfter: 1,
      nvimCapabilities: [.focusEdge]
    )
    let stateBefore = Self.state(runtime)

    let result = await runtime.focusNvimEdge(
      paneID: paneID,
      incomingEdge: .right,
      context: runtime.currentActionContext()
    )

    XCTAssertEqual(result, .staleRequest)
    XCTAssertEqual(fakeRPC.navigationRequests, [])
    XCTAssertEqual(Self.state(runtime), stateBefore)
  }

  private func assertNvimNavigationResult(
    kind: NvimRPCNavigationKind,
    rpcResult: Result<NvimRPCNavigationOutcome, NvimRPCNavigationFailure>,
    expectedResult: ToolPaneNavigationResult
  ) async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let fakeRPC = RecordingNvimRPCClient(navigationResult: rpcResult)
    let runtime = try Self.runtime(fakeRPC: fakeRPC)
    let paneID = try XCTUnwrap(
      runtime.workspaceTabStore.selectedTab?.focusState.selectedPaneContentID)
    registerProvider(
      runtime: runtime,
      paneID: paneID,
      directory: directory,
      nvimCapabilities: [kind.requiredCapability]
    )
    let stateBefore = Self.state(runtime)
    let context = runtime.currentActionContext()

    let result: ToolPaneNavigationResult
    switch kind {
    case .tryMove:
      result = await runtime.moveNvimSplit(paneID: paneID, direction: .right, context: context)
    case .focusEdge:
      result = await runtime.focusNvimEdge(paneID: paneID, incomingEdge: .right, context: context)
    }

    XCTAssertEqual(result, expectedResult)
    XCTAssertEqual(fakeRPC.navigationRequests.count, 1)
    XCTAssertEqual(Self.state(runtime), stateBefore)
  }

}

extension NvimRPCNavigationKind {
  fileprivate var requiredCapability: NvimTerminalContextCapability {
    switch self {
    case .tryMove:
      .tryMove
    case .focusEdge:
      .focusEdge
    }
  }
}
