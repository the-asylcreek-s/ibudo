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

extension RuntimeLaunchBootstrapTests {
  static func runtime() throws -> IbudoRuntime {
    let database = try Self.migratedDatabase()
    return try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      activityEventStore: InMemoryActivityEventSink(),
      copyToPasteboard: { _ in }
    )
  }

  static func runtimeWithSplitSurface() throws -> (
    runtime: IbudoRuntime,
    surface: BonsplitWorkspaceTabSurface
  ) {
    let database = try Self.migratedDatabase()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(),
      activityEventStore: InMemoryActivityEventSink(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      dispatchAction: surfaceDispatchAction(runtime)
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    _ = runtime.workspaceTabStore.splitTestPane(from: "pane-1", surface: surface)
    let rootPaneID = try XCTUnwrap(surface.paneID(for: "pane-1"))
    surface.controller.focusPane(rootPaneID)
    return (runtime, surface)
  }

  static func runtimeWithSurfaceWithLines() throws -> (
    runtime: IbudoRuntime,
    surface: BonsplitWorkspaceTabSurface,
    lines: InMemoryTraceLineSink
  ) {
    let database = try Self.migratedDatabase()
    let lines = InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      activityEventStore: InMemoryActivityEventSink(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      dispatchAction: surfaceDispatchAction(runtime)
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    return (runtime, surface, lines)
  }

  static func runtimeWithSplitSurfaceWithLines() throws -> (
    runtime: IbudoRuntime,
    surface: BonsplitWorkspaceTabSurface,
    lines: InMemoryTraceLineSink
  ) {
    let database = try Self.migratedDatabase()
    let lines = InMemoryTraceLineSink()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      activityEventStore: InMemoryActivityEventSink(),
      copyToPasteboard: { _ in },
      workspaceTabIDGenerator: .deterministic(prefix: "tab")
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    _ = runtime.workspaceTabStore.splitTestPane(from: "pane-1", surface: surface)
    let rootPaneID = try XCTUnwrap(surface.paneID(for: "pane-1"))
    surface.controller.focusPane(rootPaneID)
    return (runtime, surface, lines)
  }

  static func runtimeWithHostManagedSSHDebugHarness() throws -> (
    runtime: IbudoRuntime,
    surface: BonsplitWorkspaceTabSurface,
    adapter: RuntimeLaunchBootstrapHostManagedSSHDebugAdapter,
    lines: InMemoryTraceLineSink
  ) {
    let database = try Self.migratedDatabase()
    let lines = InMemoryTraceLineSink()
    let adapter = RuntimeLaunchBootstrapHostManagedSSHDebugAdapter()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil,
      database: database,
      runtimeTraceRecorder: Self.testTraceRecorder(lineSink: lines.enqueue),
      activityEventStore: InMemoryActivityEventSink(),
      copyToPasteboard: { _ in },
      sshCurrentProfileRead: SSHProfileActionFixture.read,
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      terminalRuntimeAdapterFactory: { _, _, _ in adapter }
    )
    let projection = WorkspaceTabActionContextProjection(
      workspaceTabStore: runtime.workspaceTabStore,
      bonsplitSurfaceRegistry: runtime.bonsplitWorkspaceTabSurfaceRegistry,
      paneContentRenderer: runtime.terminalRuntimeBootstrap.paneContentRenderer()
    )
    let surface = try XCTUnwrap(projection.selectedBonsplitSurface())
    return (runtime, surface, adapter, lines)
  }

  static func migratedDatabase() throws -> AppDatabase {
    try StorageTestFixture.migratedDatabase()
  }

  static func testTraceRecorder(
    lineSink: @escaping @Sendable (String) -> Void = { _ in }
  ) -> RuntimeTraceRecorder {
    RuntimeTraceRecorder(lineSink: lineSink)
  }

  private static func surfaceDispatchAction(_ runtime: IbudoRuntime)
    -> @MainActor (ActionRequest, ActionDispatchConfirmation) -> ActionDispatchResult
  {
    { request, confirmation in
      let context: ActionContextSnapshot
      if case .string(let tabID)? = request.payload["workspace_tab_id"] {
        context =
          runtime.actionContext(tabID: WorkspaceTabID(tabID))
          ?? runtime.currentActionContext()
      } else {
        context = runtime.currentActionContext()
      }
      return runtime.actionDispatcher.dispatch(
        request, context: context, confirmation: confirmation)
    }
  }

  static func twoPaneSnapshot(
    firstPaneID: PaneContentID = "pane-1",
    secondPaneID: PaneContentID
  ) -> WorkspaceTabLayoutState {
    WorkspaceTabLayoutState(
      root: .split(
        SerializedSplitLayoutBranch(
          id: "split-1",
          axis: .horizontal,
          ratio: 0.5,
          first: .leaf(slotID: "slot-1"),
          second: .leaf(slotID: "slot-2")
        )
      ),
      selectedSlotID: "slot-1",
      slotRecords: [
        PaneSlotRecord(
          id: "slot-1",
          contentIDs: [firstPaneID],
          selectedContentID: firstPaneID,
          createdAt: Date(timeIntervalSince1970: 1),
          updatedAt: Date(timeIntervalSince1970: 1)
        ),
        PaneSlotRecord(
          id: "slot-2",
          contentIDs: [secondPaneID],
          selectedContentID: secondPaneID,
          createdAt: Date(timeIntervalSince1970: 2),
          updatedAt: Date(timeIntervalSince1970: 2)
        ),
      ]
    )
  }

  static func parseTraceObject(
    from lines: [String],
    named name: String
  ) throws -> [String: Any] {
    guard let line = lines.first(where: { $0.contains("\"name\":\"\(name)\"") }) else {
      throw RuntimeTraceParseError.missingTraceLine(name: name)
    }
    return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
  }

  static func parseTraceObjects(
    from lines: [String],
    named name: String
  ) throws -> [[String: Any]] {
    let matchingLines = lines.filter { $0.contains("\"name\":\"\(name)\"") }
    guard !matchingLines.isEmpty else {
      throw RuntimeTraceParseError.missingTraceLine(name: name)
    }
    return try matchingLines.map { line in
      try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    }
  }

  enum RuntimeTraceParseError: Error {
    case missingTraceLine(name: String)
  }

  final class InMemoryTraceLineSink: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String] = []

    var lines: [String] {
      lock.lock()
      defer { lock.unlock() }
      return storage
    }

    func enqueue(_ line: String) {
      lock.lock()
      defer { lock.unlock() }
      storage.append(line)
    }
  }

  final class UsageScoreLoadCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    func next() -> Int {
      lock.lock()
      defer { lock.unlock() }
      value += 1
      return value
    }

    var current: Int {
      lock.lock()
      defer { lock.unlock() }
      return value
    }
  }
}

@MainActor
final class RecordingRuntimeMetadataTerminalAdapter: TerminalRuntimeAdapter,
  TerminalMetadataReportingAdapter, TerminalObservedFocusReportingAdapter,
  SSHTerminalRuntimeAdapter, TerminalKeyInputDeliveringAdapter, TerminalClosePreflightingAdapter
{
  var requiresCloseConfirmation = false
  var metadataHandler: TerminalMetadataHandler?
  var observedFocusHandler: TerminalObservedFocusHandler?
  var metadataSignalsDuringPrepare: [TerminalMetadataSignal] = []
  private var handles: Set<PaneContentID> = []
  private var hostViews: [PaneContentID: NSView] = [:]
  private(set) var prepareCallCount = 0
  private(set) var sshPrepareRequests: [SSHTerminalLaunchRequest] = []
  private(set) var focusedPaneContentIDs: [PaneContentID] = []
  private(set) var deliveredKeyRequests: [TerminalKeyDeliveryRecord] = []
  var unsupportedKeyStrokes = Set<InputKeyStroke>()
  var failedSSHPaneIDs = Set<PaneContentID>()

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    prepareCallCount += 1
    handles.insert(request.paneContentID)
    for signal in metadataSignalsDuringPrepare {
      metadataHandler?(request.paneContentID, signal)
    }
    return .running(request.paneContentID)
  }

  func prepareSSHTerminal(_ request: SSHTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    sshPrepareRequests.append(request)
    if failedSSHPaneIDs.contains(request.paneContentID) {
      return .failed(
        TerminalRuntimeFailure(
          code: .terminalRuntimeUnavailable,
          paneContentID: request.paneContentID
        )
      )
    }
    handles.insert(request.paneContentID)
    return .running(request.paneContentID)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    if let hostView = hostViews[paneContentID] {
      return hostView
    }
    let hostView = NSView()
    hostViews[paneContentID] = hostView
    return hostView
  }

  func focus(_ paneContentID: PaneContentID) {
    focusedPaneContentIDs.append(paneContentID)
  }

  func blur(_ paneContentID: PaneContentID) {}

  func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {}

  func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    handles.remove(paneContentID)
    return .closed(paneContentID)
  }

  func preflightClose(
    _ paneContentID: PaneContentID, reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    requiresCloseConfirmation
      ? .requiresConfirmation(ActionConfirmationPrompt(
        id: "terminal-close-\(paneContentID.rawValue)", title: "Close Terminal?",
        message: "Still running", destructive: true))
      : .closed(paneContentID)
  }

  func destroy(_ paneContentID: PaneContentID) {
    handles.remove(paneContentID)
  }

  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    guard handles.contains(paneContentID) else {
      return nil
    }
    return TerminalRuntimeDebugSnapshot(paneContentID: paneContentID, state: .running)
  }

  func emitMetadata(_ paneContentID: PaneContentID, _ signal: TerminalMetadataSignal) {
    metadataHandler?(paneContentID, signal)
  }

  func emitObservedFocus(_ paneContentID: PaneContentID, focused: Bool) {
    observedFocusHandler?(paneContentID, focused)
  }

  func sendKey(
    _ key: InputKeyStroke,
    to paneContentID: PaneContentID
  ) -> TerminalKeyDeliveryResult {
    guard handles.contains(paneContentID) else {
      return .unavailable(
        paneContentID,
        reason: "Terminal pane is unavailable.",
        diagnosticCode: "terminal_key_pane_unavailable"
      )
    }
    if unsupportedKeyStrokes.contains(key) {
      return .unsupportedKey(
        paneContentID,
        key: key,
        diagnosticCode: "terminal_key_unsupported"
      )
    }
    guard let input = TerminalKeyInputEvent.resolve(key) else {
      return .unsupportedKey(
        paneContentID,
        key: key,
        diagnosticCode: "terminal_key_unsupported"
      )
    }
    deliveredKeyRequests.append(
      TerminalKeyDeliveryRecord(
        paneContentID: paneContentID,
        key: key,
        input: input
      )
    )
    return .delivered(paneContentID)
  }
}

func runtimeTemporaryDirectory() throws -> URL {
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent(
      "ibudo-runtime-launch-bootstrap-\(UUID().uuidString)",
      isDirectory: true
    )
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  return directory
}

@MainActor
final class RuntimeLaunchBootstrapHostManagedSSHDebugAdapter: TerminalRuntimeAdapter,
  SSHTerminalRuntimeAdapter, TerminalLifecycleReportingAdapter, TerminalProcessExitReportingAdapter,
  SSHProcessEvidenceReportingAdapter, TerminalClosePreflightingAdapter
{
  var lifecycleHandler:
    (@MainActor (PaneContentID, TerminalRuntimeState, TerminalRuntimeFailureCode?) -> Void)?
  var processExitHandler: (@MainActor (PaneContentID, TerminalProcessExitReport) -> Void)?
  var sshProcessEvidenceHandler: SSHProcessEvidenceHandler?
  private(set) var sshPrepareRequests: [SSHTerminalLaunchRequest] = []
  private(set) var hostManagedSSHStartRequests: [SSHTerminalLaunchRequest] = []
  private(set) var lifecycleCounters: [PaneContentID: Int] = [:]
  var closeHandler: ((PaneContentID, TerminalCloseReason) -> TerminalClosePolicyResult)?
  private var states: [PaneContentID: TerminalRuntimeState] = [:]
  private var hostViews: [PaneContentID: NSView] = [:]

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    states[request.paneContentID] = .running
    return .running(request.paneContentID)
  }

  func prepareSSHTerminal(_ request: SSHTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    sshPrepareRequests.append(request)
    states[request.paneContentID] = .pendingSurface
    return .prepared(request.paneContentID, state: .pendingSurface)
  }

  func startHostManagedSSH(for paneContentID: PaneContentID) {
    guard let request = sshPrepareRequests.first(where: { $0.paneContentID == paneContentID })
    else {
      return
    }
    guard states[paneContentID] == .pendingSurface else {
      return
    }
    hostManagedSSHStartRequests.append(request)
    sshProcessEvidenceHandler?(paneContentID, request.generation, .execSucceeded)
    states[paneContentID] = .running
    lifecycleCounters[paneContentID, default: 0] += 1
    lifecycleHandler?(paneContentID, .running, nil)
  }

  func simulateSSHExit(
    _ paneContentID: PaneContentID,
    report: TerminalProcessExitReport
  ) {
    processExitHandler?(paneContentID, report)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    if let hostView = hostViews[paneContentID] {
      return hostView
    }
    let hostView = NSView()
    hostViews[paneContentID] = hostView
    return hostView
  }

  func focus(_ paneContentID: PaneContentID) {}

  func blur(_ paneContentID: PaneContentID) {}

  func resize(_ paneContentID: PaneContentID, to size: CGSize, scale: CGFloat) {}

  func close(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    if let closeHandler {
      return closeHandler(paneContentID, reason)
    }
    states[paneContentID] = .destroyed
    return .closed(paneContentID)
  }

  func preflightClose(
    _ paneContentID: PaneContentID,
    reason: TerminalCloseReason
  ) -> TerminalClosePolicyResult {
    closeHandler?(paneContentID, reason) ?? .closed(paneContentID)
  }

  func destroy(_ paneContentID: PaneContentID) {
    states[paneContentID] = .destroyed
  }

  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    guard let state = states[paneContentID] else {
      return nil
    }
    return TerminalRuntimeDebugSnapshot(paneContentID: paneContentID, state: state)
  }
}

actor PendingFileSnapshotPaletteSearch {
  private struct Request {
    let trigger: CommandPaletteSearchTrigger
    let continuation: CheckedContinuation<[RootSearchSection], Never>
  }

  private var requests: [String: [Request]] = [:]

  func sections(
    for query: String,
    trigger: CommandPaletteSearchTrigger
  ) async -> [RootSearchSection] {
    await withCheckedContinuation { continuation in
      requests[query, default: []].append(
        Request(trigger: trigger, continuation: continuation)
      )
    }
  }

  func waitUntilRequested(_ query: String, count: Int) async -> Bool {
    for _ in 0..<100 {
      if requests[query, default: []].count >= count {
        return true
      }
      try? await Task.sleep(for: .milliseconds(10))
    }
    return requests[query, default: []].count >= count
  }

  func resolveNext(_ query: String, rows: [RootSearchRow]) {
    guard var pending = requests[query], !pending.isEmpty else {
      return
    }
    let request = pending.removeFirst()
    requests[query] = pending
    request.continuation.resume(
      returning: [RootSearchSection(title: "Results", rows: rows)]
    )
  }

  func triggers(for query: String) -> [CommandPaletteSearchTrigger] {
    requests[query, default: []].map(\.trigger)
  }
}

/// Settles the reconcile scheduled by an earlier selection or cwd change before waiting; otherwise
/// the previous root's published records satisfy the poll while the retargeted root re-indexes.
@MainActor
func settleCommandPaletteFileSearchSnapshot(
  runtime: IbudoRuntime,
  tabID: WorkspaceTabID,
  expectedBasename: String = "NeedleFile.swift"
) async -> FileSearchRuntimeSnapshot? {
  await runtime.reconcileFileTreeRuntimes()
  return await waitForCommandPaletteFileSearchSnapshot(
    runtime: runtime,
    tabID: tabID,
    expectedBasename: expectedBasename
  )
}

@MainActor
func waitForCommandPaletteFileSearchSnapshot(
  runtime: IbudoRuntime,
  tabID: WorkspaceTabID,
  expectedBasename: String = "NeedleFile.swift"
) async -> FileSearchRuntimeSnapshot? {
  runtime.fileSearchRuntimeStore.requestIndex(tabID: tabID)  // the app indexes only searched roots
  for _ in 0..<1_000 {
    if let snapshot = runtime.fileSearchRuntimeStore.currentRootSnapshot(for: tabID),
      snapshot.records.contains(where: { $0.basename == expectedBasename })
    {
      return snapshot
    }
    try? await Task.sleep(nanoseconds: 2_000_000)
  }
  return runtime.fileSearchRuntimeStore.currentRootSnapshot(for: tabID)
}

/// Waits until the palette shows rows. The file-search observer refreshes results one main-actor
/// hop after the index records change, and a reconcile can clear and reload them, so an idle search
/// task does not mean the rows are current.
@MainActor
func waitForCommandPaletteRows(_ runtime: IbudoRuntime) async {
  for _ in 0..<1_000 {
    if !runtime.commandPaletteController.flatRows.isEmpty { return }
    try? await Task.sleep(nanoseconds: 2_000_000)
  }
}
