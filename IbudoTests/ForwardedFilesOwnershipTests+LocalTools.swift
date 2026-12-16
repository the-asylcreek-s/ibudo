import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell

/// The owner app's own terminals read their tools from the server, focused or not.
extension ForwardedFilesOwnershipTests {
  private func makeLocalOwner(
    _ server: FilesOwnerFixture, secondPane: Bool = false, reportedCWD: String = "/repo"
  ) throws -> IbudoRuntime {
    let rows = try Self.workspaceRows(secondPane: secondPane, reportedCWD: reportedCWD)
    let info = try JSONDecoder().decode(ServerInfo.self, from: Data(
      #"{"hostname":"owner","home":"/repo","os":"darwin","methods":["tools.read","tools.action"],"directOwnerGUI":true,"serverOwnedStorage":true}"#.utf8))
    let handshake = ServerHandshake(info: info, cursor: .init(identity: server.identity, revision: 1))
    let client = try ServerServiceClient(transport: server).pinLocalOwner(handshake)
    let service = ServerSessionService(client: client, identity: server.identity)
    let owner = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture, configuration: nil, database: StorageTestFixture.migratedDatabase(),
      restorePlan: SessionRestorePlanner(defaultTerminalCWD: reportedCWD).plan(from: rows),
      serverSessionPersistence: ServerSessionPersistence(
        service: service, revision: "remote", owner: .local),
      terminalRuntimeAdapterFactory: { _, _, _ in RecordingClosePolicyTerminalRuntimeAdapter() })
    // The fixture advertises no tools domain, so only on-demand reads and the first read of the
    // focused pane happen during a test.
    return owner
  }

  func testLocalToolsReadANonFocusedPaneOnDemandAndReuseThatReadBriefly() async throws {
    let server = try hostToolOwner(secondPane: true)
    await server.publishTools(hostToolSnapshot(paneID: "other-terminal", cwd: "/other-nvim"))
    let owner = try makeLocalOwner(server, secondPane: true)
    let tools = try XCTUnwrap(owner.ordinaryTerminalTools)
    let tabID = try XCTUnwrap(owner.workspaceTabStore.selectedTabID)
    let other: PaneContentID = "other-terminal"
    func resolved() -> ResolvedTerminalContextSnapshot? {
      owner.refreshedTerminalLikeContext(paneID: other, tabID: tabID)?.resolvedTerminalContext
    }
    XCTAssertNotEqual(resolved()?.localCWD, "/other-nvim")

    await tools.refresh(pane: other)
    XCTAssertEqual(resolved()?.localCWD, "/other-nvim")
    XCTAssertEqual(resolved()?.cwdSource, .nvimPlugin)
    await tools.refresh(pane: other)
    let reads = await server.toolReadPanes.filter { $0 == other.rawValue }
    XCTAssertEqual(reads.count, 1)

    await tools.refresh(pane: other, reusingRecent: false)
    let rereads = await server.toolReadPanes.filter { $0 == other.rawValue }
    XCTAssertEqual(rereads.count, 2)
  }

  func testCwdSensitiveContextReadsTheTargetPaneToolsBeforeReturning() async throws {
    let server = try hostToolOwner()
    let owner = try makeLocalOwner(server)
    _ = owner.currentActionContextSnapshot()
    for _ in 0..<700 where await server.toolReadPanes.isEmpty {
      try await Task.sleep(for: .milliseconds(3))
    }
    let firstReads = await server.toolReadPanes.count
    XCTAssertGreaterThan(firstReads, 0)
    await server.publishTools(hostToolSnapshot(cwd: "/nvim-root"))

    let context = await owner.contextForCwdSensitiveAction(from: owner.currentActionContextSnapshot())

    let pane = try XCTUnwrap(context.lastTerminalLikePane)
    XCTAssertEqual(pane.localCWD, "/nvim-root")
    XCTAssertEqual(pane.resolvedTerminalContext?.cwdSource, .nvimPlugin)
  }

  func testLocalToolsLoopRetriesAfterAFailedHandshakeInsteadOfStopping() async throws {
    let server = try hostToolOwner()
    await server.advertiseChangeDomains(["tools"])
    await server.failNextServerInfo(with: ServerServiceError.transport(ECONNREFUSED))
    let owner = try makeLocalOwner(server)
    _ = owner.currentActionContextSnapshot()
    func reads() async -> Int { await server.toolReadPanes.count }

    // The handshake after the first read fails; the loop reads again instead of ending.
    for _ in 0..<700 where await reads() < 2 { try await Task.sleep(for: .milliseconds(3)) }
    let readsAfterRetry = await reads()
    XCTAssertGreaterThanOrEqual(readsAfterRetry, 2)

    await server.publishTools(hostToolSnapshot(cwd: "/nvim-root"))
    for _ in 0..<700 where await reads() <= readsAfterRetry { try await Task.sleep(for: .milliseconds(3)) }
    let readsAfterChange = await reads()
    XCTAssertGreaterThan(readsAfterChange, readsAfterRetry, "A later tools change must still produce a read")
  }

  func testNvimOpenFileActionDispatchesThroughToolsActionForAnAddressedPane() async throws {
    let server = try hostToolOwner(secondPane: true)
    await server.publishTools(hostToolSnapshot(paneID: "other-terminal"))
    let owner = try makeLocalOwner(server, secondPane: true)

    let result = try await owner.actionDispatcher.dispatchAsync(
      ActionRequest(
        id: "tool.nvim.open_file",
        payload: [
          "path": .string("/repo/addressed.swift"), "mode": .string("vertical_split"),
          "pane_id": .string("other-terminal"),
        ]),
      context: owner.currentActionContext())

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "tool.nvim.open_file")))
    let actions = await server.toolActions
    XCTAssertEqual(actions.map(\.method), [.openNvim])
    XCTAssertEqual(actions.map(\.absoluteRemotePath), ["/repo/addressed.swift"])
    XCTAssertEqual(actions.map(\.openMode), [.verticalSplit])
    XCTAssertEqual(actions.map(\.address.paneContentID), ["other-terminal"])
  }

  func testNvimOpenFileActionIsUnavailableWhenThePaneHasNoNvim() async throws {
    let server = try hostToolOwner(secondPane: true)
    let owner = try makeLocalOwner(server, secondPane: true)

    let result = try await owner.actionDispatcher.dispatchAsync(
      ActionRequest(
        id: "tool.nvim.open_file",
        payload: ["path": .string("/repo/none.swift"), "pane_id": .string("other-terminal")]),
      context: owner.currentActionContext())

    guard case .unavailable(let unavailable) = result else {
      return XCTFail("Expected unavailable, got \(result)")
    }
    XCTAssertEqual(unavailable.diagnosticCode, RemoteToolActions.unavailable.diagnosticCode)
    let actions = await server.toolActions
    XCTAssertTrue(actions.isEmpty)
  }

  func testOpenFileInIbudoOpensAPathNvimReportedAndRefusesOthers() async throws {
    let root = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let buffer = root.appendingPathComponent("buffer.txt")
    try "buffer".write(to: buffer, atomically: true, encoding: .utf8)
    let server = try hostToolOwner()
    await server.publishTools(hostToolSnapshot(buffers: [buffer.path], cwd: root.path))
    let owner = try makeLocalOwner(server, reportedCWD: root.path)
    let tools = try XCTUnwrap(owner.ordinaryTerminalTools)
    await tools.refresh(pane: "files-terminal")
    try await waitForFiles {
      owner.nvimToolOpenInIbudoAvailability(context: owner.currentActionContext()) == .available
    }
    let context = owner.currentActionContext()

    let outside = owner.actionDispatcher.dispatch(
      ActionRequest(
        id: "tool.nvim.open_file_in_ibudo", payload: ["path": .string("/private/etc/hosts")]),
      context: context)
    guard case .failed(let failure) = outside else {
      return XCTFail("Expected a refusal, got \(outside)")
    }
    XCTAssertEqual(
      failure.diagnostic.diagnosticCode,
      NvimTerminalContextDiagnosticCode.pathOutsideTrustedContext.rawValue)

    let opened = owner.actionDispatcher.dispatch(
      ActionRequest(id: "tool.nvim.open_file_in_ibudo", payload: ["path": .string(buffer.path)]),
      context: context)
    // The trust check passed: the request reached `file_preview.open`, which this fixture has no
    // live workspace session to run against.
    guard case .unavailable(let unavailable) = opened else {
      return XCTFail("Expected the preview step to be reached, got \(opened)")
    }
    XCTAssertEqual(unavailable.diagnosticCode, "session_unavailable")
  }
}
