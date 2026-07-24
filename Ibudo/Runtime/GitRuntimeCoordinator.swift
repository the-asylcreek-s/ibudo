import Bonsplit
import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage

@MainActor
final class GitRuntimeCoordinator {
  private let workspaceStore: WorkspaceStore
  private let gitFocusedRepoRuntimeStore: GitFocusedRepoRuntimeStore
  private let refreshCoordinator: GitRefreshCoordinator
  private let bonsplitWorkspaceTabSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry
  private let runtimeTraceRecorder: RuntimeTraceRecorder
  private let activityEventStore: ActivityEventStore

  init(
    workspaceStore: WorkspaceStore,
    gitFocusedRepoRuntimeStore: GitFocusedRepoRuntimeStore,
    refreshCoordinator: GitRefreshCoordinator,
    bonsplitWorkspaceTabSurfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry,
    runtimeTraceRecorder: RuntimeTraceRecorder,
    activityEventStore: ActivityEventStore
  ) {
    self.workspaceStore = workspaceStore
    self.gitFocusedRepoRuntimeStore = gitFocusedRepoRuntimeStore
    self.refreshCoordinator = refreshCoordinator
    self.bonsplitWorkspaceTabSurfaceRegistry = bonsplitWorkspaceTabSurfaceRegistry
    self.runtimeTraceRecorder = runtimeTraceRecorder
    self.activityEventStore = activityEventStore
  }

  func actionContextWithRepoContext(
    _ actionContext: ActionContextSnapshot
  ) -> ActionContextSnapshot {
    var updated = actionContext
    updated.repo = repoActionContext(for: actionContext.workspaceTab?.id, matching: actionContext)
    return updated
  }

  private func resolvedContext(
    for tabID: WorkspaceTabID?,
    matching actionContext: ActionContextSnapshot
  ) -> GitFocusedRepoContext? {
    guard
      let tabID,
      let context = gitFocusedRepoRuntimeStore.model(for: tabID)?.state.resolvedContext,
      gitContext(context, matches: actionContext)
    else {
      return nil
    }
    return context
  }

  private func repoActionContext(
    for tabID: WorkspaceTabID?,
    matching actionContext: ActionContextSnapshot
  ) -> RepoActionContext? {
    guard let context = resolvedContext(for: tabID, matching: actionContext) else {
      return nil
    }
    return RepoActionContext(
      root: context.repoRoot,
      branch: context.snapshot?.branch.currentName,
      hasStagedChanges: context.snapshot?.workingTree.hasStagedChanges ?? false,
      hasUnstagedChanges: context.snapshot?.workingTree.hasUnstagedChanges ?? false,
      selectedTarget: nil
    )
  }

  private func gitContext(
    _ context: GitFocusedRepoContext,
    matches actionContext: ActionContextSnapshot
  ) -> Bool {
    guard
      actionContext.workspace?.id == context.workspaceID,
      actionContext.workspaceTab?.id == context.workspaceTabID,
      let pane = actionContext.lastTerminalLikePane,
      pane.id == context.sourcePaneContentID,
      let resolved = pane.resolvedTerminalContext,
      resolved.workspaceID == context.workspaceID,
      resolved.workspaceTabID == context.workspaceTabID,
      resolved.paneContentID == context.sourcePaneContentID,
      resolved.paneKind != .sshTerminal,
      resolved.remoteCWD == nil,
      resolved.localCWD == context.localCWD,
      resolved.cwdSource == context.cwdSource,
      resolved.providerGeneration == context.terminalProviderGeneration
    else {
      return false
    }
    return true
  }

  func reconcileFocusedRepoRuntime(context: ActionContextSnapshot) async {
    let didResolveNewContext = await gitFocusedRepoRuntimeStore.reconcileSelectedTab(
      context: context,
      liveTabIDs: Set(workspaceStore.workspaces.flatMap { $0.tabStore.tabs.map(\.id) })
    )
    guard gitFocusedRepoRuntimeStore.usesCoordinatedRefresh else {
      return
    }
    var demands: Set<GitRepositoryDemand> = []
    let sidebarDemand = gitFocusedRepoRuntimeStore.sidebarDemand(context: context)
    if let sidebar = sidebarDemand {
      demands.insert(sidebar)
    }
    var presentedSlices: [GitRepositoryID: Set<GitRepositoryRefreshSlice>] = [:]
    for demand in demands {
      switch demand.source {
      case .sidebar:
        presentedSlices[demand.repositoryID, default: []].formUnion(
          gitFocusedRepoRuntimeStore.sidebarPresentedSlices(context: context)
        )
      case .changesPane:
        break
      }
    }
    await refreshCoordinator.reconcileSidebarDemands(
      demands,
      presentedSlices: presentedSlices
    )
    if didResolveNewContext, sidebarDemand == nil,
      let oneShot = gitFocusedRepoRuntimeStore.sidebarDemand(
        context: context,
        requiresVisiblePanel: false
      ),
      case .sidebar(let receipt) = oneShot.source
    {
      await refreshCoordinator.submitImmediate(
        repositoryID: oneShot.repositoryID,
        trigger: .context,
        slices: [.workingTree],
        consumerReceipts: [.sidebar(receipt)]
      )
    }
  }

  func stopRefreshRuntime() async {
    await refreshCoordinator.stop()
  }

  #if DEBUG
    func terminalReceiptPartition(
      _ receipts: Set<GitRefreshConsumerReceipt>,
      repositoryID: GitRepositoryID
    ) -> GitRefreshTerminalReceiptPartition {
      refreshCoordinator.terminalReceiptPartition(receipts, repositoryID: repositoryID)
    }
  #endif

  func scheduleFocusedRepoRuntimeReconcile(
    currentActionContext: @escaping @MainActor () -> ActionContextSnapshot
  ) {
    Task { @MainActor in
      await reconcileFocusedRepoRuntime(context: currentActionContext())
    }
  }

  func openChangesPaneFromFocusedContext(
    actionContext: ActionContextSnapshot,
    selectedFile: String?,
    tabStore: @MainActor (WorkspaceTabID) -> WorkspaceTabStore?,
    focusPane: @MainActor (PaneContentID, WorkspaceTabID, ActionContextSnapshot) -> Void,
    activateFile: @MainActor (PaneContentID, String) -> Void = { _, _ in }
  ) -> GitActionResult {
    guard
      let workspaceTabID = actionContext.workspaceTab?.id,
      let resolvedContext = resolvedContext(for: workspaceTabID, matching: actionContext),
      let workspaceTabStore = tabStore(workspaceTabID)
    else {
      recordChangesPaneCaptureUnavailable(actionContext: actionContext)
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    }
    let unstagedFileCount =
      resolvedContext.snapshot?.workingTree.changedFiles.filter {
        $0.unstagedState != .none || $0.partiallyStaged
      }.count ?? 0
    let changesContext = ChangesPaneContext(
      repoRoot: resolvedContext.repoRoot,
      repositoryID: resolvedContext.repositoryID,
      sourceWorkspaceID: resolvedContext.workspaceID,
      sourceWorkspaceTabID: resolvedContext.workspaceTabID,
      sourcePaneContentID: resolvedContext.sourcePaneContentID,
      selectedFile: selectedFile,
      fileRailState: .initial(fileCount: unstagedFileCount)
    )
    switch createOrFocusChangesPane(
      context: changesContext,
      in: workspaceTabID,
      tabStore: workspaceTabStore
    ) {
    case .created(let paneID), .focusedExisting(let paneID):
      focusPane(paneID, workspaceTabID, actionContext)
      if let selectedFile { activateFile(paneID, selectedFile) }
      recordChangesPaneCaptureSucceeded(resolvedContext: resolvedContext)
      return .succeeded
    case .invalidContext:
      recordChangesPaneCaptureUnavailable(actionContext: actionContext)
      return .unavailable(GitActionHandlers.missingResolvedRepo())
    case .tabNotFound:
      let unavailable = ActionUnavailable(
        reason: "The Git workspace tab is no longer available.",
        diagnosticCode: "git_workspace_tab_missing"
      )
      recordChangesPaneCaptureUnavailable(
        actionContext: actionContext,
        resolvedContext: resolvedContext,
        unavailable: unavailable
      )
      return .unavailable(unavailable)
    case .layoutRejected(let reason):
      let failure = ActionDispatchFailure(
        message: "Changes pane could not be opened.",
        diagnostic: ActionDispatchDiagnostic(
          actionID: "git.open_changes",
          domain: .git,
          severity: .error,
          recovery: .needsUserAction,
          message: "Changes pane could not be opened.",
          diagnosticCode: reason
        )
      )
      recordChangesPaneCaptureFailed(
        failure,
        actionContext: actionContext,
        resolvedContext: resolvedContext
      )
      return .failed(failure)
    }
  }

  private func createOrFocusChangesPane(
    context changesContext: ChangesPaneContext,
    in workspaceTabID: WorkspaceTabID,
    tabStore: WorkspaceTabStore
  ) -> WorkspaceTabChangesPaneCreateResult {
    guard let surface = bonsplitWorkspaceTabSurfaceRegistry.surface(for: workspaceTabID) else {
      return tabStore.createOrFocusChangesPane(context: changesContext, in: workspaceTabID)
    }
    guard let tab = tabStore.tabs.first(where: { $0.id == workspaceTabID }) else {
      return .tabNotFound(workspaceTabID)
    }
    if var existingPane = tabStore.preferredChangesPane(
      matching: changesContext,
      in: workspaceTabID
    ) {
      if let selectedFile = changesContext.selectedFile,
        let existingContext = existingPane.changesContext
      {
        existingPane.changesContext = existingContext.replacingSelectedFile(selectedFile)
        switch tabStore.replacePaneContent(
          existingPane.id,
          with: existingPane,
          in: workspaceTabID
        ) {
        case .replaced:
          guard
            let updatedPane = tabStore.tabs.first(where: { $0.id == workspaceTabID })?
              .paneContents.first(where: { $0.id == existingPane.id })
          else {
            return .layoutRejected("changes_context_update_missing")
          }
          existingPane = updatedPane
          surface.updatePaneContent(updatedPane)
        case .tabNotFound(let tabID):
          return .tabNotFound(tabID)
        case .paneNotFound:
          return .layoutRejected("changes_context_update_missing")
        case .duplicatePaneContentID:
          return .layoutRejected("changes_context_update_duplicate")
        }
      }
      switch surface.performFocus(paneContentID: existingPane.id) {
      case .succeeded:
        return .focusedExisting(existingPane.id)
      case .unavailable("pane_not_found"):
        return appendExistingChangesPane(existingPane, through: surface)
      case .unavailable(let reason), .rejected(let reason):
        return .layoutRejected(reason)
      }
    }
    guard
      let paneContent = tabStore.reserveChangesPaneContent(
        context: changesContext,
        in: workspaceTabID
      )
    else {
      return .tabNotFound(workspaceTabID)
    }
    switch surface.performAppendPaneContent(paneContent) {
    case .succeeded:
      return .created(paneContent.id)
    case .unavailable(let reason), .rejected(let reason):
      return .layoutRejected(reason)
    }
  }

  private func appendExistingChangesPane(
    _ paneContent: PaneContentRecord,
    through surface: BonsplitWorkspaceTabSurface
  ) -> WorkspaceTabChangesPaneCreateResult {
    switch surface.performAppendPaneContent(paneContent) {
    case .succeeded:
      return .focusedExisting(paneContent.id)
    case .unavailable(let reason), .rejected(let reason):
      return .layoutRejected(reason)
    }
  }

  private func recordChangesPaneCaptureSucceeded(resolvedContext: GitFocusedRepoContext) {
    runtimeTraceRecorder.startSpan(
      name: "git.changes_pane.capture_succeeded",
      category: .action,
      attributes: changesPaneTraceAttributes(
        actionContext: nil,
        resolvedContext: resolvedContext,
        diagnosticCode: nil
      )
    ).finish(status: .succeeded)
  }

  func recordChangesPaneCaptureUnavailable(
    actionContext: ActionContextSnapshot,
    resolvedContext: GitFocusedRepoContext? = nil,
    unavailable: ActionUnavailable = GitActionHandlers.missingResolvedRepo()
  ) {
    runtimeTraceRecorder.startSpan(
      name: "git.changes_pane.capture_unavailable",
      category: .action,
      attributes: changesPaneTraceAttributes(
        actionContext: actionContext,
        resolvedContext: resolvedContext,
        diagnosticCode: unavailable.diagnosticCode
      )
    ).finish(status: .failed)
    _ = try? activityEventStore.append(
      ActivityEventDraft(
        category: .git,
        eventType: "git.changes_pane.open.unavailable",
        severity: .warning,
        status: .blocked,
        summary: "Changes pane could not be opened.",
        message: unavailable.reason,
        actionID: "git.open_changes",
        diagnosticCode: unavailable.diagnosticCode,
        recovery: .needsUserAction,
        attentionState: .unread,
        context: changesPaneActivityContext(
          actionContext: actionContext,
          resolvedContext: resolvedContext
        ),
        metadata: changesPaneActivityMetadata(resolvedContext: resolvedContext)
      ))
  }

  private func recordChangesPaneCaptureFailed(
    _ failure: ActionDispatchFailure,
    actionContext: ActionContextSnapshot,
    resolvedContext: GitFocusedRepoContext
  ) {
    runtimeTraceRecorder.startSpan(
      name: "git.changes_pane.capture_failed",
      category: .action,
      attributes: changesPaneTraceAttributes(
        actionContext: actionContext,
        resolvedContext: resolvedContext,
        diagnosticCode: failure.diagnostic.diagnosticCode
      )
    ).finish(status: .failed)
    _ = try? activityEventStore.append(
      ActivityEventDraft(
        category: .git,
        eventType: "git.changes_pane.open.failed",
        severity: .error,
        status: .failed,
        summary: failure.message,
        message: failure.diagnostic.message,
        actionID: "git.open_changes",
        diagnosticCode: failure.diagnostic.diagnosticCode,
        recovery: failure.diagnostic.recovery,
        attentionState: .unread,
        context: ActivityEventContext(
          workspaceID: resolvedContext.workspaceID,
          workspaceTabID: resolvedContext.workspaceTabID,
          paneID: resolvedContext.sourcePaneContentID,
          scopeType: .panel,
          scopeID: PanelModeID.git.rawValue
        ),
        metadata: [
          "repository_identity": .string(changesRepositoryIdentity(resolvedContext.repoRoot)),
          "request_id": .string(resolvedContext.requestID.rawValue),
          "context_generation": .number(Double(resolvedContext.contextGeneration)),
        ]
      ))
  }

  private func changesPaneActivityContext(
    actionContext: ActionContextSnapshot,
    resolvedContext: GitFocusedRepoContext?
  ) -> ActivityEventContext {
    let pane = actionContext.lastTerminalLikePane
    return ActivityEventContext(
      workspaceID: resolvedContext?.workspaceID ?? actionContext.workspace?.id,
      workspaceTabID: resolvedContext?.workspaceTabID ?? actionContext.workspaceTab?.id,
      paneID: resolvedContext?.sourcePaneContentID ?? pane?.id,
      paneKind: pane?.resolvedTerminalContext?.paneKind,
      scopeType: .panel,
      scopeID: PanelModeID.git.rawValue
    )
  }

  private func changesPaneActivityMetadata(
    resolvedContext: GitFocusedRepoContext?
  ) -> [String: ActivityMetadataValue] {
    guard let resolvedContext else { return [:] }
    return [
      "repository_identity": .string(changesRepositoryIdentity(resolvedContext.repoRoot)),
      "request_id": .string(resolvedContext.requestID.rawValue),
      "context_generation": .number(Double(resolvedContext.contextGeneration)),
    ]
  }

  private func changesPaneTraceAttributes(
    actionContext: ActionContextSnapshot?,
    resolvedContext: GitFocusedRepoContext?,
    diagnosticCode: String?
  ) -> [String: RuntimeTraceAttributeValue] {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "panel.mode": .string(PanelModeID.git.rawValue)
    ]
    if let workspaceID = resolvedContext?.workspaceID ?? actionContext?.workspace?.id {
      attributes["workspace.id"] = .string(workspaceID.rawValue)
    }
    if let workspaceTabID = resolvedContext?.workspaceTabID ?? actionContext?.workspaceTab?.id {
      attributes["workspace_tab.id"] = .string(workspaceTabID.rawValue)
    }
    if let resolvedContext {
      attributes["pane.id"] = .string(resolvedContext.sourcePaneContentID.rawValue)
      if let providerGeneration = resolvedContext.terminalProviderGeneration {
        attributes["provider.generation"] = .number(Double(providerGeneration))
      }
      attributes["repository.identity"] = .string(
        changesRepositoryIdentity(resolvedContext.repoRoot))
      attributes["request.id"] = .string(resolvedContext.requestID.rawValue)
      attributes["context.generation"] = .number(Double(resolvedContext.contextGeneration))
    } else if let pane = actionContext?.lastTerminalLikePane {
      attributes["pane.id"] = .string(pane.id.rawValue)
      if let resolved = pane.resolvedTerminalContext {
        if let providerGeneration = resolved.providerGeneration {
          attributes["provider.generation"] = .number(Double(providerGeneration))
        }
      }
    }
    if let diagnosticCode {
      attributes["diagnostic.code"] = .string(diagnosticCode)
    }
    return attributes
  }

  private func changesRepositoryIdentity(_ repoRoot: String) -> String {
    ChangesPaneRuntimeDiagnostic.repositoryIdentity(for: repoRoot)
  }

  private func boundedGitPath(_ path: String) -> String {
    let canonical = URL(fileURLWithPath: path).standardizedFileURL.path
    guard canonical.count > 160 else { return canonical }
    return "..." + canonical.suffix(157)
  }

  private func boundedRemotePath(_ path: String) -> String {
    guard path.count > 160 else { return path }
    return "..." + path.suffix(157)
  }
}
