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

struct GitPanelRow: Equatable, Identifiable, Sendable {
  let label: String
  let value: String

  var id: String {
    label
  }
}

struct GitPanelModel: Equatable, Sendable {
  let title: String
  let statusTitle: String
  let statusDetail: String?
  let rows: [GitPanelRow]
  let primaryActionTitle: String?

  init(
    state: GitFocusedRepoPanelState = .unavailable(
      GitFocusedRepoUnavailableState(reason: .noTerminalContext)
    )
  ) {
    switch state {
    case .resolving(let target):
      title = "Git"
      statusTitle = "Resolving repository"
      statusDetail = Self.sourceDetail(title: target.sourcePaneTitle, index: target.sourcePaneIndex)
      rows = []
      primaryActionTitle = nil
    case .resolved(let context):
      title = Self.displayName(for: context)
      statusTitle = "Repository ready"
      statusDetail = nil
      rows = Self.rows(for: context)
      primaryActionTitle = "Open Changes"
    case .refreshFailed(let context, _):
      title = Self.displayName(for: context)
      statusTitle = "Repository metadata unavailable"
      statusDetail = "Using the last resolved repository context."
      rows = Self.rows(for: context)
      primaryActionTitle = "Open Changes"
    case .unavailable(let unavailable):
      title = "Git"
      let message = Self.unavailableMessage(for: unavailable.reason)
      statusTitle = message.title
      statusDetail = message.detail
      rows = []
      primaryActionTitle = nil
    }
  }

  var visibleText: [String] {
    [title, statusTitle] + [statusDetail].compactMap { $0 } + rows.flatMap { [$0.label, $0.value] }
      + [primaryActionTitle].compactMap { $0 }
  }

  var visibleActionIDs: [ActionID] {
    primaryActionTitle == nil ? [] : ["git.open_changes"]
  }

  func openChangesRequest() -> ActionRequest? {
    primaryActionTitle == nil ? nil : ActionRequest(id: "git.open_changes")
  }

  private static func rows(for context: GitFocusedRepoContext) -> [GitPanelRow] {
    var rows = [GitPanelRow(label: "Root", value: homeRelativePath(context.repoRoot))]
    if let branchName = context.snapshot?.branch.currentName, !branchName.isEmpty {
      rows.append(GitPanelRow(label: "Branch", value: branchName))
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
