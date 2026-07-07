import Foundation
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
        hostIntent: SSHHostIntent(rawHost: "prod"),
        reportedRemoteCWD: remote,
        remoteCapabilityState: .unavailable,
        connectionState: .connected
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
    XCTAssertEqual(outcome.request.context.remoteContextState?.connectionState, .connected)
    XCTAssertEqual(outcome.request.context.remoteContextState?.capabilityState, .unavailable)
    let callCount = await scanner.callCount()
    XCTAssertEqual(callCount, 1)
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
