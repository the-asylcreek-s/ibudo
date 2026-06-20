import AppKit
import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
final class TerminalRuntimeBootstrapTests: XCTestCase {
  func testBootstrapPreparesInitialTerminalHandle() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)

    XCTAssertIdentical(
      runtime.terminalRuntimeRegistry.hostView(for: "pane-1"), adapter.hostView(for: "pane-1"))
    XCTAssertEqual(adapter.prepareRequests.map(\.paneContentID), ["pane-1"])
    XCTAssertEqual(adapter.prepareRequests.first?.workspaceTabID, "tab-1")
    XCTAssertEqual(adapter.prepareRequests.first?.paneIndex, 1)
    XCTAssertEqual(adapter.prepareRequests.first?.requestedCWD, "/tmp/ibudo-bootstrap")
    XCTAssertEqual(
      adapter.prepareRequests.first?.environment,
      [
        "IBUDO_WORKSPACE_TAB_ID": "tab-1",
        "IBUDO_PANE_ID": "pane-1",
        "IBUDO_PANE_INDEX": "1",
      ]
    )
  }

  func testAcceptedSplitPreparesNewTerminalHandle() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())

    let result = surface.performSplitRight(targetPaneContentID: "pane-1")

    XCTAssertEqual(result, .succeeded)
    XCTAssertEqual(adapter.prepareRequests.map(\.paneContentID), ["pane-1", "pane-2"])
    XCTAssertEqual(adapter.prepareRequests.last?.workspaceTabID, "tab-1")
    XCTAssertEqual(adapter.prepareRequests.last?.paneIndex, 2)
    XCTAssertEqual(adapter.prepareRequests.last?.requestedCWD, "/tmp/ibudo-bootstrap")
  }

  func testAcceptedSplitInheritsLiveReportedTerminalCWD() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let defaultCWD = try Self.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: defaultCWD) }
    let reportedCWD = defaultCWD.appendingPathComponent("subdir")
    try FileManager.default.createDirectory(at: reportedCWD, withIntermediateDirectories: true)
    let runtime = try Self.runtime(adapter: adapter, defaultTerminalCWD: defaultCWD.path)
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())

    adapter.emitWorkingDirectory("pane-1", cwd: reportedCWD.path)
    let result = surface.performSplitRight(targetPaneContentID: "pane-1")

    XCTAssertEqual(result, .succeeded)
    XCTAssertEqual(adapter.prepareRequests.map(\.paneContentID), ["pane-1", "pane-2"])
    XCTAssertEqual(adapter.prepareRequests.last?.requestedCWD, reportedCWD.path)
  }

  func testPaneFocusRoutesToPreparedTerminalHandle() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.focus",
        payload: [
          "workspace_tab_id": .string("tab-1"),
          "pane_id": .string("pane-1"),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "pane.focus")))
    XCTAssertEqual(adapter.focusedPaneContentIDs, ["pane-1"])
  }

  func testFocusedTerminalHostRoutesRendererFocusToPreparedHandle() {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let firstRequest = Self.launchRequest(paneContentID: "pane-1")
    let secondRequest = Self.launchRequest(paneContentID: "pane-2")
    _ = registry.prepareLocalTerminal(firstRequest)
    _ = registry.prepareLocalTerminal(secondRequest)

    let host = TerminalHostContainerView(
      registry: registry,
      paneContentID: "pane-1",
      isFocused: false
    )
    XCTAssertEqual(adapter.focusedPaneContentIDs, [])

    host.update(paneContentID: "pane-1", isFocused: true)
    host.update(paneContentID: "pane-1", isFocused: true)
    host.update(paneContentID: "pane-2", isFocused: true)

    XCTAssertEqual(adapter.focusedPaneContentIDs, ["pane-1", "pane-2"])
  }

  func testPreparePassesResolvedEffectiveTerminalConfiguration() {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let bootstrap = TerminalRuntimeBootstrap(
      registry: registry,
      defaultTerminalCWD: "/Users/example",
      configResolver: { _, environment, _ in
        EffectiveTerminalConfiguration(
          contents: "font-size = 18\n",
          fingerprint: environment["IBUDO_PANE_ID"] ?? "missing",
          layerNames: ["ibudo_toml"]
        )
      }
    )

    bootstrap.prepare(
      PaneContentRecord(
        id: "pane-1",
        displayIndex: 1,
        kind: .terminal,
        fallbackTitle: "Terminal 1"
      ),
      in: "tab-1"
    )

    XCTAssertEqual(
      adapter.prepareRequests.last?.effectiveConfiguration?.contents, "font-size = 18\n")
    XCTAssertEqual(adapter.prepareRequests.last?.effectiveConfiguration?.fingerprint, "pane-1")
  }

  func testObservedTerminalFocusDispatchesPaneFocusAction() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(
        onObservedFocus: { paneContentID in
          Self.dispatchPaneFocus(paneContentID, in: runtime)
        }
      ),
      terminalRuntimeBootstrap: runtime.terminalRuntimeBootstrap
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    XCTAssertEqual(surface.performSplitRight(targetPaneContentID: "pane-1"), .succeeded)
    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.focusedPaneContentID, "pane-2")

    adapter.emitFocusChange("pane-1", focused: true)

    XCTAssertEqual(runtime.workspaceTabStore.selectedTab?.focusState.focusedPaneContentID, "pane-1")
  }

  func testTerminalHostContainerRoutesBlurWhenFocusLeavesHost() {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    _ = registry.prepareLocalTerminal(Self.launchRequest(paneContentID: "pane-1"))

    let host = TerminalHostContainerView(
      registry: registry,
      paneContentID: "pane-1",
      isFocused: true
    )
    host.update(paneContentID: "pane-1", isFocused: false)

    XCTAssertEqual(adapter.focusedPaneContentIDs, ["pane-1"])
    XCTAssertEqual(adapter.blurredPaneContentIDs, ["pane-1"])
  }

  func testTerminalHostContainerReattachesCachedHostWhenAnotherContainerStealsIt() {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    _ = registry.prepareLocalTerminal(Self.launchRequest(paneContentID: "pane-1"))

    let activeContainer = TerminalHostContainerView(
      registry: registry,
      paneContentID: "pane-1",
      isFocused: false
    )
    let staleContainer = TerminalHostContainerView(
      registry: registry,
      paneContentID: "pane-1",
      isFocused: false
    )
    let terminalHost = adapter.hostView(for: "pane-1")
    XCTAssertIdentical(terminalHost.superview, staleContainer)

    activeContainer.update(paneContentID: "pane-1", isFocused: false)

    XCTAssertIdentical(terminalHost.superview, activeContainer)
  }

  func testNewTabPreparesCreatedTerminalHandle() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create")))
    XCTAssertEqual(adapter.prepareRequests.map(\.paneContentID), ["pane-1", "pane-2"])
    XCTAssertEqual(adapter.prepareRequests.last?.workspaceTabID, "tab-2")
    XCTAssertEqual(adapter.prepareRequests.last?.paneIndex, 1)
    XCTAssertEqual(adapter.prepareRequests.last?.requestedCWD, "/tmp/ibudo-bootstrap")
  }

  func testWorkspaceTabSelectRoutesFocusToSelectedTerminalHandle() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "workspace_tab.select",
        payload: ["workspace_tab_id": .string("tab-1")]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.select")))
    XCTAssertEqual(adapter.focusedPaneContentIDs, ["pane-1"])
  }

  func testWorkspaceTabNextRoutesFocusToSelectedTerminalHandle() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
    _ = runtime.workspaceTabStore.selectTab("tab-1")

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.next"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.next")))
    XCTAssertEqual(adapter.focusedPaneContentIDs, ["pane-2"])
  }

  func testInvalidInheritedCWDUsesDefaultBeforeLaunchAndRecordsRedactedWarning() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let lines = RuntimeTraceLineSink()
    let defaultCWD = try Self.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: defaultCWD) }
    let invalidCWD = "/tmp/ibudo-GITHUB_TOKEN=secret-missing"
    let runtime = try Self.runtime(
      adapter: adapter,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue),
      defaultTerminalCWD: defaultCWD.path
    )
    _ = runtime.workspaceTabStore.replacePaneContent(
      "pane-1",
      with: PaneContentRecord(
        id: "pane-1",
        displayIndex: 1,
        kind: .terminal,
        terminalContext: TerminalPaneContext(requestedCWD: invalidCWD),
        fallbackTitle: "Terminal 1"
      ),
      in: "tab-1"
    )

    let result = runtime.actionDispatcher.dispatch(
      ActionRequest(id: "workspace_tab.create"),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )

    XCTAssertEqual(result, .succeeded(ActionDispatchReceipt(actionID: "workspace_tab.create")))
    XCTAssertEqual(adapter.prepareRequests.last?.paneContentID, "pane-2")
    XCTAssertEqual(adapter.prepareRequests.last?.requestedCWD, defaultCWD.path)

    let warning = try XCTUnwrap(lines.record(named: "terminal.cwd.invalid_fallback"))
    let attributes = try XCTUnwrap(warning["attributes"] as? [String: Any])
    XCTAssertEqual(attributes["workspace_tab_id"] as? String, "tab-2")
    XCTAssertEqual(attributes["pane_content_id"] as? String, "pane-2")
    XCTAssertEqual(attributes["diagnostic.code"] as? String, "invalid_inherited_cwd")
    XCTAssertNil(attributes["requested_cwd"])
    XCTAssertNil(attributes["environment"])
    XCTAssertFalse(String(describing: warning).contains("GITHUB_TOKEN=secret"))
  }

  func testTerminalRuntimeTracesIncludeStableIDsAndSanitizedCWD() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let lines = RuntimeTraceLineSink()
    _ = try Self.runtime(
      adapter: adapter,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lines.enqueue)
    )

    let record = try XCTUnwrap(lines.record(named: "terminal.lifecycle.surface_created"))
    let attributes = try XCTUnwrap(record["attributes"] as? [String: Any])

    XCTAssertEqual(attributes["workspace_tab_id"] as? String, "tab-1")
    XCTAssertEqual(attributes["pane_content_id"] as? String, "pane-1")
    XCTAssertEqual(attributes["requested_cwd"] as? String, "/tmp/ibudo-bootstrap")
    XCTAssertEqual(attributes["terminal_state"] as? String, "running")
    XCTAssertNil(attributes["terminal_output"])
    XCTAssertNil(attributes["byte_stream"])
    XCTAssertNil(attributes["environment"])
    XCTAssertNil(attributes["GITHUB_TOKEN"])
  }

  func testTerminalSurfaceFailureRecordsLowVolumeActivityEvent() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    adapter.prepareResult = .failed(
      .init(code: .terminalRuntimeUnavailable, paneContentID: "pane-1")
    )
    let database = try StorageTestFixture.migratedDatabase()
    let activityEventStore = ActivityEventStore(database: database)
    _ = try Self.runtime(
      adapter: adapter,
      database: database,
      activityEventStore: activityEventStore
    )

    let event = try XCTUnwrap(try activityEventStore.recent(limit: 1).first?.draft)

    XCTAssertEqual(event.category, .terminal)
    XCTAssertEqual(event.eventType, "terminal.surface.failed")
    XCTAssertEqual(event.status, .failed)
    XCTAssertEqual(event.diagnosticCode, "terminalRuntimeUnavailable")
    XCTAssertEqual(event.context.workspaceTabID, "tab-1")
    XCTAssertEqual(event.context.paneID, "pane-1")
    XCTAssertEqual(event.context.cwd, "/tmp/ibudo-bootstrap")
    XCTAssertNil(event.metadata["terminal_output"])
    XCTAssertNil(event.metadata["byte_stream"])
    XCTAssertNil(event.metadata["environment"])
    XCTAssertNil(event.metadata["GITHUB_TOKEN"])
  }

  func testTerminalHostContainerSwapsHostedViewWhenPaneContentIDChanges() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    let firstPaneID = PaneContentID("pane-1")
    let secondPaneID = PaneContentID("pane-2")

    _ = runtime.terminalRuntimeRegistry.prepareLocalTerminal(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: firstPaneID,
        paneIndex: 1,
        requestedCWD: "/tmp/ibudo-bootstrap"
      )
    )
    _ = runtime.terminalRuntimeRegistry.prepareLocalTerminal(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: secondPaneID,
        paneIndex: 2,
        requestedCWD: "/tmp/ibudo-bootstrap"
      )
    )

    let container = TerminalHostContainerView(
      registry: runtime.terminalRuntimeRegistry,
      paneContentID: firstPaneID,
      isFocused: false
    )
    let firstHostedView = adapter.hostView(for: firstPaneID)

    XCTAssertIdentical(container.subviews.first, firstHostedView)

    container.update(paneContentID: secondPaneID, isFocused: false)

    XCTAssertIdentical(container.subviews.first, adapter.hostView(for: secondPaneID))
    XCTAssertNotIdentical(container.subviews.first, firstHostedView)
    XCTAssertNil(firstHostedView.superview)
  }

  func testTerminalHostContainerRoutesResizeThroughRegistry() throws {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter)
    let paneContentID = PaneContentID("pane-1")

    _ = runtime.terminalRuntimeRegistry.prepareLocalTerminal(
      LocalTerminalLaunchRequest(
        workspaceTabID: "tab-1",
        paneContentID: paneContentID,
        paneIndex: 1,
        requestedCWD: "/tmp/ibudo-bootstrap"
      )
    )
    let container = TerminalHostContainerView(
      registry: runtime.terminalRuntimeRegistry,
      paneContentID: paneContentID,
      isFocused: false
    )

    container.setFrameSize(NSSize(width: 640, height: 480))

    XCTAssertEqual(adapter.resizeRequests.last?.paneContentID, paneContentID)
    XCTAssertEqual(adapter.resizeRequests.last?.size, CGSize(width: 640, height: 480))
  }

  func testTerminalHostRepairReattachesDetachedVisibleHostWithoutStealingFocus() {
    let adapter = RecordingBootstrapTerminalRuntimeAdapter()
    let registry = TerminalRuntimeRegistry(adapter: adapter)
    let repairCoordinator = TerminalHostRepairCoordinator()
    let firstPaneID = PaneContentID("pane-1")
    let secondPaneID = PaneContentID("pane-2")
    _ = registry.prepareLocalTerminal(Self.launchRequest(paneContentID: firstPaneID))
    _ = registry.prepareLocalTerminal(Self.launchRequest(paneContentID: secondPaneID))

    let visibleContainer = TerminalHostContainerView(
      registry: registry,
      repairCoordinator: repairCoordinator,
      paneContentID: firstPaneID,
      isFocused: false
    )
    visibleContainer.setFrameSize(NSSize(width: 640, height: 480))
    _ = TerminalHostContainerView(
      registry: registry,
      repairCoordinator: repairCoordinator,
      paneContentID: firstPaneID,
      isFocused: false
    )
    let focusedContainer = TerminalHostContainerView(
      registry: registry,
      repairCoordinator: repairCoordinator,
      paneContentID: secondPaneID,
      isFocused: true
    )
    focusedContainer.setFrameSize(NSSize(width: 800, height: 600))
    let firstHost = adapter.hostView(for: firstPaneID)
    XCTAssertNotIdentical(firstHost.superview, visibleContainer)

    repairCoordinator.repairVisibleHosts(
      [
        PaneContentRenderRequest(
          paneContentID: firstPaneID,
          displayIndex: 1,
          title: "Terminal 1",
          kind: .terminal,
          isFocused: false
        ),
        PaneContentRenderRequest(
          paneContentID: secondPaneID,
          displayIndex: 2,
          title: "Terminal 2",
          kind: .terminal,
          isFocused: true
        ),
      ])

    XCTAssertIdentical(firstHost.superview, visibleContainer)
    XCTAssertEqual(adapter.focusedPaneContentIDs, [secondPaneID])
    XCTAssertEqual(
      adapter.resizeRequests.filter { $0.paneContentID == firstPaneID }.last?.size,
      CGSize(width: 640, height: 480)
    )
  }

  private static func runtime(
    adapter: RecordingBootstrapTerminalRuntimeAdapter,
    database: AppDatabase? = nil,
    runtimeTraceRecorder: RuntimeTraceRecorder? = nil,
    activityEventStore: ActivityEventStore? = nil,
    defaultTerminalCWD: String = "/tmp/ibudo-bootstrap"
  ) throws -> IbudoRuntime {
    let resolvedDatabase: AppDatabase
    if let database {
      resolvedDatabase = database
    } else {
      resolvedDatabase = try StorageTestFixture.migratedDatabase()
    }
    return try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: resolvedDatabase,
      runtimeTraceRecorder: runtimeTraceRecorder ?? RuntimeLaunchBootstrapTests.testTraceRecorder(),
      activityEventStore: activityEventStore,
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: defaultTerminalCWD,
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
  }

  private static func launchRequest(
    paneContentID: PaneContentID
  ) -> LocalTerminalLaunchRequest {
    LocalTerminalLaunchRequest(
      workspaceTabID: "tab-1",
      paneContentID: paneContentID,
      paneIndex: 1,
      requestedCWD: "/tmp/ibudo-bootstrap"
    )
  }

  private static func dispatchPaneFocus(_ paneContentID: PaneContentID, in runtime: IbudoRuntime) {
    guard
      let tabID = runtime.workspaceTabStore.tabs.first(where: { tab in
        tab.paneContents.contains { $0.id == paneContentID }
      })?.id
    else {
      XCTFail("Expected pane content to belong to a workspace tab.")
      return
    }

    _ = runtime.actionDispatcher.dispatch(
      ActionRequest(
        id: "pane.focus",
        payload: [
          "workspace_tab_id": .string(tabID.rawValue),
          "pane_id": .string(paneContentID.rawValue),
        ]
      ),
      context: runtime.currentActionContext(focusedWindowID: "window-1")
    )
  }

  private static func temporaryDirectory() throws -> URL {
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-terminal-bootstrap-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
  }
}

private final class RuntimeTraceLineSink: @unchecked Sendable {
  private let lock = NSLock()
  private var lines: [String] = []

  func enqueue(_ line: String) {
    lock.lock()
    lines.append(line)
    lock.unlock()
  }

  func record(named name: String) throws -> [String: Any]? {
    try records().first { $0["name"] as? String == name }
  }

  func records() throws -> [[String: Any]] {
    lock.lock()
    let snapshot = lines
    lock.unlock()

    return try snapshot.map { line in
      let data = try XCTUnwrap(line.data(using: .utf8))
      return try XCTUnwrap(
        JSONSerialization.jsonObject(with: data) as? [String: Any]
      )
    }
  }
}

@MainActor
private final class RecordingBootstrapTerminalRuntimeAdapter: TerminalRuntimeAdapter,
  TerminalObservedFocusReportingAdapter,
  TerminalWorkingDirectoryReportingAdapter,
  TerminalMetadataReportingAdapter
{
  private var hosts: [PaneContentID: NSView] = [:]
  private(set) var prepareRequests: [LocalTerminalLaunchRequest] = []
  private(set) var focusedPaneContentIDs: [PaneContentID] = []
  private(set) var blurredPaneContentIDs: [PaneContentID] = []
  private(set) var resizeRequests: [BootstrapResizeRequest] = []
  var prepareResult: TerminalAdapterPrepareResult?
  var observedFocusHandler: TerminalObservedFocusHandler?
  var workingDirectoryHandler: (@MainActor (PaneContentID, String) -> Void)?
  var metadataHandler: TerminalMetadataHandler?

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    prepareRequests.append(request)
    return prepareResult ?? .running(request.paneContentID)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    if let host = hosts[paneContentID] {
      return host
    }

    let host = NSView()
    hosts[paneContentID] = host
    return host
  }

  func focus(_ paneContentID: PaneContentID) {
    focusedPaneContentIDs.append(paneContentID)
  }

  func blur(_ paneContentID: PaneContentID) {
    blurredPaneContentIDs.append(paneContentID)
  }

  func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {
    resizeRequests.append(.init(paneContentID: paneContentID, size: size, scale: scale))
  }

  func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    .closed(paneContentID)
  }

  func destroy(_ paneContentID: PaneContentID) {}

  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    nil
  }

  func emitFocusChange(_ paneContentID: PaneContentID, focused: Bool) {
    observedFocusHandler?(paneContentID, focused)
  }

  func emitWorkingDirectory(_ paneContentID: PaneContentID, cwd: String) {
    metadataHandler?(paneContentID, .workingDirectory(cwd))
  }
}

private struct BootstrapResizeRequest: Equatable {
  var paneContentID: PaneContentID
  var size: CGSize
  var scale: CGFloat
}
