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
  private let persistedRestoreState: ChangesPaneRendererRestoreState
  private var loadTask: Task<Void, Never>?
  private var retryTask: Task<Void, Never>?
  private var retryOperationID: UUID?
  private var stateObservation: DiffRendererRuntimeStateObservation?

  init(
    handle: DiffRendererRuntimeHandle,
    request: DiffDocumentRequest,
    persistedRestoreState: ChangesPaneRendererRestoreState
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
      case .recovering:
        self.hostView = handle.hostView
        self.state = .recovering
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
final class DiffRuntimeCoordinator: ChangesPaneSharedRefreshRuntime {
  typealias DocumentProviderFactory =
    @MainActor (ChangesPaneContext) -> any DiffDocumentProviding

  private let workspaceStore: WorkspaceStore
  private let runtimeStore: DiffRendererRuntimeStore
  private let documentProviderFactory: DocumentProviderFactory?
  private let changesRuntimeDependencies: ChangesPaneRuntimeDependencies?
  private let sessionPersistenceCoordinator: SessionPersistenceCoordinator?
  private let bonsplitWorkspaceTabSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry?
  private var models: [PaneContentID: DiffRuntimePaneModel] = [:]
  weak var nativeConflictStore: GitFocusedRepoRuntimeStore?
  var sshProfileDisplayName: (UUID) -> String? = { _ in nil }
  var openNativeFilePreview: (@MainActor (PaneContentID, ChangesPaneContext, PaneContentID, String) -> String?)?
  private var changesModels: [PaneContentID: ChangesPaneRuntimeModel] = [:]
  /// The latest shared refresh of each repository an open changes pane shows; the scope menu reads it.
  private var scopeRepositoryModels: [GitRepositoryID: GitRepositoryStoreModel] = [:]
  private var visibleChangesPaneIDs: Set<PaneContentID> = []
  private var pendingChangesFileActivations: [PaneContentID: [String]] = [:]
  private var pendingCommentReveals: [PaneContentID: ComposerSourceComment] = [:]
  private var pendingCapturedUserReadIntents: [PaneContentID: CapturedChangesUserReadIntent] = [:]
  private var isTerminating = false
  var sharedComments: ((WorkspaceTabID) -> SharedComposerComments?)?
  private let supportsComposerComments: Bool
  private let refreshWorkspaceProjection: @MainActor () -> Void

  init(
    workspaceStore: WorkspaceStore,
    runtimeStore: DiffRendererRuntimeStore,
    documentProviderFactory: DocumentProviderFactory?,
    changesRuntimeDependencies: ChangesPaneRuntimeDependencies? = nil,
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
    self.changesRuntimeDependencies = changesRuntimeDependencies
    self.sessionPersistenceCoordinator = sessionPersistenceCoordinator
    self.bonsplitWorkspaceTabSurfaceRegistry = bonsplitWorkspaceTabSurfaceRegistry
    changesRuntimeDependencies?.sharedRefreshBridge?.bind(self)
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
      guard let self, let context = request.paneContent.changesContext else {
        return AnyView(DiffRendererUnavailableView())
      }
      guard !self.isTerminating else { return AnyView(DiffRendererUnavailableView()) }
      if self.documentProviderFactory == nil, self.changesRuntimeDependencies != nil {
        let model = self.changesModel(for: request.paneContentID, context: context)
        model.handle.setPaneFocusClaim { claimPaneFocus(request.paneContentID) }
        model.handle.setVisible(request.isVisible)
        self.setChangesPaneVisible(request.isVisible, paneID: request.paneContentID)
        model.load()
        return AnyView(
          ChangesRuntimePaneBridge(
            model: model,
            isVisible: request.isVisible,
            isKeyboardFocused: request.isKeyboardFocused,
            keyboardFocusRevision: request.keyboardFocusRevision,
            setRuntimeVisible: { [weak self] isVisible in
              self?.setChangesPaneVisible(isVisible, paneID: request.paneContentID)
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
    changesModels.removeValue(forKey: paneID)?.cancel()
    visibleChangesPaneIDs.remove(paneID)
    scheduleChangesDemandReconcile()
    pendingCommentReveals.removeValue(forKey: paneID)
    pendingChangesFileActivations.removeValue(forKey: paneID)
    pendingCapturedUserReadIntents.removeValue(forKey: paneID)
    pruneScopeRepositoryModels()
    Task { @MainActor in await runtimeStore.releaseHandle(for: paneID.rawValue) }
  }

  private func pruneScopeRepositoryModels() {
    let shownRepositories = Set(changesModels.values.map(\.context.repositoryID))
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
    changesModels.values.forEach { $0.cancel() }
    changesModels.removeAll()
    scopeRepositoryModels.removeAll()
    visibleChangesPaneIDs.removeAll()
    pendingChangesFileActivations.removeAll()
    pendingCommentReveals.removeAll()
    await reconcileChangesDemands()
    await runtimeStore.releaseAll()
  }

  func commitRestoreHints() async {
    let handles = models.mapValues(\.handle).merging(
      changesModels.mapValues(\.handle), uniquingKeysWith: { current, _ in current })
    for (paneID, handle) in handles {
      guard let hints = await handle.validatedRestoreHints(),
        let owner = workspaceStore.workspace(containingPaneContentID: paneID),
        let tabID = owner.workspaceTabID,
        let tab = owner.tabStore.tabs.first(where: { $0.id == tabID }),
        let pane = tab.paneContents.first(where: { $0.id == paneID }),
        let context = pane.changesContext
      else { continue }
      var updatedPane = pane
      updatedPane.changesContext = context.replacingRendererRestoreState(
        ChangesPaneRendererRestoreState(values: Self.values(from: hints)))
      guard
        case .replaced = owner.tabStore.replacePaneContent(
          paneID, with: updatedPane, in: tabID)
      else { continue }
      bonsplitWorkspaceTabSurfaceRegistry?.surface(for: tabID)?.updatePaneContent(updatedPane)
    }
  }

  func beginTermination() {
    guard !isTerminating else { return }
    isTerminating = true
    models.values.forEach { $0.cancel() }
    changesModels.values.forEach { $0.cancel() }
    visibleChangesPaneIDs.removeAll()
    pendingChangesFileActivations.removeAll()
    pendingCommentReveals.removeAll()
    scheduleChangesDemandReconcile()
  }

  func state(for paneID: PaneContentID) -> DiffRuntimePaneModel.State? {
    if let state = models[paneID]?.state { return state }
    guard let state = changesModels[paneID]?.presentationState else { return nil }
    switch state {
    case .loading: return .loading
    case .unavailable: return .unavailable
    case .degraded: return .degraded
    case .clean, .ready, .refreshing, .pending, .failure: return .ready
    }
  }

  #if DEBUG
    func changesNativeActionIdentity(for paneID: PaneContentID) -> DiffRendererIdentity? {
      try? changesModels[paneID]?.currentNativeActionIdentity()
    }

    func changesDocument(for paneID: PaneContentID) -> DiffDocument? {
      changesModels[paneID]?.lastSafeDocument
    }
  #endif

  func changesPresentationState(for paneID: PaneContentID) -> ChangesPanePresentationState? {
    changesModels[paneID]?.presentationState
  }
  func changesContext(for paneID: PaneContentID) -> ChangesPaneContext? {
    changesModels[paneID]?.context
  }
  func nativeChangesConnection(paneID: String) -> (label: String, tooltip: String)? {
    guard let context = changesModels[PaneContentID(paneID)]?.context,
      let label = BonsplitWorkspaceTabSurface.changesConnectionLabel(for: context, profileDisplayName: sshProfileDisplayName)
    else { return nil }
    return (label, label + "\n" + context.repositoryID.root)
  }

  func nativeChangesSupport(identity: DiffRendererIdentity) -> NativeChangesPaneSupport? {
    changesModels[PaneContentID(identity.paneID)]?.nativeSupport(identity: identity,
      connectionLabel: nativeChangesConnection(paneID: identity.paneID)?.label,
      conflictStore: nativeConflictStore, allowsOwnerFilePreview: openNativeFilePreview != nil
    ) { [weak self] context, sourcePaneID, path in
      guard let open = self?.openNativeFilePreview else { return "File preview is unavailable." }
      return open(PaneContentID(identity.paneID), context, sourcePaneID, path)
    }
  }

  func refreshChangesPane(for paneID: PaneContentID) { changesModels[paneID]?.refresh() }

  /// The pane header's scope menu. Its counts and commits are read when the menu opens, from the
  /// shared refreshes this pane's repository receives (or a one-shot read for a commit pane).
  func nativeChangesScope(paneID: String) -> GitDiffScopeMenu? {
    let paneID = PaneContentID(paneID)
    guard !isTerminating, let context = changesModels[paneID]?.context else { return nil }
    if case .stash = context.capturedSource { return nil }
    var menu = GitDiffScopeMenu(
      selection: context.capturedSource,
      // A commit pane takes no shared refreshes: without one from another pane, no count.
      uncommittedCount: { [weak self] in
        let changed = self?.scopeRepositoryModels[context.repositoryID]?.currentSnapshot.workingTree.changedFiles
        return changed?.filter(\.isInUncommittedScope).count
      },
      commits: { [weak self] in
        if let history = self?.changesModels[paneID]?.scopeHistory { return history.commits() }
        guard let model = self?.scopeRepositoryModels[context.repositoryID] else { return .loading }
        return GitDiffScopeHistory(repositoryModel: model).commits()
      },
      select: { [weak self] source in self?.selectChangesScope(source, for: paneID) })
    if case .branch(let refs) = context.capturedSource, let model = changesModels[paneID] {
      menu.branch = GitBranchScopeControl(
        refs: refs, resolution: model.branchResolution, stats: nil,
        refList: { [weak model] in await model?.branchScopeRefList() },
        select: { [weak self] refs in self?.selectChangesScope(.branch(refs), for: paneID) },
        compareDirectly: { [weak model] in model?.compareBranchDirectly() })
      menu.branch?.isDirect = model.comparesBranchDirectly
    }
    return menu
  }

  /// Switches a pane between scopes (or a branch pane between refs) in place. The pane keeps its renderer;
  /// its runtime model is replaced because every cached snapshot belongs to the old source.
  @discardableResult
  func selectChangesScope(_ source: CapturedDiffSource, for paneID: PaneContentID) -> Bool {
    guard !isTerminating, let model = changesModels[paneID] else { return false }
    if case .stash = model.context.capturedSource { return false }
    if case .stash = source { return false }
    guard !model.context.capturedSource.hasSameStableIdentity(as: source) else { return true }
    let context = model.context.replacingCapturedSource(source).replacingSelectedFile(nil)
      .replacingRendererRestoreState(ChangesPaneRendererRestoreState())
    model.cancel()
    changesModels.removeValue(forKey: paneID)
    let wasVisible = visibleChangesPaneIDs.remove(paneID) != nil
    persist(context: context, for: paneID)
    let replacement = changesModel(for: paneID, context: context)
    replacement.load()
    if wasVisible { setChangesPaneVisible(true, paneID: paneID) }
    scheduleChangesDemandReconcile()
    return true
  }

  func resumeChangesAfterExecutionStartup(for sourcePaneID: PaneContentID) {
    for model in changesModels.values where model.context.sourcePaneContentID == sourcePaneID {
      model.resumeAfterExecutionStartup()
    }
  }

  func registerCapturedUserReadIntent(
    _ intent: CapturedChangesUserReadIntent,
    for paneID: PaneContentID
  ) {
    guard changesModels[paneID] == nil else { return }
    pendingCapturedUserReadIntents[paneID] = intent
  }
  func toggleChangesPaneRail(for paneID: PaneContentID) { changesModels[paneID]?.toggleFileRail() }
  func revealComposerComment(_ comment: ComposerSourceComment, for paneID: PaneContentID) {
    guard let model = changesModels[paneID] else {
      pendingCommentReveals[paneID] = comment
      return
    }
    if let captured = comment.diffProvenance?.changesContext {
      model.applyPersistedIntent(captured)
    }
    model.revealComposerComment(comment)
  }

  func activateChangesFile(_ path: String, for paneID: PaneContentID) {
    guard let model = changesModels[paneID] else {
      pendingChangesFileActivations[paneID, default: []].append(path)
      return
    }
    model.activateFile(path)
  }

  func dispatchChangesPaneAction(
    _ action: ChangesPaneAction,
    for paneID: PaneContentID
  ) -> ChangesPaneActionResult {
    guard let model = changesModels[paneID] else {
      return .unavailable(ChangesPaneActionHandlers.missingRuntime())
    }
    let succeeded: Bool
    switch action {
    case .refresh:
      model.refresh()
      succeeded = true
    case .selectFile(let path):
      succeeded = model.selectFile(path, origin: .native)
    case .showUncommitted:
      succeeded = selectChangesScope(.uncommitted, for: paneID)
    case .toggleFileRail:
      model.toggleFileRail()
      succeeded = true
    case .stageSelectedFile:
      succeeded = model.invokeSelectedFileAction(.stage)
    case .unstageSelectedFile:
      succeeded = model.invokeSelectedFileAction(.unstage)
    case .navigate(let target):
      succeeded = model.navigate(target)
    }
    return succeeded
      ? .succeeded
      : .unavailable(
        ActionUnavailable(
          reason: "The Changes action is unavailable for the current pane state.",
          diagnosticCode: "changes_action_unavailable"))
  }

  func changesPaneActionAvailability(
    _ kind: ChangesPaneActionKind,
    for paneID: PaneContentID
  ) -> ActionAvailability {
    guard let model = changesModels[paneID], model.isActionAvailable(kind) else {
      return .unavailable(
        ActionUnavailable(
          reason: "The Changes action is unavailable for the current pane state.",
          diagnosticCode: "changes_action_unavailable"))
    }
    return .available
  }

  func consumeRendererIntent(
    _ intent: DiffRendererIntent,
    identity: DiffRendererIdentity
  ) -> Bool? {
    let paneID = PaneContentID(rawValue: identity.paneID)
    guard let model = changesModels[paneID] else { return nil }
    return model.consumeRendererIntent(intent, identity: identity)
  }

  var runtimeCount: Int { runtimeStore.count }

  private func model(
    for paneID: PaneContentID,
    context: ChangesPaneContext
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

  private func changesModel(
    for paneID: PaneContentID,
    context: ChangesPaneContext
  ) -> ChangesPaneRuntimeModel {
    if let existing = changesModels[paneID] {
      existing.applyPersistedIntent(context)
      return existing
    }
    guard let changesRuntimeDependencies else {
      preconditionFailure("Changes runtime dependencies are unavailable")
    }
    let handle = runtimeStore.prepareHandle(
      for: paneID.rawValue,
      documentProvider: UnavailableDiffDocumentProvider())
    let model = ChangesPaneRuntimeModel(
      paneContentID: paneID,
      capturedContext: context,
      handle: handle,
      initialUserReadIntent: pendingCapturedUserReadIntents.removeValue(forKey: paneID),
      dependencies: changesRuntimeDependencies,
      contextDidChange: { [weak self] context in
        self?.persist(context: context, for: paneID)
      })
    if supportsComposerComments { configureComments(for: model, paneID: paneID) }
    changesModels[paneID] = model
    pendingChangesFileActivations.removeValue(forKey: paneID)?.forEach { model.activateFile($0) }
    if let comment = pendingCommentReveals.removeValue(forKey: paneID) {
      model.revealComposerComment(comment)
    }
    return model
  }

  func reconcileCommentSources() {
    for model in changesModels.values { model.reconcileCommentSourceAvailability() }
  }

  func ownsCommentEditorKeyEquivalent(_ event: NSEvent) -> Bool {
    changesModels.values.contains { $0.ownsCommentEditorKeyEquivalent(event) }
  }

  private func configureComments(for model: ChangesPaneRuntimeModel, paneID: PaneContentID) {
    model.commentOwner = { [weak self, weak model] in
      guard let self, let model, !model.isClosed,
        let owner = self.workspaceStore.workspace(containingPaneContentID: paneID),
        let tabID = owner.workspaceTabID,
        let tab = owner.tabStore.tabs.first(where: { $0.id == tabID }),
        tab.paneContents.contains(where: { $0.id == paneID && $0.changesContext == model.context })
      else { return nil }
      let shared = self.sharedComments?(tabID)
      guard self.sharedComments == nil || shared != nil else { return nil }
      return ChangesPaneCommentOwner(
        store: owner.tabStore, tabID: tabID, shared: shared,
        didMutate: self.refreshWorkspaceProjection)
    }
    guard let owner = model.commentOwner() else { return }
    let owningTabID = owner.tabID
    let token = owner.store.observeComposerComments { [weak model] tabID in
      guard tabID == owningTabID else { return }
      model?.synchronizeCurrentPresentation()
    }
    model.cancelCommentObservation = { [weak store = owner.store] in
      store?.removeComposerCommentObserver(token)
    }
  }

  private func setChangesPaneVisible(_ isVisible: Bool, paneID: PaneContentID) {
    guard let model = changesModels[paneID] else { return }
    let wasVisible = visibleChangesPaneIDs.contains(paneID)
    guard wasVisible != isVisible else { return }
    if isVisible {
      visibleChangesPaneIDs.insert(paneID)
    } else {
      visibleChangesPaneIDs.remove(paneID)
    }
    model.setSharedVisibility(isVisible)
    if isVisible { submitSharedRefresh(for: model, trigger: .context) }
    scheduleChangesDemandReconcile()
  }

  private func scheduleChangesDemandReconcile() {
    Task { @MainActor [weak self] in
      await self?.reconcileChangesDemands()
    }
  }

  // Every new pane receipt is loaded directly by its caller, so reconciles skip
  // changes-pane catch-up; a newly installed watch still catches up.
  private func reconcileChangesDemands() async {
    guard let reconcileSharedDemands = changesRuntimeDependencies?.reconcileSharedDemands else {
      return
    }
    let demands = Set(
      visibleChangesPaneIDs.compactMap { changesModels[$0]?.sharedRefreshDemand }
    )
    await reconcileSharedDemands(demands, false)
  }

  func reconcileSharedChangesDemands() {
    scheduleChangesDemandReconcile()
  }

  func requestSharedRefresh(
    for paneID: PaneContentID,
    trigger: GitRepositoryRefreshTrigger
  ) -> Task<Void, Never>? {
    guard let model = changesModels[paneID], model.isVisible else { return nil }
    model.prepareSharedAcquisition(trigger: trigger)
    scheduleChangesDemandReconcile()
    return submitSharedRefresh(for: model, trigger: trigger)
  }

  @discardableResult
  private func submitSharedRefresh(
    for model: ChangesPaneRuntimeModel,
    trigger: GitRepositoryRefreshTrigger
  ) -> Task<Void, Never>? {
    guard let demand = model.sharedRefreshDemand,
      case .changesPane(let receipt) = demand.source,
      let submit = changesRuntimeDependencies?.submitSharedRefresh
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
        [.changesPane(receipt)]
      )
    }
  }

  func prepareForSharedMutation(
    repositoryID: GitRepositoryID,
    effect: GitRepositoryRefreshEffect
  ) async -> Set<GitChangesPaneRefreshReceipt> {
    guard effect.repositorySlices.contains(.workingTree) else { return [] }
    var preparedRequests: Set<GitChangesPaneRefreshReceipt> = []
    for model in changesModels.values
    where model.isVisible && model.sharedRefreshDemand?.repositoryID == repositoryID {
      model.prepareSharedAcquisition(trigger: .mutation)
      if case .changesPane(let receipt) = model.sharedRefreshDemand?.source { preparedRequests.insert(receipt) }
    }
    await reconcileChangesDemands()
    return preparedRequests
  }

  func publishSharedRefresh(
    _ result: GitCoalescedRefreshResult,
    receipts: Set<GitRefreshConsumerReceipt>
  ) {
    let repositoryID = result.request.acquisition.repositoryID
    if let model = result.outcome?.model,
      changesModels.values.contains(where: { $0.context.repositoryID == repositoryID })
    {
      scopeRepositoryModels[repositoryID] = model
    }
    if result.request.requestedSlices.contains(.stash),
      let outcome = result.outcome,
      outcome.error == nil,
      let snapshot = outcome.snapshot,
      snapshot.availability.state == .available
    {
      for model in changesModels.values {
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
      guard case .changesPane(let changesReceipt) = receipt else { continue }
      changesModels[changesReceipt.paneContentID]?.acceptSharedRefresh(
        result.outcome,
        receipt: changesReceipt,
        slices: result.request.requestedSlices,
        trigger: trigger
      )
    }
  }

  private func persist(context: ChangesPaneContext, for paneID: PaneContentID) {
    guard let owner = workspaceStore.workspace(containingPaneContentID: paneID),
      let tabID = owner.workspaceTabID,
      let tab = owner.tabStore.tabs.first(where: { $0.id == tabID }),
      var pane = tab.paneContents.first(where: { $0.id == paneID })
    else { return }
    pane.changesContext = context
    guard case .replaced = owner.tabStore.replacePaneContent(paneID, with: pane, in: tabID)
    else { return }
    bonsplitWorkspaceTabSurfaceRegistry?.surface(for: tabID)?.updatePaneContent(pane)
    sessionPersistenceCoordinator?.scheduleDebouncedWrite(reason: "changes.intent")
  }

  private func reconcile() async {
    let livePaneIDs = Set(
      workspaceStore.workspaces.flatMap { workspace in
        workspace.tabStore.tabs.flatMap { tab in
          tab.paneContents.compactMap { pane in
            pane.kind == .changes ? pane.id : nil
          }
        }
      })
    for paneID in Set(models.keys).subtracting(livePaneIDs) {
      models.removeValue(forKey: paneID)?.cancel()
    }
    for paneID in Set(changesModels.keys).subtracting(livePaneIDs) {
      changesModels.removeValue(forKey: paneID)?.cancel()
      visibleChangesPaneIDs.remove(paneID)
      pendingChangesFileActivations.removeValue(forKey: paneID)
      pendingCommentReveals.removeValue(forKey: paneID)
      pendingCapturedUserReadIntents.removeValue(forKey: paneID)
    }
    pruneScopeRepositoryModels()
    reconcileCommentSources()
    await reconcileChangesDemands()
    await runtimeStore.reconcile(livePaneIDs: Set(livePaneIDs.map(\.rawValue)))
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
        ProgressView("Preparing Changes…")
          .font(IbudoTheme.swiftUIFont(size: 12))
      case .unavailable:
        DiffRendererUnavailableView()
      case .degraded:
        VStack(spacing: 8) {
          Text("Changes renderer is unavailable.")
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
enum ChangesPaneRuntimeSurface: Equatable {
  case loading
  case renderer
  case degraded

  init(presentationState: ChangesPanePresentationState) {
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
private struct ChangesRuntimePaneBridge: View {
  @ObservedObject var model: ChangesPaneRuntimeModel
  let isVisible: Bool
  let isKeyboardFocused: Bool
  let keyboardFocusRevision: UInt64
  let setRuntimeVisible: @MainActor (Bool) -> Void
  let claimPaneFocus: @MainActor () -> Bool

  var body: some View {
    Group {
      switch ChangesPaneRuntimeSurface(presentationState: model.presentationState) {
      case .loading:
        ProgressView("Preparing Changes…")
          .font(IbudoTheme.swiftUIFont(size: 12))
      case .degraded:
        VStack(spacing: 8) {
          Text("Changes renderer is unavailable.")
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
    ContentUnavailableView(
      "Changes Unavailable",
      systemImage: "arrow.left.arrow.right",
      description: Text("Repository diff content will be provided by the next Git workflow.")
    )
    .font(IbudoTheme.swiftUIFont(size: 12))
  }
}

extension IbudoRuntime {
  func changesPaneActionAvailability(
    _ kind: ChangesPaneActionKind,
    paneID: PaneContentID
  ) -> ActionAvailability {
    diffRuntimeCoordinator.changesPaneActionAvailability(kind, for: paneID)
  }

  func dispatchChangesPaneAction(
    _ action: ChangesPaneAction,
    paneID: PaneContentID
  ) -> ChangesPaneActionResult {
    diffRuntimeCoordinator.dispatchChangesPaneAction(action, for: paneID)
  }

  func consumeChangesRendererIntent(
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
