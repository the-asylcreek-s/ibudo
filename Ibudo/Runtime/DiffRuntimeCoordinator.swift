import AppKit
import Combine
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiffRuntime
import IbudoPaneRuntime
import IbudoServices
import SwiftUI

@MainActor
final class DiffRuntimePaneModel: ObservableObject {
  enum State: Equatable {
    case loading
    case unavailable
    case ready
    case recovering
    case degraded
  }

  @Published private(set) var state: State = .loading
  @Published private(set) var hostView: NSView?
  let handle: DiffRendererRuntimeHandle
  private let request: DiffDocumentRequest
  private let persistedRestoreState: DiffPaneRendererRestoreState
  private var loadTask: Task<Void, Never>?
  private var retryTask: Task<Void, Never>?
  private var retryOperationID: UUID?
  private var stateObservation: DiffRendererRuntimeStateObservation?

  init(
    handle: DiffRendererRuntimeHandle,
    request: DiffDocumentRequest,
    persistedRestoreState: DiffPaneRendererRestoreState
  ) {
    self.handle = handle
    self.request = request
    self.persistedRestoreState = persistedRestoreState
    stateObservation = handle.observeState { [weak self] state in
      guard let self else { return }
      switch state {
      case .degraded:
        self.state = .degraded
      case .ready, .hidden:
        self.hostView = handle.hostView
        self.state = .ready
      case .released:
        self.state = .unavailable
      case .idle:
        break
      }
    }
  }

  func load() {
    guard loadTask == nil else { return }
    loadTask = Task { @MainActor [weak self] in
      guard let self else { return }
      do {
        try await handle.render(
          request: request,
          persistedRestoreState: persistedRestoreState
        )
        guard !Task.isCancelled else { return }
        hostView = handle.hostView
        state = .ready
      } catch is CancellationError {
      } catch {
        guard !Task.isCancelled else { return }
        state = .degraded
      }
    }
  }

  func retry() {
    guard retryTask == nil else { return }
    let operationID = UUID()
    retryOperationID = operationID
    state = .recovering
    let handle = handle
    retryTask = Task { @MainActor [weak self] in
      do {
        try await handle.retry()
        guard let self, self.ownsRetry(operationID) else { return }
        self.hostView = handle.hostView
        self.state = .ready
      } catch {
        guard let self, self.ownsRetry(operationID) else { return }
        if self.state != .degraded { self.state = .degraded }
      }
      self?.finishRetry(operationID)
    }
  }

  func cancel() {
    loadTask?.cancel()
    loadTask = nil
    retryOperationID = nil
    retryTask?.cancel()
    retryTask = nil
    handle.cancelDocumentRequest()
    stateObservation?.cancel()
    stateObservation = nil
  }

  deinit {
    loadTask?.cancel()
    loadTask = nil
    retryTask?.cancel()
    retryTask = nil
    retryOperationID = nil
  }

  private func ownsRetry(_ operationID: UUID) -> Bool {
    !Task.isCancelled && retryOperationID == operationID
  }

  private func finishRetry(_ operationID: UUID) {
    guard retryOperationID == operationID else { return }
    retryOperationID = nil
    retryTask = nil
  }
}

@MainActor
final class DiffRuntimeCoordinator: DiffPaneSharedRefreshRuntime {
  typealias DocumentProviderFactory =
    @MainActor (DiffPaneContext) -> any DiffDocumentProviding

  private let workspaceStore: WorkspaceStore
  private let runtimeStore: DiffRendererRuntimeStore
  private let documentProviderFactory: DocumentProviderFactory?
  private let diffPaneRuntimeDependencies: DiffPaneRuntimeDependencies?
  var sharedFields: SharedPaneFieldSender?
  private let sessionPersistenceCoordinator: SessionPersistenceCoordinator?
  private let bonsplitWorkspaceTabSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry?
  private var models: [PaneContentID: DiffRuntimePaneModel] = [:]
  weak var nativeConflictStore: GitFocusedRepoRuntimeStore?
  var sshProfileDisplayName: (UUID) -> String? = { _ in nil }
  var openNativeFilePreview: (@MainActor (PaneContentID, DiffPaneContext, PaneContentID, String) -> String?)?
  private var diffPaneModels: [PaneContentID: DiffPaneRuntimeModel] = [:]
  /// The latest shared refresh of each repository an open changes pane shows; the scope menu reads it.
  private var scopeRepositoryModels: [GitRepositoryID: GitRepositoryStoreModel] = [:]
  private var visibleDiffPaneIDs: Set<PaneContentID> = []
  private var pendingDiffFileActivations: [PaneContentID: [String]] = [:]
  private var pendingCommentReveals: [PaneContentID: ComposerSourceComment] = [:]
  private var pendingCapturedUserReadIntents: [PaneContentID: CapturedDiffUserReadIntent] = [:]
  private var isTerminating = false
  var sharedComments: ((WorkspaceTabID) -> SharedComposerComments?)?
  private let supportsComposerComments: Bool
  private let refreshWorkspaceProjection: @MainActor () -> Void

  init(
    workspaceStore: WorkspaceStore,
    runtimeStore: DiffRendererRuntimeStore,
    documentProviderFactory: DocumentProviderFactory?,
    diffPaneRuntimeDependencies: DiffPaneRuntimeDependencies? = nil,
    sessionPersistenceCoordinator: SessionPersistenceCoordinator? = nil,
    bonsplitWorkspaceTabSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry? = nil,
    supportsComposerComments: Bool = true,
    refreshWorkspaceProjection: @escaping @MainActor () -> Void = {}
  ) {
    self.supportsComposerComments = supportsComposerComments
    self.refreshWorkspaceProjection = refreshWorkspaceProjection
    self.workspaceStore = workspaceStore
    self.runtimeStore = runtimeStore
    self.documentProviderFactory = documentProviderFactory
    self.diffPaneRuntimeDependencies = diffPaneRuntimeDependencies
    self.sessionPersistenceCoordinator = sessionPersistenceCoordinator
    self.bonsplitWorkspaceTabSurfaceRegistry = bonsplitWorkspaceTabSurfaceRegistry
    diffPaneRuntimeDependencies?.sharedRefreshBridge?.bind(self)
  }

  convenience init(
    workspaceStore: WorkspaceStore,
    runtimeStore: DiffRendererRuntimeStore,
    documentProvider: any DiffDocumentProviding
  ) {
    self.init(
      workspaceStore: workspaceStore,
      runtimeStore: runtimeStore,
      documentProviderFactory: { _ in documentProvider })
  }

  func paneContentRenderer(
    claimPaneFocus: @escaping @MainActor (PaneContentID) -> Bool
  ) -> (PaneContentRenderRequest) -> AnyView {
    { [weak self] request in
      guard let self, let context = request.paneContent.diffContext else {
        return AnyView(DiffRendererUnavailableView())
      }
      guard !self.isTerminating else { return AnyView(DiffRendererUnavailableView()) }
      if self.documentProviderFactory == nil, self.diffPaneRuntimeDependencies != nil {
        let model = self.diffPaneModel(for: request.paneContentID, context: context)
        model.handle.setPaneFocusClaim { claimPaneFocus(request.paneContentID) }
        model.handle.setVisible(request.isVisible)
        self.setDiffPaneVisible(request.isVisible, paneID: request.paneContentID)
        model.load()
        return AnyView(
          DiffPaneRuntimeBridge(
            model: model,
            isVisible: request.isVisible,
            isKeyboardFocused: request.isKeyboardFocused,
            keyboardFocusRevision: request.keyboardFocusRevision,
            setRuntimeVisible: { [weak self] isVisible in
              self?.setDiffPaneVisible(isVisible, paneID: request.paneContentID)
            },
            claimPaneFocus: { claimPaneFocus(request.paneContentID) }))
      }
      let model = self.model(for: request.paneContentID, context: context)
      model.handle.setPaneFocusClaim { claimPaneFocus(request.paneContentID) }
      model.handle.setVisible(request.isVisible)
      model.load()
      return AnyView(
        DiffRuntimePaneBridge(
          model: model,
          isVisible: request.isVisible,
          isKeyboardFocused: request.isKeyboardFocused,
          keyboardFocusRevision: request.keyboardFocusRevision,
          claimPaneFocus: { claimPaneFocus(request.paneContentID) }
        ))
    }
  }

  func releaseRuntime(for paneID: PaneContentID) {
    models.removeValue(forKey: paneID)?.cancel()
    diffPaneModels.removeValue(forKey: paneID)?.cancel()
    visibleDiffPaneIDs.remove(paneID)
    scheduleDiffDemandReconcile()
    pendingCommentReveals.removeValue(forKey: paneID)
    pendingDiffFileActivations.removeValue(forKey: paneID)
    pendingCapturedUserReadIntents.removeValue(forKey: paneID)
    pruneScopeRepositoryModels()
    Task { @MainActor in await runtimeStore.releaseHandle(for: paneID.rawValue) }
  }

  private func pruneScopeRepositoryModels() {
    let shownRepositories = Set(diffPaneModels.values.map(\.context.repositoryID))
    scopeRepositoryModels = scopeRepositoryModels.filter { shownRepositories.contains($0.key) }
  }

  func realizeFocus(for paneID: PaneContentID, intendedWindowID: String?) -> Bool {
    runtimeStore.realizeFocus(paneID.rawValue, intendedWindowID: intendedWindowID)
  }

  func isFocusRealized(for paneID: PaneContentID, intendedWindowID: String?) -> Bool {
    runtimeStore.isFocusRealized(paneID.rawValue, intendedWindowID: intendedWindowID)
  }

  func cancelPendingFocus() {
    runtimeStore.cancelPendingFocus()
  }

  func scheduleReconcile() {
    Task { @MainActor [weak self] in await self?.reconcile() }
  }

  func releaseAll() async {
    models.values.forEach { $0.cancel() }
    models.removeAll()
    diffPaneModels.values.forEach { $0.cancel() }
    diffPaneModels.removeAll()
    scopeRepositoryModels.removeAll()
    visibleDiffPaneIDs.removeAll()
    pendingDiffFileActivations.removeAll()
    pendingCommentReveals.removeAll()
    await reconcileDiffDemands()
    await runtimeStore.releaseAll()
  }

  func commitRestoreHints() async {
    let handles = models.mapValues(\.handle).merging(
      diffPaneModels.mapValues(\.handle), uniquingKeysWith: { current, _ in current })
    for (paneID, handle) in handles {
      guard let hints = await handle.validatedRestoreHints(),
        let owner = workspaceStore.workspace(containingPaneContentID: paneID),
        let tabID = owner.workspaceTabID,
        let tab = owner.tabStore.tabs.first(where: { $0.id == tabID }),
        let pane = tab.paneContents.first(where: { $0.id == paneID }),
        let context = pane.diffContext
      else { continue }
      var updatedPane = pane
      updatedPane.diffContext = context.replacingRendererRestoreState(
        DiffPaneRendererRestoreState(values: Self.values(from: hints)))
      guard
        case .replaced = owner.tabStore.replacePaneContent(
          paneID, with: updatedPane, in: tabID)
      else { continue }
      bonsplitWorkspaceTabSurfaceRegistry?.surface(for: tabID)?.updatePaneContent(updatedPane)
      sessionPersistenceCoordinator?.markViewStateDirty()
    }
  }

  func beginTermination() {
    guard !isTerminating else { return }
    isTerminating = true
    models.values.forEach { $0.cancel() }
    diffPaneModels.values.forEach { $0.cancel() }
    visibleDiffPaneIDs.removeAll()
    pendingDiffFileActivations.removeAll()
    pendingCommentReveals.removeAll()
    scheduleDiffDemandReconcile()
  }

  func state(for paneID: PaneContentID) -> DiffRuntimePaneModel.State? {
    if let state = models[paneID]?.state { return state }
    guard let state = diffPaneModels[paneID]?.presentationState else { return nil }
    switch state {
    case .loading: return .loading
    case .unavailable: return .unavailable
    case .degraded: return .degraded
    case .clean, .ready, .refreshing, .pending, .failure: return .ready
    }
  }

  #if DEBUG
    func diffNativeActionIdentity(for paneID: PaneContentID) -> DiffRendererIdentity? {
      try? diffPaneModels[paneID]?.currentNativeActionIdentity()
    }

    func diffDocument(for paneID: PaneContentID) -> DiffDocument? {
      diffPaneModels[paneID]?.lastSafeDocument
    }
  #endif

  func diffPanePresentationState(for paneID: PaneContentID) -> DiffPanePresentationState? {
    diffPaneModels[paneID]?.presentationState
  }
  func diffContext(for paneID: PaneContentID) -> DiffPaneContext? {
    diffPaneModels[paneID]?.context
  }
  func nativeDiffSupport(identity: DiffRendererIdentity) -> NativeDiffPaneSupport? {
    diffPaneModels[PaneContentID(identity.paneID)]?.nativeSupport(identity: identity,
      conflictStore: nativeConflictStore, allowsOwnerFilePreview: openNativeFilePreview != nil
    ) { [weak self] context, sourcePaneID, path in
      guard let open = self?.openNativeFilePreview else { return "File preview is unavailable." }
      return open(PaneContentID(identity.paneID), context, sourcePaneID, path)
    }
  }

  func refreshDiffPane(for paneID: PaneContentID) { diffPaneModels[paneID]?.refresh() }

  /// The pane header's scope menu. Its counts and commits are read when the menu opens, from the
  /// shared refreshes this pane's repository receives (or a one-shot read for a commit pane).
  func nativeDiffScope(paneID: String) -> GitDiffScopeMenu? {
    let paneID = PaneContentID(paneID)
    guard !isTerminating, let context = diffPaneModels[paneID]?.context else { return nil }
    if case .stash = context.capturedSource { return nil }
    var menu = GitDiffScopeMenu(
      selection: context.capturedSource,
      // A commit pane takes no shared refreshes: without one from another pane, no count.
      uncommittedCount: { [weak self] in
        let changed = self?.scopeRepositoryModels[context.repositoryID]?.currentSnapshot.workingTree.changedFiles
        return changed?.filter(\.isInUncommittedScope).count
      },
      commits: { [weak self] in
        if let history = self?.diffPaneModels[paneID]?.scopeHistory { return history.commits() }
        guard let model = self?.scopeRepositoryModels[context.repositoryID] else { return .loading }
        return GitDiffScopeHistory(repositoryModel: model).commits()
      },
      select: { [weak self] source in self?.selectDiffScope(source, for: paneID) })
    if case .branch(let refs) = context.capturedSource, let model = diffPaneModels[paneID] {
      menu.branch = GitBranchScopeControl(
        refs: refs, resolution: model.branchResolution, stats: nil,
        refList: { [weak model] in await model?.branchScopeRefList() },
        select: { [weak self] refs in self?.selectDiffScope(.branch(refs), for: paneID) },
        compareDirectly: { [weak model] in model?.compareBranchDirectly() })
      menu.branch?.isDirect = model.comparesBranchDirectly
    }
    return menu
  }

  @discardableResult
  func selectDiffScope(_ source: CapturedDiffSource, for paneID: PaneContentID) -> Bool {
    guard !isTerminating, let model = diffPaneModels[paneID] else { return false }
    if case .stash = model.context.capturedSource { return false }
    if case .stash = source { return false }
    guard !model.context.capturedSource.hasSameStableIdentity(as: source) else { return true }
    return sharedFields?.setDiffSource(source, for: paneID, isUserGesture: true) ?? false
  }

  func rereadCapturedDiffs() {
    for model in diffPaneModels.values { model.rereadCapturedSource() }
  }

  func readMissedCapturedDiffs() {
    for model in diffPaneModels.values { model.readMissedCapturedSource() }
  }

  func resumeDiffAfterExecutionStartup(for sourcePaneID: PaneContentID) {
    for model in diffPaneModels.values where model.context.sourcePaneContentID == sourcePaneID {
      model.resumeAfterExecutionStartup()
    }
  }

  func registerCapturedUserReadIntent(
    _ intent: CapturedDiffUserReadIntent,
    for paneID: PaneContentID
  ) {
    guard diffPaneModels[paneID] == nil else { return }
    pendingCapturedUserReadIntents[paneID] = intent
  }
  func toggleDiffPaneRail(for paneID: PaneContentID) { diffPaneModels[paneID]?.toggleFileRail() }
  func revealComposerComment(_ comment: ComposerSourceComment, for paneID: PaneContentID) {
    guard let model = diffPaneModels[paneID] else {
      pendingCommentReveals[paneID] = comment
      return
    }
    if let captured = comment.diffProvenance?.diffContext,
      captured.capturedSource.hasSameStableIdentity(as: model.context.capturedSource)
    {
      model.applyPersistedIntent(captured.replacingCapturedSource(model.context.capturedSource))
    }
    model.revealComposerComment(comment)
  }

  func activateDiffFile(_ path: String, for paneID: PaneContentID) {
    guard let model = diffPaneModels[paneID] else {
      pendingDiffFileActivations[paneID, default: []].append(path)
      return
    }
    model.activateFile(path)
  }

  func dispatchDiffPaneAction(
    _ action: DiffPaneAction,
    for paneID: PaneContentID
  ) -> DiffPaneActionResult {
    guard let model = diffPaneModels[paneID] else {
      return .unavailable(DiffPaneActionHandlers.missingRuntime())
    }
    let succeeded: Bool
    switch action {
    case .refresh:
      model.refresh()
      succeeded = true
    case .selectFile(let path):
      succeeded = model.selectFile(path, origin: .native)
    case .showUncommitted:
      succeeded = selectDiffScope(.uncommitted, for: paneID)
    case .showBranchChanges:
      // Already on Branch, it keeps the refs that were picked, as the scope menu does.
      if case .branch = model.context.capturedSource {
        succeeded = true
      } else {
        succeeded = selectDiffScope(.branch(GitBranchScopeRefs()), for: paneID)
      }
    case .toggleFileRail:
      model.toggleFileRail()
      succeeded = true
    case .toggleAllFiles:
      model.handle.toggleAllFiles()
      succeeded = true
    case .stageSelectedFile:
      succeeded = model.invokeSelectedFileAction(.stage)
    case .unstageSelectedFile:
      succeeded = model.invokeSelectedFileAction(.unstage)
    case .stageAll, .unstageAll:
      let stages = action == .stageAll
      if let message = model.startNativeStageAll(stages) {
        return .failed(
          gitMutationFailure(
            stages ? "git.diff_pane.stage_all" : "git.diff_pane.unstage_all", message))
      }
      succeeded = true
    case .revertAll(let confirmed):
      return revertAll(confirmed: confirmed, in: model)
    case .navigate(let target):
      succeeded = model.navigate(target)
    }
    return succeeded
      ? .succeeded
      : .unavailable(
        ActionUnavailable(
          reason: "The Diff action is unavailable for the current pane state.",
          diagnosticCode: "diff_action_unavailable"))
  }

  /// The first dispatch returns the confirmation prompt; the confirmed one reverts through the pane's own provider.
  private func revertAll(confirmed: Bool, in model: DiffPaneRuntimeModel) -> DiffPaneActionResult {
    let actionID: ActionID = "git.diff_pane.revert_all"
    guard let identity = try? model.currentNativeActionIdentity(),
      let support = nativeDiffSupport(identity: identity), support.canMutate
    else {
      return .unavailable(
        ActionUnavailable(
          reason: "The Diff action is unavailable for the current pane state.",
          diagnosticCode: "diff_action_unavailable"))
    }
    guard let selection = GitSidebarRevertSelection.make(context: support.context) else {
      return .failed(gitMutationFailure(actionID, GitSidebarRevertSelection.refusal))
    }
    guard confirmed else { return .requiresConfirmation(selection.prompt) }
    if let message = support.provider.revert?(support.context, selection.files) {
      return .failed(gitMutationFailure(actionID, message))
    }
    return .succeeded
  }

  func diffPaneActionAvailability(
    _ kind: DiffPaneActionKind,
    for paneID: PaneContentID
  ) -> ActionAvailability {
    guard let model = diffPaneModels[paneID], model.isActionAvailable(kind) else {
      return .unavailable(
        ActionUnavailable(
          reason: "The Diff action is unavailable for the current pane state.",
          diagnosticCode: "diff_action_unavailable"))
    }
    return .available
  }

  func consumeRendererIntent(
    _ intent: DiffRendererIntent,
    identity: DiffRendererIdentity
  ) -> Bool? {
    let paneID = PaneContentID(rawValue: identity.paneID)
    guard let model = diffPaneModels[paneID] else { return nil }
    return model.consumeRendererIntent(intent, identity: identity)
  }

  var runtimeCount: Int { runtimeStore.count }

  private func model(
    for paneID: PaneContentID,
    context: DiffPaneContext
  ) -> DiffRuntimePaneModel {
    if let existing = models[paneID] { return existing }
    guard let documentProviderFactory else {
      preconditionFailure("A fixture document provider is required for the legacy diff runtime")
    }
    let provider = documentProviderFactory(context)
    let handle = runtimeStore.prepareHandle(
      for: paneID.rawValue,
      documentProvider: provider)
    let request = DiffDocumentRequest(
      requestID: UUID().uuidString,
      paneID: paneID.rawValue,
      documentID: "diff-document:\(paneID.rawValue)",
      generation: 0
    )
    let model = DiffRuntimePaneModel(
      handle: handle,
      request: request,
      persistedRestoreState: context.rendererRestoreState
    )
    models[paneID] = model
    return model
  }

  private func diffPaneModel(
    for paneID: PaneContentID,
    context: DiffPaneContext
  ) -> DiffPaneRuntimeModel {
    let wasVisible = visibleDiffPaneIDs.contains(paneID)
    if let existing = diffPaneModels[paneID] {
      guard existing.context.repositoryID == context.repositoryID else { return existing }
      if existing.context.capturedSource.hasSameStableIdentity(as: context.capturedSource) {
        existing.applyPersistedIntent(context)
        return existing
      }
      existing.cancel()
      visibleDiffPaneIDs.remove(paneID)
    }
    guard let diffPaneRuntimeDependencies else {
      preconditionFailure("Diff runtime dependencies are unavailable")
    }
    let handle = runtimeStore.prepareHandle(
      for: paneID.rawValue,
      documentProvider: UnavailableDiffDocumentProvider())
    let model = DiffPaneRuntimeModel(
      paneContentID: paneID,
      capturedContext: context,
      handle: handle,
      initialUserReadIntent: pendingCapturedUserReadIntents.removeValue(forKey: paneID),
      dependencies: diffPaneRuntimeDependencies,
      contextDidChange: { [weak self] context in
        self?.persist(context: context, for: paneID)
      })
    if supportsComposerComments { configureComments(for: model, paneID: paneID) }
    diffPaneModels[paneID] = model
    if wasVisible { setDiffPaneVisible(true, paneID: paneID) }
    pendingDiffFileActivations.removeValue(forKey: paneID)?.forEach { model.activateFile($0) }
    if let comment = pendingCommentReveals.removeValue(forKey: paneID) {
      model.revealComposerComment(comment)
    }
    return model
  }

  func reconcileCommentSources() {
    for model in diffPaneModels.values { model.reconcileCommentSourceAvailability() }
  }

  func ownsCommentEditorKeyEquivalent(_ event: NSEvent) -> Bool {
    diffPaneModels.values.contains { $0.ownsCommentEditorKeyEquivalent(event) }
  }

  private func configureComments(for model: DiffPaneRuntimeModel, paneID: PaneContentID) {
    model.commentOwner = { [weak self, weak model] in
      guard let self, let model, !model.isClosed,
        let owner = self.workspaceStore.workspace(containingPaneContentID: paneID),
        let tabID = owner.workspaceTabID,
        let tab = owner.tabStore.tabs.first(where: { $0.id == tabID }),
        tab.paneContents.contains(where: { $0.id == paneID && $0.diffContext == model.context })
      else { return nil }
      let shared = self.sharedComments?(tabID)
      guard self.sharedComments == nil || shared != nil else { return nil }
      return DiffPaneCommentOwner(
        store: owner.tabStore, tabID: tabID, shared: shared,
        didMutate: self.refreshWorkspaceProjection)
    }
    // Not through `commentOwner`, which is nil for a pane first shown while its server is offline.
    guard let owner = workspaceStore.workspace(containingPaneContentID: paneID),
      let owningTabID = owner.workspaceTabID
    else { return }
    let token = owner.tabStore.observeComposerComments { [weak model] tabID in
      guard tabID == owningTabID else { return }
      model?.synchronizeCurrentPresentation()
    }
    model.cancelCommentObservation = { [weak store = owner.tabStore] in
      store?.removeComposerCommentObserver(token)
    }
  }

  private func setDiffPaneVisible(_ isVisible: Bool, paneID: PaneContentID) {
    guard let model = diffPaneModels[paneID] else { return }
    let wasVisible = visibleDiffPaneIDs.contains(paneID)
    guard wasVisible != isVisible else { return }
    if isVisible {
      visibleDiffPaneIDs.insert(paneID)
    } else {
      visibleDiffPaneIDs.remove(paneID)
    }
    model.setSharedVisibility(isVisible)
    if isVisible { submitSharedRefresh(for: model, trigger: .context) }
    scheduleDiffDemandReconcile()
  }

  private func scheduleDiffDemandReconcile() {
    Task { @MainActor [weak self] in
      await self?.reconcileDiffDemands()
    }
  }

  // Every new pane receipt is loaded directly by its caller, so reconciles skip
  // changes-pane catch-up; a newly installed watch still catches up.
  private func reconcileDiffDemands() async {
    guard let reconcileSharedDemands = diffPaneRuntimeDependencies?.reconcileSharedDemands else {
      return
    }
    let demands = Set(
      visibleDiffPaneIDs.compactMap { diffPaneModels[$0]?.sharedRefreshDemand }
    )
    await reconcileSharedDemands(demands, false)
  }

  func reconcileSharedDiffDemands() {
    scheduleDiffDemandReconcile()
  }

  func requestSharedRefresh(
    for paneID: PaneContentID,
    trigger: GitRepositoryRefreshTrigger
  ) -> Task<Void, Never>? {
    guard let model = diffPaneModels[paneID], model.isVisible else { return nil }
    model.prepareSharedAcquisition(trigger: trigger)
    scheduleDiffDemandReconcile()
    return submitSharedRefresh(for: model, trigger: trigger)
  }

  @discardableResult
  private func submitSharedRefresh(
    for model: DiffPaneRuntimeModel,
    trigger: GitRepositoryRefreshTrigger
  ) -> Task<Void, Never>? {
    guard let demand = model.sharedRefreshDemand,
      case .diffPane(let receipt) = demand.source,
      let submit = diffPaneRuntimeDependencies?.submitSharedRefresh
    else { return nil }
    // Capture the receipt before suspension; publication rejects a superseded acquisition.
    return Task { @MainActor in
      await submit(
        demand.repositoryID,
        GitRepositoryRefreshEffect(
          // A manual refresh also updates the scope menu's Commits; remote polls may not read HEAD.
          repositorySlices: trigger == .manual ? [.workingTree, .history] : [.workingTree],
          invalidatesActiveDiffs: true,
          triggers: [trigger],
          requestCount: 1),
        [.diffPane(receipt)]
      )
    }
  }

  func prepareForSharedMutation(
    repositoryID: GitRepositoryID,
    effect: GitRepositoryRefreshEffect
  ) async -> Set<GitDiffPaneRefreshReceipt> {
    guard effect.repositorySlices.contains(.workingTree) else { return [] }
    var preparedRequests: Set<GitDiffPaneRefreshReceipt> = []
    for model in diffPaneModels.values
    where model.isVisible && model.sharedRefreshDemand?.repositoryID == repositoryID {
      model.prepareSharedAcquisition(trigger: .mutation)
      if case .diffPane(let receipt) = model.sharedRefreshDemand?.source { preparedRequests.insert(receipt) }
    }
    await reconcileDiffDemands()
    return preparedRequests
  }

  func publishSharedRefresh(
    _ result: GitCoalescedRefreshResult,
    receipts: Set<GitRefreshConsumerReceipt>
  ) {
    let repositoryID = result.request.acquisition.repositoryID
    if let model = result.outcome?.model,
      diffPaneModels.values.contains(where: { $0.context.repositoryID == repositoryID })
    {
      scopeRepositoryModels[repositoryID] = model
    }
    if result.request.requestedSlices.contains(.stash),
      let outcome = result.outcome,
      outcome.error == nil,
      let snapshot = outcome.snapshot,
      snapshot.availability.state == .available
    {
      for model in diffPaneModels.values {
        model.acceptCapturedRepositoryRefresh(
          snapshot,
          slices: result.request.requestedSlices
        )
      }
    }
    guard result.request.requestedSlices.contains(.workingTree) else { return }
    let trigger =
      result.request.effect.triggers.contains(.mutation)
      ? GitRepositoryRefreshTrigger.mutation
      : result.request.effect.triggers.contains(.manual)
        ? .manual
        : result.request.effect.triggers.contains(.watcher) ? .watcher : .context
    for receipt in receipts {
      guard case .diffPane(let diffReceipt) = receipt else { continue }
      diffPaneModels[diffReceipt.paneContentID]?.acceptSharedRefresh(
        result.outcome,
        receipt: diffReceipt,
        slices: result.request.requestedSlices,
        trigger: trigger,
        changedPaths: result.request.effect.diffContentPaths
      )
    }
  }

  private func persist(context: DiffPaneContext, for paneID: PaneContentID) {
    guard let owner = workspaceStore.workspace(containingPaneContentID: paneID),
      let tabID = owner.workspaceTabID,
      let tab = owner.tabStore.tabs.first(where: { $0.id == tabID }),
      var pane = tab.paneContents.first(where: { $0.id == paneID }),
      let stored = pane.diffContext
    else { return }
    if context.capturedSource != stored.capturedSource {
      // Runtime refreshes can relabel a stash, but only a command can change the stored source.
      guard context.capturedSource.hasSameStableIdentity(as: stored.capturedSource) else { return }
      sharedFields?.setDiffSource(context.capturedSource, for: paneID)
    }
    let viewState = context.replacingCapturedSource(stored.capturedSource)
    guard viewState != stored else { return }
    pane.diffContext = viewState
    guard case .replaced = owner.tabStore.replacePaneContent(paneID, with: pane, in: tabID)
    else { return }
    bonsplitWorkspaceTabSurfaceRegistry?.surface(for: tabID)?.updatePaneContent(pane)
    sessionPersistenceCoordinator?.markViewStateDirty()
  }

  private func reconcile() async {
    let panes = workspaceStore.workspaces.flatMap { $0.tabStore.tabs }
      .flatMap(\.paneContents).filter { $0.kind == .diff }
    let livePaneIDs = Set(panes.map(\.id))
    for pane in panes {
      guard diffPaneModels[pane.id] != nil, let context = pane.diffContext else { continue }
      diffPaneModel(for: pane.id, context: context).load()
    }
    for paneID in Set(models.keys).subtracting(livePaneIDs) {
      models.removeValue(forKey: paneID)?.cancel()
    }
    for paneID in Set(diffPaneModels.keys).subtracting(livePaneIDs) {
      diffPaneModels.removeValue(forKey: paneID)?.cancel()
      visibleDiffPaneIDs.remove(paneID)
      pendingDiffFileActivations.removeValue(forKey: paneID)
      pendingCommentReveals.removeValue(forKey: paneID)
      pendingCapturedUserReadIntents.removeValue(forKey: paneID)
    }
    pruneScopeRepositoryModels()
    reconcileCommentSources()
    await runtimeStore.reconcile(livePaneIDs: Set(livePaneIDs.map(\.rawValue)))
    await reconcileDiffDemands()
  }

  private static func values(from hints: DiffRestoreHints) -> [String: String] {
    var values: [String: String] = [:]
    if let focused = hints.focusedTarget {
      values["focused_file"] = focused.fileID
      values["focused_hunk"] = focused.hunkID
      values["focused_line"] = focused.lineID
    }
    if let selection = hints.selection {
      values["selection_start_file"] = selection.start.fileID
      values["selection_start_line"] = selection.start.lineID
      values["selection_start_side"] = selection.start.side.rawValue
      values["selection_start_offset"] = String(selection.start.offset)
      values["selection_end_file"] = selection.end.fileID
      values["selection_end_line"] = selection.end.lineID
      values["selection_end_side"] = selection.end.side.rawValue
      values["selection_end_offset"] = String(selection.end.offset)
    }
    return values
  }
}

@MainActor
private struct DiffRuntimePaneBridge: View {
  @ObservedObject var model: DiffRuntimePaneModel
  let isVisible: Bool
  let isKeyboardFocused: Bool
  let keyboardFocusRevision: UInt64
  let claimPaneFocus: @MainActor () -> Bool

  var body: some View {
    Group {
      switch model.state {
      case .loading:
        ProgressView("Preparing Diff…")
          .font(IbudoTheme.swiftUIFont(size: 12))
      case .unavailable:
        DiffRendererUnavailableView()
      case .degraded:
        VStack(spacing: 8) {
          Text("Diff renderer is unavailable.")
          Button(action: model.retry) { Text("Retry").font(IbudoTheme.swiftUIFont(size: 12)) }
        }
        .font(IbudoTheme.swiftUIFont(size: 12))
      case .ready, .recovering:
        DiffRendererNativeHost(
          runtimeView: model.hostView,
          isVisible: isVisible,
          isKeyboardFocused: isKeyboardFocused,
          keyboardFocusRevision: keyboardFocusRevision,
          claimPaneFocus: claimPaneFocus,
          setRuntimeVisible: model.handle.setVisible,
          focusRuntime: { _ = model.handle.reverifyFocus() },
          attachmentDidChange: model.handle.attachmentDidChange
        )
      }
    }
    .onAppear { model.handle.setVisible(isVisible) }
    .onDisappear { model.handle.setVisible(false) }
  }
}

@MainActor
enum DiffPaneRuntimeSurface: Equatable {
  case loading
  case renderer
  case degraded

  init(presentationState: DiffPanePresentationState) {
    switch presentationState {
    case .loading:
      self = .loading
    case .degraded:
      self = .degraded
    case .clean, .ready, .refreshing, .pending, .unavailable, .failure:
      self = .renderer
    }
  }
}

@MainActor
private struct DiffPaneRuntimeBridge: View {
  @ObservedObject var model: DiffPaneRuntimeModel
  let isVisible: Bool
  let isKeyboardFocused: Bool
  let keyboardFocusRevision: UInt64
  let setRuntimeVisible: @MainActor (Bool) -> Void
  let claimPaneFocus: @MainActor () -> Bool

  var body: some View {
    Group {
      switch DiffPaneRuntimeSurface(presentationState: model.presentationState) {
      case .loading:
        ProgressView("Preparing Diff…")
          .font(IbudoTheme.swiftUIFont(size: 12))
      case .degraded:
        VStack(spacing: 8) {
          Text("Diff renderer is unavailable.")
          Button(action: model.retry) { Text("Retry").font(IbudoTheme.swiftUIFont(size: 12)) }
        }
        .font(IbudoTheme.swiftUIFont(size: 12))
      case .renderer:
        DiffRendererNativeHost(
          runtimeView: model.hostView,
          isVisible: isVisible,
          isKeyboardFocused: isKeyboardFocused,
          keyboardFocusRevision: keyboardFocusRevision,
          claimPaneFocus: claimPaneFocus,
          setRuntimeVisible: model.handle.setVisible,
          focusRuntime: { _ = model.handle.reverifyFocus() },
          attachmentDidChange: model.handle.attachmentDidChange)
      }
    }
    .onAppear {
      model.handle.setVisible(isVisible)
      setRuntimeVisible(isVisible)
    }
    .onDisappear {
      model.handle.setVisible(false)
      setRuntimeVisible(false)
    }
  }
}

private struct DiffRendererUnavailableView: View {
  var body: some View {
    ThemedUnavailableView(
      "Diff Unavailable",
      systemImage: "arrow.left.arrow.right",
      description: "Repository diff content will be provided by the next Git workflow."
    )
  }
}

extension IbudoRuntime {
  func diffPaneActionAvailability(
    _ kind: DiffPaneActionKind,
    paneID: PaneContentID
  ) -> ActionAvailability {
    diffRuntimeCoordinator.diffPaneActionAvailability(kind, for: paneID)
  }

  func dispatchDiffPaneAction(
    _ action: DiffPaneAction,
    paneID: PaneContentID
  ) -> DiffPaneActionResult {
    diffRuntimeCoordinator.dispatchDiffPaneAction(action, for: paneID)
  }

  func consumeDiffRendererIntent(
    _ intent: DiffRendererIntent,
    identity: DiffRendererIdentity
  ) -> Bool? {
    diffRuntimeCoordinator.consumeRendererIntent(intent, identity: identity)
  }

  func diffPaneContentRenderer() -> (PaneContentRenderRequest) -> AnyView {
    diffRuntimeCoordinator.paneContentRenderer { [weak self] paneID in
      guard let self else { return false }
      let result = focusPaneKeyboardOwner(
        paneID,
        context: currentActionContext(),
        reason: .paneFocusAction
      )
      if case .succeeded = result { return true }
      return false
    }
  }

  func releaseDiffRuntime(for paneID: PaneContentID) {
    diffRuntimeCoordinator.releaseRuntime(for: paneID)
  }

  func scheduleDiffRuntimeReconcile() {
    diffRuntimeCoordinator.scheduleReconcile()
  }
}
