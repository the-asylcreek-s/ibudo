import AppKit
import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoStorage
import IbudoTerminalRuntime

@MainActor
final class TerminalMetadataScheduledTask {
  private let operation: @MainActor () -> Void
  private var isCancelled = false
  private var hasRun = false

  init(_ operation: @escaping @MainActor () -> Void) {
    self.operation = operation
  }

  func cancel() {
    isCancelled = true
  }

  func runIfNeeded() {
    guard !isCancelled, !hasRun else {
      return
    }
    hasRun = true
    operation()
  }
}

@MainActor
protocol TerminalMetadataScheduling {
  @discardableResult
  func schedule(after delay: TimeInterval, _ operation: @escaping @MainActor () -> Void)
    -> TerminalMetadataScheduledTask
}

@MainActor
final class TerminalMetadataDispatchScheduler: TerminalMetadataScheduling {
  @discardableResult
  func schedule(after delay: TimeInterval, _ operation: @escaping @MainActor () -> Void)
    -> TerminalMetadataScheduledTask
  {
    let task = TerminalMetadataScheduledTask(operation)
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
      Task { @MainActor in
        task.runIfNeeded()
      }
    }
    return task
  }
}

@MainActor
final class TerminalMetadataCoordinator {
  private let workspaceTabStore: WorkspaceTabStore
  private let paneOwnerProvider: (PaneContentID) -> WorkspaceRuntimeOwner?
  private let selectedWorkspaceTabStoreProvider: () -> WorkspaceTabStore
  private let terminalRuntimeRegistry: TerminalRuntimeRegistry
  private let traceRecorder: TerminalRuntimeTraceRecorder?
  private let activityEventStore: (any ActivityEventSink)?
  private let policy: TerminalMetadataPolicy
  private let scheduler: TerminalMetadataScheduling
  private let onProjectionInvalidated: () -> Void
  private let onTerminalWorkingDirectoryReported: (PaneContentID, String, Bool) -> Void
  private let onSessionMetadataChanged: () -> Void
  private let syncVisiblePaneContent: ((WorkspaceTabID, PaneContentRecord) -> Void)?
  private var pendingTitles: [PaneContentID: PendingTitle] = [:]
  private var unreadNotificationCounts: [PaneContentID: Int] = [:]
  private var progressStates: [PaneContentID: TerminalMetadataProgressState] = [:]
  private var shellIntegrationUnavailableEventIsOpen: Set<PaneContentID> = []

  init(
    workspaceTabStore: WorkspaceTabStore,
    terminalRuntimeRegistry: TerminalRuntimeRegistry,
    traceRecorder: TerminalRuntimeTraceRecorder? = nil,
    activityEventStore: (any ActivityEventSink)? = nil,
    policy: TerminalMetadataPolicy = TerminalMetadataPolicy(),
    scheduler: TerminalMetadataScheduling = TerminalMetadataDispatchScheduler(),
    paneOwnerProvider: ((PaneContentID) -> WorkspaceRuntimeOwner?)? = nil,
    selectedWorkspaceTabStoreProvider: (() -> WorkspaceTabStore)? = nil,
    onSessionMetadataChanged: @escaping () -> Void = {},
    onProjectionInvalidated: @escaping () -> Void = {},
    onTerminalWorkingDirectoryReported: @escaping (PaneContentID, String, Bool) -> Void = { _, _, _ in },
    syncVisiblePaneContent: ((WorkspaceTabID, PaneContentRecord) -> Void)? = nil
  ) {
    self.workspaceTabStore = workspaceTabStore
    self.paneOwnerProvider =
      paneOwnerProvider
      ?? { paneContentID in
        workspaceTabStore.terminalPaneLocation(for: paneContentID).map { location in
          WorkspaceRuntimeOwner(
            workspaceID: WorkspaceStore.defaultWorkspaceID,
            workspaceTabID: location.workspaceTabID,
            paneContentID: paneContentID,
            tabStore: workspaceTabStore
          )
        }
      }
    self.selectedWorkspaceTabStoreProvider =
      selectedWorkspaceTabStoreProvider ?? { workspaceTabStore }
    self.terminalRuntimeRegistry = terminalRuntimeRegistry
    self.traceRecorder = traceRecorder
    self.activityEventStore = activityEventStore
    self.policy = policy
    self.scheduler = scheduler
    self.onSessionMetadataChanged = onSessionMetadataChanged
    self.onProjectionInvalidated = onProjectionInvalidated
    self.onTerminalWorkingDirectoryReported = onTerminalWorkingDirectoryReported
    self.syncVisiblePaneContent = syncVisiblePaneContent
  }

  func handle(_ signal: TerminalMetadataSignal, for paneContentID: PaneContentID) {
    switch signal {
    case .workingDirectory(let cwd):
      handleWorkingDirectory(cwd, for: paneContentID)
    case .title(let title):
      handleTitle(title, for: paneContentID)
    case .progress(let progress):
      handleProgress(progress, for: paneContentID)
    case .desktopNotification(let report):
      handleNotification(report, for: paneContentID)
    case .commandFinished(let report):
      handleCommandFinished(report, for: paneContentID)
    case .shellIntegrationStatus(let status):
      handleShellIntegrationStatus(status, for: paneContentID)
    }
  }

  func unreadNotificationCount(for paneContentID: PaneContentID) -> Int {
    unreadNotificationCounts[paneContentID, default: 0]
  }

  func handleTmuxEvent(
    _ event: TmuxPaneEvent,
    from tmuxPaneID: String,
    for paneID: PaneContentID,
    isActivePane: Bool
  ) {
    switch event {
    case .commandFinished(let exitCode, let durationNanos):
      handleCommandFinished(
        TerminalCommandFinishedReport(exitCode: exitCode, durationNanos: durationNanos),
        for: paneID, tmuxPaneID: tmuxPaneID)
    case .desktopNotification(let title, let body):
      handleNotification(
        TerminalDesktopNotificationReport(title: title, body: body),
        for: paneID, tmuxPaneID: tmuxPaneID, isActiveTmuxPane: isActivePane)
    }
  }

  private func handleWorkingDirectory(_ cwd: String, for paneContentID: PaneContentID) {
    guard !isSSHTerminalPane(paneContentID) else {
      recordTrace(
        "terminal.metadata.cwd_ignored",
        paneContentID: paneContentID,
        metadataAttributes: ["terminal_metadata_ignore_reason": "ssh_pane"]
      )
      return
    }
    switch policy.acceptWorkingDirectory(cwd) {
    case .accepted(let acceptedCWD):
      recordAcceptedWorkingDirectory(acceptedCWD, for: paneContentID)
    case .ignored(let reason):
      recordTrace(
        "terminal.metadata.cwd_ignored",
        paneContentID: paneContentID,
        metadataAttributes: ["terminal_metadata_ignore_reason": reason]
      )
    }
  }

  func recordAcceptedWorkingDirectory(_ cwd: String, for paneContentID: PaneContentID) {
    let didMutateStore = store(for: paneContentID).recordTerminalReportedCWD(cwd, for: paneContentID)
    terminalRuntimeRegistry.updateMetadataSnapshot(for: paneContentID) { snapshot in
      snapshot.reportedCWD = cwd
    }
    if didMutateStore {
      onSessionMetadataChanged()
    }
    onTerminalWorkingDirectoryReported(paneContentID, cwd, didMutateStore)
    recordTrace("terminal.metadata.cwd_changed", paneContentID: paneContentID)
  }

  private func handleTitle(_ title: String, for paneContentID: PaneContentID) {
    let ownerStore = store(for: paneContentID)
    let location = ownerStore.terminalPaneLocation(for: paneContentID)
    let context = TerminalTitlePolicyContext(
      requestedCWD: location?.requestedCWD,
      reportedCWD: location?.reportedCWD,
      currentProgramTitle: ownerStore.terminalMetadataSnapshot(for: paneContentID)?
        .titleMetadata.programTitle
    )

    switch policy.acceptTitle(title, context: context) {
    case .accepted(let acceptedTitle):
      pendingTitles[paneContentID]?.task.cancel()
      let task = scheduler.schedule(after: 0.03) { [weak self] in
        self?.flushTitle(for: paneContentID)
      }
      pendingTitles[paneContentID] = PendingTitle(title: acceptedTitle, task: task)
    case .ignored(let reason):
      recordTrace(
        "terminal.metadata.title_ignored",
        paneContentID: paneContentID,
        metadataAttributes: ["terminal_metadata_ignore_reason": reason]
      )
    }
  }

  private func flushTitle(for paneContentID: PaneContentID) {
    guard let pending = pendingTitles.removeValue(forKey: paneContentID) else {
      return
    }
    let ownerStore = store(for: paneContentID)
    guard terminalRuntimeRegistry.isLive(paneContentID) else {
      return
    }
    let location = ownerStore.terminalPaneLocation(for: paneContentID)
    let sshPane = sshPaneRecord(for: paneContentID, in: ownerStore)
    guard location != nil || sshPane != nil,
      terminalRuntimeRegistry.isLive(paneContentID)
    else {
      return
    }

    let acceptedAt = Date()
    let didMutateStore =
      sshPane != nil
      ? ownerStore.recordSSHTerminalProgramTitle(
        pending.title,
        for: paneContentID,
        acceptedAt: acceptedAt
      )
      : ownerStore.recordTerminalProgramTitle(
        pending.title,
        for: paneContentID,
        acceptedAt: acceptedAt
      )
    terminalRuntimeRegistry.updateMetadataSnapshot(for: paneContentID) { snapshot in
      snapshot.titleMetadata = TerminalTitleMetadata(
        programTitle: pending.title,
        lastReportedTitle: pending.title,
        lastAcceptedAt: acceptedAt
      )
      snapshot.titleSource = .program
    }
    let updatedLocation = ownerStore.terminalPaneLocation(for: paneContentID)
    let paneContent =
      terminalPaneRecord(for: paneContentID, in: ownerStore)
      ?? sshPaneRecord(for: paneContentID, in: ownerStore)
    terminalRuntimeRegistry.updatePanePresentation(
      for: paneContentID,
      titleSource: updatedLocation?.titleSource
        ?? (paneContent?.pane.titleOverride == nil ? .program : .userOverride),
      hasUserTitleOverride: paneContent?.pane.titleOverride != nil
    )
    if let paneContent, isSelected(ownerStore) {
      syncVisiblePaneContent?(paneContent.tab.id, paneContent.pane)
    }
    if didMutateStore {
      onSessionMetadataChanged()
    }
    if isSelected(ownerStore) {
      onProjectionInvalidated()
    }
    recordTrace("terminal.metadata.title_changed", paneContentID: paneContentID)
  }

  private func isSSHTerminalPane(_ paneContentID: PaneContentID) -> Bool {
    guard let pane = terminalPaneRecord(for: paneContentID, in: store(for: paneContentID)) else {
      return false
    }
    return pane.pane.kind == .sshTerminal
  }

  private func handleProgress(
    _ progress: TerminalProgressMetadata,
    for paneContentID: PaneContentID
  ) {
    let normalized = policy.normalizeProgress(
      state: progress.state,
      percent: progress.percent,
      updatedAt: progress.updatedAt ?? Date()
    )
    terminalRuntimeRegistry.updateRuntimeMetadataSnapshot(for: paneContentID) { snapshot in
      snapshot.progressMetadata = normalized
    }

    guard progressStates[paneContentID] != normalized.state else {
      return
    }

    progressStates[paneContentID] = normalized.state
    recordTrace(
      "terminal.metadata.progress",
      paneContentID: paneContentID,
      metadataAttributes: [
        "terminal_progress_state": normalized.state.rawValue,
        "terminal_progress_percent": normalized.percent.map(String.init) ?? "",
      ]
    )
  }

  private func handleNotification(
    _ report: TerminalDesktopNotificationReport,
    for paneContentID: PaneContentID,
    tmuxPaneID: String? = nil,
    isActiveTmuxPane: Bool = true
  ) {
    let title = policy.sanitizeNotificationText(report.title)
    let body = policy.sanitizeNotificationText(report.body)
    let deliveredAt = Date()
    var location = terminalPaneLocation(for: paneContentID)
    if !isActiveTmuxPane {
      location?.isSelected = false
    }
    var unreadCount =
      terminalRuntimeRegistry.debugSnapshot(for: paneContentID)?.notificationMetadata.unreadCount
      ?? unreadNotificationCounts[paneContentID, default: 0]
    if location?.isSelected != true {
      unreadCount += 1
    }
    unreadNotificationCounts[paneContentID] = unreadCount
    terminalRuntimeRegistry.updateRuntimeMetadataSnapshot(for: paneContentID) { snapshot in
      snapshot.notificationMetadata = TerminalNotificationMetadata(
        title: title,
        body: body,
        deliveredAt: deliveredAt,
        unreadCount: unreadCount
      )
    }
    var attributes = ["terminal_notification_unread_count": String(unreadCount)]
    attributes["tmux.pane.id"] = tmuxPaneID
    recordTrace(
      "terminal.metadata.notification",
      paneContentID: paneContentID,
      metadataAttributes: attributes
    )
    recordNotificationActivity(title: title, body: body, location: location, tmuxPaneID: tmuxPaneID)
  }

  private func handleCommandFinished(
    _ report: TerminalCommandFinishedReport,
    for paneContentID: PaneContentID,
    tmuxPaneID: String? = nil
  ) {
    var attributes = [
      "terminal_command_duration_ms": String(report.durationNanos / 1_000_000)
    ]
    attributes["tmux.pane.id"] = tmuxPaneID
    if let exitCode = report.exitCode {
      attributes["terminal_command_exit_code"] = String(exitCode)
    }
    attributes.merge(appKitFocusMetadata(prefix: "before")) { _, new in new }
    recordTrace(
      "terminal.metadata.command_finished",
      paneContentID: paneContentID,
      metadataAttributes: attributes
    )
    DispatchQueue.main.async { [weak self] in
      guard let self else {
        return
      }
      recordTrace(
        "terminal.metadata.command_finished.focus_after",
        paneContentID: paneContentID,
        metadataAttributes: appKitFocusMetadata(prefix: "after").merging(
          tmuxPaneID.map { ["tmux.pane.id": $0] } ?? [:]
        ) { _, new in new }
      )
    }
  }

  private func handleShellIntegrationStatus(
    _ status: TerminalShellIntegrationStatus,
    for paneContentID: PaneContentID
  ) {
    let ownerStore = store(for: paneContentID)
    let didMutateStore = ownerStore.recordTerminalShellIntegrationStatus(
      status,
      for: paneContentID
    )
    terminalRuntimeRegistry.updateMetadataSnapshot(for: paneContentID) { snapshot in
      snapshot.shellIntegrationStatus = status
    }
    if didMutateStore {
      onSessionMetadataChanged()
    }
    recordTrace(
      "terminal.metadata.shell_integration",
      paneContentID: paneContentID,
      metadataAttributes: ["terminal_shell_integration_status": status.rawValue]
    )

    if status == .unavailable {
      guard !shellIntegrationUnavailableEventIsOpen.contains(paneContentID) else {
        return
      }
      shellIntegrationUnavailableEventIsOpen.insert(paneContentID)
      recordShellIntegrationUnavailableActivity(
        location: ownerStore.terminalPaneLocation(for: paneContentID)
      )
    } else {
      shellIntegrationUnavailableEventIsOpen.remove(paneContentID)
    }
  }

  private func recordTrace(
    _ name: String,
    paneContentID: PaneContentID,
    metadataAttributes: [String: String] = [:]
  ) {
    let location = terminalPaneLocation(for: paneContentID)
    let debugSnapshot = terminalRuntimeRegistry.debugSnapshot(for: paneContentID)
    var attributes = metadataAttributes
    if let location {
      attributes["terminal_title_source"] = location.titleSource.rawValue
      attributes["terminal_has_user_title_override"] = String(location.hasUserTitleOverride)
      attributes["terminal_selected"] = String(location.isSelected)
    }
    traceRecorder?(
      TerminalRuntimeTraceEvent(
        name: name,
        workspaceTabID: location?.workspaceTabID,
        paneContentID: paneContentID,
        requestedCWD: location?.requestedCWD ?? debugSnapshot?.requestedCWD,
        reportedCWD: location?.reportedCWD ?? debugSnapshot?.reportedCWD,
        effectiveCWD: location?.effectiveCWD ?? debugSnapshot?.effectiveCWD,
        state: debugSnapshot?.state ?? .destroyed,
        failureCode: debugSnapshot?.failureCode,
        metadataAttributes: attributes
      )
    )
  }

  private func appKitFocusMetadata(prefix: String) -> [String: String] {
    let window = NSApp.keyWindow ?? NSApp.mainWindow
    let responder = window?.firstResponder
    let responderClass = responder.map { String(describing: type(of: $0)) }
    return [
      "\(prefix).window.id": window.map { String($0.windowNumber) } ?? "null",
      "\(prefix).appkit.first_responder.class": responderClass ?? "null",
      "\(prefix).appkit.first_responder.is_text_input": String(responder is NSTextInputClient),
      "\(prefix).appkit.first_responder.is_composer": String(
        responderClass == "ComposerDraftNSTextView"),
      "\(prefix).appkit.first_responder.is_terminal": String(
        responderClass == "IbudoGhosttyTerminalView"),
    ]
  }

  private func recordNotificationActivity(
    title: String,
    body: String,
    location: TerminalPaneLocation?,
    tmuxPaneID: String? = nil
  ) {
    guard let activityEventStore else {
      return
    }
    let summary = title.isEmpty ? "Terminal notification" : title
    var metadata: [String: ActivityMetadataValue] = [
      "terminal_notification_title": .string(title),
      "terminal_notification_body": .string(body),
    ]
    metadata["tmux.pane.id"] = tmuxPaneID.map { .string($0) }
    try? activityEventStore.submit(
      ActivityEventDraft(
        category: .terminal,
        eventType: "terminal.notification",
        severity: .info,
        status: .succeeded,
        summary: summary,
        message: body.isEmpty ? nil : body,
        attentionState: location?.isSelected == true ? .none : .unread,
        context: activityContext(from: location),
        metadata: metadata
      )
    )
  }

  private func recordShellIntegrationUnavailableActivity(location: TerminalPaneLocation?) {
    guard let activityEventStore else {
      return
    }
    try? activityEventStore.submit(
      ActivityEventDraft(
        category: .terminal,
        eventType: "terminal.shell_integration.unavailable",
        severity: .warning,
        status: .failed,
        summary: "Terminal shell integration unavailable",
        diagnosticCode: "terminal_shell_integration_unavailable",
        recovery: .needsUserAction,
        context: activityContext(from: location)
      )
    )
  }

  private func activityContext(from location: TerminalPaneLocation?) -> ActivityEventContext {
    ActivityEventContext(
      workspaceTabID: location?.workspaceTabID,
      paneID: location?.paneContentID,
      paneIndexAtCreation: location?.paneIndex,
      paneKind: .terminal,
      paneTitle: location?.paneTitle,
      cwd: location?.effectiveCWD,
      scopeType: .pane,
      scopeID: location?.paneContentID.rawValue
    )
  }

  private func store(for paneContentID: PaneContentID) -> WorkspaceTabStore {
    paneOwnerProvider(paneContentID)?.tabStore ?? workspaceTabStore
  }

  private func terminalPaneLocation(for paneContentID: PaneContentID) -> TerminalPaneLocation? {
    let ownerStore = store(for: paneContentID)
    guard var location = ownerStore.terminalPaneLocation(for: paneContentID) else {
      return nil
    }
    if !isSelected(ownerStore) {
      location.isSelected = false
    }
    return location
  }

  private func isSelected(_ store: WorkspaceTabStore) -> Bool {
    store === selectedWorkspaceTabStoreProvider()
  }

  private func terminalPaneRecord(
    for paneContentID: PaneContentID,
    in store: WorkspaceTabStore
  ) -> (tab: WorkspaceTabRecord, pane: PaneContentRecord)? {
    for tab in store.tabs {
      if let pane = tab.paneContents.first(where: { $0.id == paneContentID }) {
        return (tab, pane)
      }
    }
    return nil
  }

  private func sshPaneRecord(
    for paneContentID: PaneContentID,
    in store: WorkspaceTabStore
  ) -> (tab: WorkspaceTabRecord, pane: PaneContentRecord)? {
    guard let record = terminalPaneRecord(for: paneContentID, in: store),
      record.pane.kind == .sshTerminal
    else {
      return nil
    }
    return record
  }
}

private struct PendingTitle {
  var title: String
  var task: TerminalMetadataScheduledTask
}
