import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoStorage
import XCTest

@testable import IbudoAppShell

@MainActor
extension ForwardedPaneOwnershipTests {
  func testOwnerLastPaneExitFollowsTheOwnersPublishedPolicyAndCloseAvailabilityFollowsIt() async throws {
    let owner = OwnerPaneService(rows: try SessionRestoreFixture.validTwoTabRows())
    await owner.publishTerminalPolicy("new_terminal")
    let graph = try makeGraph(await load(owner))
    defer { graph.retire() }
    graph.isDisplayed = true
    XCTAssertEqual(graph.ownerLastPaneExit, .newTerminal)
    try await wait("policy observation") { await owner.terminalPolicyWaits >= 1 }
    // Leave one pane in the selected tab, so closing it depends on the policy.
    let store = graph.workspaceStore.selectedTabStore
    let selected = try XCTUnwrap(store.selectedTab)
    for extra in selected.paneContents.dropFirst() { _ = store.closePaneContent(extra.id, in: selected.id) }
    XCTAssertEqual(store.selectedTab?.paneContents.count, 1)
    XCTAssertGreaterThan(graph.workspaceStore.selectedTabStore.tabs.count, 1)
    func closeAvailability() -> ActionAvailability {
      ActionDispatcher(registry: graph.actionRegistry)
        .availability(ActionRequest(id: "pane.close"), context: graph.actionContext())
    }
    XCTAssertNotEqual(closeAvailability(), .available)

    await owner.publishTerminalPolicy("close_workspace_tab")
    try await wait("the owner's new policy") { graph.ownerLastPaneExit == .closeWorkspaceTab }
    XCTAssertEqual(closeAvailability(), .available)

    await owner.publishTerminalPolicy("new_terminal")
    try await wait("the owner's policy to revert") { graph.ownerLastPaneExit == .newTerminal }
    XCTAssertNotEqual(closeAvailability(), .available)
  }

  func testRetiredGraphStopsObservingTheOwnersPolicy() async throws {
    let owner = OwnerPaneService(rows: try SessionRestoreFixture.validTwoTabRows())
    await owner.publishTerminalPolicy("new_terminal")
    let graph = try makeGraph(await load(owner))
    try await wait("policy observation") { await owner.terminalPolicyWaits >= 1 }

    graph.retire()
    await owner.publishTerminalPolicy("close_workspace_tab")
    try await Task.sleep(for: .milliseconds(100))

    XCTAssertEqual(graph.ownerLastPaneExit, .newTerminal)
  }

  func testViewedProgramsFollowTheOwnersList() async throws {
    let lazygit = TerminalProgram(id: "lazygit", name: "Lazygit", command: "lazygit")
    let codex = TerminalProgram(id: "codex", name: "Codex", command: "codex")
    let owner = OwnerPaneService(rows: try SessionRestoreFixture.validTwoTabRows())
    await owner.publishTerminalPolicy("new_terminal", programs: [lazygit])
    let graph = try makeGraph(await load(owner))
    defer { graph.retire() }
    XCTAssertEqual(graph.ownerPrograms, [lazygit])
    try await wait("policy observation") { await owner.terminalPolicyWaits >= 1 }

    await owner.publishTerminalPolicy("new_terminal", programs: [codex, lazygit])

    try await wait("the owner's new list") { graph.ownerPrograms == [codex, lazygit] }
  }

  func testServersWithoutProgramsAskForAnUpdateBeforeOpeningOne() async throws {
    let owner = OwnerPaneService(rows: try SessionRestoreFixture.validTwoTabRows())
    let graph = try makeGraph(await load(owner))
    defer { graph.retire() }
    graph.isDisplayed = true

    let availability = ActionDispatcher(registry: graph.actionRegistry).availability(
      ActionRequest(id: "program.open", payload: ["program": .string("lazygit")]),
      context: graph.actionContext())

    guard case .unavailable(let refusal) = availability else {
      return XCTFail("\(availability)")
    }
    XCTAssertEqual(refusal.diagnosticCode, "remote_workspace_update_required")
  }

  func testServersWithoutThePolicyDomainKeepTheHandshakeValue() async throws {
    let owner = OwnerPaneService(rows: try SessionRestoreFixture.validTwoTabRows())
    let graph = try makeGraph(await load(owner))
    defer { graph.retire() }

    XCTAssertEqual(graph.ownerLastPaneExit, .default)
    let waits = await owner.terminalPolicyWaits
    XCTAssertEqual(waits, 0)
  }
  func testForwardedGraphReadsTheViewersLatestBrowserSettings() async throws {
    let owner = OwnerPaneService(rows: try SessionRestoreFixture.validTwoTabRows())
    let loaded = try await load(owner)
    var viewer = IbudoConfig.defaults
    let graph = try ForwardedWorkspaceGraph(
      handshake: loaded.handshake, service: loaded.service, layout: loaded.layout.value,
      viewStateRoot: URL.temporaryDirectory.appendingPathComponent(UUID().uuidString),
      configuration: nil, trace: RuntimeTraceRecorder(lineSink: { _ in }),
      adapter: RecordingClosePolicyTerminalRuntimeAdapter(), onWriteFailure: { _ in },
      onReconnect: {}, paneContentIDGenerator: .deterministic(prefix: "viewer"),
      configurationProvider: {
        ConfigurationBootstrapResult(
          config: viewer, keymap: .defaults,
          paths: ConfigurationPaths(
            configURL: URL(fileURLWithPath: "/dev/null"), keymapURL: URL(fileURLWithPath: "/dev/null")),
          createdFiles: [], configState: .loaded, keymapState: .defaulted, diagnostics: [])
      })
    defer { graph.retire() }
    XCTAssertEqual(graph.browserSettings.pullRequestOpenDestination, .systemBrowser)

    viewer.browser.defaultSearchEngine = .google
    viewer.browser.pullRequestOpenDestination = .embeddedBrowser

    XCTAssertEqual(graph.browserSettings.defaultSearchEngine, .google)
    XCTAssertEqual(graph.browserSettings.pullRequestOpenDestination, .embeddedBrowser)
  }

}
