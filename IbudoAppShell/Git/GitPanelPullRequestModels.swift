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
  /// Why each open pull request cannot merge now; empty means ready.
  public let mergeBlockers: [GitHubPullRequestID: [GitHubMergeBlocker]]
  /// Open pull requests in the held repository-wide list; `nil` until it was read.
  public let openCount: Int?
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
    mergeBlockers: [GitHubPullRequestID: [GitHubMergeBlocker]] = [:],
    openCount: Int? = nil,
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
    self.mergeBlockers = mergeBlockers
    self.openCount = openCount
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

/// What the section lists, as its heading offers it.
enum GitPanelPullRequestScope: CaseIterable, Sendable {
  case open
  case currentBranch
  case finished

  var filter: GitHubPullRequestFilter {
    switch self {
    case .open: .open
    case .currentBranch: .all
    // GitHub's closed pull requests include the merged ones.
    case .finished: .closed
    }
  }
}

/// One of the three bars of an open pull request: checks, review and merge.
struct GitPanelPullRequestBar: Equatable, Sendable {
  enum Tone: Equatable, Sendable {
    case idle
    case ok
    case go
    case bad
    case running
    case draft
  }

  var tone: Tone
  var label: String

  static func bars(
    summary: GitHubPullRequestSummary, checks: GitHubCheckSummary?,
    blockers: [GitHubMergeBlocker]?
  ) -> [Self] {
    var bars = [Self.checks(checks), review(summary), merge(blockers, isLoaded: checks != nil)]
    if summary.isDraft {
      bars[1].label = "Review: draft"
      bars[2].label = "Merge: draft"
      for index in bars.indices { bars[index].tone = .draft }
    } else if blockers?.isEmpty == true {
      // GitHub allows a merge over requested changes when no rule asks for reviews.
      for index in bars.indices where bars[index].tone != .bad { bars[index].tone = .go }
    }
    return bars
  }

  private static func checks(_ checks: GitHubCheckSummary?) -> Self {
    guard let counts = checks?.counts else {
      return Self(tone: .idle, label: "Checks: not loaded yet")
    }
    func label(_ parts: (count: Int, outcome: String)...) -> String {
      "Checks: "
        + parts.filter { $0.count > 0 }.map { "\($0.count) \($0.outcome)" }.joined(separator: ", ")
    }
    let unfinished = counts.pending + counts.unknown
    let passed = counts.pass + counts.skipping
    if counts.fail + counts.cancelled > 0 {
      return Self(
        tone: .bad, label: label((counts.fail, "failed"), (counts.cancelled, "cancelled")))
    }
    if unfinished > 0 {
      return Self(tone: .running, label: "Checks: \(passed) of \(passed + unfinished) done")
    }
    if passed > 0 {
      return Self(
        tone: .ok, label: label((counts.pass, "passed"), (counts.skipping, "skipped")))
    }
    return Self(tone: .idle, label: "Checks: none")
  }

  private static func review(_ summary: GitHubPullRequestSummary) -> Self {
    let decision =
      summary.reviewDecision
      ?? (summary.reviews.contains { $0.outcome == .changesRequested }
        ? .changesRequested
        : summary.reviews.contains { $0.outcome == .approved } ? .approved : nil)
    return switch decision {
    case .approved: Self(tone: .ok, label: "Review: approved")
    case .changesRequested: Self(tone: .bad, label: "Review: changes requested")
    case .reviewRequired: Self(tone: .idle, label: "Review: needs a review")
    case nil: Self(tone: .idle, label: "Review: no approval yet")
    }
  }

  /// The merge status comes with the checks.
  private static func merge(_ blockers: [GitHubMergeBlocker]?, isLoaded: Bool) -> Self {
    if blockers?.contains(.conflicts) == true {
      return Self(tone: .bad, label: "Merge: conflicts")
    }
    if !isLoaded, blockers?.contains(.checkingMergeability) != false {
      return Self(tone: .idle, label: "Merge: not loaded yet")
    }
    return Self(tone: .idle, label: blockers?.isEmpty == true ? "Merge: ready" : "Merge: waiting")
  }
}

struct GitPanelPullRequestRow: Equatable, Identifiable, Sendable {
  let summary: GitHubPullRequestSummary
  let targetID: String?
  let checks: GitHubCheckSummary?
  let isCurrent: Bool
  let isUnsettled: Bool
  var forwardedActions: Set<ActionID>? = nil
  var blockers: [GitHubMergeBlocker]?
  var defaultBaseRefName: String?
  let age: String

  var id: GitHubPullRequestID { summary.id }
  var numberTitle: String { "#\(summary.id.number)" }
  var title: String { summary.title }
  var branchTitle: String { summary.headRefName }
  /// Only a base other than the default branch is worth naming.
  var baseTitle: String? {
    summary.baseRefName == defaultBaseRefName ? nil : summary.baseRefName
  }
  /// Empty once the pull request is finished.
  var bars: [GitPanelPullRequestBar] {
    guard summary.state == .open else { return [] }
    return GitPanelPullRequestBar.bars(summary: summary, checks: checks, blockers: blockers)
  }
  var stateTitle: String { summary.state.rawValue.capitalized }
  var spokenSummary: String {
    [
      numberTitle, title, "branch \(branchTitle)", baseTitle.map { "into \($0)" },
      summary.author.map { "by \($0.login)" },
      "updated \(summary.updatedAt.formatted(date: .long, time: .shortened))",
    ].compactMap { $0 }.joined(separator: ", ")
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
  let scope: GitPanelPullRequestScope
  let openCount: Int?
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
    projection: GitPanelPullRequestsProjection, isAttached: Bool, hasNoRemotes: Bool = false,
    now: Date = .now
  ) {
    access = projection.access
    repositoryID = projection.repositoryID
    repositoryTargetID = projection.repositoryTargetID
    selectedFilter = projection.selectedFilter
    showsCurrentBranch = projection.showsCurrentBranch
    showsCurrentBranchFilter = projection.supportsCurrentBranchFilter
    scope =
      if projection.showsCurrentBranch {
        projection.supportsCurrentBranchFilter ? .currentBranch : .open
      } else {
        projection.selectedFilter == .closed || projection.selectedFilter == .merged
          ? .finished : .open
      }
    openCount = projection.openCount
    func row(
      _ summary: GitHubPullRequestSummary, targetID: String?, isCurrent: Bool
    ) -> GitPanelPullRequestRow {
      GitPanelPullRequestRow(
        summary: summary, targetID: targetID,
        checks: projection.checks[summary.id], isCurrent: isCurrent,
        isUnsettled: projection.unsettledIDs.contains(summary.id),
        forwardedActions: projection.forwardedActions,
        blockers: projection.mergeBlockers[summary.id],
        defaultBaseRefName: projection.defaultBaseRefName,
        age: GitDiffScope.age(summary.updatedAt, now: now))
    }
    let currentSummary = projection.current.value.flatMap { $0 }
    current = currentSummary.map {
      row($0, targetID: projection.currentTargetID, isCurrent: true)
    }
    var listed = Array((projection.list.value ?? []).prefix(30))
    if projection.showsCurrentBranch {
      listed = listed.filter { $0.state == .open } + listed.filter { $0.state != .open }
    }
    rows = listed.map {
      row($0, targetID: projection.rowTargetIDs[$0.id], isCurrent: $0.id == currentSummary?.id)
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

  var offeredScopes: [GitPanelPullRequestScope] {
    GitPanelPullRequestScope.allCases.filter { $0 != .currentBranch || showsCurrentBranchFilter }
  }

  func title(of scope: GitPanelPullRequestScope) -> String {
    switch scope {
    case .open:
      guard let openCount else { return "Open" }
      let limit = GitHubPullRequestListQuery.maximumCount
      return openCount >= limit ? "Open (\(limit)+)" : "Open (\(openCount))"
    case .currentBranch: return "Current Branch"
    case .finished: return "Finished"
    }
  }

  func request(for scope: GitPanelPullRequestScope) -> ActionRequest? {
    filterRequest(scope.filter, showsCurrentBranch: scope == .currentBranch)
  }

  /// Re-reads the shown list and its checks each time the section comes into view.
  /// A branch without an upstream falls back to Open.
  var loadOnOpenRequest: ActionRequest? {
    guard canLoadAutomatically else { return nil }
    if showsCurrentBranch, !showsCurrentBranchFilter { return request(for: .open) }
    return filterRequest(selectedFilter)
  }

  /// Re-reads only the checks that can still change.
  var pollChecksRequest: ActionRequest? {
    guard rows.contains(where: \.isUnsettled) else { return nil }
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
