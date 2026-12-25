import Foundation
import IbudoCommands
import IbudoCore

public enum GitPanelPullRequestAccess: Equatable, Sendable {
  case notLoaded
  case loading
  case ready
  case unsupportedNetworkConfiguration
  case environmentUnavailable
  case executableMissing
  case repositoryUnresolved
  case repositoryAmbiguous
  case authenticationRequired
  case remoteUnavailable
  case unreachable
  case requestFailed
}

public enum GitPanelPullRequestSlice<Value: Equatable & Sendable>: Equatable, Sendable {
  case notLoaded
  case loading(Value?)
  case accepted(Value)
  case stale(Value)
  case failed
  case failedRetaining(Value)

  var value: Value? {
    switch self {
    case .notLoaded: nil
    case .loading(let value): value
    case .accepted(let value): value
    case .stale(let value): value
    case .failed: nil
    case .failedRetaining(let value): value
    }
  }

  var isLoading: Bool {
    if case .loading = self { return true }
    return false
  }
}

public struct GitPanelPullRequestsProjection: Equatable, Sendable {
  /// Looks this close together, such as a click and the panel's own request, share one read.
  public static let sharedLookInterval: TimeInterval = 5

  public let access: GitPanelPullRequestAccess
  public let repositoryID: GitRepositoryID?
  public let repositoryTargetID: String?
  public let currentTargetID: String?
  public let rowTargetIDs: [GitHubPullRequestID: String]
  public let defaultBaseRefName: String?
  public let selectedFilter: GitHubPullRequestFilter
  public let showsCurrentBranch: Bool
  public let supportsCurrentBranchFilter: Bool
  public let current: GitPanelPullRequestSlice<GitHubPullRequestSummary?>
  public let list: GitPanelPullRequestSlice<[GitHubPullRequestSummary]>
  public let checks: [GitHubPullRequestID: GitHubCheckSummary]
  /// Open pull requests whose checks or merge state can still change by themselves.
  public let unsettledIDs: Set<GitHubPullRequestID>
  public let createEligible: Bool
  public let requiresRemoteSelection: Bool
  public let operationOwnership: GitHubOperationOwnership?
  public let checkoutProgress: GitHubCheckoutProgress?
  public let forwardedActions: Set<ActionID>?
  public let supportsOwnerRecovery: Bool

  public init(
    access: GitPanelPullRequestAccess,
    repositoryID: GitRepositoryID? = nil,
    repositoryTargetID: String? = nil,
    currentTargetID: String? = nil,
    rowTargetIDs: [GitHubPullRequestID: String] = [:],
    defaultBaseRefName: String? = nil,
    selectedFilter: GitHubPullRequestFilter = .initial,
    showsCurrentBranch: Bool = false,
    supportsCurrentBranchFilter: Bool = false,
    current: GitPanelPullRequestSlice<GitHubPullRequestSummary?> = .loading(nil),
    list: GitPanelPullRequestSlice<[GitHubPullRequestSummary]> = .loading(nil),
    checks: [GitHubPullRequestID: GitHubCheckSummary] = [:],
    unsettledIDs: Set<GitHubPullRequestID> = [],
    createEligible: Bool? = nil,
    requiresRemoteSelection: Bool = false,
    operationOwnership: GitHubOperationOwnership? = nil,
    checkoutProgress: GitHubCheckoutProgress? = nil,
    forwardedActions: Set<ActionID>? = nil, supportsOwnerRecovery: Bool = true
  ) {
    self.access = access
    self.repositoryID = repositoryID
    self.repositoryTargetID = repositoryTargetID
    self.currentTargetID = currentTargetID
    self.rowTargetIDs = rowTargetIDs
    self.defaultBaseRefName = defaultBaseRefName
    self.selectedFilter = selectedFilter
    self.showsCurrentBranch = showsCurrentBranch
    self.supportsCurrentBranchFilter = supportsCurrentBranchFilter
    self.current = current
    self.list = list
    self.checks = checks
    self.unsettledIDs = unsettledIDs
    self.createEligible = createEligible ?? current.isAcceptedNoCurrent
    self.requiresRemoteSelection = requiresRemoteSelection
    self.operationOwnership = operationOwnership
    self.checkoutProgress = checkoutProgress
    self.forwardedActions = forwardedActions
    self.supportsOwnerRecovery = supportsOwnerRecovery
  }
}

struct GitPanelPullRequestContextMenuItem: Equatable, Identifiable, Sendable {
  enum ID: Equatable, Hashable, Sendable {
    case checkout
    case close
    case merge
    case openInBrowserPane
    case openInDefaultBrowser
    case copyURL
  }

  let id: ID
  let title: String
  let actionID: ActionID
  let destination: String?
  let isDestructive: Bool

  init?(actionID: ActionID) {
    switch actionID.rawValue {
    case "github.checkout_pull_request":
      self.init(id: .checkout, title: "Checkout", actionID: actionID)
    case "github.close_pull_request":
      self.init(id: .close, title: "Close", actionID: actionID, isDestructive: true)
    case "github.open_merge_pull_request_modal":
      self.init(id: .merge, title: "Merge", actionID: actionID)
    default:
      return nil
    }
  }

  private init(
    id: ID, title: String, actionID: ActionID, destination: String? = nil,
    isDestructive: Bool = false
  ) {
    self.id = id
    self.title = title
    self.actionID = actionID
    self.destination = destination
    self.isDestructive = isDestructive
  }

  static let urlItems = [
    GitPanelPullRequestContextMenuItem(
      id: .openInBrowserPane, title: "Open in Browser Pane",
      actionID: "github.open_pull_request", destination: "embedded_browser"),
    GitPanelPullRequestContextMenuItem(
      id: .openInDefaultBrowser, title: "Open in Default Browser",
      actionID: "github.open_pull_request", destination: "system_browser"),
    GitPanelPullRequestContextMenuItem(
      id: .copyURL, title: "Copy URL", actionID: "github.copy_pull_request_url"),
  ]
}

struct GitPanelPullRequestRow: Equatable, Identifiable, Sendable {
  let summary: GitHubPullRequestSummary
  let targetID: String?
  let checks: GitHubCheckSummary?
  let isCurrent: Bool
  let isUnsettled: Bool
  var forwardedActions: Set<ActionID>? = nil

  var id: GitHubPullRequestID { summary.id }
  var numberTitle: String { "#\(summary.id.number)" }
  var title: String { summary.title }
  var stateTitle: String {
    if summary.isDraft { return "Draft" }
    return summary.state.rawValue.capitalized
  }
  var baseTitle: String { summary.baseRefName }
  var headTitle: String {
    let repository = summary.headRepositoryID?.nameWithOwner ?? "deleted fork"
    return "\(repository):\(summary.headRefName)"
  }
  var mergeabilityTitle: String? {
    guard summary.state == .open else { return nil }
    return switch summary.mergeability {
    // GitHub's value covers conflicts only, not reviews or required checks.
    case .mergeable: "No conflicts"
    case .conflicting: "Conflicts"
    case .unknown: nil
    }
  }
  var checkStatus: GitHubCheckOverallStatus { checks?.overallStatus ?? .unknown }
  var checkStatusTitle: String? {
    guard summary.state == .open, checks != nil else { return nil }
    return switch checkStatus {
    case .noChecks: "No checks"
    case .failing: "Failing"
    case .pending: "Pending"
    case .unknown: nil
    case .cancelled: "Cancelled"
    case .skipping: "Skipping"
    case .passing: "Passing"
    }
  }
  var checkCountsTitle: String? {
    guard checkStatusTitle != nil, let counts = checks?.counts else { return nil }
    let parts = [
      (counts.pass, "passed"),
      (counts.fail, "failed"),
      (counts.pending, "pending"),
      (counts.skipping, "skipped"),
      (counts.cancelled, "cancelled"),
      (counts.unknown, "unknown"),
    ].compactMap { count, label in count == 0 ? nil : "\(count) \(label)" }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }
  var unavailableReason: String? {
    summary.headRepositoryID == nil
      ? "The head repository is no longer available."
      : nil
  }
  var actionIDs: [ActionID] {
    guard targetID != nil else { return [] }
    return ["github.open_pull_request"] + contextActionIDs
  }

  var contextActionIDs: [ActionID] {
    guard targetID != nil, summary.state == .open else { return [] }
    var ids: [ActionID] = []
    if !isCurrent, summary.headRepositoryID != nil {
      ids.append("github.checkout_pull_request")
    }
    ids.append("github.close_pull_request")
    if !summary.isDraft, summary.headRepositoryID != nil {
      ids.append("github.open_merge_pull_request_modal")
    }
    return ids.filter { forwardedActions?.contains($0) != false }
  }

  var contextMenuItems: [GitPanelPullRequestContextMenuItem] {
    guard targetID != nil else { return [] }
    return contextActionIDs.compactMap(GitPanelPullRequestContextMenuItem.init(actionID:))
      + GitPanelPullRequestContextMenuItem.urlItems.filter {
        forwardedActions == nil || $0.id != .openInBrowserPane
      }
  }

  func accessibilityIdentifier(for actionID: ActionID) -> String {
    let prefix =
      isCurrent
      ? "github-current-pull-request"
      : "github-pull-request-row-\(id.number)"
    let action =
      switch actionID.rawValue {
      case "github.checkout_pull_request": "checkout"
      case "github.close_pull_request": "close"
      case "github.open_merge_pull_request_modal": "merge"
      default: "open"
      }
    return "\(prefix)-\(action)"
  }

  func accessibilityIdentifier(for menuItemID: GitPanelPullRequestContextMenuItem.ID) -> String {
    let prefix =
      isCurrent
      ? "github-current-pull-request"
      : "github-pull-request-row-\(id.number)"
    let action =
      switch menuItemID {
      case .checkout: "checkout"
      case .close: "close"
      case .merge: "merge"
      case .openInBrowserPane: "open-browser-pane"
      case .openInDefaultBrowser: "open-default-browser"
      case .copyURL: "copy-url"
      }
    return "\(prefix)-\(action)"
  }
}

struct GitPanelPullRequestModel: Equatable, Sendable {
  let access: GitPanelPullRequestAccess
  let repositoryID: GitRepositoryID?
  let repositoryTargetID: String?
  let selectedFilter: GitHubPullRequestFilter
  let showsCurrentBranch: Bool
  let showsCurrentBranchFilter: Bool
  let current: GitPanelPullRequestRow?
  let rows: [GitPanelPullRequestRow]
  let statusMessage: String?
  let currentMessage: String?
  let listMessage: String?
  let isRefreshing: Bool
  let operationMessage: String?
  let offersRecovery: Bool
  let checkoutProgress: GitHubCheckoutProgress?
  let operationOwnership: GitHubOperationOwnership?
  let showsCreate: Bool
  let createButtonTitle: String
  private let canLoadAutomatically: Bool

  init(
    projection: GitPanelPullRequestsProjection, isAttached: Bool, hasNoRemotes: Bool = false
  ) {
    access = projection.access
    repositoryID = projection.repositoryID
    repositoryTargetID = projection.repositoryTargetID
    selectedFilter = projection.selectedFilter
    showsCurrentBranch = projection.showsCurrentBranch
    showsCurrentBranchFilter = projection.supportsCurrentBranchFilter
    current = projection.current.value.flatMap { $0 }.map {
      GitPanelPullRequestRow(
        summary: $0, targetID: projection.currentTargetID,
        checks: projection.checks[$0.id], isCurrent: true,
        isUnsettled: projection.unsettledIDs.contains($0.id),
        forwardedActions: projection.forwardedActions)
    }
    let currentID = projection.current.value.flatMap { $0 }?.id
    rows = Array((projection.list.value ?? []).prefix(30)).map {
      GitPanelPullRequestRow(
        summary: $0, targetID: projection.rowTargetIDs[$0.id],
        checks: projection.checks[$0.id], isCurrent: $0.id == currentID,
        isUnsettled: projection.unsettledIDs.contains($0.id),
        forwardedActions: projection.forwardedActions)
    }
    statusMessage =
      hasNoRemotes && projection.access == .notLoaded
      ? "Add a Git remote to load pull requests."
      : Self.status(access: projection.access)
    currentMessage = Self.currentMessage(
      slice: projection.current, current: current, isAttached: isAttached,
      requiresRemoteSelection: projection.requiresRemoteSelection)
    listMessage = projection.access == .ready ? Self.listMessage(projection.list) : nil
    isRefreshing = projection.list.isLoading
    checkoutProgress = projection.checkoutProgress
    let offersRecovery = projection.supportsOwnerRecovery && projection.operationOwnership?.state == .unresolved
    self.offersRecovery = offersRecovery
    operationMessage =
      projection.checkoutProgress.map {
        $0 == .running ? "Checking out pull request…" : "Cancelling checkout…"
      }
      ?? projection.operationOwnership.map {
        switch $0.state {
        case .active: "GitHub operation in progress…"
        case .persistingUnresolved, .deletingUnresolved: "Saving GitHub operation recovery…"
        case .unresolved:
          offersRecovery
            ? "GitHub operation outcome is unresolved. Sync to recover."
            : "GitHub operation outcome is unresolved."
        case .applied: "GitHub operation applied."
        case .notApplied: "GitHub operation was not applied."
        }
      }
    operationOwnership = projection.operationOwnership
    showsCreate =
      isAttached && projection.access == .ready
      && projection.forwardedActions?.contains("github.open_create_pull_request_modal") != false
      && projection.repositoryTargetID != nil
      && (projection.createEligible || projection.requiresRemoteSelection)
      && projection.operationOwnership?.excludesMutations != true
      && projection.checkoutProgress == nil
    createButtonTitle = projection.requiresRemoteSelection ? "Select Remote" : "Create PR"
    canLoadAutomatically =
      switch projection.access {
      case .notLoaded, .ready, .environmentUnavailable, .unreachable, .requestFailed:
        !hasNoRemotes
      default: false
      }
  }

  /// Re-reads the shown list and its checks each time the section comes into view.
  /// A branch without an upstream falls back to the repository-wide list.
  var loadOnOpenRequest: ActionRequest? {
    guard canLoadAutomatically else { return nil }
    return filterRequest(
      selectedFilter, showsCurrentBranch: showsCurrentBranch && showsCurrentBranchFilter)
  }

  /// Re-reads only the checks that can still change.
  var pollChecksRequest: ActionRequest? {
    guard ([current].compactMap { $0 } + rows).contains(where: \.isUnsettled) else { return nil }
    return loadOnOpenRequest?.onlyUnsettled
  }

  var createRequest: ActionRequest? {
    guard showsCreate, let repositoryTargetID else { return nil }
    return ActionRequest(
      id: "github.open_create_pull_request_modal",
      payload: ["target_id": .string(repositoryTargetID)])
  }

  /// The reason to show inline when a dispatch refuses to open the Create Pull Request sheet.
  static func createFailureMessage(_ result: ActionDispatchResult) -> String? {
    switch result {
    case .unavailable(let unavailable): unavailable.reason
    case .failed(let failure): failure.message
    case .succeeded, .requiresConfirmation: nil
    }
  }

  var syncRequest: ActionRequest? {
    guard let repositoryTargetID,
      operationOwnership.map({ $0.state == .unresolved }) ?? true
    else { return nil }
    return ActionRequest(
      id: "github.refresh_pull_requests",
      payload: ["target_id": .string(repositoryTargetID)])
  }

  func filterRequest(
    _ filter: GitHubPullRequestFilter, showsCurrentBranch: Bool? = nil
  ) -> ActionRequest? {
    guard let repositoryTargetID else { return nil }
    return ActionRequest(
      id: "github.select_pull_request_list",
      payload: [
        "target_id": .string(repositoryTargetID),
        "filter": .string(filter.rawValue),
        "current_branch": .string(
          String(showsCurrentBranch ?? self.showsCurrentBranch)),
      ])
  }

  func request(for row: GitPanelPullRequestRow, actionID: ActionID) -> ActionRequest? {
    guard row.actionIDs.contains(actionID), let targetID = row.targetID else { return nil }
    return ActionRequest(id: actionID, payload: ["target_id": .string(targetID)])
  }

  func request(
    for row: GitPanelPullRequestRow, menuItemID: GitPanelPullRequestContextMenuItem.ID
  ) -> ActionRequest? {
    guard let targetID = row.targetID,
      let item = row.contextMenuItems.first(where: { $0.id == menuItemID })
    else { return nil }
    var payload: [String: ActionPayload] = ["target_id": .string(targetID)]
    if let destination = item.destination {
      payload["destination"] = .string(destination)
    }
    return ActionRequest(id: item.actionID, payload: payload)
  }

  private static func status(access: GitPanelPullRequestAccess) -> String? {
    switch access {
    case .notLoaded, .loading: "Loading pull requests…"
    case .ready: nil
    case .unsupportedNetworkConfiguration:
      "Repository proxy or certificate settings are not supported by the GitHub connection."
    case .environmentUnavailable: "Repository environment could not be loaded. Sync to retry."
    case .executableMissing: "GitHub CLI was not found in the repository environment."
    case .repositoryUnresolved: "GitHub repository could not be resolved."
    case .repositoryAmbiguous: "Choose a default repository with gh repo set-default."
    case .authenticationRequired: "GitHub authentication is required."
    case .remoteUnavailable: "Can't reach this repository's Git session. Reconnect to load pull requests."
    case .unreachable: "Could not reach GitHub. Sync to retry."
    case .requestFailed: "GitHub could not complete the request. Sync to retry."
    }
  }

  private static func currentMessage(
    slice: GitPanelPullRequestSlice<GitHubPullRequestSummary?>,
    current: GitPanelPullRequestRow?, isAttached: Bool,
    requiresRemoteSelection: Bool
  ) -> String? {
    guard isAttached else { return "Detached HEAD. Create Pull Request is unavailable." }
    if requiresRemoteSelection {
      return "Select a remote to check the current branch for a pull request."
    }
    switch slice {
    case .notLoaded: return "Sync to load the current pull request."
    case .loading:
      return current == nil ? "Loading current pull request…" : "Refreshing current pull request…"
    case .accepted: return current == nil ? "No pull request for the current branch." : nil
    case .stale: return "Showing cached current pull request data."
    case .failed: return "Current pull request refresh failed."
    case .failedRetaining: return "Current pull request refresh failed. Showing retained data."
    }
  }

  private static func listMessage(
    _ slice: GitPanelPullRequestSlice<[GitHubPullRequestSummary]>
  ) -> String? {
    switch slice {
    case .notLoaded: return "Loading pull requests…"
    case .loading(let rows):
      guard let rows else { return "Loading pull requests…" }
      return rows.isEmpty ? "No pull requests." : nil
    case .accepted(let rows), .stale(let rows): return rows.isEmpty ? "No pull requests." : nil
    case .failed: return "Pull request refresh failed."
    case .failedRetaining: return "Pull request refresh failed. Showing retained data."
    }
  }
}

/// What the pull request section shows; a change is a new look at it.
struct GitPanelPullRequestLook: Equatable {
  let repositoryID: GitRepositoryID?
  let request: ActionRequest?

  /// A commit or an edit only replaces the target, so the same list is not read again for it.
  /// Right after a look it is: the look was refused if the old target was already gone.
  func request(after previous: Self, sinceLastLook: TimeInterval) -> ActionRequest? {
    guard onlyReplacesTarget(of: previous),
      sinceLastLook >= GitPanelPullRequestsProjection.sharedLookInterval
    else { return request }
    return request?.onlyUnsettled
  }

  func onlyReplacesTarget(of previous: Self) -> Bool {
    guard self != previous, repositoryID == previous.repositoryID,
      let request, let previousRequest = previous.request
    else { return false }
    return request.payload.filter { $0.key != "target_id" }
      == previousRequest.payload.filter { $0.key != "target_id" }
  }
}

extension ActionRequest {
  fileprivate var onlyUnsettled: ActionRequest {
    ActionRequest(
      id: id, payload: payload.merging(["only_unsettled": .string("true")]) { $1 })
  }
}

extension GitPanelPullRequestSlice where Value == GitHubPullRequestSummary? {
  fileprivate var isAcceptedNoCurrent: Bool {
    guard case .accepted(let value) = self else { return false }
    return value == nil
  }
}
