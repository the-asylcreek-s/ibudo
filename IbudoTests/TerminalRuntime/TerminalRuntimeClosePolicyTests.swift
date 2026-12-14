import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
final class TerminalRuntimeClosePolicyTests: XCTestCase {
  override func setUp() {
    super.setUp()
    ManagedSSHConnectionRuntime.retryDelayForTesting = .milliseconds(10)
  }

  override func tearDown() {
    ManagedSSHConnectionRuntime.retryDelayForTesting = nil
    super.tearDown()
  }

  static func runtime(
    adapter: RecordingClosePolicyTerminalRuntimeAdapter,
    lastPaneExitPolicy: TerminalLastPaneExitPolicy = .newTerminal,
    lineSink: @escaping @Sendable (String) -> Void = { _ in },
    workspaceTabMutationObserver: WorkspaceTabStoreMutationObserver? = nil,
    sessionPersistenceScheduler: SessionPersistenceScheduling =
      SessionPersistenceDispatchScheduler()
  ) throws -> IbudoRuntime {
    try RuntimeLaunchBootstrap.runtime(
      configuration: configuration(lastPaneExitPolicy: lastPaneExitPolicy),
      database: StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: lineSink),
      activityEventStore: InMemoryActivityEventSink(),
      copyToPasteboard: { _ in },
      workspaceTabMutationObserver: workspaceTabMutationObserver,
      sessionPersistenceScheduler: sessionPersistenceScheduler,
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/tmp/ibudo-close-policy",
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
  }

  static func selectedSurface(_ runtime: IbudoRuntime) throws -> BonsplitWorkspaceTabSurface {
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      dispatchAction: { request, confirmation in
        runtime.actionDispatcher.dispatch(
          request,
          context: runtime.currentActionContext(focusedWindowID: "window-1"),
          confirmation: confirmation
        )
      }
    )
    return try XCTUnwrap(projection.selectedBonsplitSurface())
  }

  static func selectedSurfaceWithSessionCallbacks(_ runtime: IbudoRuntime) throws
    -> BonsplitWorkspaceTabSurface
  {
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer(),
      onSessionLayoutChanged: {
        runtime.sessionPersistenceCoordinator?.markViewStateDirty()
      },
      onSessionFocusChanged: {
        runtime.sessionPersistenceCoordinator?.markViewStateDirty()
      },
      dispatchAction: { request, confirmation in
        runtime.actionDispatcher.dispatch(
          request,
          context: runtime.currentActionContext(focusedWindowID: "window-1"),
          confirmation: confirmation
        )
      }
    )
    return try XCTUnwrap(projection.selectedBonsplitSurface())
  }

  static func surfacePaneContentIDs(
    _ surface: BonsplitWorkspaceTabSurface
  ) -> [PaneContentID] {
    surface.controller.allTabIds.compactMap { tabID in
      surface.placeholderItem(for: tabID)?.id
    }
  }

  static func assertRenderable(
    _ paneContentID: PaneContentID,
    in surface: BonsplitWorkspaceTabSurface,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws {
    let tabID = try XCTUnwrap(surface.tabID(for: paneContentID), file: file, line: line)
    let paneID = try XCTUnwrap(surface.paneID(for: paneContentID), file: file, line: line)
    let request = try XCTUnwrap(
      surface.renderRequest(for: tabID, in: paneID),
      file: file,
      line: line
    )
    XCTAssertEqual(request.paneContentID, paneContentID, file: file, line: line)
  }

  static func flushMainQueue() async {
    await withCheckedContinuation { continuation in
      DispatchQueue.main.async {
        continuation.resume()
      }
    }
  }

  static func terminalEvent(
    _ eventType: String,
    in store: any ActivityEventSink,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws -> ActivityEventDraft {
    try activityEvent(eventType, category: .terminal, in: store, file: file, line: line)
  }

  static func activityEvent(
    _ eventType: String,
    category: ActivityEventCategory,
    in store: any ActivityEventSink,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws -> ActivityEventDraft {
    let events = try store.recent(
      limit: 20,
      filter: ActivityEventFilter(category: category)
    ).map(\.draft)
    return try XCTUnwrap(
      events.first { $0.eventType == eventType },
      file: file,
      line: line
    )
  }

  static func sessionPayload(_ rows: SessionRowSnapshot) -> String {
    (rows.windows.map(\.payload)
      + rows.workspaceTabs.map(\.payload)
      + rows.paneTabs.map(\.payload)
      + rows.layoutSnapshots.map(\.payload)).joined(separator: "\n")
  }

  static func assertProcessExitMetadataForOutcome(
    _ eventType: String,
    report: TerminalProcessExitReport,
    lastPaneExitPolicy: TerminalLastPaneExitPolicy = .newTerminal,
    paneContentID: PaneContentID = "pane-1",
    trigger: (IbudoRuntime, URL) throws -> Void,
    assertReportMetadata: (ActivityEventDraft) -> Void,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws {
    let adapter = RecordingClosePolicyTerminalRuntimeAdapter()
    let runtime = try Self.runtime(adapter: adapter, lastPaneExitPolicy: lastPaneExitPolicy)
    let reportedCWD = try Self.temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: reportedCWD) }

    runtime.terminalMetadataCoordinator.applyServerMetadata(.init(terminal: [
      paneContentID.rawValue: .init(cwd: reportedCWD.path),
    ]))
    try trigger(runtime, reportedCWD)

    let event = try Self.terminalEvent(
      eventType, in: runtime.activityEventStore, file: file, line: line)
    XCTAssertEqual(event.context.cwd, reportedCWD.path, file: file, line: line)
    XCTAssertEqual(
      event.metadata["requested_cwd"],
      .string("/tmp/ibudo-close-policy"),
      file: file,
      line: line
    )
    XCTAssertEqual(
      event.metadata["reported_cwd"], .string(reportedCWD.path), file: file, line: line)
    XCTAssertEqual(
      event.metadata["effective_cwd"], .string(reportedCWD.path), file: file, line: line)
    XCTAssertEqual(
      event.metadata["exit_status_source"],
      .string(report.source.rawValue),
      file: file,
      line: line
    )
    assertReportMetadata(event)
  }

  static func temporaryDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("ibudo-close-policy-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  static func traceAttributes(
    from lines: [String],
    named name: String,
    file: StaticString = #filePath,
    line: UInt = #line
  ) throws -> [String: Any] {
    let traceLine = try XCTUnwrap(
      lines.first { $0.contains("\"name\":\"\(name)\"") },
      file: file,
      line: line
    )
    let object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(traceLine.utf8)) as? [String: Any],
      file: file,
      line: line
    )
    return try XCTUnwrap(object["attributes"] as? [String: Any], file: file, line: line)
  }

  private static func closePaneOneRequest() -> ActionRequest {
    ActionRequest(
      id: "pane.close",
      payload: [
        "workspace_tab_id": .string("tab-1"),
        "pane_id": .string("pane-1"),
      ]
    )
  }

  static func replacePaneWithSSHTerminal(
    _ paneID: PaneContentID,
    in runtime: IbudoRuntime
  ) throws {
    let tab = try XCTUnwrap(runtime.workspaceTabStore.selectedTab)
    let sshPane = PaneContentRecord(
      id: paneID,
      displayIndex: 1,
      kind: .sshTerminal,
      sshTerminalContext: SSHTerminalPaneContext(launchIdentity: SSHPaneLaunchIdentity.testProfile(address: "prod")),
      fallbackTitle: "ssh prod"
    )
    XCTAssertEqual(
      runtime.workspaceTabStore.replacePaneContent(paneID, with: sshPane, in: tab.id),
      .replaced(oldPaneContentID: paneID, newPaneContentID: paneID)
    )
    runtime.terminalRuntimeBootstrap.prepare(sshPane, in: tab.id)
  }

  static func prompt(id: ActionConfirmationID) -> ActionConfirmationPrompt {
    ActionConfirmationPrompt(
      id: id,
      title: "Close Terminal?",
      message: "The terminal is still running.",
      destructive: true
    )
  }

  private static func configuration(
    lastPaneExitPolicy: TerminalLastPaneExitPolicy
  ) -> ConfigurationBootstrapResult {
    var config = IbudoConfig.defaults
    config.terminal.whenLastPaneExits = lastPaneExitPolicy
    return ConfigurationBootstrapResult(
      config: config,
      keymap: .defaults,
      paths: ConfigurationPaths(
        configURL: URL(fileURLWithPath: "/tmp/ibudo-close-policy-config/config.toml"),
        keymapURL: URL(fileURLWithPath: "/tmp/ibudo-close-policy-config/keymap.toml")
      ),
      createdFiles: [],
      configState: .loaded,
      keymapState: .loaded,
      diagnostics: []
    )
  }
}

@MainActor
final class RecordingClosePolicyTerminalRuntimeAdapter: TerminalRuntimeAdapter,
  TerminalProcessExitReportingAdapter, TerminalMetadataReportingAdapter,
  SSHTerminalRuntimeAdapter, TerminalClosePreflightingAdapter,
  TerminalChildTerminatingAdapter, SSHProcessEvidenceReportingAdapter
{
  private var hosts: [PaneContentID: NSView] = [:]
  var closeResults: [PaneContentID: TerminalClosePolicyResult] = [:]
  var processExitHandler: (@MainActor (PaneContentID, TerminalProcessExitReport) -> Void)?
  var metadataHandler: TerminalMetadataHandler?
  var sshProcessEvidenceHandler: SSHProcessEvidenceHandler?
  private(set) var prepareRequests: [LocalTerminalLaunchRequest] = []
  private(set) var sshPrepareRequests: [SSHTerminalLaunchRequest] = []
  private(set) var closeRequests: [(paneContentID: PaneContentID, reason: TerminalCloseReason)] = []
  private(set) var focusedPaneContentIDs: [PaneContentID] = []
  private(set) var blurredPaneContentIDs: [PaneContentID] = []
  private(set) var destroyedPaneContentIDs: [PaneContentID] = []
  var onDestroy: ((PaneContentID) -> Void)?
  var onTerminate: ((PaneContentID) -> Void)?

  func emitProcessExit(_ paneContentID: PaneContentID, status: TerminalProcessExitStatus) {
    processExitHandler?(paneContentID, .statusOnly(status))
  }

  func emitProcessExit(_ paneContentID: PaneContentID, report: TerminalProcessExitReport) {
    processExitHandler?(paneContentID, report)
  }

  func emitMetadata(_ paneContentID: PaneContentID, _ signal: TerminalMetadataSignal) {
    metadataHandler?(paneContentID, signal)
  }

  func emitSSHExecSucceeded(_ paneContentID: PaneContentID) {
    guard
      let generation = sshPrepareRequests.first(where: { $0.paneContentID == paneContentID })?
        .generation
    else {
      return
    }
    sshProcessEvidenceHandler?(paneContentID, generation, .execSucceeded)
  }

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    prepareRequests.append(request)
    return .running(request.paneContentID)
  }

  func prepareSSHTerminal(_ request: SSHTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    sshPrepareRequests.append(request)
    return .running(request.paneContentID)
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

  func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {}

  func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    closeRequests.append((paneContentID, reason))
    if case .userConfirmed = reason {
      return .closed(paneContentID)
    }
    return closeResults[paneContentID] ?? .closed(paneContentID)
  }

  func preflightClose(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    closeRequests.append((paneContentID, reason))
    if case .userConfirmed = reason {
      return .closed(paneContentID)
    }
    return closeResults[paneContentID] ?? .closed(paneContentID)
  }

  func terminateChild(_ paneContentID: PaneContentID) {
    onTerminate?(paneContentID)
  }

  func destroy(_ paneContentID: PaneContentID) {
    onDestroy?(paneContentID)
    destroyedPaneContentIDs.append(paneContentID)
  }

  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    nil
  }
}
