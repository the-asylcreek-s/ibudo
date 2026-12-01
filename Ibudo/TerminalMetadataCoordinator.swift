import AppKit
import IbudoAppShell
import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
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
  private var notifications: [PaneContentID: TerminalNotificationMetadata] = [:]
  private var notificationRows: [ActivityEventDraft] = []
  private var unreadNotifications: [PaneContentID: ActivityEventDraft] = [:]
  private var acknowledgingNotifications: Set<String> = []
  private var failedNotificationAcknowledgements: Set<String> = []
  private var retryNotificationRows: (() -> Void)?
  private var notificationObservation: Task<Void, Never>?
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

  var serverOwnsOrdinaryMetadata = false

  func handle(_ signal: TerminalMetadataSignal, for paneContentID: PaneContentID) {
    switch signal {
    case .workingDirectory where receivesServerMetadata(for: paneContentID),
      .title where receivesServerMetadata(for: paneContentID, includesSSH: true):
      return
    case .workingDirectory(let cwd):
      handleWorkingDirectory(cwd, for: paneContentID)
    case .title(let title):
      handleTitle(title, for: paneContentID)
    case .progress(let progress):
      handleProgress(progress, for: paneContentID)
    case .desktopNotification:
      recordTrace("terminal.metadata.notification_signal", paneContentID: paneContentID)
    case .commandFinished(let report):
      handleCommandFinished(report, for: paneContentID)
    case .shellIntegrationStatus(let status):
      handleShellIntegrationStatus(status, for: paneContentID)
    }
  }

  private func receivesServerMetadata(
    for paneID: PaneContentID, includesSSH: Bool = false
  ) -> Bool {
    guard serverOwnsOrdinaryMetadata else { return false }
    let ownerStore = store(for: paneID)
    return ownerStore.terminalPaneLocation(for: paneID) != nil
      || (includesSSH && sshPaneRecord(for: paneID, in: ownerStore) != nil)
  }

  func applyServerMetadata(_ metadata: [String: ServerSessionService.TerminalMetadata]) {
    for (id, report) in metadata {
      let paneID = PaneContentID(id)
      let ownerStore = store(for: paneID)
      let location = ownerStore.terminalPaneLocation(for: paneID)
      let sshContext = sshPaneRecord(for: paneID, in: ownerStore)?.pane.sshTerminalContext
      guard location != nil || sshContext != nil else { continue }
      if let location, let cwd = report.cwd, cwd != location.reportedCWD {
        recordAcceptedWorkingDirectory(cwd, for: paneID, persist: false)
      }
      let previousTitle =
        sshContext?.titleMetadata.programTitle
        ?? ownerStore.terminalMetadataSnapshot(for: paneID)?.titleMetadata.programTitle
      if let title = report.title, title != previousTitle {
        applyTitle(title, for: paneID, in: ownerStore, persist: false)
      }
    }
  }

  func unreadNotificationCount(for paneContentID: PaneContentID) -> Int {
    notifications[paneContentID]?.unreadCount ?? 0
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
    case .desktopNotification:
      recordTrace(
        "terminal.metadata.notification_signal", paneContentID: paneID,
        metadataAttributes: ["tmux.pane.id": tmuxPaneID, "tmux.pane.active": String(isActivePane)])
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

  func recordAcceptedWorkingDirectory(
    _ cwd: String, for paneContentID: PaneContentID, persist: Bool = true
  ) {
    let didMutateStore = store(for: paneContentID).recordTerminalReportedCWD(cwd, for: paneContentID)
    terminalRuntimeRegistry.updateMetadataSnapshot(for: paneContentID) { snapshot in
      snapshot.reportedCWD = cwd
    }
    if didMutateStore && persist {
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

    applyTitle(pending.title, for: paneContentID, in: ownerStore)
  }

  private func applyTitle(
    _ title: String, for paneContentID: PaneContentID, in ownerStore: WorkspaceTabStore,
    persist: Bool = true
  ) {
    let sshPane = sshPaneRecord(for: paneContentID, in: ownerStore)
    let acceptedAt = Date()
    let didMutateStore =
      sshPane != nil
      ? ownerStore.recordSSHTerminalProgramTitle(
        title,
        for: paneContentID,
        acceptedAt: acceptedAt
      )
      : ownerStore.recordTerminalProgramTitle(
        title,
        for: paneContentID,
        acceptedAt: acceptedAt
      )
    terminalRuntimeRegistry.updateMetadataSnapshot(for: paneContentID) { snapshot in
      snapshot.titleMetadata = TerminalTitleMetadata(
        programTitle: title,
        lastReportedTitle: title,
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
    if didMutateStore && persist {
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

  deinit { notificationObservation?.cancel() }

  func stopObservingNotifications() {
    notificationObservation?.cancel()
    notificationObservation = nil
    retryNotificationRows = nil
    terminalRuntimeRegistry.bindPaneFocusedHandler(nil)
  }

  func retryPendingNotifications() {
    retryNotificationRows?()
  }

  func observeNotifications(
    service: ServerActivityService, ownerID: String, workspaceStore: WorkspaceStore,
    surfaces: BonsplitWorkspaceTabSurfaceRegistry, isDisplayed: @escaping @MainActor () -> Bool,
    replacing previous: TerminalMetadataCoordinator? = nil
  ) {
    stopObservingNotifications()
    if let previous {
      previous.stopObservingNotifications()
      notificationRows = previous.notificationRows
    }
    terminalRuntimeRegistry.bindPaneFocusedHandler { [weak self] paneID in
      guard isDisplayed(), let self, let notification = unreadNotifications[paneID] else { return }
      acknowledge(notification, using: service)
    }
    surfaces.bindNotificationBadges { [weak self] in self?.unreadNotificationCount(for: $0) ?? 0 }
    retryNotificationRows = { [weak self, weak workspaceStore, weak surfaces] in
      guard let self, let workspaceStore, let surfaces else { return }
      projectNotifications(
        ownerID: ownerID, workspaceStore: workspaceStore, surfaces: surfaces,
        service: service, isDisplayed: isDisplayed())
    }
    retryPendingNotifications()
    notificationObservation = Task { [weak self] in
      while !Task.isCancelled {
        do {
          try await service.observeHistory(
            limit: ActivityRetentionPolicy.default.maxEvents, eventType: "terminal.notification",
            includeUnchanged: true
          ) { @MainActor [weak self] records in
            guard !Task.isCancelled else { return }
            self?.notificationRows = records.map(\.draft).filter {
              $0.eventType == "terminal.notification" && $0.metadata["producer_kind"] == .string("server")
            }
            if let self {
              failedNotificationAcknowledgements.formIntersection(
                notificationRows.lazy.filter { $0.attentionState == .unread }.map(\.id))
              retryPendingNotifications()
            }
          }
        } catch {
          do { try await Task.sleep(for: .seconds(1)) } catch { return }
        }
      }
    }
  }

  private func acknowledge(_ notification: ActivityEventDraft, using service: ServerActivityService) {
    guard let paneID = notification.context.paneID,
      acknowledgingNotifications.insert(notification.id).inserted else { return }
    Task { [weak self] in
      do {
        try await service.acknowledgeTerminalNotifications(paneID: paneID, throughID: notification.id)
        self?.acknowledgingNotifications.remove(notification.id)
      } catch {
        guard let self else { return }
        acknowledgingNotifications.remove(notification.id)
        failedNotificationAcknowledgements.insert(notification.id)
        retryPendingNotifications()
      }
    }
  }

  private func projectNotifications(
    ownerID: String, workspaceStore: WorkspaceStore, surfaces: BonsplitWorkspaceTabSurfaceRegistry,
    service: ServerActivityService, isDisplayed: Bool
  ) {
    unreadNotifications.removeAll(keepingCapacity: true)
    let rowsByTerminal = Dictionary(grouping: notificationRows) { $0.context.paneID }
    var projectedPanes: Set<PaneContentID> = []
    for (terminalID, rows) in rowsByTerminal {
      guard let terminalID, let latest = rows.first,
        let pane = notificationPane(terminalID, ownerID: ownerID, workspaceStore: workspaceStore)
      else { continue }
      projectedPanes.insert(pane.id)
      let unread = rows.filter { $0.attentionState == .unread }
      unreadNotifications[pane.id] = unread.first
      let unreadCount: Int
      if isDisplayed, terminalRuntimeRegistry.focusedPaneID == pane.id, isSelected(pane.store),
        pane.store.selectedTabID == pane.tab.id,
        let through = unread.firstIndex(where: { $0.metadata["active"] != .bool(false) }),
        !failedNotificationAcknowledgements.contains(unread[through].id)
      {
        acknowledge(unread[through], using: service)
        unreadCount = through
      } else {
        unreadCount = unread.count
      }
      let metadata = TerminalNotificationMetadata(
        title: policy.sanitizeNotificationText(latest.summary),
        body: policy.sanitizeNotificationText(latest.message ?? ""),
        deliveredAt: latest.occurredAt, unreadCount: unreadCount)
      if notifications[pane.id] != metadata {
        updateNotificationMetadata(metadata, for: pane.id, in: pane.tab.id, surfaces: surfaces)
        var attributes = ["terminal_notification_unread_count": String(unreadCount)]
        if case .string(let tmuxPaneID) = latest.metadata["tmux_pane_id"] {
          attributes["tmux.pane.id"] = tmuxPaneID
        }
        recordTrace("terminal.metadata.notification", paneContentID: pane.id, metadataAttributes: attributes)
      }
    }
    for paneID in Set(notifications.keys).subtracting(projectedPanes) {
      if let tabID = paneOwnerProvider(paneID)?.workspaceTabID {
        updateNotificationMetadata(.init(), for: paneID, in: tabID, surfaces: surfaces)
      }
      notifications[paneID] = nil
    }
  }

  private func updateNotificationMetadata(
    _ metadata: TerminalNotificationMetadata, for paneID: PaneContentID, in tabID: WorkspaceTabID,
    surfaces: BonsplitWorkspaceTabSurfaceRegistry
  ) {
    notifications[paneID] = metadata
    terminalRuntimeRegistry.updateRuntimeMetadataSnapshot(for: paneID) {
      $0.notificationMetadata = metadata
    }
    surfaces.surface(for: tabID)?.setNotificationBadge(metadata.unreadCount > 0, for: paneID)
  }

  private func notificationPane(
    _ terminalID: PaneContentID, ownerID: String, workspaceStore: WorkspaceStore
  ) -> (store: WorkspaceTabStore, tab: WorkspaceTabRecord, id: PaneContentID)? {
    for workspace in workspaceStore.workspaces {
      for tab in workspace.tabStore.tabs {
        if let pane = tab.paneContents.first(where: { pane in
          if pane.kind == .terminal { return pane.id == terminalID }
          guard let resource = pane.sshTerminalContext?.serverResource else { return false }
          return resource.owner.serverID == ownerID && resource.terminalID == terminalID.rawValue
        }) {
          return (workspace.tabStore, tab, pane.id)
        }
      }
    }
    return nil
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
