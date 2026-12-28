import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoServices

/// One Git action on a repository, told in the bell from the moment it starts.
@MainActor
struct GitBellRun {
  /// Asked when the action ends: true while the sheet that started it is open to show why.
  @TaskLocal static var sheetShowsFailure: @MainActor () -> Bool = { false }

  private let running: String?
  private let done: String?
  private let name: String
  private let id: String
  private let subject: [AnyHashable]
  private let place: String
  private let paneID: PaneContentID
  private let notices = GitRuntimeComposition.notices

  /// `name` completes "Couldn't …" and "… not confirmed".
  private init(
    _ running: String?, done: String?, name: String, actionID: ActionID,
    repositoryID: GitRepositoryID, operationID: GitOperationID, paneID: PaneContentID
  ) {
    self.running = running
    self.done = done
    self.name = name
    id = "git-local-\(operationID.rawValue)"
    // Per action, so a success never clears the unseen failure of another, such as a push.
    subject = [repositoryID, actionID]
    place = (repositoryID.root as NSString).lastPathComponent
    self.paneID = paneID
  }

  var failedTitle: String { "Couldn't \(name.prefix(1).lowercased())\(name.dropFirst())" }
  var unconfirmedTitle: String { "\(name) not confirmed" }

  /// The bell reads which Mac the pane is on here, while the pane is still there.
  func began() {
    if let running { notices?.begin(notice(running)) }
  }

  func succeeded() {
    if let done { post(notice(done), .done) } else { dropped() }
  }

  func dropped() { notices?.drop(id) }

  /// True when the user has been told or can see it.
  @discardableResult
  func failed(_ error: GitContractError, shownElsewhere: Bool) -> Bool {
    if error.code == .cancelled {
      dropped()
      return shownElsewhere
    }
    return report(
      error.diagnosticCode == "git_outcome_uncertain" ? unconfirmedTitle : failedTitle,
      detail: error.message, shownElsewhere: shownElsewhere)
  }

  /// True when the user has been told or can see it. A sheet still has to show it, and reports it
  /// if it closes first.
  @discardableResult
  func report(_ title: String, detail: String, shownElsewhere: Bool) -> Bool {
    if shownElsewhere {
      dropped()
      return !Self.sheetShowsFailure()
    }
    guard notices != nil else { return false }
    let detail = GitDiagnosticText.domainMessage(detail)
    post(notice(title, detail: detail.trimmingCharacters(in: .whitespacesAndNewlines)), .failed)
    return true
  }

  private func notice(_ title: String, detail: String? = nil) -> BellNotice {
    BellNotice(
      id: id, subject: subject, title: title, detail: detail, place: place, paneID: paneID)
  }

  private func post(_ notice: BellNotice, _ outcome: BellOutcome) {
    Task { await notices?.announce(notice, outcome) }
  }
}

extension GitBellRun {
  init(_ mutation: GitFocusedRepoMutation) {
    let words: (running: String?, done: String?) =
      switch mutation {
      case .commit(let commit):
        commit.amend ? ("Amending…", "Amended") : ("Committing…", "Committed")
      case .revert: ("Reverting…", "Reverted")
      // The files move at once in the panel, so only a failure is worth words.
      case .file, .fileBatch, .bulk, .hunk: (nil, nil)
      }
    self.init(
      words.running, done: words.done, name: mutation.name, actionID: mutation.actionID,
      repositoryID: mutation.context.repositoryID, operationID: mutation.operationID,
      paneID: mutation.context.sourcePaneContentID)
  }

  init(
    _ target: GitBranchWorkflowTarget, actionID: ActionID, operationID: GitOperationID,
    context: GitFocusedRepoContext
  ) {
    func short(_ fullRefName: String) -> String {
      String(fullRefName.dropFirst("refs/heads/".count))
    }
    let words: (running: String, done: String, name: String)
    switch target {
    case .create(let target):
      words = ("Creating \(target.name)…", "Created \(target.name)", "Create \(target.name)")
    case .rename(let target):
      let old = short(target.currentFullRefName)
      words = ("Renaming \(old)…", "Renamed to \(target.newName)", "Rename \(old)")
    case .checkoutRemote(let target):
      let branch = target.localName
      words = ("Checking out \(branch)…", "Checked out \(branch)", "Check out \(branch)")
    case .switchLocal(let target):
      let branch = short(target.fullRefName)
      words = ("Switching to \(branch)…", "Switched to \(branch)", "Switch to \(branch)")
    case .delete(let target):
      let branch = short(target.fullRefName)
      words = ("Deleting \(branch)…", "Deleted \(branch)", "Delete \(branch)")
    case .fastForward(let target):
      let branch = short(target.fullRefName)
      words = ("Updating \(branch)…", "Updated \(branch)", "Fast-forward \(branch)")
    case .setUpstream(let target):
      let branch = short(target.fullRefName)
      words = (
        "Setting upstream of \(branch)…", "Set upstream of \(branch)", "Set upstream of \(branch)")
    case .unsetUpstream(let target):
      let branch = short(target.fullRefName)
      words = (
        "Removing upstream of \(branch)…", "Removed upstream of \(branch)",
        "Unset upstream of \(branch)")
    }
    self.init(
      words.running, done: words.done, name: words.name, actionID: actionID,
      repositoryID: context.repositoryID, operationID: operationID,
      paneID: context.sourcePaneContentID)
  }

  init(stash actionID: ActionID, operationID: GitOperationID, context: GitFocusedRepoContext) {
    let words: (running: String, done: String, name: String) =
      switch actionID.rawValue {
      case "git.apply_stash": ("Applying stash…", "Applied stash", "Apply stash")
      case "git.pop_stash": ("Popping stash…", "Popped stash", "Pop stash")
      case "git.drop_stash": ("Dropping stash…", "Dropped stash", "Drop stash")
      default: ("Stashing changes…", "Stashed changes", "Stash changes")
      }
    self.init(
      words.running, done: words.done, name: words.name, actionID: actionID,
      repositoryID: context.repositoryID, operationID: operationID,
      paneID: context.sourcePaneContentID)
  }

  init(
    checkoutOfPullRequest number: Int, repositoryID: GitRepositoryID, operationID: GitOperationID,
    paneID: PaneContentID
  ) {
    self.init(
      "Checking out #\(number)…", done: "Checked out #\(number)", name: "Check out #\(number)",
      actionID: "github.checkout_pull_request", repositoryID: repositoryID,
      operationID: operationID, paneID: paneID)
  }
}

extension GitBranchMutationResult {
  var failure: GitContractError? {
    switch self {
    case .refused(let error), .commandStarted(.failed(let error), _),
      .possiblyDispatched(.failed(let error), _):
      error
    case .commandStarted, .possiblyDispatched: nil
    }
  }
}

extension GitFocusedRepoRuntimeModel {
  /// The open Git panel is showing this very failure. A stash notification does not count: only an
  /// expanded Stashes section draws it.
  func panelShowsFailure(_ actionID: ActionID, _ diagnosticCode: String) -> Bool {
    isPanelInFront()
      && [lastInlineFailure, branchInlineNotification].contains {
        $0?.actionID == actionID && $0?.diagnosticCode == diagnosticCode
      }
  }
}
