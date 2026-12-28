import Foundation
import IbudoCommands
import IbudoCore

private struct GitPanelResolvedContentProjection {
  let title: String
  let rows: [GitPanelRow]
  let refreshStateTitle: String
  let sections: [GitPanelSection]
  let cleanStateTitle: String?
  let cleanStateDetail: String?
  let canCommitStagedChanges: Bool
  let isCommitEnabled: Bool
  let historyRows: [GitPanelHistoryRow]
  let stashRows: [GitPanelStashRow]
  let createStashOptions: [GitPanelStashCreateOption]
}

struct GitPanelModel: Equatable, Sendable {
  let workspaceTabID: WorkspaceTabID?
  let title: String
  let statusTitle: String
  let statusDetail: String?
  let rows: [GitPanelRow]
  let rootTrustTitle: String?
  let primaryActionTitle: String?
  let refreshTitle: String?
  let refreshStateTitle: String?
  let sections: [GitPanelSection]
  let cleanStateTitle: String?
  let cleanStateDetail: String?
  let hasRepositorySnapshot: Bool
  let isWorkingTreeTruncated: Bool
  let latestCommit: GitHistoryEntry?
  let latestCommitTargetID: String?
  let commitDraft: String
  let commitDraftProvider: GitCommitDraftProvider?
  let canCommitStagedChanges: Bool
  let isCommitEnabled: Bool
  let historyRows: [GitPanelHistoryRow]
  let stashRows: [GitPanelStashRow]
  let createStashOptions: [GitPanelStashCreateOption]
  let isStashOperationPending: Bool
  let prTitle: String?
  let prStateTitle: String?
  let pullRequests: GitPanelPullRequestModel?
  let inlineFailure: GitPanelInlineFailure?
  let stashInlineNotification: GitPanelInlineFailure?
  let branchInlineNotification: GitPanelInlineFailure?
  let showsCommitControls: Bool
  let branchTitle: String?
  let aheadCount: Int
  let behindCount: Int
  let additions: Int
  let deletions: Int
  let hasPendingFileOperations: Bool
  let isBulkOperationPending: Bool
  let isStageAllEnabled: Bool
  let isUnstageAllEnabled: Bool
  let repositoryKey: String?
  let stashPickerOwnerID: String?
  let selectedTab: GitPanelTab
  let selectedPath: String?
  let expandedNodeIDs: Set<String>?
  let scrollAnchor: String?
  let isRetargeting: Bool
  let workingTreeRefreshPhase: GitPanelRefreshPhase
  let historyRefreshPhase: GitPanelRefreshPhase
  let stashRefreshPhase: GitPanelRefreshPhase
  let diffScope: CapturedDiffSource
  let diffScopeHistory: GitDiffScopeHistory
  let repositoryPicker: GitPanelRepositoryPickerModel
  let branchPicker: GitBranchPickerModel

  static func == (lhs: GitPanelModel, rhs: GitPanelModel) -> Bool {
    lhs.repositoryKey == rhs.repositoryKey
      && lhs.stashPickerOwnerID == rhs.stashPickerOwnerID
      && lhs.selectedTab == rhs.selectedTab
      && lhs.selectedPath == rhs.selectedPath
      && lhs.expandedNodeIDs == rhs.expandedNodeIDs
      && lhs.scrollAnchor == rhs.scrollAnchor
      && lhs.isRetargeting == rhs.isRetargeting
      && lhs.workingTreeRefreshPhase == rhs.workingTreeRefreshPhase
      && lhs.historyRefreshPhase == rhs.historyRefreshPhase
      && lhs.stashRefreshPhase == rhs.stashRefreshPhase
      && lhs.diffScope == rhs.diffScope && lhs.diffScopeHistory == rhs.diffScopeHistory
      && lhs.repositoryPicker == rhs.repositoryPicker
      && lhs.branchPicker == rhs.branchPicker
      && lhs.hasRepositorySnapshot == rhs.hasRepositorySnapshot
      && lhs.isWorkingTreeTruncated == rhs.isWorkingTreeTruncated
      && lhs.latestCommit == rhs.latestCommit
      && lhs.latestCommitTargetID == rhs.latestCommitTargetID
      && lhs.commitDraft == rhs.commitDraft
      && lhs.inlineFailure == rhs.inlineFailure
      && lhs.stashInlineNotification == rhs.stashInlineNotification
      && lhs.branchInlineNotification == rhs.branchInlineNotification
      && lhs.title == rhs.title
      && lhs.statusTitle == rhs.statusTitle
      && lhs.statusDetail == rhs.statusDetail
      && lhs.rootTrustTitle == rhs.rootTrustTitle
      && lhs.primaryActionTitle == rhs.primaryActionTitle
      && lhs.refreshTitle == rhs.refreshTitle
      && lhs.refreshStateTitle == rhs.refreshStateTitle
      && lhs.cleanStateTitle == rhs.cleanStateTitle
      && lhs.cleanStateDetail == rhs.cleanStateDetail
      && lhs.canCommitStagedChanges == rhs.canCommitStagedChanges
      && lhs.isCommitEnabled == rhs.isCommitEnabled
      && lhs.stashRows == rhs.stashRows
      && lhs.createStashOptions == rhs.createStashOptions
      && lhs.isStashOperationPending == rhs.isStashOperationPending
      && lhs.prTitle == rhs.prTitle
      && lhs.prStateTitle == rhs.prStateTitle
      && lhs.pullRequests == rhs.pullRequests
      && lhs.showsCommitControls == rhs.showsCommitControls
      && lhs.branchTitle == rhs.branchTitle
      && lhs.aheadCount == rhs.aheadCount
      && lhs.behindCount == rhs.behindCount
      && lhs.additions == rhs.additions
      && lhs.deletions == rhs.deletions
      && lhs.hasPendingFileOperations == rhs.hasPendingFileOperations
      && lhs.isBulkOperationPending == rhs.isBulkOperationPending
      && lhs.isStageAllEnabled == rhs.isStageAllEnabled
      && lhs.isUnstageAllEnabled == rhs.isUnstageAllEnabled
      && lhs.rows == rhs.rows
      && lhs.sections == rhs.sections
      && lhs.historyRows == rhs.historyRows
  }

  init(
    state: GitFocusedRepoPanelState = .unavailable(
      GitFocusedRepoUnavailableState(reason: .noTerminalContext)
    ),
    transient: GitPanelTransientState = GitPanelTransientState(),
    pullRequestsProjection: GitPanelPullRequestsProjection? = nil,
    sectionCache: GitPanelSectionProjectionCache? = nil,
    now: Date = .now
  ) {
    switch state {
    case .resolved(let context), .refreshFailed(let context, _):
      hasRepositorySnapshot = context.snapshot != nil
      isWorkingTreeTruncated = context.snapshot?.workingTree.isTruncated == true
      latestCommit = context.snapshot?.branch.latestCommit
    case .resolving, .unavailable:
      hasRepositorySnapshot = false
      isWorkingTreeTruncated = false
      latestCommit = nil
    }
    latestCommitTargetID = transient.latestCommitTargetID
    commitDraft = transient.commitDraft
    commitDraftProvider = transient.commitDraftProvider
    inlineFailure = transient.inlineFailure
    stashInlineNotification = transient.stashInlineNotification
    branchInlineNotification = transient.branchInlineNotification
    repositoryKey = transient.repositoryKey
    stashPickerOwnerID = transient.stashPickerOwnerID
    selectedTab = transient.selectedTab
    selectedPath = transient.selectedPath
    expandedNodeIDs = transient.expandedNodeIDs
    scrollAnchor = transient.scrollAnchor
    hasPendingFileOperations = !transient.pendingRowOperations.isEmpty
    isBulkOperationPending = transient.isBulkOperationPending
    isRetargeting = transient.isRetargeting
    switch state {
    case .resolved, .refreshFailed:
      workingTreeRefreshPhase = transient.workingTreeRefreshPhase
    case .resolving, .unavailable:
      // The status already says why there is no diff; a leftover phase would add a stray line.
      workingTreeRefreshPhase = .idle
    }
    historyRefreshPhase = transient.historyRefreshPhase
    stashRefreshPhase = transient.stashRefreshPhase
    diffScope = transient.diffScope
    diffScopeHistory = transient.diffScopeHistory
    isStashOperationPending = transient.isStashOperationPending
    branchPicker = GitBranchPickerModel(state: state, transient: transient)
    let repositoryPickerIdentity = branchPicker.identity.flatMap { identity -> GitBranchPickerIdentity? in
      let context: GitFocusedRepoContext? = switch state {
      case .resolved(let context), .refreshFailed(let context, _): context
      case .resolving, .unavailable: nil
      }
      guard let context,
        transient.repositoryCandidates.contains(identity.repositoryID) else { return nil }
      // Several repositories only come from a parent folder. Its path may go through a symlink, which
      // git's paths never do.
      if transient.repositoryCandidates.count > 1 { return identity }
      let directory = GitRepositoryPath.lexicalRoot(transient.repositoryDiscoveryPath ?? context.localCWD)
      let parent = "/" + identity.repositoryID.root.split(separator: "/").dropLast().joined(separator: "/")
      return parent == directory ? identity : nil
    }
    repositoryPicker = GitPanelRepositoryPickerModel(
      identity: repositoryPickerIdentity, candidates: transient.repositoryCandidates,
      isRetargeting: transient.isRetargeting, statuses: transient.repositoryStatuses)
    workspaceTabID =
      switch state {
      case .resolved(let context), .refreshFailed(let context, _): context.workspaceTabID
      case .resolving, .unavailable: nil
      }
    var headerBranchTitle: String?
    var headerAheadCount = 0
    var headerBehindCount = 0
    var headerAdditions = 0
    var headerDeletions = 0
    var stageAllEnabled = false
    var unstageAllEnabled = false

    switch state {
    case .resolving(let target):
      title = "Git"
      statusTitle = "Resolving repository"
      statusDetail = Self.sourceDetail(title: target.sourcePaneTitle, index: target.sourcePaneIndex)
      rows = []
      rootTrustTitle = nil
      primaryActionTitle = nil
      refreshTitle = nil
      refreshStateTitle = nil
      sections = []
      cleanStateTitle = nil
      cleanStateDetail = nil
      canCommitStagedChanges = false
      isCommitEnabled = false
      historyRows = []
      stashRows = []
      createStashOptions = []
      prTitle = nil
      prStateTitle = nil
      pullRequests = nil
      showsCommitControls = true
    case .resolved(let context):
      let resolved = Self.resolvedContent(
        context: context,
        transient: transient,
        sectionCache: sectionCache,
        now: now
      )
      title = resolved.title
      statusTitle = context.snapshot == nil ? "Loading repository…" : "Repository ready"
      statusDetail = nil
      rows = resolved.rows
      rootTrustTitle = "Trusted root"
      primaryActionTitle = "Open Diff"
      refreshTitle = "Refresh"
      refreshStateTitle = resolved.refreshStateTitle
      sections = resolved.sections
      cleanStateTitle = resolved.cleanStateTitle
      cleanStateDetail = resolved.cleanStateDetail
      canCommitStagedChanges = resolved.canCommitStagedChanges
      isCommitEnabled = resolved.isCommitEnabled
      historyRows = resolved.historyRows
      stashRows = resolved.stashRows
      createStashOptions = resolved.createStashOptions
      prTitle = "Create PR"
      prStateTitle = "Unavailable"
      pullRequests = (pullRequestsProjection ?? transient.pullRequestsProjection).map {
        GitPanelPullRequestModel(
          projection: $0,
          isAttached: context.snapshot?.branch.isDetached != true,
          hasNoRemotes: transient.remoteSyncAvailability?.fetch == .unavailable(.noRemotes),
          now: now)
      }
      showsCommitControls = true
      let snapshot = context.snapshot
      headerBranchTitle = Self.displayBranchTitle(snapshot?.branch)
      headerAheadCount = snapshot?.branch.aheadCount ?? 0
      headerBehindCount = snapshot?.branch.behindCount ?? 0
      headerAdditions = snapshot?.workingTree.changedFiles.compactMap(\.additions).reduce(0, +) ?? 0
      headerDeletions = snapshot?.workingTree.changedFiles.compactMap(\.deletions).reduce(0, +) ?? 0
      stageAllEnabled =
        snapshot?.workingTree.hasUnstagedChanges == true
        && snapshot?.workingTree.hasConflicts == false
        && transient.pendingRowOperations.isEmpty
        && !transient.isBulkOperationPending
      unstageAllEnabled =
        snapshot?.workingTree.hasStagedChanges == true
        && transient.pendingRowOperations.isEmpty
        && !transient.isBulkOperationPending
    case .refreshFailed(let context, let reason):
      let resolved = Self.resolvedContent(
        context: context,
        transient: transient,
        sectionCache: sectionCache,
        now: now
      )
      title = resolved.title
      if reason == .remoteGitUnavailable {
        statusTitle = Self.unavailableMessage(for: reason).title
        statusDetail = GitFocusedRepoPanelState.remoteSessionLostDetail
      } else {
        statusTitle = "Repository metadata unavailable"
        statusDetail = "Using the last resolved repository context."
      }
      rows = resolved.rows
      rootTrustTitle = "Trusted root"
      primaryActionTitle = "Open Diff"
      refreshTitle = "Refresh"
      refreshStateTitle = "Failed"
      sections = resolved.sections
      cleanStateTitle = resolved.cleanStateTitle
      cleanStateDetail = resolved.cleanStateDetail
      canCommitStagedChanges = resolved.canCommitStagedChanges
      isCommitEnabled = resolved.isCommitEnabled
      historyRows = resolved.historyRows
      stashRows = resolved.stashRows
      createStashOptions = resolved.createStashOptions
      prTitle = "Create PR"
      prStateTitle = "Unavailable"
      pullRequests = (pullRequestsProjection ?? transient.pullRequestsProjection).map {
        GitPanelPullRequestModel(
          projection: $0,
          isAttached: context.snapshot?.branch.isDetached != true,
          hasNoRemotes: transient.remoteSyncAvailability?.fetch == .unavailable(.noRemotes),
          now: now)
      }
      showsCommitControls = true
      let snapshot = context.snapshot
      headerBranchTitle = Self.displayBranchTitle(snapshot?.branch)
      headerAheadCount = snapshot?.branch.aheadCount ?? 0
      headerBehindCount = snapshot?.branch.behindCount ?? 0
      headerAdditions = snapshot?.workingTree.changedFiles.compactMap(\.additions).reduce(0, +) ?? 0
      headerDeletions = snapshot?.workingTree.changedFiles.compactMap(\.deletions).reduce(0, +) ?? 0
      stageAllEnabled =
        snapshot?.workingTree.hasUnstagedChanges == true
        && snapshot?.workingTree.hasConflicts == false
        && transient.pendingRowOperations.isEmpty
        && !transient.isBulkOperationPending
      unstageAllEnabled =
        snapshot?.workingTree.hasStagedChanges == true
        && transient.pendingRowOperations.isEmpty
        && !transient.isBulkOperationPending
    case .unavailable(let unavailable):
      title = "Git"
      let message = Self.unavailableMessage(for: unavailable.reason)
      statusTitle = message.title
      statusDetail = message.detail
      rows = []
      rootTrustTitle = nil
      primaryActionTitle = nil
      refreshTitle = nil
      refreshStateTitle = nil
      sections = []
      cleanStateTitle = nil
      cleanStateDetail = nil
      canCommitStagedChanges = false
      isCommitEnabled = false
      historyRows = []
      stashRows = []
      createStashOptions = []
      prTitle = nil
      prStateTitle = nil
      pullRequests = nil
      showsCommitControls = false
    }
    branchTitle = headerBranchTitle
    aheadCount = headerAheadCount
    behindCount = headerBehindCount
    additions = headerAdditions
    deletions = headerDeletions
    isStageAllEnabled = stageAllEnabled
    isUnstageAllEnabled = unstageAllEnabled
  }

  var visibleText: [String] {
    var text = [title, statusTitle]
    text.append(contentsOf: [statusDetail].compactMap { $0 })
    text.append(contentsOf: rows.flatMap { [$0.label, $0.value] })
    text.append(contentsOf: [rootTrustTitle].compactMap { $0 })
    text.append(
      contentsOf: [primaryActionTitle, refreshTitle, refreshStateTitle].compactMap { $0 })
    text.append(contentsOf: [cleanStateTitle, cleanStateDetail].compactMap { $0 })
    text.append(
      contentsOf: sections.flatMap { section in
        [section.title]
          + section.rows.flatMap { row in
            [row.title, row.detail, row.statusTitle, row.pendingTitle].compactMap { $0 }
          }
      })
    if !commitDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      text.append(commitDraft.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    text.append(
      contentsOf: historyRows.flatMap {
        [$0.hash, $0.subject, $0.author, $0.relativeTime, $0.absoluteTime].compactMap { $0 }
      })
    text.append(
      contentsOf: stashRows.flatMap {
        [$0.selector, $0.subject, $0.branch, $0.relativeTime, $0.absoluteTime].compactMap { $0 }
      })
    text.append(contentsOf: [prTitle, prStateTitle].compactMap { $0 })
    if let pullRequests {
      text.append(
        contentsOf: [
          pullRequests.statusMessage, pullRequests.currentMessage,
          pullRequests.listMessage, pullRequests.operationMessage,
        ].compactMap { $0 })
      text.append(
        contentsOf: pullRequests.rows.flatMap {
          [$0.numberTitle, $0.title, $0.age, $0.branchTitle, $0.baseTitle, $0.summary.author?.login]
            .compactMap { $0 }
        })
    }
    if let inlineFailure {
      text.append(inlineFailure.message)
      text.append(inlineFailure.recovery)
    }
    if let stashInlineNotification {
      text.append(stashInlineNotification.message)
      text.append(stashInlineNotification.recovery)
    }
    if let branchInlineNotification {
      text.append(branchInlineNotification.message)
      text.append(branchInlineNotification.recovery)
    }
    return text
  }

  var visibleActionIDs: [ActionID] {
    var ids: [ActionID] = latestCommitRequest == nil ? [] : ["git.open_commit_diff"]
    if primaryActionTitle != nil {
      ids.append("git.open_diff_pane")
    }
    if refreshTitle != nil {
      ids.append("git.refresh")
    }
    if isStageAllEnabled {
      ids.append("git.stage_all")
    }
    if isUnstageAllEnabled {
      ids.append("git.unstage_all")
    }
    for row in sections.flatMap(\.rows) {
      ids.append(contentsOf: row.actionIDs)
    }
    if isCommitEnabled {
      ids.append("git.commit")
      if latestCommit != nil { ids.append("git.amend") }
    }
    if selectedTab == .history {
      if !historyRows.isEmpty {
        ids.append("git.open_commit_diff")
      }
      if !stashRows.isEmpty {
        ids.append("git.open_stash_diff")
      }
      if stashRows.contains(where: \.mutationsEnabled) {
        ids.append(contentsOf: ["git.apply_stash", "git.pop_stash", "git.drop_stash"])
      }
      if !isStashOperationPending && createStashOptions.contains(where: \.isAvailable) {
        ids.append("git.create_stash")
      }
    }
    return ids.reduce(into: []) { unique, id in
      if !unique.contains(id) {
        unique.append(id)
      }
    }
  }

  func request(for actionID: ActionID) -> ActionRequest? {
    switch actionID {
    case "git.open_diff_pane":
      return primaryActionTitle == nil ? nil : ActionRequest(id: "git.open_diff_pane")
    case "git.refresh":
      return refreshTitle == nil ? nil : ActionRequest(id: "git.refresh")
    case "git.stage_all":
      return isStageAllEnabled ? ActionRequest(id: "git.stage_all") : nil
    case "git.unstage_all":
      return isUnstageAllEnabled ? ActionRequest(id: "git.unstage_all") : nil
    case "git.commit", "git.amend":
      guard actionID != "git.amend" || latestCommit != nil else { return nil }
      guard isCommitEnabled else {
        return nil
      }
      return ActionRequest(id: actionID, payload: ["message": .string(trimmedCommitDraft)])
    default:
      return nil
    }
  }

  func request(forRowPath path: String, actionID: ActionID) -> ActionRequest? {
    guard let row = row(path: path) else {
      return nil
    }
    return request(for: row, actionID: actionID)
  }

  func request(for row: GitPanelChangeRow, actionID: ActionID) -> ActionRequest? {
    switch actionID {
    case "git.open_diff_pane":
      return ActionRequest(id: "git.open_diff_pane", payload: ["path": .string(row.path)])
    case "git.stage_file", "git.unstage_file":
      guard row.actionIDs.contains(actionID) else {
        return nil
      }
      return ActionRequest(id: actionID, payload: ["path": .string(row.path)])
    default:
      return nil
    }
  }

  func checkboxRequest(for node: GitPanelTreeNode, sectionID: String) -> ActionRequest? {
    guard !node.hasPendingRows else {
      return nil
    }
    let fileActionID: ActionID =
      node.checkboxState == .checked
      ? "git.unstage_file"
      : "git.stage_file"
    if let row = node.row {
      return request(for: row, actionID: fileActionID)
    }
    guard node.checkboxState != .unavailable else {
      return nil
    }
    let actionID: ActionID =
      node.checkboxState == .checked
      ? "git.unstage_folder"
      : "git.stage_folder"
    return ActionRequest(
      id: actionID,
      payload: [
        "path": .string(node.id),
        "section": .string(sectionID),
      ]
    )
  }

  func row(path: String) -> GitPanelChangeRow? {
    sections.flatMap(\.rows).first { $0.path == path }
  }

  func openDiffPaneRequest() -> ActionRequest? {
    request(for: "git.open_diff_pane")
  }

  @MainActor
  var liveCommitDraft: String {
    commitDraftProvider?.currentDraft() ?? commitDraft
  }

  @MainActor
  var isLiveCommitEnabled: Bool {
    canCommitStagedChanges
      && !liveCommitDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  @MainActor
  func liveCommitRequest(for actionID: ActionID) -> ActionRequest? {
    guard actionID == "git.commit" || actionID == "git.amend" else { return nil }
    guard actionID != "git.amend" || latestCommit != nil else { return nil }
    let trimmed = liveCommitDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard canCommitStagedChanges, !trimmed.isEmpty else { return nil }
    return ActionRequest(id: actionID, payload: ["message": .string(trimmed)])
  }

  private var trimmedCommitDraft: String {
    commitDraft.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func resolvedContent(
    context: GitFocusedRepoContext,
    transient: GitPanelTransientState,
    sectionCache: GitPanelSectionProjectionCache?,
    now: Date
  ) -> GitPanelResolvedContentProjection {
    let snapshot = context.snapshot
    let workingTree = snapshot?.workingTree
    let files = workingTree?.changedFiles ?? []
    let sections =
      sectionCache?.sections(files: files, pending: transient.pendingRowOperations)
      ?? sections(for: files, pending: transient.pendingRowOperations)
    let cleanStateTitle = workingTree?.isTruncated == false && sections.isEmpty ? "Working tree is clean" : nil
    let cleanStateDetail: String? = nil
    let hasPendingRowOperations = !transient.pendingRowOperations.isEmpty
    let canCommitStagedChanges =
      workingTree?.hasStagedChanges == true && !hasPendingRowOperations
      && !transient.isCommitPending
    let isCommitEnabled =
      canCommitStagedChanges
      && !transient.commitDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

    return GitPanelResolvedContentProjection(
      title: displayName(for: context),
      rows: rows(for: context, usesViewerHome: transient.ownerRepositoryKey == nil),
      refreshStateTitle: refreshState(for: snapshot),
      sections: sections,
      cleanStateTitle: cleanStateTitle,
      cleanStateDetail: cleanStateDetail,
      canCommitStagedChanges: canCommitStagedChanges,
      isCommitEnabled: isCommitEnabled,
      historyRows: sectionCache?.historyRows(
        for: snapshot?.recentHistory ?? [], targetIDs: transient.historyTargetIDs, now: now)
        ?? historyRows(
          for: snapshot?.recentHistory ?? [],
          targetIDs: transient.historyTargetIDs,
          now: now
        ),
      stashRows: sectionCache?.stashRows(
        for: snapshot?.stashes ?? [],
        targetIDs: transient.stashTargetIDs,
        mutationsEnabled: !transient.isStashOperationPending,
        now: now
      )
        ?? stashRows(
          for: snapshot?.stashes ?? [],
          targetIDs: transient.stashTargetIDs,
          mutationsEnabled: !transient.isStashOperationPending,
          now: now
        ),
      createStashOptions: sectionCache?.createStashOptions(
        availability: transient.stashCreateTargetAvailability)
        ?? createStashOptions(availability: transient.stashCreateTargetAvailability)
    )
  }

  static func sections(
    for files: [GitChangedFile],
    pending: [String: GitPanelPendingRowOperation]
  ) -> [GitPanelSection] {
    let buckets: [(id: String, title: String, files: [GitChangedFile])] = [
      (
        id: "tracked",
        title: "Tracked",
        files: files.filter { !isUnresolvedConflict($0) && !isUntracked($0) && !isIgnored($0) }
      ),
      (
        id: "untracked",
        title: "Untracked",
        files: files.filter { !isUnresolvedConflict($0) && isUntracked($0) }
      ),
      (
        id: "conflicts",
        title: "Conflicts",
        files: files.filter(isUnresolvedConflict)
      ),
    ]

    return buckets.compactMap { bucket in
      let rows = bucket.files
        .sorted { $0.path.localizedCaseInsensitiveCompare($1.path) == .orderedAscending }
        .map { row(for: $0, pending: pending[$0.path]) }
      return rows.isEmpty
        ? nil
        : GitPanelSection(
          id: bucket.id,
          title: bucket.title,
          rows: rows,
          tree: treeNodes(rows: rows)
        )
    }
  }

  static func treeNodes(
    rows: [GitPanelChangeRow],
    depth: Int = 0,
    parentPath: String = ""
  ) -> [GitPanelTreeNode] {
    let grouped = Dictionary(grouping: rows) { row in
      let components = row.path.split(separator: "/", omittingEmptySubsequences: true)
      return depth < components.count ? String(components[depth]) : row.path
    }

    return grouped.compactMap { component, groupedRows in
      let path = parentPath.isEmpty ? component : "\(parentPath)/\(component)"
      if groupedRows.count == 1,
        groupedRows[0].path.split(separator: "/", omittingEmptySubsequences: true).count == depth
          + 1
      {
        let row = groupedRows[0]
        return GitPanelTreeNode(
          id: row.path,
          title: component,
          row: row,
          children: [],
          checkboxState: row.checkboxState
        )
      }

      let children = treeNodes(
        rows: groupedRows,
        depth: depth + 1,
        parentPath: path
      )
      return GitPanelTreeNode(
        id: path,
        title: component,
        row: nil,
        children: children,
        checkboxState: folderCheckboxState(children: children)
      )
    }
    .sorted { lhs, rhs in
      if lhs.isFolder != rhs.isFolder {
        return lhs.isFolder
      }
      return lhs.title.localizedCaseInsensitiveCompare(rhs.title) == .orderedAscending
    }
  }

  private static func checkboxState(
    supportsStage: Bool,
    supportsUnstage: Bool
  ) -> GitPanelCheckboxState {
    if supportsStage && supportsUnstage {
      return .mixed
    }
    if supportsUnstage {
      return .checked
    }
    if supportsStage {
      return .unchecked
    }
    return .unavailable
  }

  private static func folderCheckboxState(
    children: [GitPanelTreeNode]
  ) -> GitPanelCheckboxState {
    let states = children.flatMap(leafCheckboxStates).filter { $0 != .unavailable }
    guard let first = states.first else {
      return .unavailable
    }
    return states.allSatisfy { $0 == first } ? first : .mixed
  }

  private static func leafCheckboxStates(_ node: GitPanelTreeNode) -> [GitPanelCheckboxState] {
    if node.isFolder {
      return node.children.flatMap(leafCheckboxStates)
    }
    return [node.checkboxState]
  }

  static func row(
    for file: GitChangedFile,
    pending: GitPanelPendingRowOperation?
  ) -> GitPanelChangeRow {
    let pendingTitle = pending.map { $0 == .stage ? "Staging" : "Unstaging" }
    let supportsStage = !isUnresolvedConflict(file) && stageable(file)
    let supportsUnstage = !isUnresolvedConflict(file) && unstageable(file)
    let canStage = pending == nil && supportsStage
    let canUnstage = pending == nil && supportsUnstage
    var actions: [ActionID] = []
    if canUnstage {
      actions.append("git.unstage_file")
    }
    if canStage {
      actions.append("git.stage_file")
    }
    return GitPanelChangeRow(
      id: file.path,
      path: file.path,
      title: title(for: file),
      detail: detail(for: file),
      status: file.status,
      statusTitle: statusTitle(for: file),
      pendingTitle: pendingTitle,
      // Conflicts stage through the conflict view once resolved, not the row checkbox.
      checkboxState: isUnresolvedConflict(file)
        ? .unavailable
        : checkboxState(supportsStage: supportsStage, supportsUnstage: supportsUnstage),
      actionIDs: actions,
      canStage: canStage,
      canUnstage: canUnstage
    )
  }

  private static func rows(
    for context: GitFocusedRepoContext, usesViewerHome: Bool
  ) -> [GitPanelRow] {
    let root = usesViewerHome ? homeRelativePath(context.repoRoot) : context.repoRoot
    var rows = [GitPanelRow(label: "Root", value: root)]
    if let branchName = displayBranchTitle(context.snapshot?.branch), !branchName.isEmpty {
      rows.append(GitPanelRow(label: "Branch", value: branchName))
    }
    if let upstream = context.snapshot?.branch.upstreamName, !upstream.isEmpty {
      rows.append(GitPanelRow(label: "Upstream", value: upstream))
    }
    if let sync = syncTitle(context.snapshot?.branch) {
      rows.append(GitPanelRow(label: "Sync", value: sync))
    }
    if let source = sourceDetail(title: context.sourcePaneTitle, index: context.sourcePaneIndex) {
      rows.append(GitPanelRow(label: "Source", value: source))
    }
    return rows
  }

  private static func displayName(for context: GitFocusedRepoContext) -> String {
    if let displayName = context.snapshot?.displayName.trimmingCharacters(
      in: .whitespacesAndNewlines),
      !displayName.isEmpty
    {
      return displayName
    }
    let name = URL(fileURLWithPath: context.repoRoot).lastPathComponent
    return name.isEmpty ? "Repository" : name
  }

  private static func sourceDetail(title: String, index: Int) -> String? {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    if !trimmed.isEmpty {
      return "\(trimmed) \(index)"
    }
    return index > 0 ? "Terminal \(index)" : nil
  }

  private static func unavailableMessage(
    for reason: GitFocusedRepoUnavailableReason
  ) -> (title: String, detail: String?) {
    switch reason {
    case .noTerminalContext:
      ("No terminal context", "Focus a terminal pane to resolve Git context.")
    case .noFolder:
      (
        "No folder for this pane",
        "Focus a terminal, file preview, or diff pane to resolve Git context."
      )
    case .noLocalCWD:
      ("Local folder unavailable", "The focused local terminal has no folder yet.")
    case .noRemoteCWD:
      ("Remote folder unavailable", "The focused SSH terminal has no remote folder yet.")
    case .remoteGitUnavailable:
      ("Remote Git unavailable", "Git could not use the focused SSH session.")
    case .workspaceServerUnavailable:
      ("Git unavailable", "The workspace server is offline or does not support Git.")
    case .pathMissing:
      ("Local folder missing", "The focused terminal folder is not available.")
    case .pathNotAbsolute:
      ("Local folder unavailable", "The focused terminal folder is not absolute.")
    case .notARepository:
      ("No repository", "Current folder is not in a Git repository.")
    case .gitUnavailable:
      ("Git unavailable", "Git is not available for the focused folder.")
    case .repoUnavailable, .staleResult:
      ("Repository unavailable", "Git context is not available for the focused folder.")
    case .refreshFailed:
      ("Repository metadata unavailable", "Git context is not available for the focused folder.")
    }
  }

  private static func title(for bucket: GitStatusBucket) -> String {
    switch bucket {
    case .staged:
      "Staged"
    case .unstaged:
      "Unstaged"
    case .untracked:
      "Untracked"
    case .conflicted:
      "Conflicted"
    case .renamed:
      "Renamed"
    case .deleted:
      "Deleted"
    case .ignored:
      "Ignored"
    case .partiallyStaged:
      "Partially Staged"
    }
  }

  private static func title(for file: GitChangedFile) -> String {
    guard let oldPath = file.oldPath, !oldPath.isEmpty else {
      return file.path
    }
    return "\(oldPath) → \(file.path)"
  }

  private static func detail(for file: GitChangedFile) -> String? {
    guard file.additions != nil || file.deletions != nil else {
      return nil
    }
    return "+\(file.additions ?? 0) -\(file.deletions ?? 0)"
  }

  private static func statusTitle(for file: GitChangedFile) -> String {
    if file.partiallyStaged {
      return "Partially staged"
    }
    if file.conflict != nil || file.status == .conflicted {
      return "Conflict"
    }
    return title(for: file.bucket)
  }

  private static func stageable(_ file: GitChangedFile) -> Bool {
    return file.unstagedState != .none
      || file.status == .untracked
      || file.status == .conflicted
      || file.bucket == .unstaged
      || file.bucket == .untracked
      || file.bucket == .partiallyStaged
      || file.bucket == .conflicted
  }

  private static func unstageable(_ file: GitChangedFile) -> Bool {
    guard !hasConflictState(file) else {
      return false
    }
    return file.stagedState != .none
      || file.bucket == .staged
      || file.bucket == .partiallyStaged
  }

  private static func hasConflictState(_ file: GitChangedFile) -> Bool {
    isUnresolvedConflict(file)
  }

  private static func isUnresolvedConflict(_ file: GitChangedFile) -> Bool {
    file.status == .conflicted
      || file.stagedState == .conflicted
      || file.unstagedState == .conflicted
      || file.conflict != nil
  }

  private static func isUntracked(_ file: GitChangedFile) -> Bool {
    file.status == .untracked
      || file.unstagedState == .untracked
      || file.bucket == .untracked
  }

  static func isIgnored(_ file: GitChangedFile) -> Bool {
    file.status == .ignored
      || file.stagedState == .ignored
      || file.unstagedState == .ignored
      || file.bucket == .ignored
  }

  private static func displayBranchTitle(_ branch: GitBranchSnapshot?) -> String? {
    guard let branch else {
      return nil
    }
    if let currentName = branch.currentName, !currentName.isEmpty {
      let maximumLength = 40
      guard currentName.count > maximumLength else {
        return currentName
      }
      return "\(currentName.prefix(maximumLength - 1))…"
    }
    if branch.isDetached, let oid = branch.detachedHeadOID, !oid.isEmpty {
      return "Detached \(String(oid.prefix(7)))"
    }
    return nil
  }

  private static func syncTitle(_ branch: GitBranchSnapshot?) -> String? {
    guard let branch, branch.aheadCount > 0 || branch.behindCount > 0 else {
      return nil
    }
    var parts: [String] = []
    if branch.aheadCount > 0 {
      parts.append("\(branch.aheadCount) ahead")
    }
    if branch.behindCount > 0 {
      parts.append("\(branch.behindCount) behind")
    }
    return parts.joined(separator: ", ")
  }

  private static func refreshState(for snapshot: GitRepositorySnapshot?) -> String {
    guard let snapshot else {
      return "Loading"
    }
    return snapshot.pendingOperations.contains { $0.family == .refresh || $0.family == .status }
      ? "Refreshing"
      : "Ready"
  }

}

private func homeRelativePath(_ path: String) -> String {
  let home = FileManager.default.homeDirectoryForCurrentUser.path
  if path == home {
    return "~"
  }
  if path.hasPrefix(home + "/") {
    return "~" + path.dropFirst(home.count)
  }
  return path
}
