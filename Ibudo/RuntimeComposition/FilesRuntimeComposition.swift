import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
@_spi(WorkspaceLifecycle) import IbudoPaneRuntime
import IbudoServices
import IbudoStorage

@MainActor
struct FilesPreviewTreeAssembly {
  let previewStore: FilePreviewRuntimeStore
  let treeStore: FileTreeRuntimeStore
}

@MainActor
struct FilesRuntimeAssembly {
  let previewTree: FilesPreviewTreeAssembly
  let searchStore: FileSearchRuntimeStore
  let watchCoordinator: FileWatchRefreshCoordinator
}

@MainActor
enum FilesRuntimeComposition {
  private struct PreviewTreeInputs {
    let services: FilesRuntimeServices
    let previewLoader: LocalFilePreviewRuntimeLoader?
    let treeLoader: LocalFileTreeRuntimeLoader?
    let runtimeTraceRecorder: RuntimeTraceRecorder
    let activityEventStore: ActivityEventStore
    let workspaceStore: () -> WorkspaceStore
    let schedulePersistence: (String) -> Void
    let schedulePreviewReconcile: () -> Void
    let updatePanePresentation: (WorkspaceTabID, PaneContentRecord) -> Void
  }

  struct SearchWatchInputs {
    let services: FilesRuntimeServices
    let database: AppDatabase
    let runtimeSearcher: FileSearchRuntimeCachedSearcher?
    let localWatchStarter: LocalFileWatchStarter?
    let previewTree: FilesPreviewTreeAssembly
    let runtimeTraceRecorder: RuntimeTraceRecorder
    let activityEventStore: ActivityEventStore
  }

  static func makePreviewTreeAssembly(
    inputs: RuntimeLaunchInputs.Files,
    foundation: RuntimeLaunchFoundationAssembly
  ) -> FilesPreviewTreeAssembly {
    let workspaceStoreReference = foundation.workspaceStoreReference
    let persistenceSchedulingReference = foundation.persistenceSchedulingReference
    let runtimeReference = foundation.runtimeReference
    return makePreviewTreeAssembly(
      inputs: PreviewTreeInputs(
        services: inputs.services,
        previewLoader: inputs.localPreviewLoader,
        treeLoader: inputs.localTreeLoader,
        runtimeTraceRecorder: foundation.traceRecorder,
        activityEventStore: foundation.activityEventStore,
        workspaceStore: { [workspaceStoreReference] in
          workspaceStoreReference.resolved()
        },
        schedulePersistence: { [persistenceSchedulingReference] reason in
          persistenceSchedulingReference.coordinator?.scheduleDebouncedWrite(
            reason: reason
          )
        },
        schedulePreviewReconcile: { [runtimeReference] in
          runtimeReference.runtime?.scheduleFilePreviewRuntimeReconcile()
        },
        updatePanePresentation: { [surfaceRegistry = foundation.surfaceRegistry] tabID, pane in
          surfaceRegistry.surface(for: tabID)?.updatePaneContent(pane)
        }
      )
    )
  }

  private static func makePreviewTreeAssembly(
    inputs: PreviewTreeInputs
  ) -> FilesPreviewTreeAssembly {
    let previewLoader = inputs.previewLoader
    let treeLoader = inputs.treeLoader
    let runtimeTraceRecorder = inputs.runtimeTraceRecorder
    let activityEventStore = inputs.activityEventStore
    let workspaceStore = inputs.workspaceStore
    let replaceContext = makePreviewContextReplacementHandler(inputs: inputs)
    let contextUpdateHandler: @MainActor (FilePreviewRuntimeContextUpdate) -> Void = { update in
      _ = replaceContext(update, update.context.location)
    }
    let previewStore =
      previewLoader.map {
        FilePreviewRuntimeStore(
          loader: $0,
          traceRecorder: runtimeTraceRecorder,
          contextUpdateHandler: contextUpdateHandler
        )
      }
      ?? FilePreviewRuntimeStore(
        loader: inputs.services.preview,
        traceRecorder: runtimeTraceRecorder,
        contextUpdateHandler: contextUpdateHandler
      )
    previewStore.recoveryContextUpdateHandler = { update, expected in
      guard let original = expected.remote, let recovered = update.context.location.remote,
        original.reconnecting(
          sourcePaneContentID: recovered.sourcePaneContentID,
          launchIdentity: recovered.launchIdentity, rootPath: recovered.rootPath) == recovered
      else { return false }
      return replaceContext(update, expected)
    }
    let listingFailureObserver: FileTreeRuntimeListingFailureObserver
    listingFailureObserver = { [activityEventStore, workspaceStore] result in
      recordListingFailure(
        result,
        workspaceStore: workspaceStore,
        activityEventStore: activityEventStore
      )
    }
    let treeStore =
      treeLoader.map {
        FileTreeRuntimeStore(
          loader: $0,
          traceRecorder: runtimeTraceRecorder,
          listingFailureObserver: listingFailureObserver
        )
      }
      ?? FileTreeRuntimeStore(
        loader: inputs.services.tree,
        traceRecorder: runtimeTraceRecorder,
        listingFailureObserver: listingFailureObserver
      )
    if treeLoader == nil { treeStore.serverFiles = inputs.services.server }
    return FilesPreviewTreeAssembly(previewStore: previewStore, treeStore: treeStore)
  }

  static func makeSearchWatchAssembly(
    inputs: SearchWatchInputs
  ) -> FilesRuntimeAssembly {
    let runtimeTraceRecorder = inputs.runtimeTraceRecorder
    let activityEventStore = inputs.activityEventStore
    let previewTree = inputs.previewTree
    let indexStore = FileSearchIndexStore(
      database: inputs.database,
      recordReadMeasurement: { [runtimeTraceRecorder] measurement in
        recordReadMeasurement(measurement, traceRecorder: runtimeTraceRecorder)
      }
    )
    let fileSearchRuntimeStore = FileSearchRuntimeStore(
      indexStore: indexStore,
      rebuildIndex: inputs.services.index,
      searchRecords: inputs.runtimeSearcher,
      recordActivity: { [activityEventStore] draft in
        _ = try? activityEventStore.append(draft)
      },
      traceRecorder: runtimeTraceRecorder
    )
    let localFileWatchStarter =
      inputs.localWatchStarter ?? inputs.services.watch
    let fileTreeRuntimeStore = previewTree.treeStore
    let filePreviewRuntimeStore = previewTree.previewStore
    let fileWatchRefreshCoordinator = FileWatchRefreshCoordinator(
      startWatching: localFileWatchStarter,
      treeRefresh: { [fileTreeRuntimeStore] tabID, path in
        guard let model = fileTreeRuntimeStore.model(for: tabID) else {
          return false
        }
        return await model.refreshForFileWatch(path: path)
      },
      previewRefresh: { [filePreviewRuntimeStore] paneID in
        await filePreviewRuntimeStore.refresh(paneID: paneID)
      },
      invalidateTreeListings: { [fileTreeRuntimeStore] scope, event in
        guard case .treeRoot(let tree) = scope else { return }
        fileTreeRuntimeStore.model(for: tree.workspaceTabID)?.invalidateDirectoryListings(for: event)
      },
      treeEventConsumed: { [fileSearchRuntimeStore] scope, event in
        fileSearchRuntimeStore.markActiveRootStaleAndRebuild(
          scope: scope,
          reason: event.kind.rawValue
        )
      },
      trace: { [runtimeTraceRecorder] name, attributes, status in
        let span = runtimeTraceRecorder.startSpan(
          name: name,
          category: .asyncService,
          attributes: attributes
        )
        span.finish(status: status)
      },
      recordActivity: { [activityEventStore] draft in
        _ = try? activityEventStore.append(draft)
      }
    )
    return FilesRuntimeAssembly(
      previewTree: previewTree,
      searchStore: fileSearchRuntimeStore,
      watchCoordinator: fileWatchRefreshCoordinator
    )
  }

  private static func makePreviewContextReplacementHandler(
    inputs: PreviewTreeInputs
  ) -> @MainActor (FilePreviewRuntimeContextUpdate, FilePreviewLocation) -> Bool {
    let workspaceStore = inputs.workspaceStore
    let schedulePersistence = inputs.schedulePersistence
    let schedulePreviewReconcile = inputs.schedulePreviewReconcile
    let updatePanePresentation = inputs.updatePanePresentation
    return { [schedulePersistence, schedulePreviewReconcile, workspaceStore] update, expected in
      let workspaceStore = workspaceStore()
      guard
        let owner = workspaceStore.workspace(containingPaneContentID: update.paneID),
        owner.workspaceID == update.workspaceID,
        owner.workspaceTabID == update.tabID,
        let tab = owner.tabStore.tabs.first(where: { $0.id == update.tabID }),
        let pane = tab.paneContents.first(where: { $0.id == update.paneID }),
        pane.kind == .filePreview,
        pane.filePreviewContext?.location.matchesSameFile(expected) == true
      else {
        return false
      }

      var updatedPane = pane
      updatedPane.filePreviewContext = update.context
      guard
        case .replaced = owner.tabStore.replacePaneContent(
          pane.id,
          with: updatedPane,
          in: tab.id
        )
      else {
        return false
      }
      if expected != update.context.location {
        updatePanePresentation(tab.id, updatedPane)
      }
      schedulePersistence(
        expected == update.context.location ? "file_preview.metadata" : "file_preview.recovery")
      schedulePreviewReconcile()
      return true
    }
  }

  private static func recordListingFailure(
    _ result: LocalFileTreeListResult,
    workspaceStore: () -> WorkspaceStore,
    activityEventStore: ActivityEventStore
  ) {
    let workspaceTabID = WorkspaceTabID(result.diagnostics.workspaceTabID)
    let workspaceStore = workspaceStore()
    guard
      workspaceStore.selectedTabStore.selectedTabID == workspaceTabID,
      let selectedTab = workspaceStore.selectedTabStore.selectedTab,
      selectedTab.sidebarState.isVisible,
      selectedTab.sidebarState.activeMode == .files
    else {
      return
    }
    let event: (type: String, summary: String, code: String)
    switch result.state {
    case .failed(let reason, _):
      event = ("file_tree.listing.failed", "Files listing failed.", reason.rawValue)
    case .unavailable(let reason):
      event = ("file_tree.listing.unavailable", "Files listing is unavailable.", reason.rawValue)
    case .idle, .loading, .loaded:
      return
    }
    _ = try? activityEventStore.append(
      ActivityEventDraft(
        category: .fileTree,
        eventType: event.type,
        severity: .error,
        status: .failed,
        summary: event.summary,
        message: event.summary,
        diagnosticCode: event.code,
        recovery: .retryable,
        attentionState: .unread,
        context: ActivityEventContext(
          workspaceID: WorkspaceID(result.diagnostics.workspaceID),
          workspaceTabID: workspaceTabID,
          paneID: PaneContentID(result.diagnostics.sourcePaneContentID),
          cwd: LocalFileTreeDiagnostics.displayPath(result.diagnostics.directoryPath),
          scopeType: .panel,
          scopeID: PanelModeID.files.rawValue
        ),
        metadata: [
          "root_path": .string(result.diagnostics.rootPath),
          "directory_path": .string(result.diagnostics.directoryPath),
          "request_id": .string(result.diagnostics.requestID),
          "context_generation": .number(Double(result.diagnostics.contextGeneration)),
        ]
      ))
  }

  nonisolated private static func recordReadMeasurement(
    _ measurement: FileSearchStoredRecordReadMeasurement,
    traceRecorder: RuntimeTraceRecorder
  ) {
    let totalDurationMilliseconds =
      measurement.queryDurationMilliseconds + measurement.materializationDurationMilliseconds
    let span = traceRecorder.startSpan(
      name: "file.search.snapshot.records_read",
      category: .storage,
      attributes: [
        "workspace_id": .string(measurement.root.workspaceID.rawValue),
        "workspace_tab_id": .string(measurement.root.workspaceTabID.rawValue),
        "source_pane_content_id": .string(measurement.root.sourcePaneContentID.rawValue),
        "root_generation": .number(Double(measurement.root.rootGeneration.rawValue)),
        "index_generation": .number(Double(measurement.root.indexGeneration.rawValue)),
        "content_revision": .number(Double(measurement.root.contentRevision.rawValue)),
        "root_path": .string(FileSearchDiagnostics.displayPath(measurement.root.rootPath)),
      ],
      startedAt: Date().addingTimeInterval(-totalDurationMilliseconds / 1_000)
    )
    span.finish(
      attributes: [
        "row_count": .number(Double(measurement.rowCount)),
        "query_duration_ms": .number(measurement.queryDurationMilliseconds),
        "materialization_duration_ms": .number(
          measurement.materializationDurationMilliseconds
        ),
      ]
    )
  }
}
