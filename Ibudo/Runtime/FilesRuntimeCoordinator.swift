import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import SwiftUI
import IbudoServices

@MainActor
final class FilesRuntimeCoordinator {
  private let workspaceStore: WorkspaceStore
  private let filePreviewRuntimeStore: FilePreviewRuntimeStore
  private let fileTreeRuntimeStore: FileTreeRuntimeStore
  private let fileSearchRuntimeStore: FileSearchRuntimeStore
  private let fileWatchRefreshCoordinator: FileWatchRefreshCoordinator
  private let sourceCommentRuntimeBridge: FilePreviewSourceCommentRuntimeBridge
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
    case all
  }

  init(
    workspaceStore: WorkspaceStore,
    filePreviewRuntimeStore: FilePreviewRuntimeStore,
    fileTreeRuntimeStore: FileTreeRuntimeStore,
    fileSearchRuntimeStore: FileSearchRuntimeStore,
    fileWatchRefreshCoordinator: FileWatchRefreshCoordinator,
    refreshWorkspaceProjection: @escaping @MainActor () -> Void = {},
    sourceCommentIDGenerator: @escaping @MainActor () -> ComposerSourceCommentID = {
      ComposerSourceCommentID(UUID().uuidString)
    }
  ) {
    self.workspaceStore = workspaceStore
    self.filePreviewRuntimeStore = filePreviewRuntimeStore
    self.fileTreeRuntimeStore = fileTreeRuntimeStore
    self.fileSearchRuntimeStore = fileSearchRuntimeStore
    self.fileWatchRefreshCoordinator = fileWatchRefreshCoordinator
    self.sourceCommentRuntimeBridge = FilePreviewSourceCommentRuntimeBridge(
      workspaceStore: workspaceStore,
      runtimeStore: filePreviewRuntimeStore,
      refreshWorkspaceProjection: refreshWorkspaceProjection,
      sourceCommentIDGenerator: sourceCommentIDGenerator
    )
  }

  func configureSharedComments(_ provider: @escaping () -> SharedComposerComments?) {
    sourceCommentRuntimeBridge.sharedComments = { _ in provider() }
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
    currentActionContext: @escaping @MainActor () -> ActionContextSnapshot?,
    paneOwner: @escaping @MainActor (PaneContentID) -> WorkspaceRuntimeOwner?
  ) {
    _ = requestFilePreviewRuntimeReconcile(
      watchReconcile: .all,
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
      await filePreviewRuntimeStore.reconcile(workspaceStore: workspaceStore)
      switch watchReconcile {
      case .none:
        break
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
      fileTreeRuntimeStore.panelMemory.forgetTabs(except: liveTabIDs)
      await fileTreeRuntimeStore.reconcileSelectedTab(context: context, liveTabIDs: liveTabIDs)
      fileTreeRuntimeStore.sshSearch.revalidate()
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
    let remoteRoot = treeState.rootContext.flatMap { $0.isRemote ? $0 : nil }
    let localSearchSnapshot = fileSearchRuntimeStore.currentRootSnapshot(for: targetTabID).map {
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
    let searchSnapshot =
      remoteRoot.map { fileTreeRuntimeStore.sshSearch.snapshot(for: $0.searchIdentity) }
      ?? localSearchSnapshot
    var presentation = makeFileTreePanelPresentation(
      treeState: treeState,
      searchSnapshot: searchSnapshot,
      searchWorkIdentities: fileSearchRuntimeStore.activePresentationWorkIdentities(
        for: targetTabID
      )
    )
    presentation.revealRequest = fileTreeRuntimeStore.model(for: targetTabID)?.revealRequest
    return presentation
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
    if fileTreeRuntimeStore.model(for: selectedTabID)?.state.rootContext?.isRemote == true {
      fileTreeRuntimeStore.sshSearch.update(query, identity: expectedIdentity)
      return
    }
    fileTreeRuntimeStore.sshSearch.end()
    if !query.normalizedText.isEmpty {
      fileSearchRuntimeStore.requestIndex(tabID: expectedIdentity.workspaceTabID)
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
      previewCandidates: { [weak self] in
        guard let self else { return [] }
        return fileWatchPreviewCandidates(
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
      previewCandidates: { [weak self] in
        guard let self else { return [] }
        return fileWatchPreviewCandidates(
          context: currentActionContext() ?? context,
          paneOwner: paneOwner
        )
      }
    )
  }

  private func fileWatchPreviewCandidates(
    context: ActionContextSnapshot,
    paneOwner: @MainActor (PaneContentID) -> WorkspaceRuntimeOwner?
  ) -> [FileWatchRefreshCoordinator.PreviewCandidate] {
    guard
      let selectedTabID = context.workspaceTab?.id,
      let tab = workspaceStore.workspace(containingTabID: selectedTabID)?.tabStore.tabs
        .first(where: { $0.id == selectedTabID })
    else {
      return []
    }
    return tab.paneContents.compactMap { pane in
      guard pane.kind == .filePreview else { return nil }
      return fileWatchPreviewCandidate(for: pane.id, context: context, paneOwner: paneOwner)
    }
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
      tab.isPaneVisible(paneID),
      let paneContext = pane.filePreviewContext,
      let model = filePreviewRuntimeStore.model(for: paneID),
      model.isClosed == false,
      model.context.location.matchesSameFile(paneContext.location)
    else {
      return nil
    }
    let recoveryRootPath = model.context.location.previewWatchRootPath
    guard !recoveryRootPath.isEmpty else { return nil }
    return FileWatchRefreshCoordinator.PreviewCandidate(
      workspaceID: owner.workspaceID,
      workspaceTabID: selectedTabID,
      paneID: paneID,
      context: model.context,
      recoveryRootPath: recoveryRootPath,
      isClosed: model.isClosed,
      hasLoadedContent: model.hasLoadedContent,
      skipInitialRefresh: model.isLoading || model.skipNextWatchAttachRefresh
    )
  }

  func filePreviewPaneContentRenderer(
    composerProjection: @escaping @MainActor (WorkspaceTabID) -> WorkspaceTabComposerProjection?,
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
          composerProjection: composerProjection,
          sourceCommentActions: sourceCommentRuntimeBridge.actions,
          dispatch: dispatch
        ))
    }
  }
}

@MainActor
final class FilePreviewSourceCommentRuntimeBridge {
  var sharedComments: ((WorkspaceTabID) -> SharedComposerComments?)?
  var acceptsSource: (WorkspaceTabID) -> Bool = { _ in true }
  private let runtimeStore: FilePreviewRuntimeStore?
  private let workspaceStore: WorkspaceStore
  private let refreshWorkspaceProjection: @MainActor () -> Void
  private let sourceCommentIDGenerator: @MainActor () -> ComposerSourceCommentID

  init(
    workspaceStore: WorkspaceStore,
    runtimeStore: FilePreviewRuntimeStore? = nil,
    refreshWorkspaceProjection: @escaping @MainActor () -> Void,
    sourceCommentIDGenerator: @escaping @MainActor () -> ComposerSourceCommentID = {
      ComposerSourceCommentID(UUID().uuidString)
    }
  ) {
    self.workspaceStore = workspaceStore
    self.runtimeStore = runtimeStore
    self.refreshWorkspaceProjection = refreshWorkspaceProjection
    self.sourceCommentIDGenerator = sourceCommentIDGenerator
  }

  func addSourceComment(
    _ request: FilePreviewSourceCommentAddRequest
  ) async -> FilePreviewSourceCommentMutationResult {
    guard !request.commentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return .invalidComment
    }
    guard
      let tabStore = currentPreviewTabStore(
        workspaceTabID: request.workspaceTabID,
        paneContentID: request.paneContentID,
        location: request.location,
        remoteTarget: request.remoteTarget,
        previewContentID: request.previewContentID
      )
    else {
      return .stalePreview
    }
    if sharedComments != nil || request.location.remote != nil {
      guard let model = runtimeStore?.model(for: request.paneContentID),
        case .text(let content) = model.content,
        IbudoAppShell.FilePreviewTextContent(text: content.text).selectedText(in: request.lineRange)
          == request.selectedText
      else { return .stalePreview }
    }
    let comment: ComposerSourceComment
    do {
      comment = try ComposerSourceComment(
        id: sourceCommentIDGenerator(),
        location: .init(capturing: request.location),
        lineRange: request.lineRange,
        selectedText: request.selectedText,
        commentText: request.commentText,
        remoteTarget: request.remoteTarget
      )
    } catch ComposerSourceCommentValidationError.invalidSource {
      return .stalePreview
    } catch {
      return .invalidComment
    }
    if let sharedComments {
      guard let comments = sharedComments(request.workspaceTabID) else { return .stalePreview }
      do {
        try await comments.add(comment, tabID: request.workspaceTabID)
        return .updated
      } catch { return .failed }
    }
    return publish(
      tabStore.addComposerSourceComment(comment, for: request.workspaceTabID))
  }

  func updateSourceComment(
    _ request: FilePreviewSourceCommentEditRequest
  ) async -> FilePreviewSourceCommentMutationResult {
    guard !request.commentText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
      return .invalidComment
    }
    guard
      let tabStore = currentPreviewTabStore(
        workspaceTabID: request.workspaceTabID,
        paneContentID: request.paneContentID,
        location: request.location,
        remoteTarget: request.remoteTarget,
        previewContentID: request.previewContentID
      )
    else {
      return .stalePreview
    }
    guard
      sourceComment(
        request.commentID,
        in: tabStore,
        tabID: request.workspaceTabID,
        matches: request.location,
        remoteTarget: request.remoteTarget
      )
    else {
      return .commentNotFound
    }
    if let sharedComments {
      guard let comments = sharedComments(request.workspaceTabID) else { return .stalePreview }
      return await comments.updateResult(
        request.commentID, text: request.commentText, tabID: request.workspaceTabID)
    }
    return publish(
      tabStore.updateComposerSourceComment(
        request.commentID,
        commentText: request.commentText,
        for: request.workspaceTabID
      ))
  }

  func deleteSourceComment(
    _ request: FilePreviewSourceCommentDeleteRequest
  ) async -> FilePreviewSourceCommentMutationResult {
    guard
      let tabStore = currentPreviewTabStore(
        workspaceTabID: request.workspaceTabID,
        paneContentID: request.paneContentID,
        location: request.location,
        remoteTarget: request.remoteTarget,
        previewContentID: request.previewContentID
      )
    else {
      return .stalePreview
    }
    guard
      sourceComment(
        request.commentID,
        in: tabStore,
        tabID: request.workspaceTabID,
        matches: request.location,
        remoteTarget: request.remoteTarget
      )
    else {
      return .commentNotFound
    }
    if let sharedComments {
      guard let comments = sharedComments(request.workspaceTabID) else { return .stalePreview }
      do {
        try await comments.remove(ids: [request.commentID], tabID: request.workspaceTabID)
        return .updated
      } catch { return .failed }
    }
    return publish(
      tabStore.removeComposerSourceComment(request.commentID, for: request.workspaceTabID))
  }

  var actions: FilePreviewSourceCommentActions {
    FilePreviewSourceCommentActions(
      add: { [weak self] in await self?.addSourceComment($0) ?? .stalePreview },
      update: { [weak self] in await self?.updateSourceComment($0) ?? .stalePreview },
      delete: { [weak self] in await self?.deleteSourceComment($0) ?? .stalePreview }
    )
  }

  private func currentPreviewTabStore(
    workspaceTabID: WorkspaceTabID,
    paneContentID: PaneContentID,
    location: FilePreviewLocation,
    remoteTarget: TerminalContextTarget?, previewContentID: String?
  ) -> WorkspaceTabStore? {
    guard acceptsSource(workspaceTabID),
      let owner = workspaceStore.workspace(containingTabID: workspaceTabID),
      let tab = owner.tabStore.tabs.first(where: { $0.id == workspaceTabID }),
      let pane = tab.paneContents.first(where: { $0.id == paneContentID }),
      pane.kind == .filePreview,
      let paneLocation = pane.filePreviewContext?.location, paneLocation.matchesSameFile(location)
    else {
      return nil
    }
    if sharedComments != nil || location.remote != nil {
      guard paneLocation == location, let model = runtimeStore?.model(for: paneContentID), !model.isClosed,
        model.context.location == location,
        previewContentID != nil, model.contentID == previewContentID,
        case .text? = model.presentedResolution
      else { return nil }
    }
    if let remote = location.remote {
      guard let remoteTarget,
        tab.paneContents.contains(where: { $0.id == remote.sourcePaneContentID && $0.kind == .sshTerminal }),
        runtimeStore?.remoteRuntime?.commentTarget(for: remote) == remoteTarget
      else { return nil }
    }
    return owner.tabStore
  }

  private func sourceComment(
    _ commentID: ComposerSourceCommentID,
    in tabStore: WorkspaceTabStore,
    tabID: WorkspaceTabID,
    matches location: FilePreviewLocation,
    remoteTarget: TerminalContextTarget?
  ) -> Bool {
    tabStore.tabs.first(where: { $0.id == tabID })?
      .composerState.composerDraft.sourceComments.contains {
        $0.id == commentID && $0.diffSide == nil && $0.location.matchesPreview(location)
          && $0.matchesLiveRemoteTarget(remoteTarget)
      } == true
  }

  private func publish(
    _ result: WorkspaceTabComposerMutationResult
  ) -> FilePreviewSourceCommentMutationResult {
    switch result {
    case .updated:
      refreshWorkspaceProjection()
      return .updated
    case .invalidComment:
      return .invalidComment
    case .commentNotFound:
      return .commentNotFound
    case .tabNotFound:
      return .stalePreview
    }
  }
}
