import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import XCTest

@testable import IbudoAppShell

@MainActor
final class RuntimeLaunchBootstrapPortsTests: XCTestCase {
  func testRuntimeConstructionDoesNotScanUntilThePanelRefreshes() async throws {
    let scanner = RecordingLocalPortScanner()
    let runtime = try Self.runtime(localPortScanner: scanner)

    let startupCalls = await scanner.callCount()
    XCTAssertEqual(startupCalls, 0)
    await runtime.portsPanelController.refresh()
    let refreshCalls = await scanner.callCount()
    XCTAssertEqual(refreshCalls, 1)
  }

  func testPanelRefreshUsesScannerAndExternalOpenInjection() async throws {
    let database = try RuntimeLaunchBootstrapTests.migratedDatabase()
    var opened: [URL] = []
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: database,
      browserExternalOpenURL: {
        opened.append($0)
        return true
      },
      localPortScanner: PanelLocalPortScanner())
    await runtime.portsPanelController.refresh()
    let listener = try XCTUnwrap(runtime.portsPanelController.snapshot.listeners.first)
    runtime.portsPanelController.perform(.openInSystemBrowser, listener: listener)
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
    await runtime.portsPanelController.refresh()
    let listener = try XCTUnwrap(runtime.portsPanelController.snapshot.listeners.first)
    runtime.portsPanelController.perform(.copyURL, listener: listener)
    runtime.portsPanelController.perform(.openInSystemBrowser, listener: listener)
    runtime.portsPanelController.perform(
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

  static func runtime(localPortScanner: any LocalPortScanning) throws -> IbudoRuntime {
    let database = try RuntimeLaunchBootstrapTests.migratedDatabase()
    return try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: RuntimeLaunchBootstrapTests.testTraceRecorder(),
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
