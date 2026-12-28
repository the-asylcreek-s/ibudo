import Foundation
import IbudoCore
import IbudoServices

struct GitRemoteSyncWorkflowRequest: Sendable {
  let workspaceID: WorkspaceID
  let workspaceTabID: WorkspaceTabID
  let sourcePaneContentID: PaneContentID
  let authority: GitRemoteSyncAuthority
  let action: GitRemoteSyncAction
  var bundle: GitRepositoryServiceBundle? = nil
  /// What the post-command refresh reads through. A local repository has no `bundle` (its commands
  /// run through the app's runner) yet its refresh still needs the server binding.
  var refreshBundle: GitRepositoryServiceBundle? = nil
  var executionRuntime: GitRepositoryExecutionRuntime? = nil

  var executionContext: GitRemoteSyncExecutionContext {
    GitRemoteSyncExecutionContext(
      workspaceID: workspaceID, workspaceTabID: workspaceTabID,
      sourcePaneContentID: sourcePaneContentID,
      contextGeneration: authority.contextGeneration)
  }
}

struct GitRemoteSyncWorkflowAdmission: Sendable, Equatable {
  let accepted: Bool
  let operationID: GitOperationID?
  let outcome: GitRemoteSyncOutcome?

  static func accepted(_ operationID: GitOperationID) -> Self {
    Self(accepted: true, operationID: operationID, outcome: nil)
  }

  static func rejected(_ outcome: GitRemoteSyncOutcome) -> Self {
    Self(accepted: false, operationID: nil, outcome: outcome)
  }
}

struct GitRemoteSyncRefreshAcceptance: Sendable, Equatable {
  let accepted: Bool
  let localHeadChanged: Bool
  /// The repository as the refresh left it, for the completion notice.
  var snapshot: GitRepositorySnapshot? = nil

  static let acceptedUnchanged = Self(accepted: true, localHeadChanged: false)
}

@MainActor
final class GitRemoteSyncWorkflowCoordinator {
  typealias Execute =
    @Sendable (
      GitRemoteSyncAction, GitRemoteSyncAuthority, GitRemoteSyncExecutionContext,
      GitOperationID, GitRequestID
    ) async -> GitRemoteSyncServiceResult
  typealias LegacyExecute =
    @Sendable (
      GitRemoteSyncAction, GitRemoteSyncAuthority, GitOperationID, GitRequestID
    ) async -> GitRemoteSyncServiceResult
  typealias CurrentGeneration = @MainActor (GitRepositoryID) -> Int?
  typealias Refresh =
    @MainActor (
      GitRepositoryID, GitRemoteSyncLocalRefreshEffect
    ) async -> GitRemoteSyncRefreshAcceptance
  typealias GitHubRefresh =
    @MainActor (
      GitRepositoryID, GitRemoteSyncGitHubRefreshEffect
    ) async -> Void
  typealias ProjectionChanged =
    @MainActor (
      GitRepositoryID, GitRemoteSyncProjection
    ) -> Void
  typealias ClearProjections = @MainActor () -> Void

  var refreshWithOperation: (@MainActor (GitRepositoryID, GitRemoteSyncLocalRefreshEffect, GitOperationID) async -> GitRemoteSyncRefreshAcceptance)?
  private let execute: Execute
  private let currentGeneration: CurrentGeneration
  private let refresh: Refresh
  private let refreshGitHub: GitHubRefresh
  private let projectionChanged: ProjectionChanged
  private let activityRecorder: GitRemoteSyncActivityRecorder?
  private let notifier: (any GitRemoteSyncNotifying)?
  private let clearProjections: ClearProjections
  private var projections: [GitRepositoryID: GitRemoteSyncProjection] = [:]
  private var tasks: [GitRepositoryID: Task<Void, Never>] = [:]
  private var isTerminating = false
  private var connectionDrops = 0

  init(
    execute: @escaping Execute,
    currentGeneration: @escaping CurrentGeneration,
    refresh: @escaping Refresh,
    refreshGitHub: @escaping GitHubRefresh = { _, _ in },
    projectionChanged: @escaping ProjectionChanged = { _, _ in },
    activityRecorder: GitRemoteSyncActivityRecorder? = nil,
    notifier: (any GitRemoteSyncNotifying)? = nil,
    clearProjections: @escaping ClearProjections = {}
  ) {
    self.execute = execute
    self.currentGeneration = currentGeneration
    self.refresh = refresh
    self.refreshGitHub = refreshGitHub
    self.projectionChanged = projectionChanged
    self.activityRecorder = activityRecorder
    self.notifier = notifier
    self.clearProjections = clearProjections
  }

  convenience init(
    execute: @escaping LegacyExecute,
    currentGeneration: @escaping CurrentGeneration,
    refresh: @escaping Refresh,
    refreshGitHub: @escaping GitHubRefresh = { _, _ in },
    projectionChanged: @escaping ProjectionChanged = { _, _ in },
    activityRecorder: GitRemoteSyncActivityRecorder? = nil,
    notifier: (any GitRemoteSyncNotifying)? = nil,
    clearProjections: @escaping ClearProjections = {}
  ) {
    self.init(
      execute: { action, authority, _, operationID, requestID in
        await execute(action, authority, operationID, requestID)
      }, currentGeneration: currentGeneration, refresh: refresh,
      refreshGitHub: refreshGitHub, projectionChanged: projectionChanged,
      activityRecorder: activityRecorder, notifier: notifier,
      clearProjections: clearProjections)
  }

  convenience init(
    service: GitRemoteSyncService,
    currentGeneration: @escaping CurrentGeneration,
    refresh: @escaping Refresh,
    refreshGitHub: @escaping GitHubRefresh = { _, _ in },
    projectionChanged: @escaping ProjectionChanged = { _, _ in },
    activityRecorder: GitRemoteSyncActivityRecorder? = nil,
    notifier: (any GitRemoteSyncNotifying)? = nil,
    clearProjections: @escaping ClearProjections = {}
  ) {
    self.init(
      execute: { action, authority, executionContext, operationID, requestID in
        await service.execute(
          action: action, capturedAuthority: authority,
          operationID: operationID, requestID: requestID,
          executionContext: executionContext,
          lifecycleObserver: activityRecorder?.lifecycleObserver(
            operationID: operationID, action: action))
      }, currentGeneration: currentGeneration, refresh: refresh,
      refreshGitHub: refreshGitHub, projectionChanged: projectionChanged,
      activityRecorder: activityRecorder, notifier: notifier,
      clearProjections: clearProjections)
  }

  func start(_ request: GitRemoteSyncWorkflowRequest) -> GitRemoteSyncWorkflowAdmission {
    let repositoryID = request.authority.repositoryID
    let operationID = GitOperationID(UUID().uuidString)
    activityRecorder?.trace(
      "git.remote.requested", operationID: operationID,
      action: request.action, status: .succeeded)
    guard !isTerminating else {
      return reject(
        .cancelled, request: request, operationID: operationID,
        diagnosticCode: "git_remote_terminating")
    }
    guard currentGeneration(repositoryID) == request.authority.contextGeneration else {
      return reject(
        .stale, request: request, operationID: operationID,
        diagnosticCode: "git_remote_stale")
    }
    guard tasks[repositoryID] == nil else {
      return reject(
        .notApplied(.rejected), request: request, operationID: operationID,
        diagnosticCode: "git_remote_operation_active")
    }
    if projections[repositoryID]?.unresolvedBlock != nil,
      Self.isBlockedByUnresolvedState(request.action)
    {
      return reject(
        .unresolved, request: request, operationID: operationID,
        diagnosticCode: "git_remote_unresolved")
    }

    let startedAt = activityRecorder?.begin(
      operationID: operationID, action: request.action,
      context: ActivityEventContext(
        workspaceID: request.workspaceID, workspaceTabID: request.workspaceTabID,
        paneID: request.sourcePaneContentID,
        repoPath: repositoryID.endpoint == .local ? repositoryID.root : nil,
        scopeType: .repo))
    let pending = GitRemoteSyncPendingOperation(operationID: operationID, action: request.action)
    let previous = projections[repositoryID]
    let projection = GitRemoteSyncProjection(
      repositoryID: repositoryID, pending: pending,
      lastInlineOutcome: previous?.lastInlineOutcome,
      lastInlineAction: previous?.lastInlineAction,
      lastInlineDiagnosticCode: previous?.lastInlineDiagnosticCode,
      lastInlineDiagnosticMessage: previous?.lastInlineDiagnosticMessage,
      unresolvedBlock: previous?.unresolvedBlock)
    projections[repositoryID] = projection
    notify(repositoryID, projection)
    notifier?.began(
      GitRemoteSyncNotice.runningTitle(action: request.action, authority: request.authority),
      action: request.action, repositoryID: repositoryID, operationID: operationID,
      paneID: request.sourcePaneContentID)
    let requestID = GitRequestID(UUID().uuidString)
    let dropsAtStart = connectionDrops
    request.executionRuntime?.bindOperation(
      operationID, bundle: request.refreshBundle ?? request.bundle)
    tasks[repositoryID] = Task { [weak self] in
      defer { request.executionRuntime?.bindOperation(operationID, bundle: nil) }
      guard let self else { return }
      let result: GitRemoteSyncServiceResult
      if let bundle = request.bundle {
        result = await bundle.remoteSync.execute(
          action: request.action, capturedAuthority: request.authority,
          operationID: operationID, requestID: requestID, executionContext: request.executionContext,
          lifecycleObserver: self.activityRecorder?.lifecycleObserver(operationID: operationID, action: request.action))
      } else {
        result = await self.execute(request.action, request.authority, request.executionContext, operationID, requestID)
      }
      await self.complete(
        request: request, operationID: operationID, result: result,
        connectionDropped: connectionDrops != dropsAtStart, startedAt: startedAt)
    }
    return .accepted(operationID)
  }

  private func reject(
    _ outcome: GitRemoteSyncOutcome,
    request: GitRemoteSyncWorkflowRequest,
    operationID: GitOperationID,
    diagnosticCode: String
  ) -> GitRemoteSyncWorkflowAdmission {
    activityRecorder?.trace(
      "git.remote.preflight_rejected", operationID: operationID,
      action: request.action, status: .failed,
      diagnosticCode: diagnosticCode, outcome: outcome, commandStartDisposition: .notStarted)
    return .rejected(outcome)
  }

  func projection(for repositoryID: GitRepositoryID) -> GitRemoteSyncProjection? {
    projections[repositoryID]
  }

  /// The server is gone. An operation that had sent nothing yet says so when it ends.
  func connectionDropped() { connectionDrops += 1 }

  func waitForIdle() async {
    for task in Array(tasks.values) { await task.value }
  }

  func beginTermination() {
    guard !isTerminating else { return }
    isTerminating = true
    for task in tasks.values { task.cancel() }
  }

  func terminate() async {
    beginTermination()
    let ownedTasks = Array(tasks.values)
    for task in ownedTasks { await task.value }
    tasks = [:]
    projections = [:]
    clearProjections()
  }

  private func complete(
    request: GitRemoteSyncWorkflowRequest,
    operationID: GitOperationID,
    result: GitRemoteSyncServiceResult,
    connectionDropped: Bool,
    startedAt: Date?
  ) async {
    let repositoryID = request.authority.repositoryID
    guard projections[repositoryID]?.pending?.operationID == operationID else { return }
    let outcome = result.outcome
    var presentationOutcome = outcome
    var refreshFailedAfterSuccess = false
    var refreshAcceptance: GitRemoteSyncRefreshAcceptance?
    var diagnosticCode = result.diagnosticCode
    var diagnosticMessage = result.diagnosticMessage
    // A command that reached the server ends unconfirmed when the connection drops, never cancelled.
    if connectionDropped, outcome == .stale || outcome == .cancelled {
      presentationOutcome = .notApplied(.rejected)
      diagnosticCode = GitRemoteSyncNotice.connectionDroppedCode
    }
    if result.commandStartDisposition != .notStarted, let effect = result.localRefreshEffect {
      activityRecorder?.trace(
        "git.remote.refresh_requested", operationID: operationID,
        action: request.action, status: .succeeded,
        refreshSlices: effect.repositorySlices, outcome: result.outcome,
        commandStartDisposition: result.commandStartDisposition)
      if let refreshWithOperation { refreshAcceptance = await refreshWithOperation(repositoryID, effect, operationID) }
      else { refreshAcceptance = await refresh(repositoryID, effect) }
      // Any other outcome matters more than the refresh, so it keeps its own message.
      if refreshAcceptance?.accepted != true, outcome == .succeeded {
        refreshFailedAfterSuccess = true
        presentationOutcome = .needsUserAction
        diagnosticCode = "git_remote_refresh_reconciliation_failed"
        diagnosticMessage = "Remote operation succeeded, but refreshed local truth was not accepted."
      }
    }
    let gitHubEffect = GitRemoteSyncPolicy.gitHubRefreshEffect(
      for: request.action, outcome: outcome,
      localHeadChanged: refreshAcceptance?.localHeadChanged == true)
    if refreshAcceptance?.accepted == true, gitHubEffect != .none {
      await refreshGitHub(repositoryID, gitHubEffect)
    }
    guard !isTerminating else {
      notifier?.dropped(operationID: operationID)
      tasks[repositoryID] = nil
      if let startedAt {
        activityRecorder?.finish(
          operationID: operationID, action: request.action, outcome: outcome,
          diagnosticCode: diagnosticCode, diagnosticMessage: result.diagnosticMessage,
          refreshReconciliationFailed: refreshFailedAfterSuccess,
          commandStartDisposition: result.commandStartDisposition,
          startedAt: startedAt)
      }
      return
    }

    var unresolvedBlock = projections[repositoryID]?.unresolvedBlock
    if refreshAcceptance?.accepted == true, outcome == .succeeded,
      let remoteName = Self.fetchedRemote(request.action)
    {
      unresolvedBlock = GitRemoteSyncPolicy.unresolvedBlock(
        afterAcceptedFetchOf: remoteName, repositoryID: repositoryID,
        currentBlock: unresolvedBlock)
    } else if outcome == .unresolved,
      let remoteName = Self.remoteName(for: request.action, authority: request.authority),
      let blockedAction = Self.blockedAction(for: request.action)
    {
      unresolvedBlock = GitRemoteSyncUnresolvedBlock(
        repositoryID: repositoryID, remoteName: remoteName, action: blockedAction)
    }
    let projection = GitRemoteSyncProjection(
      repositoryID: repositoryID, lastInlineOutcome: presentationOutcome,
      lastInlineAction: request.action,
      lastInlineDiagnosticCode: diagnosticCode,
      lastInlineDiagnosticMessage: diagnosticMessage,
      unresolvedBlock: unresolvedBlock)
    projections[repositoryID] = projection
    tasks[repositoryID] = nil
    projectionChanged(repositoryID, projection)
    if let startedAt {
      activityRecorder?.finish(
        operationID: operationID, action: request.action, outcome: outcome,
        diagnosticCode: diagnosticCode, diagnosticMessage: result.diagnosticMessage,
        refreshReconciliationFailed: refreshFailedAfterSuccess,
        commandStartDisposition: result.commandStartDisposition,
        startedAt: startedAt)
    }
    guard let notifier else { return }
    if let notice = GitRemoteSyncNotice.make(
      action: request.action, outcome: presentationOutcome,
      commandSucceeded: outcome == .succeeded,
      diagnosticCode: diagnosticCode, diagnosticMessage: diagnosticMessage,
      snapshot: refreshAcceptance?.snapshot)
    {
      // Unawaited: a first-run permission prompt must not hold the operation or app quit.
      Task {
        await notifier.notify(
          notice, action: request.action, repositoryID: repositoryID, operationID: operationID)
      }
    } else {
      notifier.dropped(operationID: operationID)
    }
  }

  private func notify(_ repositoryID: GitRepositoryID, _ projection: GitRemoteSyncProjection) {
    projectionChanged(repositoryID, projection)
  }

  /// The one remote a successful fetch refreshed. `fetch --all` skips `skipFetchAll` remotes yet
  /// exits 0, so it cannot prove any particular remote was refreshed.
  private static func fetchedRemote(_ action: GitRemoteSyncAction) -> GitRemoteName? {
    switch action {
    case .fetch(let remote), .fetchPrune(let remote): remote
    default: nil
    }
  }

  private static func isBlockedByUnresolvedState(_ action: GitRemoteSyncAction) -> Bool {
    switch action {
    case .push, .publish, .deleteRemoteBranch: true
    case .fetch, .fetchPrune, .fetchAll, .pull, .pullMerge, .pullRebase: false
    }
  }

  private static func blockedAction(
    for action: GitRemoteSyncAction
  ) -> GitRemoteSyncBlockedAction? {
    switch action {
    case .push: .push
    case .publish: .publish
    case .deleteRemoteBranch: .deleteRemoteBranch
    case .fetch, .fetchPrune, .fetchAll, .pull, .pullMerge, .pullRebase: nil
    }
  }

  private static func remoteName(
    for action: GitRemoteSyncAction, authority: GitRemoteSyncAuthority
  ) -> GitRemoteName? {
    switch action {
    case .fetch(let remoteName), .fetchPrune(let remoteName), .publish(let remoteName),
      .deleteRemoteBranch(let remoteName, _, _):
      remoteName
    case .push, .pull, .pullMerge, .pullRebase: authority.upstream?.remoteName
    case .fetchAll: nil
    }
  }
}
