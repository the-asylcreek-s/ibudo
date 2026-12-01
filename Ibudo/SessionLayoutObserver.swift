import IbudoCore
import IbudoServices
import IbudoStorage

@MainActor
enum SessionLayoutObserver {
  static func accepts(
    _ read: ServerServiceResult<ServerSessionService.ReadResult>, after identity: ServerIdentity,
    lineage: ServerSessionService.Lineage, allowsEpochChange: Bool
  ) -> Bool {
    if read.cursor.identity == identity { return read.value.lineage == lineage }
    return allowsEpochChange && read.cursor.identity.serverID == identity.serverID
      && read.value.lineage?.databaseGeneration == lineage.databaseGeneration
      && read.value.lineage?.resetCounter == 0
  }

  static func start(
    service: ServerSessionService, cursor initialCursor: ServerChangeCursor,
    lineage: ServerSessionService.Lineage, coordinator: SessionPersistenceCoordinator,
    isCurrent: @escaping @MainActor () -> Bool,
    applyMetadata: @escaping @MainActor ([String: ServerSessionService.TerminalMetadata]) -> Void,
    install: @escaping @MainActor (SessionRowSnapshot) throws -> Void,
    reload: (@MainActor (Error) -> Void)?
  ) -> Task<Void, Never> {
    Task { [weak coordinator] in
      var cursor = initialCursor
      var currentLineage = lineage
      while !Task.isCancelled, isCurrent(), coordinator?.observedLayoutRevision != nil {
        do {
          do {
            let wake = try await service.client.waitForChanges(after: cursor, domains: [.session])
            if wake == cursor { continue }
          } catch ServerServiceError.staleIdentity where service.client.hasPinnedLocalOwner {
            // A revision cursor is local to its process. Read a new snapshot.
          }
          try Task.checkCancellation()
          guard isCurrent(), let previousRevision = coordinator?.observedLayoutRevision else { return }

          let read = try await service.read(
            afterExitActivity: coordinator?.serverSessionPersistence?.exitActivityCursor,
            exitActivityEpoch: cursor.identity.epoch)
          try Task.checkCancellation()
          guard isCurrent(), let coordinator else { return }
          guard let nextLineage = read.value.lineage,
            accepts(read, after: cursor.identity, lineage: currentLineage,
                    allowsEpochChange: service.client.hasPinnedLocalOwner)
          else { throw ServerServiceError.staleIdentity }
          if try await coordinator.reconcileObservedLayout(
            read.value, previousRevision: previousRevision, isCurrent: isCurrent, install: install
          ) {
            applyMetadata(read.value.terminalMetadata ?? [:])
            coordinator.serverSessionPersistence?.acceptExitActivity(read.value)
            cursor = read.cursor
            currentLineage = nextLineage
          }
        } catch {
          guard !Task.isCancelled, isCurrent() else { return }
          if let reload {
            reload(error)
            return
          }
          switch error {
          case ServerServiceError.disconnected, ServerServiceError.transport, ServerServiceError.timeout:
            // The local socket can be interrupted without changing the owner epoch.
            try? await Task.sleep(for: .seconds(1))
          default:
            coordinator?.failObservedLayout(error)
            return
          }
        }
      }
    }
  }
}

@MainActor
extension SessionPersistenceCoordinator {
  func observeLayout(
    loaded: ServerServiceResult<ServerSessionService.ReadResult>,
    isCurrent: @escaping @MainActor () -> Bool = { true },
    applyMetadata: @escaping @MainActor ([String: ServerSessionService.TerminalMetadata]) -> Void = { _ in },
    install: @escaping @MainActor (SessionRowSnapshot) throws -> Void,
    reload: (@MainActor (Error) -> Void)? = nil
  ) {
    serverSessionPersistence?.observeLayout(
      loaded: loaded, coordinator: self, isCurrent: isCurrent, applyMetadata: applyMetadata,
      install: install, reload: reload)
  }

  var usesServerTerminalMetadata: Bool { serverSessionPersistence?.usesServerTerminalMetadata == true }

  var observedLayoutRevision: String? {
    guard let writer = serverSessionPersistence, writer.canObserveLayout else { return nil }
    return writer.revision
  }

  func reconcileObservedLayout(
    _ read: ServerSessionService.ReadResult, previousRevision: String,
    isCurrent: () -> Bool, install: (SessionRowSnapshot) throws -> Void
  ) async throws -> Bool {
    guard let writer = serverSessionPersistence, writer.canObserveLayout else {
      throw CancellationError()
    }
    return try await writer.reconcileObservedLayout(
      read, previousRevision: previousRevision, isCurrent: isCurrent
    ) { rows in
      try installSessionLayout(rows, perform: install)
    }
  }

  func installSessionLayout(
    _ rows: SessionRowSnapshot, perform install: (SessionRowSnapshot) throws -> Void
  ) throws {
    try withApplyingRestore(when: true) {
      cancelPendingDebouncedWrite(supersededBy: "observed_layout")
      try install(rows)
    }
    if let snapshot = captureSnapshot(reason: "observed_layout"), let writer = serverSessionPersistence {
      writer.seedSharedBaseline(snapshot, layoutStateFrom: rows)
      writer.captureViewerState(snapshot)
    }
  }
}

@MainActor
extension IbudoRuntime {
  func observeLocalSessionLayout(
    _ loaded: ServerServiceResult<ServerSessionService.ReadResult>,
    projection: WorkspaceTabActionContextProjection, defaultTerminalCWD: String,
    isCurrent: @escaping @MainActor () -> Bool = { true }
  ) {
    sessionPersistenceCoordinator?.serverSessionPersistence?.recordCommittedExitActivity = { [weak self] draft in
      guard let self else { return }
      _ = ActivityLaunchRecorder.append(draft, store: activityEventStore, runtimeTraceRecorder: runtimeTraceRecorder)
    }
    sessionPersistenceCoordinator?.observeLayout(
      loaded: loaded, isCurrent: isCurrent,
      applyMetadata: { [weak self] in self?.terminalMetadataCoordinator.applyServerMetadata($0) },
      install: { [weak self, weak projection] rows in
        guard let self, let projection else { throw CancellationError() }
        let installed = try AppShellRestorer.installAuthoritativeLayout(
          rows, in: workspaceStore, projection: projection, terminalRegistry: terminalRuntimeRegistry,
          defaultTerminalCWD: defaultTerminalCWD, isGraphActive: remoteServers.activeGraph == nil,
          savedTerminalDirectories: sessionPersistenceCoordinator?.savedTerminalDirectories ?? [:],
          savedPaneTitles: sessionPersistenceCoordinator?.savedPaneTitles ?? [:],
          savedWorkspaceTabTitles: sessionPersistenceCoordinator?.savedWorkspaceTabTitles ?? [:])
        for pane in installed.removedPanes {
          removeTerminalContextProviders(for: pane.content.id)
          releaseBrowserRuntime(for: pane.content.id)
          releaseDiffRuntime(for: pane.content.id)
        }
        for pane in installed.insertedPanes {
          terminalRuntimeBootstrap.prepareSyncedPane(pane.content, in: pane.tabID)
        }
        observeOwnerComposerTabs()
        terminalMetadataCoordinator.retryPendingNotifications()
        refreshSSHProfilePaneProjection()
        reconcileBrowserRuntimes()
        scheduleDiffRuntimeReconcile()
        scheduleFileTreeRuntimeReconcile()
        // An installed directory can move the focused terminal to another repository.
        scheduleGitFocusedRepoRuntimeReconcile()
      })
  }
}
