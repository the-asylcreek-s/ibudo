import Foundation
import IbudoCommands
import IbudoCore

extension GitFocusedRepoPanelState {
  public init(state: GitFocusedRepoState) {
    switch state {
    case .unavailable(let unavailable):
      self = .unavailable(unavailable)
    case .resolving(let target, _):
      self = .resolving(target: target)
    case .resolved(let context):
      self = .resolved(context)
    case .refreshFailed(let context, _):
      self = .refreshFailed(context: context, reason: .refreshFailed)
    }
  }
}

public enum GitPanelPendingRowOperation: String, Sendable, Equatable {
  case stage
  case unstage
}

public enum GitPanelTab: String, CaseIterable, Identifiable, Sendable, Equatable {
  case changes = "Changes"
  case history = "History"

  public var id: String { rawValue }
}

public enum GitPanelRefreshPhase: String, Sendable, Equatable {
  case idle
  case loading
  case revalidating
  case failed
}

public enum GitPanelInteraction: Sendable, Equatable {
  case selectTab(GitPanelTab)
  case selectPath(String?)
  case setExpandedNodeIDs(Set<String>)
  case setScrollAnchor(String?)
}

public struct GitPanelInlineFailure: Sendable, Equatable {
  public let actionID: ActionID
  public let message: String
  public let recovery: String

  public init(actionID: ActionID, message: String, recovery: String) {
    self.actionID = actionID
    self.message = message
    self.recovery = recovery
  }
}

public struct GitPanelTransientState: Sendable, Equatable {
  public let commitDraft: String
  public let pendingRowOperations: [String: GitPanelPendingRowOperation]
  public let isBulkOperationPending: Bool
  public let inlineFailure: GitPanelInlineFailure?
  public let repositoryKey: String?
  public let selectedTab: GitPanelTab
  public let selectedPath: String?
  public let expandedNodeIDs: Set<String>?
  public let scrollAnchor: String?
  public let isRetargeting: Bool
  public let workingTreeRefreshPhase: GitPanelRefreshPhase
  public let historyRefreshPhase: GitPanelRefreshPhase
  public let stashRefreshPhase: GitPanelRefreshPhase

  public init(
    commitDraft: String = "",
    pendingRowOperations: [String: GitPanelPendingRowOperation] = [:],
    isBulkOperationPending: Bool = false,
    inlineFailure: GitPanelInlineFailure? = nil,
    repositoryKey: String? = nil,
    selectedTab: GitPanelTab = .changes,
    selectedPath: String? = nil,
    expandedNodeIDs: Set<String>? = nil,
    scrollAnchor: String? = nil,
    isRetargeting: Bool = false,
    workingTreeRefreshPhase: GitPanelRefreshPhase = .idle,
    historyRefreshPhase: GitPanelRefreshPhase = .idle,
    stashRefreshPhase: GitPanelRefreshPhase = .idle
  ) {
    self.commitDraft = commitDraft
    self.pendingRowOperations = pendingRowOperations
    self.isBulkOperationPending = isBulkOperationPending
    self.inlineFailure = inlineFailure
    self.repositoryKey = repositoryKey
    self.selectedTab = selectedTab
    self.selectedPath = selectedPath
    self.expandedNodeIDs = expandedNodeIDs
    self.scrollAnchor = scrollAnchor
    self.isRetargeting = isRetargeting
    self.workingTreeRefreshPhase = workingTreeRefreshPhase
    self.historyRefreshPhase = historyRefreshPhase
    self.stashRefreshPhase = stashRefreshPhase
  }
}

struct GitPanelRow: Equatable, Identifiable, Sendable {
  let label: String
  let value: String

  var id: String {
    label
  }
}

struct GitPanelChangeRow: Equatable, Identifiable, Sendable {
  let id: String
  let path: String
  let title: String
  let detail: String?
  let status: GitFileStatus
  let statusTitle: String
  let pendingTitle: String?
  let actionIDs: [ActionID]
  let canStage: Bool
  let canUnstage: Bool

  var isPending: Bool {
    pendingTitle != nil
  }

  var statusCode: String {
    switch status {
    case .modified: "M"
    case .renamed: "R"
    case .deleted: "D"
    case .added, .copied, .untracked: "A"
    case .conflicted: "!"
    case .ignored: ""
    }
  }
}

enum GitPanelCheckboxState: Equatable, Sendable {
  case unchecked
  case checked
  case mixed
  case unavailable
}

struct GitPanelTreeNode: Equatable, Identifiable, Sendable {
  let id: String
  let title: String
  let row: GitPanelChangeRow?
  let children: [GitPanelTreeNode]
  let checkboxState: GitPanelCheckboxState

  var isFolder: Bool {
    row == nil
  }
}

struct GitPanelSection: Equatable, Identifiable, Sendable {
  let id: String
  let title: String
  let rows: [GitPanelChangeRow]
  let tree: [GitPanelTreeNode]
}

struct GitPanelHistoryRow: Equatable, Identifiable, Sendable {
  let id: String
  let hash: String
  let subject: String
}

struct GitPanelStashPreview: Equatable, Sendable {
  let title: String
  let subject: String?
}

private struct GitPanelResolvedContentProjection {
  let title: String
  let rows: [GitPanelRow]
  let refreshStateTitle: String
  let sections: [GitPanelSection]
  let cleanStateTitle: String?
  let cleanStateDetail: String?
  let isCommitEnabled: Bool
  let showsCommitControls: Bool
  let recentHistory: [GitPanelHistoryRow]
  let stashPreview: GitPanelStashPreview?
}

struct GitPanelModel: Equatable, Sendable {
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
  let commitDraft: String
  let isCommitEnabled: Bool
  let recentHistory: [GitPanelHistoryRow]
  let stashPreview: GitPanelStashPreview?
  let prTitle: String?
  let prStateTitle: String?
  let inlineFailure: GitPanelInlineFailure?
  let showsCommitControls: Bool
  let branchTitle: String?
  let aheadCount: Int
  let behindCount: Int
  let additions: Int
  let deletions: Int
  let isStageAllEnabled: Bool
  let isUnstageAllEnabled: Bool
  let repositoryKey: String?
  let selectedTab: GitPanelTab
  let selectedPath: String?
  let expandedNodeIDs: Set<String>?
  let scrollAnchor: String?
  let isRetargeting: Bool
  let workingTreeRefreshPhase: GitPanelRefreshPhase
  let historyRefreshPhase: GitPanelRefreshPhase
  let stashRefreshPhase: GitPanelRefreshPhase

  init(
    state: GitFocusedRepoPanelState = .unavailable(
      GitFocusedRepoUnavailableState(reason: .noTerminalContext)
    ),
    transient: GitPanelTransientState = GitPanelTransientState()
  ) {
    commitDraft = transient.commitDraft
    inlineFailure = transient.inlineFailure
    repositoryKey = transient.repositoryKey
    selectedTab = transient.selectedTab
    selectedPath = transient.selectedPath
    expandedNodeIDs = transient.expandedNodeIDs
    scrollAnchor = transient.scrollAnchor
    isRetargeting = transient.isRetargeting
    workingTreeRefreshPhase = transient.workingTreeRefreshPhase
    historyRefreshPhase = transient.historyRefreshPhase
    stashRefreshPhase = transient.stashRefreshPhase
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
      isCommitEnabled = false
      recentHistory = []
      stashPreview = nil
      prTitle = nil
      prStateTitle = nil
      showsCommitControls = false
    case .resolved(let context):
      let resolved = Self.resolvedContent(context: context, transient: transient)
      title = resolved.title
      statusTitle = "Repository ready"
      statusDetail = nil
      rows = resolved.rows
      rootTrustTitle = "Trusted root"
      primaryActionTitle = "Open Changes"
      refreshTitle = "Refresh"
      refreshStateTitle = resolved.refreshStateTitle
      sections = resolved.sections
      cleanStateTitle = resolved.cleanStateTitle
      cleanStateDetail = resolved.cleanStateDetail
      isCommitEnabled = resolved.isCommitEnabled
      recentHistory = resolved.recentHistory
      stashPreview = resolved.stashPreview
      prTitle = "Create PR"
      prStateTitle = "Unavailable"
      showsCommitControls = resolved.showsCommitControls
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
    case .refreshFailed(let context, _):
      let resolved = Self.resolvedContent(context: context, transient: transient)
      title = resolved.title
      statusTitle = "Repository metadata unavailable"
      statusDetail = "Using the last resolved repository context."
      rows = resolved.rows
      rootTrustTitle = "Trusted root"
      primaryActionTitle = "Open Changes"
      refreshTitle = "Refresh"
      refreshStateTitle = "Failed"
      sections = resolved.sections
      cleanStateTitle = resolved.cleanStateTitle
      cleanStateDetail = resolved.cleanStateDetail
      isCommitEnabled = resolved.isCommitEnabled
      recentHistory = resolved.recentHistory
      stashPreview = resolved.stashPreview
      prTitle = "Create PR"
      prStateTitle = "Unavailable"
      showsCommitControls = resolved.showsCommitControls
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
      isCommitEnabled = false
      recentHistory = []
      stashPreview = nil
      prTitle = nil
      prStateTitle = nil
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
    text.append(contentsOf: recentHistory.flatMap { [$0.hash, $0.subject] })
    if let stashPreview {
      text.append(stashPreview.title)
      text.append(contentsOf: [stashPreview.subject].compactMap { $0 })
    }
    text.append(contentsOf: [prTitle, prStateTitle].compactMap { $0 })
    if let inlineFailure {
      text.append(inlineFailure.message)
      text.append(inlineFailure.recovery)
    }
    return text
  }

  var visibleActionIDs: [ActionID] {
    var ids: [ActionID] = []
    if primaryActionTitle != nil {
      ids.append("git.open_changes")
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
    }
    return ids.reduce(into: []) { unique, id in
      if !unique.contains(id) {
        unique.append(id)
      }
    }
  }

  func request(for actionID: ActionID) -> ActionRequest? {
    switch actionID {
    case "git.open_changes":
      return primaryActionTitle == nil ? nil : ActionRequest(id: "git.open_changes")
    case "git.refresh":
      return refreshTitle == nil ? nil : ActionRequest(id: "git.refresh")
    case "git.stage_all":
      return isStageAllEnabled ? ActionRequest(id: "git.stage_all") : nil
    case "git.unstage_all":
      return isUnstageAllEnabled ? ActionRequest(id: "git.unstage_all") : nil
    case "git.commit":
      guard isCommitEnabled else {
        return nil
      }
      return ActionRequest(id: "git.commit", payload: ["message": .string(trimmedCommitDraft)])
    default:
      return nil
    }
  }

  func request(forRowPath path: String, actionID: ActionID) -> ActionRequest? {
    guard let row = row(path: path) else {
      return nil
    }
    switch actionID {
    case "git.open_changes":
      return ActionRequest(id: "git.open_changes", payload: ["path": .string(row.path)])
    case "git.stage_file", "git.unstage_file":
      guard row.actionIDs.contains(actionID) else {
        return nil
      }
      return ActionRequest(id: actionID, payload: ["path": .string(path)])
    default:
      return nil
    }
  }

  func row(path: String) -> GitPanelChangeRow? {
    sections.flatMap(\.rows).first { $0.path == path }
  }

  func openChangesRequest() -> ActionRequest? {
    request(for: "git.open_changes")
  }

  private var trimmedCommitDraft: String {
    commitDraft.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func resolvedContent(
    context: GitFocusedRepoContext,
    transient: GitPanelTransientState
  ) -> GitPanelResolvedContentProjection {
    let snapshot = context.snapshot
    let workingTree = snapshot?.workingTree
    let sections = sections(
      for: workingTree?.changedFiles ?? [],
      pending: transient.pendingRowOperations
    )
    let cleanStateTitle = workingTree?.hasChanges == false ? "Working tree clean" : nil
    let cleanStateDetail = workingTree?.hasChanges == false ? "No changes" : nil
    let hasPendingRowOperations = !transient.pendingRowOperations.isEmpty
    let isCommitEnabled =
      workingTree?.hasStagedChanges == true
      && !transient.commitDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && !hasPendingRowOperations

    return GitPanelResolvedContentProjection(
      title: displayName(for: context),
      rows: rows(for: context),
      refreshStateTitle: refreshState(for: snapshot),
      sections: sections,
      cleanStateTitle: cleanStateTitle,
      cleanStateDetail: cleanStateDetail,
      isCommitEnabled: isCommitEnabled,
      showsCommitControls: snapshot != nil,
      recentHistory: historyRows(for: snapshot?.recentHistory ?? []),
      stashPreview: stashPreview(for: snapshot?.stashes ?? [])
    )
  }

  private static func sections(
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

  private static func treeNodes(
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
          checkboxState: checkboxState(for: row)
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

  private static func checkboxState(for row: GitPanelChangeRow) -> GitPanelCheckboxState {
    if row.canStage && row.canUnstage {
      return .mixed
    }
    if row.canUnstage {
      return .checked
    }
    if row.canStage {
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

  private static func row(
    for file: GitChangedFile,
    pending: GitPanelPendingRowOperation?
  ) -> GitPanelChangeRow {
    let pendingTitle = pending.map { $0 == .stage ? "Staging" : "Unstaging" }
    let canStage = pending == nil && !isUnresolvedConflict(file) && stageable(file)
    let canUnstage = pending == nil && !isUnresolvedConflict(file) && unstageable(file)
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
      actionIDs: actions,
      canStage: canStage,
      canUnstage: canUnstage
    )
  }

  private static func rows(for context: GitFocusedRepoContext) -> [GitPanelRow] {
    var rows = [GitPanelRow(label: "Root", value: homeRelativePath(context.repoRoot))]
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
    case .noLocalCWD:
      ("Local folder unavailable", "The focused local terminal has no folder yet.")
    case .remoteGitUnavailable:
      ("Remote Git unavailable", "SSH and remote terminal Git are not available yet.")
    case .pathMissing:
      ("Local folder missing", "The focused terminal folder is not available.")
    case .pathNotAbsolute:
      ("Local folder unavailable", "The focused terminal folder is not absolute.")
    case .notARepository:
      ("No repository", "Current local folder is not in a Git repository.")
    case .gitUnavailable:
      ("Git unavailable", "Local Git is not available for the focused folder.")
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
    return "\(oldPath) -> \(file.path)"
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

  private static func isIgnored(_ file: GitChangedFile) -> Bool {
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
      return currentName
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

  private static func historyRows(for history: [GitHistoryEntry]) -> [GitPanelHistoryRow] {
    history.prefix(3).map { entry in
      GitPanelHistoryRow(
        id: entry.hash,
        hash: entry.shortHash ?? String(entry.hash.prefix(7)),
        subject: entry.subject
      )
    }
  }

  private static func stashPreview(for stashes: [GitStashEntry]) -> GitPanelStashPreview? {
    guard !stashes.isEmpty else {
      return nil
    }
    let title = stashes.count == 1 ? "1 stash" : "\(stashes.count) stashes"
    return GitPanelStashPreview(title: title, subject: stashes.first?.subject)
  }
}

extension GitPanelModel {
  var isWorkingTreeRefreshing: Bool {
    workingTreeRefreshPhase == .loading || workingTreeRefreshPhase == .revalidating
  }

  var workingTreeRefreshMessage: String? {
    switch workingTreeRefreshPhase {
    case .loading:
      sections.isEmpty ? "Loading changes…" : nil
    case .revalidating:
      nil
    case .failed:
      sections.isEmpty
        ? "Changes unavailable."
        : "Changes refresh failed. Showing cached data."
    case .idle:
      nil
    }
  }

  var historyRefreshMessage: String? {
    switch historyRefreshPhase {
    case .loading:
      "Loading history…"
    case .revalidating:
      "Refreshing history…"
    case .failed:
      recentHistory.isEmpty
        ? "History unavailable." : "History refresh failed. Showing cached data."
    case .idle:
      nil
    }
  }

  var stashRefreshMessage: String? {
    switch stashRefreshPhase {
    case .loading:
      "Loading stashes…"
    case .revalidating:
      "Refreshing stashes…"
    case .failed:
      stashPreview == nil ? "Stashes unavailable." : "Stash refresh failed. Showing cached data."
    case .idle:
      nil
    }
  }

  var expandableNodeIDs: Set<String> {
    Set(sections.map { "section:\($0.id)" })
      .union(sections.flatMap { expandableNodeIDs(in: $0.tree) })
  }

  private func expandableNodeIDs(in nodes: [GitPanelTreeNode]) -> [String] {
    nodes.reduce(into: []) { result, node in
      guard node.isFolder else {
        return
      }
      result.append("folder:\(node.id)")
      result.append(contentsOf: expandableNodeIDs(in: node.children))
    }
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
