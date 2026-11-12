import AppKit
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime
import XCTest

@testable import IbudoAppShell

@MainActor
final class RuntimeLaunchBootstrapSessionRestoreTests: XCTestCase {
  static func harness(
    restoreOnStartup: IbudoConfig.RestoreOnStartup,
    savedRows: SessionRowSnapshot? = nil,
    planOverride: SessionRestorePlan? = nil,
    failedTerminalPaneIDs: Set<PaneContentID> = [],
    failedSSHTerminalPaneIDs: Set<PaneContentID> = [],
    terminalMetadataSignalsDuringPrepare: [TerminalMetadataSignal] = [],
    restoreApplicationCoordinatorHook: (@MainActor (SessionPersistenceCoordinator) -> Void)? = nil,
    localFileTreeLoader: LocalFileTreeRuntimeLoader? = nil,
    localFileWatchStarter: LocalFileWatchStarter? = nil,
    localFilePreviewLoader: FilePreviewRuntimeLoader? = nil,
    paneContentIDGenerator: PaneContentIDGenerator = .deterministic(prefix: "pane")
  ) throws -> SessionRestoreHarness {
    let database = try StorageTestFixture.migratedDatabase()
    let sessionStore = SessionStore(database: database)
    let savedRows = try savedRows ?? Self.multiWorkspaceRows()
    try sessionStore.replaceCurrentSession(savedRows, updatedAt: savedRows.updatedAt)

    let plannedRestore = try Self.plannedRestore(
      restoreOnStartup: restoreOnStartup,
      rows: try sessionStore.currentSessionRows()
    )
    let plan = planOverride ?? plannedRestore
    let adapter = RecordingSessionRestoreTerminalAdapter()
    adapter.failedPaneIDs = failedTerminalPaneIDs
    adapter.failedSSHPaneIDs = failedSSHTerminalPaneIDs
    adapter.metadataSignalsDuringPrepare = terminalMetadataSignalsDuringPrepare
    let scheduler = TestSessionPersistenceScheduler()
    let traceLines = SessionRestoreTraceLineSink()
    let activityEventStore = ActivityEventStore(database: database)
    let runtime = try RuntimeLaunchBootstrap.runtime(
      filesServices: .localFixture,
      configuration: Self.configuration(restoreOnStartup: restoreOnStartup),
      database: database,
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.enqueue),
      activityEventStore: activityEventStore,
      copyToPasteboard: { _ in },
      restorePlan: plan,
      sessionPersistenceScheduler: scheduler,
      workspaceTabIDGenerator: .deterministic(prefix: "tab"),
      defaultTerminalCWD: "/Users/example",
      terminalRuntimeAdapterFactory: { _, _, _ in adapter },
      restoreApplicationCoordinatorHook: restoreApplicationCoordinatorHook,
      paneContentIDGenerator: paneContentIDGenerator,
      localFilePreviewLoader: localFilePreviewLoader,
      localFileTreeLoader: localFileTreeLoader,
      gitFocusedRepoResolver: { path, requestID in
        await GitRepositoryResolver().resolve(path: path, requestID: requestID)
      },
      localFileWatchStarter: localFileWatchStarter
    )
    return SessionRestoreHarness(
      runtime: runtime,
      sessionStore: sessionStore,
      savedRows: savedRows,
      plan: plan,
      adapter: adapter,
      scheduler: scheduler,
      traceLines: traceLines,
      activityEventStore: activityEventStore
    )
  }

  static func plannedRestore(
    restoreOnStartup: IbudoConfig.RestoreOnStartup,
    rows: SessionRowSnapshot? = nil
  ) throws -> SessionRestorePlan {
    let planner = SessionRestorePlanner(defaultTerminalCWD: "/Users/example")
    return try planner.plan(
      from: rows ?? Self.multiWorkspaceRows(),
      restoreOnStartup: restoreOnStartup
    )
  }

  private static func configuration(
    restoreOnStartup: IbudoConfig.RestoreOnStartup
  ) -> ConfigurationBootstrapResult {
    var config = IbudoConfig.defaults
    config.session.restoreOnStartup = restoreOnStartup
    return ConfigurationBootstrapResult(
      config: config,
      keymap: IbudoKeymap(bindings: []),
      paths: ConfigurationPaths(
        configURL: URL(fileURLWithPath: "/tmp/ibudo-config.toml"),
        keymapURL: URL(fileURLWithPath: "/tmp/ibudo-keymap.jsonc")
      ),
      createdFiles: [],
      configState: .loaded,
      keymapState: .loaded,
      diagnostics: []
    )
  }

  private static func multiWorkspaceRows() throws -> SessionRowSnapshot {
    let baseWorkspaceID = WorkspaceStore.defaultWorkspaceID
    let restoredWorkspaceID = SessionRestoreFixture.workspaceID
    let tabA = WorkspaceTabID("tab-a")
    let tabB = WorkspaceTabID("tab-b")
    let paneA = PaneContentID("pane-a")
    let paneB = PaneContentID("pane-b")
    let paneC = PaneContentID("pane-c")

    return try SessionRestoreFixture.rows(
      selectedTabID: tabB,
      selectedWorkspaceID: restoredWorkspaceID,
      workspaceRows: [
        SessionRestoreFixture.workspaceRow(
          id: baseWorkspaceID,
          position: 0,
          name: "base",
          isDefault: true,
          selectedTabID: tabA
        ),
        SessionRestoreFixture.workspaceRow(
          id: restoredWorkspaceID,
          position: 1,
          name: "Feature",
          selectedTabID: tabB
        ),
      ],
      tabs: [
        SessionRestoreFixture.tabPayload(
          id: tabA,
          generatedTitle: "Base",
          focusedPaneID: paneA,
          lastFocusedTerminalLikePaneID: paneB,
          focusHistory: [paneA, paneB]
        ),
        SessionRestoreFixture.tabPayload(
          id: tabB,
          generatedTitle: "Feature",
          focusedPaneID: paneC,
          sidebarState: RightSidebarTabState(
            activeMode: .git,
            isVisible: false,
            modeWidths: [.git: 280]
          )
        ),
      ],
      tabWorkspaceIDs: [baseWorkspaceID, restoredWorkspaceID],
      panes: [
        SessionRestoreFixture.panePayload(id: paneA, tabID: tabA),
        SessionRestoreFixture.panePayload(id: paneB, tabID: tabA),
        SessionRestoreFixture.panePayload(
          id: paneC,
          tabID: tabB,
          terminalContext: SessionRestoreFixture.terminalContext(
            environmentOverrides: [
              "CUSTOM_VALUE": "raw",
              "IBUDO_SOCKET_PATH": "/tmp/socket",
              "PATH": "/custom",
              "SECRET_TOKEN": "raw-secret",
              "SHELL": "/bin/zsh",
            ],
            terminalProfileID: "profile-restored"
          ),
          sanitizedEnvironmentOverrides: [
            "CUSTOM_VALUE": "restored",
            "IBUDO_SOCKET_PATH": "/persisted/socket",
            "PATH": "/persisted/path",
            "SAFE_FLAG": "1",
            "SECRET_TOKEN": "persisted-secret",
          ]
        ),
      ],
      layouts: [
        SessionRestoreFixture.layoutPayload(
          tabID: tabA,
          paneIDs: [paneA, paneB],
          slotIDs: ["stable-slot-a", "stable-slot-b"]
        ),
        SessionRestoreFixture.layoutPayload(
          tabID: tabB,
          paneIDs: [paneC],
          slotIDs: ["stable-slot-c"]
        ),
      ]
    )
  }

  static func multiWorkspaceRowsWithSSHTerminal() throws -> SessionRowSnapshot {
    try multiWorkspaceRowsWithPaneC(
      SessionRestoreFixture.panePayload(
        id: "pane-ssh",
        tabID: "tab-b",
        kind: .sshTerminal,
        generatedTitle: "ssh prod",
        lastProgramTitle: "ssh prod",
        terminalContext: nil,
        sshTerminalContext: SessionRestoreFixture.sshTerminalContext(rawHost: "prod")
      ),
      paneC: "pane-ssh"
    )
  }

  static func multiWorkspaceRowsWithInvalidSSHTerminal() throws -> SessionRowSnapshot {
    var rows = try multiWorkspaceRowsWithPaneC(
      SessionRestoreFixture.panePayload(
        id: "pane-ssh-invalid",
        tabID: "tab-b",
        kind: .sshTerminal,
        generatedTitle: "ssh invalid",
        terminalContext: nil,
        sshTerminalContext: SessionRestoreFixture.sshTerminalContext(rawHost: "invalid.example")
      ),
      paneC: "pane-ssh-invalid"
    )
    let row = rows.paneTabs[2]
    rows.paneTabs[2] = SessionPaneTabRow(
      id: row.id, workspaceTabID: row.workspaceTabID, position: row.position,
      kind: row.kind,
      payload: row.payload.replacingOccurrences(of: "invalid.example", with: "-bad"),
      updatedAt: row.updatedAt)
    return rows
  }

  static func multiWorkspaceRowsWithFilePreview(fileURL: URL) throws -> SessionRowSnapshot {
    try multiWorkspaceRowsWithPaneC(
      SessionRestoreFixture.panePayload(
        id: "pane-preview",
        tabID: "tab-b",
        kind: .filePreview,
        generatedTitle: fileURL.lastPathComponent,
        terminalContext: nil,
        filePreviewContext: FilePreviewPaneContext(
          location: try LocalFileLocation(
            path: fileURL.path,
            rootPath: fileURL.deletingLastPathComponent().path
          ),
          mode: .text,
          scroll: FilePreviewScrollPosition(line: 2, column: 1, verticalOffset: 12),
          selection: FilePreviewSelection(start: 0, end: 7),
          metadata: FilePreviewPersistedMetadata(
            displayName: fileURL.lastPathComponent,
            detectedType: .missing
          )
        )
      ),
      paneC: "pane-preview"
    )
  }

  static func multiWorkspaceRowsWithPaneC(
    _ paneCPayload: SessionPanePayloadV1,
    paneC: PaneContentID
  ) throws -> SessionRowSnapshot {
    var rows = try multiWorkspaceRows()
    rows.workspaceTabs[1] = SessionWorkspaceTabRow(
      id: "tab-b",
      windowID: SessionRestoreFixture.windowID,
      workspaceID: SessionRestoreFixture.workspaceID.rawValue,
      position: 2,
      payload: try SessionRestoreFixture.json(
        SessionWorkspaceTabPayloadV2(
          SessionRestoreFixture.tabPayload(
            id: "tab-b",
            generatedTitle: "Feature",
            focusedPaneID: paneC,
            lastFocusedTerminalLikePaneID: paneC,
            focusHistory: [paneC],
            sidebarState: RightSidebarTabState(
              activeMode: .git,
              isVisible: false,
              modeWidths: [.git: 280]
            )
          ),
          workspaceID: SessionRestoreFixture.workspaceID.rawValue
        )
      ),
      updatedAt: SessionRestoreFixture.now
    )
    rows.paneTabs[2] = SessionPaneTabRow(
      id: paneCPayload.paneContentID,
      workspaceTabID: paneCPayload.workspaceTabID,
      position: 3,
      kind: paneCPayload.kind,
      payload: try SessionRestoreFixture.json(paneCPayload),
      updatedAt: SessionRestoreFixture.now
    )
    rows.layoutSnapshots[1] = SessionLayoutSnapshotRow(
      workspaceTabID: "tab-b",
      layoutVersion: 1,
      payload: try SessionRestoreFixture.json(
        SessionRestoreFixture.layoutPayload(
          tabID: "tab-b",
          paneIDs: [paneC],
          slotIDs: ["stable-slot-c"]
        )
      ),
      updatedAt: SessionRestoreFixture.now
    )
    return rows
  }

}

func projectionDecoder() -> JSONDecoder {
  let decoder = JSONDecoder()
  decoder.dateDecodingStrategy = .iso8601
  return decoder
}

final class SessionRestoreTraceLineSink: @unchecked Sendable {
  private let lock = NSLock()
  private var storedLines: [String] = []

  var lines: [String] {
    lock.lock()
    defer { lock.unlock() }
    return storedLines
  }

  func enqueue(_ line: String) {
    lock.lock()
    storedLines.append(line)
    lock.unlock()
  }

  func contains(_ pattern: String) -> Bool {
    lines.contains { $0.contains(pattern) }
  }

  func records(named name: String) -> [String] {
    lines.filter { $0.contains(#""name":"\#(name)""#) }
  }

  func attributes(named name: String) throws -> [String: Any] {
    let record = try XCTUnwrap(records(named: name).first)
    let object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(record.utf8)) as? [String: Any]
    )
    return try XCTUnwrap(object["attributes"] as? [String: Any])
  }
}

@MainActor
struct SessionRestoreHarness {
  let runtime: IbudoRuntime
  let sessionStore: SessionStore
  let savedRows: SessionRowSnapshot
  let plan: SessionRestorePlan
  let adapter: RecordingSessionRestoreTerminalAdapter
  let scheduler: TestSessionPersistenceScheduler
  let traceLines: SessionRestoreTraceLineSink
  let activityEventStore: ActivityEventStore
}

@MainActor
final class RecordingSessionRestoreTerminalAdapter: TerminalRuntimeAdapter,
  TerminalMetadataReportingAdapter, SSHTerminalRuntimeAdapter
{
  private(set) var prepareRequests: [LocalTerminalLaunchRequest] = []
  private(set) var sshPrepareRequests: [SSHTerminalLaunchRequest] = []
  private(set) var focusedPaneIDs: [PaneContentID] = []
  private var handles: Set<PaneContentID> = []
  private var environmentKeys: [PaneContentID: [String]] = [:]
  var failedPaneIDs = Set<PaneContentID>()
  var failedSSHPaneIDs = Set<PaneContentID>()
  var metadataHandler: TerminalMetadataHandler?
  var metadataSignalsDuringPrepare: [TerminalMetadataSignal] = []

  func prepare(_ request: LocalTerminalLaunchRequest) -> TerminalAdapterPrepareResult {
    prepareRequests.append(request)
    handles.insert(request.paneContentID)
    environmentKeys[request.paneContentID] = request.environment.keys.sorted()
    for signal in metadataSignalsDuringPrepare {
      metadataHandler?(request.paneContentID, signal)
    }
    if failedPaneIDs.contains(request.paneContentID) {
      return .failed(
        TerminalRuntimeFailure(
          code: .terminalRuntimeUnavailable,
          paneContentID: request.paneContentID
        )
      )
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
    environmentKeys[request.paneContentID] = request.environment.keys.sorted()
    return .running(request.paneContentID)
  }

  func hostView(for paneContentID: PaneContentID) -> NSView {
    NSView()
  }

  func focus(_ paneContentID: PaneContentID) {
    focusedPaneIDs.append(paneContentID)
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

  func destroy(_ paneContentID: PaneContentID) {
    handles.remove(paneContentID)
  }

  func debugSnapshot(for paneContentID: PaneContentID) -> TerminalRuntimeDebugSnapshot? {
    guard handles.contains(paneContentID) else {
      return nil
    }
    return TerminalRuntimeDebugSnapshot(
      paneContentID: paneContentID,
      state: .running,
      environmentKeys: environmentKeys[paneContentID] ?? []
    )
  }
}
