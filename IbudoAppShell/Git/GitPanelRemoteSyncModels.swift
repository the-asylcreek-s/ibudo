import Foundation
import IbudoCommands
import IbudoCore

struct GitPanelRemoteOption: Identifiable, Sendable, Equatable {
  let name: GitRemoteName
  let index: Int

  var id: String { "\(index):\(name.rawValue)" }
  var title: String { name.rawValue }
}

struct GitPanelRemotePickerIdentity: Sendable, Hashable {
  let repositoryID: GitRepositoryID
  let workspaceID: WorkspaceID
  let workspaceTabID: WorkspaceTabID
  let sourcePaneContentID: PaneContentID
  let contextGeneration: Int

  func matches(_ context: ActionContextSnapshot) -> Bool {
    context.workspace?.id == workspaceID
      && context.workspaceTab?.id == workspaceTabID
      && (repositoryID.endpoint == .local || context.repo?.sourcePaneContentID == sourcePaneContentID)
      && context.repo?.root == repositoryID.root
      && context.repo?.contextGeneration == contextGeneration
  }
}

struct GitPanelRemotePickerSession: Sendable, Equatable {
  let action: GitRemoteSyncPickerAction
  let identity: GitPanelRemotePickerIdentity
  let context: ActionContextSnapshot
}

public typealias GitPanelRemoteSyncDispatch =
  @MainActor (
    ActionRequest,
    ActionContextSnapshot,
    @escaping @MainActor @Sendable (ActionDispatchResult) -> Void
  ) -> Void

struct GitPanelRemoteSyncControl: Sendable, Equatable {
  let actionID: ActionID
  let title: String
  let help: String
  let accessibilityIdentifier: String
  let request: ActionRequest?
  let pickerAction: GitRemoteSyncPickerAction?
  let pickerOptions: [GitPanelRemoteOption]
  let unavailableReason: String?

  var isEnabled: Bool { request != nil || pickerAction != nil }
}

enum GitPanelRemoteSyncActivation: Sendable, Equatable {
  case dispatch(ActionRequest)
  case presentPicker(GitRemoteSyncPickerAction)
  case unavailable(String)
}

struct GitPanelRemoteSyncModel: Sendable, Equatable {
  let contextGeneration: Int
  let repositoryID: GitRepositoryID
  let pickerIdentity: GitPanelRemotePickerIdentity
  let fetch: GitPanelRemoteSyncControl
  let pull: GitPanelRemoteSyncControl
  let pushOrPublish: GitPanelRemoteSyncControl
  let pendingTitle: String?
  let pendingActionID: ActionID?
  let outcomeTitle: String?
  let outcomeDetail: String?
  let cachedCountsHelp: String

  init(
    context: GitFocusedRepoContext,
    availability: GitRemoteSyncActionAvailability,
    hasTrackingAuthority: Bool,
    projection: GitPanelRemoteSyncProjection?
  ) {
    contextGeneration = context.contextGeneration
    repositoryID = context.repositoryID
    pickerIdentity = GitPanelRemotePickerIdentity(
      repositoryID: context.repositoryID,
      workspaceID: context.workspaceID,
      workspaceTabID: context.workspaceTabID,
      sourcePaneContentID: context.sourcePaneContentID,
      contextGeneration: context.contextGeneration)
    let snapshot = context.snapshot
    let acceptedProjection = projection.flatMap {
      $0.contextGeneration == context.contextGeneration
        && $0.projection.repositoryID == context.repositoryID ? $0.projection : nil
    }
    let policy = availability
    fetch = Self.control(
      title: "Fetch", actionID: "git.fetch", availability: policy.fetch)
    pull = Self.control(
      title: "Pull", count: snapshot?.branch.behindCount ?? 0,
      actionID: "git.pull", availability: policy.pull)
    let showsPush = hasTrackingAuthority
    let outgoingAvailability = showsPush ? policy.push : policy.publish
    let outgoingID: ActionID = showsPush ? "git.push" : "git.publish"
    pushOrPublish = Self.control(
      title: showsPush ? "Push" : "Publish",
      count: showsPush ? snapshot?.branch.aheadCount ?? 0 : 0,
      actionID: outgoingID,
      availability: outgoingAvailability)
    pendingTitle = acceptedProjection?.pending.map(Self.pendingTitle)
    pendingActionID = acceptedProjection?.pending.map { Self.actionID($0.action) }
    let outcome = acceptedProjection?.lastInlineOutcome
    outcomeTitle = outcome.flatMap(Self.outcomeTitle)
    outcomeDetail = acceptedProjection.flatMap(Self.outcomeDetail)
    cachedCountsHelp = Self.cachedCountsHelp(
      ahead: snapshot?.branch.aheadCount ?? 0,
      behind: snapshot?.branch.behindCount ?? 0)
  }

  var controls: [GitPanelRemoteSyncControl] {
    [fetch, pull, pushOrPublish]
  }

  func request(
    for control: GitPanelRemoteSyncControl,
    choosing remote: GitRemoteName
  ) -> ActionRequest? {
    guard control.pickerOptions.contains(where: { $0.name == remote }) else {
      return nil
    }
    return ActionRequest(
      id: control.actionID,
      payload: ["remote": .string(remote.rawValue)])
  }

  func activation(
    for control: GitPanelRemoteSyncControl
  ) -> GitPanelRemoteSyncActivation {
    if let request = control.request {
      return .dispatch(request)
    }
    if let pickerAction = control.pickerAction {
      return .presentPicker(pickerAction)
    }
    return .unavailable(control.unavailableReason ?? "This action is unavailable.")
  }

  private static func control(
    title: String,
    count: Int = 0,
    actionID: ActionID,
    availability: GitRemoteSyncAvailability
  ) -> GitPanelRemoteSyncControl {
    let displayTitle = count > 0 ? "\(title) \(count)" : title
    switch availability {
    case .available:
      return GitPanelRemoteSyncControl(
        actionID: actionID, title: displayTitle,
        help: help(title: title, remote: availableRemote(availability)),
        accessibilityIdentifier: identifier(actionID),
        request: ActionRequest(id: actionID), pickerAction: nil,
        pickerOptions: [], unavailableReason: nil)
    case .requiresRemoteSelection(let action, let remotes):
      return GitPanelRemoteSyncControl(
        actionID: actionID, title: displayTitle,
        help: "Choose the exact configured remote for \(title.lowercased()).",
        accessibilityIdentifier: identifier(actionID), request: nil,
        pickerAction: action,
        pickerOptions: remotes.enumerated().map {
          GitPanelRemoteOption(name: $0.element, index: $0.offset)
        }, unavailableReason: nil)
    case .unavailable(let reason):
      return GitPanelRemoteSyncControl(
        actionID: actionID, title: displayTitle,
        help: unavailableCopy(reason), accessibilityIdentifier: identifier(actionID),
        request: nil, pickerAction: nil, pickerOptions: [],
        unavailableReason: unavailableCopy(reason))
    }
  }

  private static func availableRemote(
    _ availability: GitRemoteSyncAvailability
  ) -> GitRemoteName? {
    guard case .available(let action) = availability else { return nil }
    return action.remoteName
  }

  private static func help(title: String, remote: GitRemoteName?) -> String {
    guard let remote else { return title }
    return "\(title) using exact remote \(remote.rawValue)."
  }

  private static func identifier(_ actionID: ActionID) -> String {
    "git.remote.\(actionID.rawValue.dropFirst("git.".count))"
  }

  private static func unavailableCopy(_ reason: GitRemoteSyncUnavailableReason) -> String {
    switch reason {
    case .noRepository: "Repository state is unavailable."
    case .remoteContext: "Remote Git actions require a local repository."
    case .detachedHead: "This action requires an attached branch."
    case .noRemotes: "Configure a Git remote first."
    case .noUpstream: "No exact upstream is configured for this branch."
    case .upstreamAlreadyConfigured: "This branch already has an upstream."
    case .optionLikePullRemote: "Rename or reconfigure the upstream remote before pulling."
    case .missingUpstreamTrackingRef: "Fetch the exact upstream before pulling or pushing."
    case .missingLocalObject: "Create a commit before pushing or publishing this branch."
    case .busy: "Another remote operation is active for this repository."
    case .staleAuthority: "Refresh Git before starting this action."
    case .unresolvedOutcome: "Fetch the affected remote before another push or publish."
    case .unresolvedRemoteNotConfigured: "The unresolved remote is no longer configured."
    }
  }

  private static func pendingTitle(_ pending: GitRemoteSyncPendingOperation) -> String {
    switch pending.action {
    case .fetch: "Fetching…"
    case .pull: "Pulling…"
    case .push: "Pushing…"
    case .publish: "Publishing…"
    }
  }

  private static func actionID(_ action: GitRemoteSyncAction) -> ActionID {
    switch action {
    case .fetch: "git.fetch"
    case .pull: "git.pull"
    case .push: "git.push"
    case .publish: "git.publish"
    }
  }

  private static func outcomeTitle(_ outcome: GitRemoteSyncOutcome) -> String? {
    switch outcome {
    case .succeeded: nil
    case .notApplied: "Remote operation was rejected."
    case .authenticationRequired: "Authentication is required."
    case .needsUserAction: "The operation needs your attention."
    case .cancelled: "Remote operation cancelled."
    case .timedOut: "Remote operation timed out."
    case .stale: "Repository state changed before the operation could continue."
    case .unresolved: "The remote result could not be confirmed."
    }
  }

  private static func outcomeDetail(_ projection: GitRemoteSyncProjection) -> String? {
    switch (projection.lastInlineOutcome, projection.lastInlineDiagnosticCode) {
    case (.notApplied, "git_remote_push_non_fast_forward"):
      "Fetch the remote changes and integrate them into the local branch before pushing again."
    case (.notApplied, "git_remote_push_destination_absent"):
      "Inspect the intended remote branch and upstream, then restore them explicitly outside this action."
    case (.notApplied, "git_remote_push_not_applied"),
      (.notApplied, "git_remote_push_rejected"):
      "Inspect remote protection or hook output before taking another action."
    case (.notApplied, _):
      "Inspect the remote or hook output before taking another action."
    case (.authenticationRequired, _):
      "Check the configured Git credential helper or askpass integration."
    case (.needsUserAction, "git_remote_pull_needs_user_action"):
      "Complete or abort the current merge or rebase in Git."
    case (.needsUserAction, "git_remote_refresh_reconciliation_failed"):
      "The remote outcome was recorded, but refreshed local truth requires attention."
    case (.needsUserAction, _):
      "Inspect the Git operation state before taking another action."
    case (.unresolved, _):
      "Fetch the affected exact remote to establish remote truth."
    default:
      nil
    }
  }

  private static func cachedCountsHelp(ahead: Int, behind: Int) -> String {
    "Locally known: \(behind) behind, \(ahead) ahead"
  }
}

struct GitPanelRemotePickerState: Sendable, Equatable {
  private(set) var session: GitPanelRemotePickerSession?

  @discardableResult
  mutating func present(
    _ action: GitRemoteSyncPickerAction,
    identity: GitPanelRemotePickerIdentity,
    context: ActionContextSnapshot
  ) -> Bool {
    guard identity.matches(context) else {
      session = nil
      return false
    }
    session = GitPanelRemotePickerSession(
      action: action, identity: identity, context: context)
    return true
  }

  mutating func cancel() {
    session = nil
  }

  mutating func rebind(to identity: GitPanelRemotePickerIdentity) {
    guard let session, session.identity != identity else { return }
    self.session = nil
  }

  func isPresented(
    _ action: GitRemoteSyncPickerAction,
    matching identity: GitPanelRemotePickerIdentity
  ) -> Bool {
    session?.action == action && session?.identity == identity
  }

  func session(
    for action: GitRemoteSyncPickerAction,
    matching identity: GitPanelRemotePickerIdentity
  ) -> GitPanelRemotePickerSession? {
    guard isPresented(action, matching: identity) else { return nil }
    return session
  }
}
