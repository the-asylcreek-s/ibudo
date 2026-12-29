import AppKit
import IbudoAppShell
import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime

@MainActor
final class TerminalMetadataCoordinator {
  private let workspaceTabStore: WorkspaceTabStore
  private let paneOwnerProvider: (PaneContentID) -> WorkspaceRuntimeOwner?
  private let selectedWorkspaceTabStoreProvider: () -> WorkspaceTabStore
  private let terminalRuntimeRegistry: TerminalRuntimeRegistry
  private let traceRecorder: TerminalRuntimeTraceRecorder?
  private let activityEventStore: (any ActivityEventSink)?
  private let policy: TerminalMetadataPolicy
  private let onProjectionInvalidated: () -> Void
  private let onTerminalWorkingDirectoryReported: (PaneContentID, String) -> Void
  private let onCommandFinished: (PaneContentID) -> Void
  private let onSessionMetadataChanged: () -> Void
  private let syncVisiblePaneContent: ((WorkspaceTabID, PaneContentRecord) -> Void)?
  private var commandsFinished = CommandsFinishedTracker()
  private var notifications: [PaneContentID: TerminalNotificationMetadata] = [:]
  private var notificationRows: [ActivityEventDraft] = []
  private var unreadNotifications: [PaneContentID: ActivityEventDraft] = [:]
  private var acknowledgingNotifications: Set<String> = []
  private var failedNotificationAcknowledgements: Set<String> = []
  private var retryNotificationRows: (() -> Void)?
  /// Focused with the app in the background, so the user sees it once the app comes forward.
  private var paneFocusedInBackground: PaneContentID?
  private var notificationObservation: Task<Void, Never>?
  private var progressStates: [PaneContentID: TerminalMetadataProgressState] = [:]
  private let paneStatusStore: PaneStatusStore
  private let progressExpiry: Duration
  private var progressExpiryTasks: [PaneContentID: Task<Void, Never>] = [:]
  private var progressDeadlines: [PaneContentID: ContinuousClock.Instant] = [:]
  /// Panes this coordinator has published program status for, with the newest updatedAt seen.
  /// It decides which panes it may acknowledge and clear.
  private var programStatusPanes: [PaneContentID: Int64] = [:]
  /// What is already known about this owner, so only later changes raise a banner.
  private var alertDetector = PaneAlertDetector()
  /// The updatedAt already sent for acknowledgement, until the server's metadata drops the record.
  private var acknowledgedProgramStatus: [PaneContentID: Int64] = [:]
  private var statusAcknowledger: StatusAcknowledger?
  private var activationObservers: [NSObjectProtocol] = []
  /// Whether the user can be looking at Ibudo: it is in front, with its window open.
  /// Settable so runtime-composed tests can stand in for an active app.
  var isAppActive: @MainActor () -> Bool
  private let notificationCenter: NotificationCenter
  private var shellIntegrationUnavailableEventIsOpen: Set<PaneContentID> = []

  private struct StatusAcknowledger {
    let service: ServerActivityService
    let isDisplayed: @MainActor () -> Bool
  }

  init(
    workspaceTabStore: WorkspaceTabStore,
    terminalRuntimeRegistry: TerminalRuntimeRegistry,
    traceRecorder: TerminalRuntimeTraceRecorder? = nil,
    activityEventStore: (any ActivityEventSink)? = nil,
    policy: TerminalMetadataPolicy = TerminalMetadataPolicy(),
    paneStatusStore: PaneStatusStore = .shared,
    progressExpiry: Duration = .seconds(15),
    isAppActive: (@MainActor () -> Bool)? = nil,
    notificationCenter: NotificationCenter = .default,
    paneOwnerProvider: ((PaneContentID) -> WorkspaceRuntimeOwner?)? = nil,
    selectedWorkspaceTabStoreProvider: (() -> WorkspaceTabStore)? = nil,
    onSessionMetadataChanged: @escaping () -> Void = {},
    onProjectionInvalidated: @escaping () -> Void = {},
    onTerminalWorkingDirectoryReported: @escaping (PaneContentID, String) -> Void = { _, _ in },
    onCommandFinished: @escaping (PaneContentID) -> Void = { _ in },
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
    self.paneStatusStore = paneStatusStore
    self.progressExpiry = progressExpiry
    self.isAppActive =
      isAppActive
      ?? { [weak terminalRuntimeRegistry] in
        NSApp.isActive
          && terminalRuntimeRegistry?.mainWindow.map { $0.isVisible && !$0.isMiniaturized } ?? true
      }
    self.notificationCenter = notificationCenter
    self.onSessionMetadataChanged = onSessionMetadataChanged
    self.onProjectionInvalidated = onProjectionInvalidated
    self.onTerminalWorkingDirectoryReported = onTerminalWorkingDirectoryReported
    self.onCommandFinished = onCommandFinished
    self.syncVisiblePaneContent = syncVisiblePaneContent
    paneStatusStore.onAcknowledge(self) { [weak self] paneIDs in
      self?.acknowledgeProgramStatus(of: paneIDs)
    }
  }

  func handle(_ signal: TerminalMetadataSignal, for paneContentID: PaneContentID) {
    switch signal {
    case .workingDirectory:
      if isSSHTerminalPane(paneContentID) {
        recordTrace(
          "terminal.metadata.cwd_ignored",
          paneContentID: paneContentID,
          metadataAttributes: ["terminal_metadata_ignore_reason": "ssh_pane"]
        )
      }
    case .title:
      return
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

  func applyServerMetadata(_ metadata: ServerSessionMetadata) {
    applyTerminalMetadata(metadata.terminal)
    applyProgramStatus(metadata.programStatus)
  }

  private func applyTerminalMetadata(_ metadata: [String: ServerSessionService.TerminalMetadata]) {
    for (id, report) in metadata {
      let paneID = PaneContentID(id)
      let ownerStore = store(for: paneID)
      let location = ownerStore.terminalPaneLocation(for: paneID)
      let sshContext = sshPaneRecord(for: paneID, in: ownerStore)?.pane.sshTerminalContext
      guard location != nil || sshContext != nil else { continue }
      // Commands that finish inside tmux never reach this app's terminal signals.
      if commandsFinished.didFinishCommand(count: report.commandsFinished, in: paneID) {
        handleCommandFinished(
          TerminalCommandFinishedReport(exitCode: nil, durationNanos: 0), for: paneID)
      }
      if let location, let cwd = report.cwd, cwd != location.reportedCWD {
        recordAcceptedWorkingDirectory(cwd, for: paneID)
      }
      let previousTitle =
        sshContext?.titleMetadata.programTitle
        ?? ownerStore.terminalMetadataSnapshot(for: paneID)?.titleMetadata.programTitle
      if report.title != previousTitle {
        // The title is also this Mac's restore hint, so the change is reported for saving.
        applyTitle(report.title, for: paneID, in: ownerStore)
      }
    }
  }

  /// The server's records replace what this coordinator published before: panes that lost all of
  /// theirs are cleared, and records are never dropped locally.
  private func applyProgramStatus(_ statuses: [String: [ProgramStatusRecord]]) {
    // Judged on the raw snapshot, so a pane that is not located yet cannot look new later.
    let alerts = alertDetector.ingest(programStatus: statuses)
    var published: [PaneContentID: Int64] = [:]
    for (id, records) in statuses {
      let paneID = PaneContentID(id)
      let ownerStore = store(for: paneID)
      guard ownerStore.terminalPaneLocation(for: paneID) != nil
        || sshPaneRecord(for: paneID, in: ownerStore) != nil,
        let newest = records.map(\.updatedAt).max()
      else { continue }
      published[paneID] = newest
      paneStatusStore.setRecords(records, for: paneID, owner: self)
    }
    for paneID in programStatusPanes.keys where published[paneID] == nil {
      paneStatusStore.setRecords([], for: paneID, owner: self)
      acknowledgedProgramStatus[paneID] = nil
    }
    programStatusPanes = published
    acknowledgeSeenProgramStatus(of: published.keys)
    alerts.forEach(paneStatusStore.raise)
  }

  /// Done and error records on a pane the user is looking at are acknowledged without a click.
  private func acknowledgeSeenProgramStatus(
    of paneIDs: some Sequence<PaneContentID>, requiringVisibleFocus: Bool = true
  ) {
    guard let statusAcknowledger else { return }
    let appIsSeen = statusAcknowledger.isDisplayed() && isAppActive()
    acknowledgeProgramStatus(
      of: paneIDs.filter {
        // The popup and the floating pane are used with the app in the background.
        terminalRuntimeRegistry.ownWindowHasKeyboard($0)
          || appIsSeen && (!requiringVisibleFocus || isFocusedAndVisible($0))
      })
  }

  /// Acknowledges the finished records of the panes this coordinator owns. It clears nothing: the
  /// server's next metadata removes them, so a failed acknowledgement leaves the row.
  private func acknowledgeProgramStatus(of paneIDs: [PaneContentID]) {
    guard let service = statusAcknowledger?.service else { return }
    var panes: [(paneID: PaneContentID, throughUpdatedAt: Int64)] = []
    for paneID in paneIDs {
      guard let through = programStatusPanes[paneID],
        paneStatusStore.records(for: paneID).contains(where: \.isFinished),
        through > (acknowledgedProgramStatus[paneID] ?? .min)
      else { continue }
      acknowledgedProgramStatus[paneID] = through
      panes.append((paneID, through))
    }
    guard !panes.isEmpty else { return }
    Task { [weak self] in
      do {
        try await service.acknowledgeProgramStatus(panes)
      } catch {
        guard let self else { return }
        for (paneID, through) in panes where acknowledgedProgramStatus[paneID] == through {
          acknowledgedProgramStatus[paneID] = nil
        }
      }
    }
  }

  private func isFocusedAndVisible(_ paneID: PaneContentID) -> Bool {
    let ownerStore = store(for: paneID)
    guard terminalRuntimeRegistry.focusedPaneID == paneID, isSelected(ownerStore),
      let record = terminalPaneRecord(for: paneID, in: ownerStore)
    else { return false }
    return ownerStore.selectedTabID == record.tab.id
  }

  func unreadNotificationCount(for paneContentID: PaneContentID) -> Int {
    notifications[paneContentID]?.unreadCount ?? 0
  }

  private func recordAcceptedWorkingDirectory(
    _ cwd: String, for paneContentID: PaneContentID
  ) {
    let ownerStore = store(for: paneContentID)
    let previousTitle = ownerStore.terminalPaneLocation(for: paneContentID)?.paneTitle
    _ = ownerStore.recordTerminalReportedCWD(cwd, for: paneContentID)
    terminalRuntimeRegistry.updateMetadataSnapshot(for: paneContentID) { snapshot in
      snapshot.reportedCWD = cwd
    }
    // A terminal without a title is named after its folder.
    if isSelected(ownerStore),
      let record = terminalPaneRecord(for: paneContentID, in: ownerStore),
      record.pane.effectiveTitle != previousTitle
    {
      syncVisiblePaneContent?(record.tab.id, record.pane)
      onProjectionInvalidated()
    }
    onTerminalWorkingDirectoryReported(paneContentID, cwd)
    recordTrace("terminal.metadata.cwd_changed", paneContentID: paneContentID)
  }

  /// Without a title, the program that set the last one quit, and the pane has its default name.
  private func applyTitle(
    _ title: String?, for paneContentID: PaneContentID, in ownerStore: WorkspaceTabStore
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
      snapshot.titleSource = title == nil ? .fallback : .program
    }
    let paneContent =
      terminalPaneRecord(for: paneContentID, in: ownerStore)
      ?? sshPaneRecord(for: paneContentID, in: ownerStore)
    terminalRuntimeRegistry.updatePanePresentation(
      for: paneContentID,
      titleSource: paneContent?.pane.terminalTitleSource ?? .fallback,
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
    publishStatus(PaneStatus(progress: normalized), for: paneContentID)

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

  /// A program that stops reporting without sending state 0 would leave the status up forever,
  /// so every report pushes a deadline back. One sleeping task per pane serves the whole stream:
  /// progress arrives many times a second, and a task per report would churn.
  private func publishStatus(_ status: PaneStatus, for paneContentID: PaneContentID) {
    paneStatusStore.setProgress(status, for: paneContentID, owner: self)
    guard status != .none else {
      progressDeadlines[paneContentID] = nil
      progressExpiryTasks.removeValue(forKey: paneContentID)?.cancel()
      return
    }
    progressDeadlines[paneContentID] = .now + progressExpiry
    guard progressExpiryTasks[paneContentID] == nil else { return }
    progressExpiryTasks[paneContentID] = Task { [weak self] in
      while let deadline = self?.progressDeadlines[paneContentID] {
        try? await Task.sleep(until: deadline, clock: .continuous)
        guard !Task.isCancelled, let self else { return }
        // A report during the sleep moved the deadline; sleep out the rest.
        if let current = progressDeadlines[paneContentID], current > .now { continue }
        progressDeadlines[paneContentID] = nil
        progressExpiryTasks[paneContentID] = nil
        paneStatusStore.setProgress(.none, for: paneContentID, owner: self)
        return
      }
    }
  }

  deinit {
    notificationObservation?.cancel()
    progressExpiryTasks.values.forEach { $0.cancel() }
  }

  func stopObservingNotifications() {
    notificationObservation?.cancel()
    notificationObservation = nil
    retryNotificationRows = nil
    statusAcknowledger = nil
    activationObservers.forEach(notificationCenter.removeObserver)
    activationObservers = []
    terminalRuntimeRegistry.bindPaneFocusedHandler(nil)
  }

  func retryPendingNotifications() {
    retryNotificationRows?()
  }

  /// Drops what this coordinator published once it can no longer keep it current. A replacement
  /// that wrote the same pane keeps its entry.
  func releasePaneStatus() {
    for task in progressExpiryTasks.values { task.cancel() }
    progressExpiryTasks.removeAll()
    progressDeadlines.removeAll()
    // A graph that resumes publishes the same notifications again.
    notifications.removeAll()
    paneStatusStore.release(owner: self)
  }

  func observeNotifications(
    service: ServerActivityService, ownerID: String, workspaceStore: WorkspaceStore,
    isDisplayed: @escaping @MainActor () -> Bool,
    replacing previous: TerminalMetadataCoordinator? = nil
  ) {
    stopObservingNotifications()
    if let previous {
      previous.stopObservingNotifications()
      notificationRows = previous.notificationRows
      programStatusPanes = previous.programStatusPanes
      alertDetector = previous.alertDetector
    }
    statusAcknowledger = StatusAcknowledger(service: service, isDisplayed: isDisplayed)
    terminalRuntimeRegistry.bindPaneFocusedHandler { [weak self] paneID in
      guard isDisplayed(), let self else { return }
      paneFocusedInBackground = isAppActive() ? nil : paneID
      if isAppActive(), let notification = unreadNotifications[paneID] {
        acknowledge(notification, using: service)
      }
      acknowledgeSeenProgramStatus(of: [paneID], requiringVisibleFocus: false)
    }
    activationObservers = [
      NSApplication.didBecomeActiveNotification, NSWindow.didDeminiaturizeNotification,
      // The close button only hides the window, and showing it again makes it key.
      NSWindow.didBecomeKeyNotification,
    ].map { name in
      notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
        MainActor.assumeIsolated {
          guard let self else { return }
          if isDisplayed(), self.isAppActive(), let paneID = self.paneFocusedInBackground {
            self.paneFocusedInBackground = nil
            if self.isFocusedAndVisible(paneID), let notification = self.unreadNotifications[paneID] {
              self.acknowledge(notification, using: service)
            }
          }
          self.acknowledgeSeenProgramStatus(of: self.programStatusPanes.keys)
          self.retryPendingNotifications()
        }
      }
    }
    retryNotificationRows = { [weak self, weak workspaceStore] in
      guard let self, let workspaceStore else { return }
      projectNotifications(
        ownerID: ownerID, workspaceStore: workspaceStore, service: service,
        isDisplayed: isDisplayed())
    }
    retryPendingNotifications()
    notificationObservation = Task { [weak self, weak workspaceStore] in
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
              if let workspaceStore { raiseNotificationAlerts(ownerID: ownerID, workspaceStore: workspaceStore) }
              retryPendingNotifications()
            }
          }
        } catch {
          do { try await Task.sleep(for: .seconds(1)) } catch { return }
        }
      }
    }
  }

  /// The first history is the baseline. After it, each unread row not seen before raises an alert
  /// for the pane it belongs to; a row whose pane is not in the workspace is skipped.
  private func raiseNotificationAlerts(ownerID: String, workspaceStore: WorkspaceStore) {
    let unread = notificationRows.compactMap { row -> PaneAlertDetector.NotificationRow? in
      guard row.attentionState == .unread, let terminalID = row.context.paneID else { return nil }
      return .init(
        id: row.id, paneID: terminalID, title: row.summary, body: row.message ?? "",
        deliveredAt: row.occurredAt)
    }
    for var alert in alertDetector.ingest(unreadNotifications: unread) {
      guard let pane = notificationPane(alert.paneID, ownerID: ownerID, workspaceStore: workspaceStore)
      else { continue }
      alert.paneID = pane.id
      paneStatusStore.raise(alert)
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
    ownerID: String, workspaceStore: WorkspaceStore, service: ServerActivityService,
    isDisplayed: Bool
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
      // Only a user looking at the pane has seen it; in the background it waits for activation.
      let isSeen =
        terminalRuntimeRegistry.ownWindowHasKeyboard(pane.id)
        || isDisplayed && isAppActive() && terminalRuntimeRegistry.focusedPaneID == pane.id
          && isSelected(pane.store) && pane.store.selectedTabID == pane.tab.id
      if isSeen,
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
        updateNotificationMetadata(
          metadata,
          attention: unreadCount > 0
            ? PaneNotificationAttention(
              id: latest.id, title: metadata.title ?? "", body: metadata.body ?? "",
              deliveredAt: latest.occurredAt)
            : nil,
          for: pane.id)
        var attributes = ["terminal_notification_unread_count": String(unreadCount)]
        if case .string(let tmuxPaneID) = latest.metadata["tmux_pane_id"] {
          attributes["tmux.pane.id"] = tmuxPaneID
        }
        recordTrace("terminal.metadata.notification", paneContentID: pane.id, metadataAttributes: attributes)
      }
    }
    for paneID in Set(notifications.keys).subtracting(projectedPanes) {
      if paneOwnerProvider(paneID) != nil {
        updateNotificationMetadata(.init(), attention: nil, for: paneID)
      } else {
        // A closed pane must not keep counting in the bell.
        paneStatusStore.setNotification(nil, for: paneID, owner: self)
      }
      notifications[paneID] = nil
    }
  }

  private func updateNotificationMetadata(
    _ metadata: TerminalNotificationMetadata, attention: PaneNotificationAttention?,
    for paneID: PaneContentID
  ) {
    notifications[paneID] = metadata
    terminalRuntimeRegistry.updateRuntimeMetadataSnapshot(for: paneID) {
      $0.notificationMetadata = metadata
    }
    paneStatusStore.setNotification(attention, for: paneID, owner: self)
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
    for paneContentID: PaneContentID
  ) {
    onCommandFinished(paneContentID)
    // Only traces come out of this; skip gathering AppKit focus state when none are recorded.
    guard traceRecorder != nil else { return }
    var attributes = [
      "terminal_command_duration_ms": String(report.durationNanos / 1_000_000)
    ]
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
        metadataAttributes: appKitFocusMetadata(prefix: "after")
      )
    }
  }

  private func handleShellIntegrationStatus(
    _ status: TerminalShellIntegrationStatus,
    for paneContentID: PaneContentID
  ) {
    let ownerStore = store(for: paneContentID)
    _ = ownerStore.recordTerminalShellIntegrationStatus(
      status,
      for: paneContentID
    )
    terminalRuntimeRegistry.updateMetadataSnapshot(for: paneContentID) { snapshot in
      snapshot.shellIntegrationStatus = status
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
    metadataAttributes: @autoclosure () -> [String: String] = [:]
  ) {
    // Metadata arrives at frame rate; without a recorder nothing below is worth building.
    guard let traceRecorder else { return }
    let location = terminalPaneLocation(for: paneContentID)
    let debugSnapshot = terminalRuntimeRegistry.debugSnapshot(for: paneContentID)
    var attributes = metadataAttributes()
    if let location {
      attributes["terminal_title_source"] = location.titleSource.rawValue
      attributes["terminal_has_user_title_override"] = String(location.hasUserTitleOverride)
      attributes["terminal_selected"] = String(location.isSelected)
    }
    traceRecorder(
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
