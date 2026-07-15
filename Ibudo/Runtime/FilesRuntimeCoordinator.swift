import IbudoAppShell
import IbudoCommands
import IbudoCore
@_spi(WorkspaceLifecycle) import IbudoPaneRuntime
import SwiftUI

@MainActor
final class FilesRuntimeCoordinator {
  private let workspaceStore: WorkspaceStore
  private let filePreviewRuntimeStore: FilePreviewRuntimeStore
  private let fileTreeRuntimeStore: FileTreeRuntimeStore
  private let fileSearchRuntimeStore: FileSearchRuntimeStore
  private let fileWatchRefreshCoordinator: FileWatchRefreshCoordinator
  private var filePreviewReconcileTask: Task<Void, Never>?
  private var needsFilePreviewReconcile = false
  private var pendingFilePreviewWatchReconcile = FilePreviewWatchReconcile.none
  private var fileTreeReconcileTask: Task<Void, Never>?
  private var needsFileTreeReconcile = false
  private var needsFileTreeWatchReconcile = false
  private var isReconcilingFileWatchSubscriptions = false
  private var needsFileWatchSubscriptionReconcile = false

  private enum FilePreviewWatchReconcile: Int {
    case none
    case preview
    case all
  }

  init(
    workspaceStore: WorkspaceStore,
    filePreviewRuntimeStore: FilePreviewRuntimeStore,
    fileTreeRuntimeStore: FileTreeRuntimeStore,
    fileSearchRuntimeStore: FileSearchRuntimeStore,
    fileWatchRefreshCoordinator: FileWatchRefreshCoordinator
  ) {
    self.workspaceStore = workspaceStore
    self.filePreviewRuntimeStore = filePreviewRuntimeStore
    self.fileTreeRuntimeStore = fileTreeRuntimeStore
    self.fileSearchRuntimeStore = fileSearchRuntimeStore
    self.fileWatchRefreshCoordinator = fileWatchRefreshCoordinator
  }

  func reconcileFilePreviewRuntimes(
    currentActionContext: @escaping @MainActor () -> ActionContextSnapshot?,
    paneOwner: @escaping @MainActor (PaneContentID) -> WorkspaceRuntimeOwner?
  ) async {
    _ = requestFilePreviewRuntimeReconcile(
      watchReconcile: .none,
      currentActionContext: currentActionContext,
      paneOwner: paneOwner
    )
    while let filePreviewReconcileTask {
      await filePreviewReconcileTask.value
    }
  }

  func scheduleFilePreviewRuntimeReconcile(
    previewWatchOnly: Bool,
    currentActionContext: @escaping @MainActor () -> ActionContextSnapshot?,
    paneOwner: @escaping @MainActor (PaneContentID) -> WorkspaceRuntimeOwner?
  ) {
    _ = requestFilePreviewRuntimeReconcile(
      watchReconcile: previewWatchOnly ? .preview : .all,
      currentActionContext: currentActionContext,
      paneOwner: paneOwner
    )
  }

  private func requestFilePreviewRuntimeReconcile(
    watchReconcile: FilePreviewWatchReconcile,
    currentActionContext: @escaping @MainActor () -> ActionContextSnapshot?,
    paneOwner: @escaping @MainActor (PaneContentID) -> WorkspaceRuntimeOwner?
  ) -> Task<Void, Never> {
    needsFilePreviewReconcile = true
    if watchReconcile.rawValue > pendingFilePreviewWatchReconcile.rawValue {
      pendingFilePreviewWatchReconcile = watchReconcile
    }
    if let filePreviewReconcileTask {
      return filePreviewReconcileTask
    }
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      await drainFilePreviewRuntimeReconciles(
        currentActionContext: currentActionContext,
        paneOwner: paneOwner
      )
    }
    filePreviewReconcileTask = task
    return task
  }

  private func drainFilePreviewRuntimeReconciles(
    currentActionContext: @escaping @MainActor () -> ActionContextSnapshot?,
    paneOwner: @escaping @MainActor (PaneContentID) -> WorkspaceRuntimeOwner?
  ) async {
    while needsFilePreviewReconcile {
      needsFilePreviewReconcile = false
      let watchReconcile = pendingFilePreviewWatchReconcile
      pendingFilePreviewWatchReconcile = .none
      await filePreviewRuntimeStore.reconcile(
        workspaces: workspaceStore.workspaces.map {
          FilePreviewRuntimeWorkspaceSnapshot(workspaceID: $0.id, tabs: $0.tabStore.tabs)
        }
      )
      switch watchReconcile {
      case .none:
        break
      case .preview:
        await reconcilePreviewFileWatchSubscription(
          currentActionContext: currentActionContext,
          paneOwner: paneOwner
        )
      case .all:
        await reconcileFileWatchSubscriptions(
          currentActionContext: currentActionContext,
          paneOwner: paneOwner
        )
      }
    }
    filePreviewReconcileTask = nil
  }

  func reconcileFileTreeRuntimes(
    currentActionContext: @escaping @MainActor () -> ActionContextSnapshot?,
    paneOwner: @escaping @MainActor (PaneContentID) -> WorkspaceRuntimeOwner?
  ) async {
    _ = requestFileTreeRuntimeReconcile(
      reconcileFileWatch: false,
      currentActionContext: currentActionContext,
      paneOwner: paneOwner
    )
    while let fileTreeReconcileTask {
      await fileTreeReconcileTask.value
    }
  }

  func scheduleFileTreeRuntimeReconcile(
    currentActionContext: @escaping @MainActor () -> ActionContextSnapshot?,
    paneOwner: @escaping @MainActor (PaneContentID) -> WorkspaceRuntimeOwner?
  ) {
    _ = requestFileTreeRuntimeReconcile(
      reconcileFileWatch: true,
      currentActionContext: currentActionContext,
      paneOwner: paneOwner
    )
  }

  private func requestFileTreeRuntimeReconcile(
    reconcileFileWatch: Bool,
    currentActionContext: @escaping @MainActor () -> ActionContextSnapshot?,
    paneOwner: @escaping @MainActor (PaneContentID) -> WorkspaceRuntimeOwner?
  ) -> Task<Void, Never> {
    needsFileTreeReconcile = true
    needsFileTreeWatchReconcile = needsFileTreeWatchReconcile || reconcileFileWatch
    if let fileTreeReconcileTask {
      return fileTreeReconcileTask
    }
    let task = Task { @MainActor [weak self] in
      guard let self else { return }
      await drainFileTreeRuntimeReconciles(
        currentActionContext: currentActionContext,
        paneOwner: paneOwner
      )
    }
    fileTreeReconcileTask = task
    return task
  }

  private func drainFileTreeRuntimeReconciles(
    currentActionContext: @escaping @MainActor () -> ActionContextSnapshot?,
    paneOwner: @escaping @MainActor (PaneContentID) -> WorkspaceRuntimeOwner?
  ) async {
    while needsFileTreeReconcile {
      needsFileTreeReconcile = false
      let reconcileFileWatch = needsFileTreeWatchReconcile
      needsFileTreeWatchReconcile = false
      guard let context = currentActionContext() else {
        continue
      }
      let liveTabIDs = Set(workspaceStore.workspaces.flatMap { $0.tabStore.tabs.map(\.id) })
      await fileTreeRuntimeStore.reconcileSelectedTab(context: context, liveTabIDs: liveTabIDs)
      await fileSearchRuntimeStore.reconcileSelectedTab(
        context: context,
        fileTreePanelState: (context.workspaceTab?.id).flatMap {
          fileTreeRuntimeStore.model(for: $0)?.state
        },
        liveTabIDs: liveTabIDs
      )
      if reconcileFileWatch {
        await reconcileFileWatchSubscriptions(
          currentActionContext: currentActionContext,
          paneOwner: paneOwner
        )
      }
    }
    fileTreeReconcileTask = nil
  }

  func selectFileTreeEntry(
    _ entryID: FileTreeEntryID?,
    tabID: WorkspaceTabID?,
    selectedTabID: WorkspaceTabID
  ) {
    fileTreeRuntimeStore.model(for: tabID ?? selectedTabID)?.select(entryID)
  }

  func fileTreePanelPresentation(
    tabID: WorkspaceTabID?,
    selectedTabID: WorkspaceTabID
  ) -> FileTreePanelPresentation {
    let targetTabID = tabID ?? selectedTabID
    let treeState =
      fileTreeRuntimeStore.model(for: targetTabID)?.state
      ?? FileTreePanelState(directoryState: .unavailable(.noTerminalContext))
    let searchSnapshot = fileSearchRuntimeStore.currentRootSnapshot(for: targetTabID).map {
      FileTreePanelSearchSnapshot(
        identity: FileTreePanelSearchIdentity(
          workspaceID: $0.root.workspaceID,
          workspaceTabID: $0.root.workspaceTabID,
          rootPath: $0.root.rootPath,
          sourcePaneContentID: $0.root.sourcePaneContentID,
          rootGeneration: $0.root.rootGeneration
        ),
        status: $0.status,
        query: $0.query,
        results: $0.results,
        hasAcceptedQueryPresentation: $0.hasAcceptedQueryPresentation,
        isSearching: $0.isSearching
      )
    }
    return makeFileTreePanelPresentation(
      treeState: treeState,
      searchSnapshot: searchSnapshot,
      searchWorkIdentities: fileSearchRuntimeStore.activePresentationWorkIdentities(
        for: targetTabID
      )
    )
  }

  func updateFileTreePanelSearchQuery(
    _ query: FileSearchQuery,
    expectedIdentity: FileTreePanelSearchIdentity,
    selectedTabID: WorkspaceTabID
  ) {
    guard
      !Task.isCancelled,
      expectedIdentity.workspaceTabID == selectedTabID,
      fileTreePanelPresentation(
        tabID: expectedIdentity.workspaceTabID, selectedTabID: selectedTabID
      )
      .searchSnapshot?.identity == expectedIdentity
    else {
      return
    }
    fileSearchRuntimeStore.searchCurrentRoot(tabID: expectedIdentity.workspaceTabID, query: query)
  }

  func scheduleFileWatchSubscriptionReconcile(
    currentActionContext: @escaping @MainActor () -> ActionContextSnapshot?,
    paneOwner: @escaping @MainActor (PaneContentID) -> WorkspaceRuntimeOwner?
  ) {
    Task { @MainActor in
      await reconcileFileWatchSubscriptions(
        currentActionContext: currentActionContext,
        paneOwner: paneOwner
      )
    }
  }

  func reconcileFileWatchSubscriptions(
    currentActionContext: @escaping @MainActor () -> ActionContextSnapshot?,
    paneOwner: @escaping @MainActor (PaneContentID) -> WorkspaceRuntimeOwner?
  ) async {
    if isReconcilingFileWatchSubscriptions {
      needsFileWatchSubscriptionReconcile = true
      return
    }
    isReconcilingFileWatchSubscriptions = true
    defer { isReconcilingFileWatchSubscriptions = false }
    repeat {
      needsFileWatchSubscriptionReconcile = false
      await reconcileFileWatchSubscriptionsOnce(
        currentActionContext: currentActionContext,
        paneOwner: paneOwner
      )
    } while needsFileWatchSubscriptionReconcile
  }

  func reconcilePreviewFileWatchSubscription(
    currentActionContext: @escaping @MainActor () -> ActionContextSnapshot?,
    paneOwner: @escaping @MainActor (PaneContentID) -> WorkspaceRuntimeOwner?
  ) async {
    if isReconcilingFileWatchSubscriptions {
      needsFileWatchSubscriptionReconcile = true
      return
    }
    isReconcilingFileWatchSubscriptions = true
    defer { isReconcilingFileWatchSubscriptions = false }
    needsFileWatchSubscriptionReconcile = false
    await reconcilePreviewFileWatchSubscriptionOnce(
      currentActionContext: currentActionContext,
      paneOwner: paneOwner
    )
    while needsFileWatchSubscriptionReconcile {
      needsFileWatchSubscriptionReconcile = false
      await reconcileFileWatchSubscriptionsOnce(
        currentActionContext: currentActionContext,
        paneOwner: paneOwner
      )
    }
  }

  func drainFileWatchRefreshCoordinator() async {
    await fileWatchRefreshCoordinator.drain()
  }

  private func reconcileFileWatchSubscriptionsOnce(
    currentActionContext: @escaping @MainActor () -> ActionContextSnapshot?,
    paneOwner: @escaping @MainActor (PaneContentID) -> WorkspaceRuntimeOwner?
  ) async {
    guard let context = currentActionContext() else { return }
    let treePanelStateTabID = context.workspaceTab?.id
    await fileWatchRefreshCoordinator.reconcile(
      contextProvider: { currentActionContext() ?? context },
      fileTreePanelStateProvider: { [weak self] in
        guard let treePanelStateTabID else { return nil }
        return self?.fileTreeRuntimeStore.model(for: treePanelStateTabID)?.state
      },
      previewCandidate: { [weak self] paneID in
        guard let self else { return nil }
        return fileWatchPreviewCandidate(
          for: paneID,
          context: currentActionContext() ?? context,
          paneOwner: paneOwner
        )
      }
    )
  }

  private func reconcilePreviewFileWatchSubscriptionOnce(
    currentActionContext: @escaping @MainActor () -> ActionContextSnapshot?,
    paneOwner: @escaping @MainActor (PaneContentID) -> WorkspaceRuntimeOwner?
  ) async {
    guard let context = currentActionContext() else { return }
    await fileWatchRefreshCoordinator.reconcilePreview(
      contextProvider: { currentActionContext() ?? context },
      previewCandidate: { [weak self] paneID in
        guard let self else { return nil }
        return fileWatchPreviewCandidate(
          for: paneID,
          context: currentActionContext() ?? context,
          paneOwner: paneOwner
        )
      }
    )
  }

  private func fileWatchPreviewCandidate(
    for paneID: PaneContentID,
    context: ActionContextSnapshot,
    paneOwner: @MainActor (PaneContentID) -> WorkspaceRuntimeOwner?
  ) -> FileWatchRefreshCoordinator.PreviewCandidate? {
    guard
      let selectedTabID = context.workspaceTab?.id,
      let owner = paneOwner(paneID),
      owner.workspaceTabID == selectedTabID,
      let tab = owner.tabStore.tabs.first(where: { $0.id == selectedTabID }),
      let pane = tab.paneContents.first(where: { $0.id == paneID }),
      pane.kind == .filePreview,
      let paneContext = pane.filePreviewContext,
      let model = filePreviewRuntimeStore.model(for: paneID),
      model.isClosed == false,
      model.context.location.matchesSameLocalFile(paneContext.location)
    else {
      return nil
    }
    let recoveryRootPath =
      model.context.location.rootPath
      ?? (model.context.location.path as NSString).deletingLastPathComponent
    guard !recoveryRootPath.isEmpty else { return nil }
    return FileWatchRefreshCoordinator.PreviewCandidate(
      workspaceID: owner.workspaceID,
      workspaceTabID: selectedTabID,
      paneID: paneID,
      context: model.context,
      recoveryRootPath: recoveryRootPath,
      isClosed: model.isClosed
    )
  }

  func filePreviewPaneContentRenderer(
    dispatch: @escaping @MainActor (ActionRequest) -> ActionDispatchResult
  ) -> (PaneContentRenderRequest) -> AnyView {
    { [weak self] request in
      guard let self else {
        return AnyView(
          FilePreviewPaneView(
            request: request,
            state: .idle,
            dispatch: { _ in
              .unavailable(
                ActionUnavailable(
                  reason: "File preview runtime is not available.",
                  diagnosticCode: "missing_file_preview_runtime"
                ))
            }
          ))
      }
      return AnyView(
        FilePreviewRuntimePaneBridge(
          request: request,
          runtimeStore: filePreviewRuntimeStore,
          dispatch: dispatch
        ))
    }
  }
}
