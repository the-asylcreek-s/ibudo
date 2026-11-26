import AppKit
import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage

extension IbudoRuntime {
  func makeActivityDiagnosticsOwner() -> ActivityDiagnosticsOwner {
    ActivityDiagnosticsOwner(
      context: { [weak self] now in
        guard let self else { return ActionContextDiagnosticsReport(context: .init(), now: now) }
        let context = currentActionContextSnapshot(
          focusedWindowID: NSApp?.keyWindow == nil ? nil : "focused-window")
        let terminal = context.deliveryTargetPane?.resolvedTerminalContext
          ?? context.lastTerminalLikePane?.resolvedTerminalContext
        let ssh = terminal.flatMap { terminal in
          workspaceStore.workspaces.flatMap { $0.tabStore.tabs }.flatMap(\.paneContents)
            .first { $0.id == terminal.paneContentID }?.sshTerminalContext
        }
        return ActionContextDiagnosticsReport(context: context, sshContext: ssh, now: now)
      },
      services: { [weak self] in await self?.diagnosticsServices() ?? ActivityDiagnosticsServices() },
      history: { [weak self] in self?.terminalRuntimeRegistry.remoteToolDiagnostics ?? [] },
      readDatabase: { [weak self] in
        try await self?.readStorageDiagnostics?()
      },
      readFailures: { [activityEventStore] in try await activityEventStore.failedDiagnostics() },
      writer: { [weak self] in self?.diagnosticsWriter?.healthSnapshot() },
      trace: runtimeTraceRecorder,
      appendActivity: { [activityEventStore, runtimeTraceRecorder] draft in
        _ = ActivityLaunchRecorder.append(draft, store: activityEventStore,
                                         runtimeTraceRecorder: runtimeTraceRecorder)
      })
  }

  func installActivityDiagnostics(
    storage: DatabaseBootstrapResult? = nil, writer: RuntimeTraceFileWriter?, restorePlan: SessionRestorePlan,
    ownerService: ServerSessionService? = nil, clientDatabase: AppDatabase? = nil
  ) {
    if let ownerService, let clientDatabase {
      let client = ownerService.client
      let clientSummary = DatabaseSummaryStore(clientDatabase: clientDatabase)
      readStorageDiagnostics = {
        let status = try await ServerStorageStatus.read(
          client: client, owner: ownerService.identity, includeRowCounts: true)
        let clientCounts = try await clientSummary.rowCounts()
        return DatabaseDiagnosticsReport(
          schemaVersion: status.schemaVersion, appliedMigrationVersions: status.appliedMigrationVersions,
          pendingMigrationVersions: [],
          rowCounts: (status.rowCounts ?? [:]).merging(clientCounts) { _, clientCount in clientCount },
          recoveryState: status.recovered == true ? .recovered : .opened)
      }
    } else if let storage {
      let fixture = DatabaseSummaryStore(database: storage.database)
      let recovery = storage.recoveryState
      let pending = storage.pendingMigrations.map(\.version)
      readStorageDiagnostics = {
        try await fixture.diagnostics(recoveryState: recovery, pendingMigrationVersions: pending)
      }
    }
    diagnosticsWriter = writer
    let mode: ActivityDiagnosticsRestore.Mode
    switch restorePlan.mode {
    case .restored: mode = .restored
    case .emptyDefault: mode = .emptyDefault
    case .disabled: mode = .disabled
    case .recoveredDefault: mode = .recoveredDefault
    }
    // Capture persisted restore inputs before later connections can add live identities.
    let panes = restorePlan.workspaces.flatMap(\.tabs).flatMap(\.paneContents)
    let ssh = panes.compactMap(\.sshTerminalContext)
    activityDiagnostics.restore = ActivityDiagnosticsRestore(
      mode: mode, workspaceCount: restorePlan.workspaces.count,
      tabCount: restorePlan.workspaces.flatMap(\.tabs).count,
      terminalCount: restorePlan.restoredTerminalPaneIDs.count,
      sshTerminalCount: restorePlan.restoredSSHTerminalPaneIDs.count,
      warningCount: restorePlan.warnings.count,
      warnings: restorePlan.warnings.map { .init(rawValue: $0.code) ?? .unknown },
      sshPanesWithLiveIdentity: ssh.filter {
        $0.remoteConnectionGeneration != nil || $0.remoteCapabilitySessionID != nil
      }.count,
      sshPanesWithRegistrations: restorePlan.restoredSSHTerminalPaneIDs.filter {
        !(terminalRuntimeRegistry.remoteToolSnapshot(for: $0)?.registrations.isEmpty ?? true)
      }.count)
  }

  func diagnosticsServices() async -> ActivityDiagnosticsServices {
    var report = ActivityDiagnosticsServices()
    let tabs = workspaceStore.workspaces.flatMap { $0.tabStore.tabs }
    report.workspaceCount = workspaceStore.workspaces.count
    report.tabCount = tabs.count
    let capabilityCounts = terminalRuntimeRegistry.activeRemoteCapabilityDiagnosticsCounts
    report.connectionGenerationCount = capabilityCounts.generations
    report.helperSessionCount = capabilityCounts.helperSessions
    for pane in tabs.flatMap(\.paneContents) where pane.kind == .terminal || pane.kind == .sshTerminal {
      let state: DiagnosticsServiceState
      switch terminalRuntimeRegistry.debugSnapshot(for: pane.id)?.state {
      case .running: state = .ready
      case .failed: state = .failed
      case .closing, .destroyed: state = .ended
      case .recorded, .pendingSurface, .waitingForWindow, .waitingForSize: state = .working
      case nil: state = .unknown
      }
      report.terminalStates[state, default: 0] += 1
      guard pane.kind == .sshTerminal else { continue }
      report.sshProcessStates[terminalRuntimeRegistry.sshProcessSnapshot(for: pane.id)?.state ?? .notStarted,
                              default: 0] += 1
      let capability = terminalRuntimeRegistry.sshRemoteCapabilitySnapshot(for: pane.id)
      report.sshCapabilityStates[capability?.state ?? .notStarted, default: 0] += 1
      let tools = terminalRuntimeRegistry.remoteToolSnapshot(for: pane.id)
      let bridge: DiagnosticsServiceState = tools.map { $0.isFresh(at: Date()) ? .ready : .stale } ?? .unavailable
      report.remoteBridgeStates[bridge, default: 0] += 1
      report.registeredToolCount += tools?.registrations.count ?? 0
    }
    for tab in tabs {
      let search: DiagnosticsServiceState
      if fileSearchRuntimeStore.hasActivePresentationWork(for: tab.id) { search = .working }
      else {
        switch fileSearchRuntimeStore.model(for: tab.id)?.status {
        case .idle: search = .idle
        case .queued, .indexing: search = .working
        case .ready: search = .ready
        case .stale: search = .stale
        case .limited: search = .limited
        case .failed: search = .failed
        case .unavailable: search = .unavailable
        case nil: search = .unknown
        }
      }
      report.fileSearchStates[search, default: 0] += 1
      let git: DiagnosticsServiceState
      if let model = gitFocusedRepoRuntimeStore.models[tab.id] {
        if model.isRetargeting || !model.activeRefreshSlices.isEmpty { git = .working }
        else {
          switch model.state {
          case .unavailable: git = .unavailable
          case .resolving: git = .working
          case .resolved: git = .ready
          case .refreshFailed: git = .failed
          }
        }
      } else { git = .unknown }
      report.gitStates[git, default: 0] += 1
    }
    report.portsState = await localPortDiscoveryStore.status()
    report.portListenerCount = await localPortDiscoveryStore.snapshot()?.listeners.count ?? 0
    report.portsRefreshPending = await localPortDiscoveryStore.pendingRefresh() != nil
    return report
  }
}
