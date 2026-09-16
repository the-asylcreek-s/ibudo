import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@_spi(TerminalContextProviderWriters) import IbudoPaneRuntime
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
final class RuntimeLaunchBootstrapPortsTests: XCTestCase {
  func testRuntimeConstructionRetainsLocalPortDiscoveryStoreWithoutStartupScan() async throws {
    let scanner = RecordingLocalPortScanner()

    let runtime = try Self.runtime(localPortScanner: scanner)

    XCTAssertNotNil(runtime.localPortDiscoveryStore)
    let status = await runtime.localPortDiscoveryStore.status()
    let callCount = await scanner.callCount()
    XCTAssertEqual(status, .idle)
    XCTAssertEqual(callCount, 0)
  }

  func testExplicitRefreshInvokesScannerAndUsesRuntimeTraceRecorder() async throws {
    let scanner = RecordingLocalPortScanner()
    let lines = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let runtime = try Self.runtime(
      localPortScanner: scanner,
      runtimeTraceRecorder: RuntimeLaunchBootstrapTests.testTraceRecorder(lineSink: lines.enqueue)
    )

    let outcome = await runtime.refreshLocalPorts(reason: LocalPortRefreshReason.manual)
    let callCount = await scanner.callCount()

    XCTAssertEqual(outcome.kind, LocalPortRefreshOutcomeKind.completed)
    XCTAssertEqual(callCount, 1)
    XCTAssertTrue(lines.lines.contains { $0.contains("\"name\":\"ports.scan.refresh\"") })
  }

  func testExplicitRefreshAnnotatesLocalTerminalContext() async throws {
    let scanner = RecordingLocalPortScanner()
    let runtime = try Self.runtime(localPortScanner: scanner)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.id)
    let paneID = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.paneContents.first?.id)
    let workspaceID = try XCTUnwrap(runtime.workspaceStore.selectedWorkspaceID)

    runtime.recordNvimTerminalContextProvider(
      NvimTerminalContextProviderSnapshot(
        status: .available,
        workingDirectory: "/provider-cwd",
        instanceID: "nvim-1",
        lastSeenAt: Date(timeIntervalSince1970: 1),
        staleAfter: Date().addingTimeInterval(30).timeIntervalSince1970
      ),
      for: paneID
    )

    let outcome = await runtime.refreshLocalPorts(reason: LocalPortRefreshReason.manual)

    XCTAssertEqual(outcome.request.context.workspaceID, workspaceID)
    XCTAssertEqual(outcome.request.context.workspaceTabID, tabID)
    XCTAssertEqual(outcome.request.context.paneContentID, paneID)
    XCTAssertEqual(outcome.request.context.localCWD, "/provider-cwd")
    XCTAssertEqual(outcome.request.context.localScanRoot, "/provider-cwd")
    XCTAssertNil(outcome.request.context.remoteContextState)
  }

  func testExplicitRefreshKeepsSSHRemoteContextOutOfLocalScanRoot() async throws {
    let scanner = RecordingLocalPortScanner()
    let runtime = try Self.runtime(localPortScanner: scanner)
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.id)
    let paneID = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.paneContents.first?.id)
    let remote = RemoteLocation(authority: "prod", path: "/srv/app", trust: .reported)
    let sshPane = PaneContentRecord(
      id: paneID,
      displayIndex: 1,
      kind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(
        launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod"),
        reportedRemoteCWD: remote,
        remoteCapabilityState: .unavailable,
        processState: .running
      ),
      fallbackTitle: "ssh prod"
    )
    XCTAssertEqual(
      runtime.workspaceTabStore.replacePaneContent(paneID, with: sshPane, in: tabID),
      .replaced(oldPaneContentID: paneID, newPaneContentID: paneID)
    )

    let outcome = await runtime.refreshLocalPorts(reason: LocalPortRefreshReason.manual)

    XCTAssertNil(outcome.request.context.localCWD)
    XCTAssertNil(outcome.request.context.localScanRoot)
    XCTAssertEqual(outcome.request.context.remoteContextState?.reportedRemoteCWD, remote)
    XCTAssertEqual(outcome.request.context.remoteContextState?.processState, .running)
    XCTAssertEqual(outcome.request.context.remoteContextState?.capabilityState, .unavailable)
    let callCount = await scanner.callCount()
    XCTAssertEqual(callCount, 1)
  }

  func testPanelActivationUsesScannerAndExternalOpenInjection() async throws {
    let database = try RuntimeLaunchBootstrapTests.migratedDatabase()
    var opened: [URL] = []
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: database,
      browserExternalOpenURL: {
        opened.append($0)
        return true
      },
      localPortScanner: PanelLocalPortScanner())
    await runtime.portsPanelController.activate()
    let listener = try XCTUnwrap(runtime.portsPanelController.snapshot.listeners.first)
    await runtime.portsPanelController.perform(.openInSystemBrowser, listener: listener)
    XCTAssertEqual(opened.map(\.absoluteString), ["http://127.0.0.1:3000"])
  }

  func testPanelActionTracesRecordOutcomesWithoutClipboardContents() async throws {
    let lines = RuntimeLaunchBootstrapTests.InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: RuntimeLaunchBootstrapTests.migratedDatabase(),
      runtimeTraceRecorder: RuntimeLaunchBootstrapTests.testTraceRecorder(lineSink: lines.enqueue),
      pasteboardCopyResult: { _ in true },
      browserExternalOpenURL: { _ in false },
      localPortScanner: PanelLocalPortScanner())
    await runtime.portsPanelController.activate()
    let listener = try XCTUnwrap(runtime.portsPanelController.snapshot.listeners.first)
    await runtime.portsPanelController.perform(.copyURL, listener: listener)
    await runtime.portsPanelController.perform(.openInSystemBrowser, listener: listener)
    await runtime.portsPanelController.perform(
      .copyURL, listener: LocalPortListener(port: 9999, endpoints: []))
    let actions = lines.lines.filter { $0.contains("\"name\":\"ports.panel.action\"") }
    for outcome in ["succeeded", "failed", "unavailable"] {
      XCTAssertTrue(actions.contains { $0.contains("\"ports.outcome\":\"\(outcome)\"") })
    }
    XCTAssertTrue(actions.contains { $0.contains("\"ports.action\":\"copy_url\"") })
    XCTAssertTrue(actions.contains { $0.contains("\"ports.action\":\"open_in_system_browser\"") })
    XCTAssertFalse(actions.contains { $0.contains("http://") })
  }

  func testPortsTogglePersistsPresentationOnSelectedTab() throws {
    let runtime = try Self.runtime(localPortScanner: RecordingLocalPortScanner())
    let tabID = try XCTUnwrap(runtime.workspaceTabStore.selectedTab?.id)
    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.toggle_ports_sidebar"),
      context: runtime.currentActionContext())
    XCTAssertEqual(
      result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.toggle_ports_sidebar")))
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.sidebarState.activeMode, .ports)
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.sidebarState.isVisible, true)
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.toggle_ports_sidebar"),
      context: runtime.currentActionContext())
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.id, tabID)
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.sidebarState.isVisible, false)
  }

  static func runtime(
    localPortScanner: any LocalPortScanning,
    runtimeTraceRecorder: RuntimeTraceRecorder = RuntimeLaunchBootstrapTests.testTraceRecorder()
  ) throws -> IbudoRuntime {
    let database = try RuntimeLaunchBootstrapTests.migratedDatabase()
    return try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: runtimeTraceRecorder,
      copyToPasteboard: { _ in },
      localPortScanner: localPortScanner
    )
  }
}

private actor RecordingLocalPortScanner: LocalPortScanning {
  private(set) var calls: [(requestID: LocalPortRequestID?, generation: Int)] = []

  func callCount() -> Int {
    calls.count
  }

  func scan(requestID: LocalPortRequestID?, generation: Int) async -> LocalPortSnapshot {
    calls.append((requestID: requestID, generation: generation))
    return LocalPortSnapshot(
      requestID: requestID,
      generation: generation,
      status: .ready,
      scannedAt: Date(timeIntervalSince1970: 1),
      freshness: LocalPortFreshness(refreshedAt: Date(timeIntervalSince1970: 1), staleAfter: 5)
    )
  }
}

private struct PanelLocalPortScanner: LocalPortScanning {
  func scan(requestID: LocalPortRequestID?, generation: Int) async -> LocalPortSnapshot {
    LocalPortSnapshot(
      requestID: requestID, generation: generation, status: .ready,
      listeners: [LocalPortListener(port: 3000, endpoints: [LocalPortEndpoint(bindAddress: "*")])],
      freshness: LocalPortFreshness(refreshedAt: Date(), staleAfter: 30))
  }
}
