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
  public let inlineFailure: GitPanelInlineFailure?

  public init(
    commitDraft: String = "",
    pendingRowOperations: [String: GitPanelPendingRowOperation] = [:],
    inlineFailure: GitPanelInlineFailure? = nil
  ) {
    self.commitDraft = commitDraft
    self.pendingRowOperations = pendingRowOperations
    self.inlineFailure = inlineFailure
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
  let statusTitle: String
  let pendingTitle: String?
  let actionIDs: [ActionID]
  let canStage: Bool
  let canUnstage: Bool

  var isPending: Bool {
    pendingTitle != nil
  }
}

struct GitPanelSection: Equatable, Identifiable, Sendable {
  let id: GitStatusBucket
  let title: String
  let rows: [GitPanelChangeRow]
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

  init(
    state: GitFocusedRepoPanelState = .unavailable(
      GitFocusedRepoUnavailableState(reason: .noTerminalContext)
    ),
    transient: GitPanelTransientState = GitPanelTransientState()
  ) {
    commitDraft = transient.commitDraft
    inlineFailure = transient.inlineFailure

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
  ) -> (
    title: String,
    rows: [GitPanelRow],
    refreshStateTitle: String,
    sections: [GitPanelSection],
    cleanStateTitle: String?,
    cleanStateDetail: String?,
    isCommitEnabled: Bool,
    showsCommitControls: Bool,
    recentHistory: [GitPanelHistoryRow],
    stashPreview: GitPanelStashPreview?
  ) {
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

    return (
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
    bucketOrder.compactMap { bucket in
      let rows = files.filter { $0.bucket == bucket }.map {
        row(for: $0, pending: pending[$0.path])
      }
      return rows.isEmpty ? nil : GitPanelSection(id: bucket, title: title(for: bucket), rows: rows)
    }
  }

  private static func row(
    for file: GitChangedFile,
    pending: GitPanelPendingRowOperation?
  ) -> GitPanelChangeRow {
    let pendingTitle = pending.map { $0 == .stage ? "Staging" : "Unstaging" }
    let canStage = pending == nil && stageable(file)
    let canUnstage = pending == nil && unstageable(file)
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
      statusTitle: statusTitle(for: file),
      pendingTitle: pendingTitle,
      actionIDs: actions,
      canStage: canStage,
      canUnstage: canUnstage
    )
  }

  private static func rows(for context: GitFocusedRepoContext) -> [GitPanelRow] {
    var rows = [GitPanelRow(label: "Root", value: homeRelativePath(context.repoRoot))]
    if let branchName = branchTitle(context.snapshot?.branch), !branchName.isEmpty {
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

  private static var bucketOrder: [GitStatusBucket] {
    [.staged, .unstaged, .untracked, .conflicted, .renamed, .deleted, .partiallyStaged]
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
    file.status == .conflicted
      || file.stagedState == .conflicted
      || file.unstagedState == .conflicted
      || file.bucket == .conflicted
      || file.conflict != nil
  }

  private static func branchTitle(_ branch: GitBranchSnapshot?) -> String? {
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
