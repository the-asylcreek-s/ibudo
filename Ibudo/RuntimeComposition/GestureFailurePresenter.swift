import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore

@MainActor
final class GestureFailurePresenter {
  private static let shared = GestureFailurePresenter { title, message in
    guard !LocalTerminalServer.isRunningUnderXCTest else { return }
    let keepsRow =
      GestureFailurePresenter.failedAfterReturn || title == GestureFailurePresenter.unconfirmedTitle
    Task {
      await ImagePasteNotificationService.shared.notifyGestureFailure(
        title: title, message: message, keepsRow: keepsRow)
    }
  }

  @TaskLocal static var override: GestureFailurePresenter?
  @TaskLocal static var silence = Silence.none
  /// Nothing on screen answers a failure that comes after its click returned, so it keeps a row.
  @TaskLocal private static var failedAfterReturn = false

  /// Who else tells the user. A task started by a dispatch inherits it.
  enum Silence {
    case none
    /// The palette reports what its dispatch returns, but not what fails after that.
    case untilReturn
    case all
  }

  static func silence(for source: String) -> Silence {
    switch source {
    case _ where silence == .all: .all
    case "local_control": .all
    case "command_palette": .untilReturn
    default: silence
    }
  }

  private static let sources: Set<String> = [
    "menu", "shortcut", "workspace_switcher", "workspace_tab_strip", "native_tab_button",
    "pane_surface", "browser_pane", "git_panel", "file_preview_pane",
  ]
  private static let actions: Set<ActionID> = [
    "workspace.create", "workspace.rename", "workspace.open_rename_modal", "workspace_tab.create",
    "workspace_tab.rename", "workspace_tab.clear_title", "workspace_tab.reorder", "workspace_tab.move_left",
    "workspace_tab.move_right", "terminal.new_pane", "pane.split_right",
    "pane.split_down", "pane.move_left", "pane.move_right", "pane.move_up", "pane.move_down",
    "pane.reorder_in_slot", "pane.move_to_slot", "pane.split_with_pane", "pane.rename",
    "pane.clear_title", "file_preview.open",
    "file_preview.open_remote_sibling", "browser.open_url", "git.open_diff_pane", "git.open_commit_diff", "git.open_stash_diff",
    "ssh.connect_profile", "ssh.reconnect_pane", "program.open",
  ]

  /// Menus and buttons show a failed close themselves, so only one from a key is reported here.
  private static let closes: Set<ActionID> = [
    "pane.close", "workspace_tab.close", "workspace.delete",
  ]

  /// Buttons whose refusal changes nothing on screen, so the reason itself is shown.
  private static let actionsShowingTheirReason: Set<ActionID> = [
    "git.commit", "git.amend", "git.revert_all", "git.diff_pane.revert_all",
    "git.fetch", "git.pull", "git.push", "git.publish",
  ]

  private let deliver: @MainActor (_ title: String, _ message: String) -> Void

  init(deliver: @escaping @MainActor (_ title: String, _ message: String) -> Void) {
    self.deliver = deliver
  }

  static func reportDispatch(
    _ result: ActionDispatchResult, action: ActionID, source: String, reportsRemoteRefusal: Bool
  ) {
    guard sources.contains(source) else { return }
    if reportsRemoteRefusal, case .unavailable(let refusal) = result, refusal.isRemoteWorkspaceRefusal {
      return
    }
    if actionsShowingTheirReason.contains(action) { return reportReason(result) }
    guard actions.contains(action) || source == "shortcut" && closes.contains(action) else {
      return
    }
    report(result)
  }

  /// For a button whose refusal changes nothing on screen.
  static func reportReason(_ result: ActionDispatchResult) {
    switch result {
    case .unavailable(let refusal) where !refusal.isAlreadyTold:
      report(refusal.diagnosticCode, refusal.reason)
    case .failed(let failure) where !failure.isAlreadyTold:
      report(failure.diagnostic.diagnosticCode, failure.message)
    default: break
    }
  }

  /// For a sheet's action when the sheet can no longer show the result.
  static func reportAfterReturn(_ result: ActionDispatchResult) {
    afterReturn { reportReason(result) }
  }

  /// Reports a failure that comes after its dispatch returned, so nothing else tells the user.
  static func afterReturn(_ report: () -> Void) {
    $silence.withValue(silence == .untilReturn ? .none : silence) {
      $failedAfterReturn.withValue(true, operation: report)
    }
  }

  /// An action's own result. It can also be a local precondition (no pane to the left, nothing
  /// focused), which was silent before commands existed and stays silent: only a code with its own
  /// sentence is reported.
  static func report(_ result: ActionDispatchResult) {
    switch result {
    case .unavailable(let refusal): report(result: refusal.diagnosticCode)
    case .failed(let failure): report(result: failure.diagnostic.diagnosticCode)
    case .succeeded, .requiresConfirmation: break
    }
  }

  static func report(result code: String) {
    guard let sentence = sentence(for: code) else { return }
    report(code, sentence)
  }

  /// A failed send or a missing arrival: the user is always told.
  static func report(_ code: String) {
    report(code, sentence(for: code) ?? fallback)
  }

  /// For a clicked terminal link, so the sentence names it.
  static func report(_ code: String, link path: String) {
    let name = quoted(path)
    switch code {
    case "link_not_found": report(code, "\(name) was not found.")
    case "link_folder_outside_root": report(code, "\(name) is outside this pane's folder.")
    case _ where code.hasPrefix("link_"): report(code, "\(name) could not be opened as a file.")
    default: report(code)
    }
  }

  /// For a file preview, so the sentence names the file.
  static func report(_ code: String, opening path: String) {
    let name = quoted(path)
    switch code {
    case "invalid_location", "cwd_unavailable":
      report(code, "\(name) could not be opened: its location is unavailable.")
    case "source_pane_not_found", "pane_not_found", "tab_not_found":
      report(code, "\(name) could not be opened: the pane or tab it came from was closed.")
    case _ where (sentence(for: code) ?? fallback) == fallback:
      report(code, "\(name) could not be opened.")
    default: report(code)
    }
  }

  private static func quoted(_ path: String) -> String {
    "“\((path as NSString).lastPathComponent)”"
  }

  /// Says why a port on another machine cannot open. Silent when it can.
  static func report(relay: RelayedURL) {
    if let code = relay.failureCode { report(code) }
  }

  /// Runs work its dispatch does not wait for, and reports what it throws.
  static func reporting(_ sentence: String, _ work: () async throws -> Void) async {
    do { try await work() } catch { report(error, sentence) }
  }

  /// For work its dispatch did not wait for. `failed` says what did not happen. A lost reply keeps
  /// its own sentence: the server may have acted.
  static func report(_ error: Error, _ failed: String) {
    let code = TerminalLinkOpener.reason(error)
    afterReturn {
      switch code {
      case "timeout", "disconnected", "stale_identity": report(code)
      default: report(code, failed)
      }
    }
  }

  private static let fallback = "The action could not be completed."

  static func folderMissing(_ path: String? = nil) -> String {
    "\(path.map(quoted) ?? "That folder") no longer exists. "
      + "If it was a worktree, run git worktree prune."
  }

  static func report(_ code: String, _ sentence: String) {
    guard silence == .none, !Task.isCancelled else { return }
    switch code {
    case _ where isCancellation(code): return
    case "requires_confirmation", "last_pane_rejected", "last_workspace_tab": return
    default: (override ?? shared).deliver(title(for: code), sentence)
    }
  }

  /// The palette always says why: the user picked the action by name, and a repeat is a new attempt.
  static func reportPaletteRefusal(_ message: String, _ code: String) {
    guard !isCancellation(code) else { return }
    (override ?? shared).deliver(title(for: code), message)
  }

  /// The user stopped it, such as by closing a password prompt. A stopped checkout may already have
  /// changed the branch, so that one is still reported.
  private static func isCancellation(_ code: String) -> Bool {
    code == "cancelled" || code.hasSuffix("_cancelled") && code != "github_checkout_cancelled"
  }

  private static let unconfirmedTitle = "Action not confirmed"

  private static func title(for code: String) -> String {
    if code == "github_merge_cleanup_incomplete" {
      return GitHubModalCoordinator.mergeCleanupIssuesTitle
    }
    let isUnconfirmed =
      switch code {
      case "close_not_applied", "github_owner_receipt_pending", "github_checkout_uncertain",
        "github_checkout_cancelled":
        true
      default:
        code.hasPrefix("github_") && code.hasSuffix("_unresolved") || unconfirmed(code) != nil
      }
    return isUnconfirmed ? unconfirmedTitle : "Action failed"
  }

  /// The server may still have done these, so they are not called failures.
  static func unconfirmed(_ code: String) -> String? {
    switch code {
    case "timeout", "disconnected", "stale_identity", "pane_not_arrived", "tab_not_arrived":
      sentence(for: code)
    default: nil
    }
  }

  /// What a refused new pane or tab says when its code has more to tell than "it could not be
  /// created".
  static func creationReason(_ code: String, cwd: String? = nil) -> String? {
    switch code {
    case "folder_missing": folderMissing(cwd)
    case "program_not_found", "program_folder_missing", "ssh_unavailable", "profile_not_found",
      "invalid_profile":
      sentence(for: code)
    default: unconfirmed(code)
    }
  }

  private static func sentence(for code: String) -> String? {
    switch code {
    case "session_unavailable", "remote_workspace_offline":
      "The workspace connection is unavailable."
    case "disconnected", "stale_identity":
      "The connection dropped before the server confirmed the action. Check before you repeat it."
    case "timeout":
      "The server did not confirm the action in time. It may still finish."
    case "close_not_applied":
      ImagePasteNotificationService.closeUnconfirmed
    case "pane_not_arrived", "tab_not_arrived":
      "The new item has not appeared yet. It may still arrive."
    case "pane_not_found", "source_pane_not_found", "source_pane_not_in_tab", "tab_not_found",
      "workspace_tab_not_found", "workspace_not_found", "window_not_found", "slot_not_found", "branch_not_found":
      "The item you acted on is no longer available."
    case "protected_default_workspace":
      "The default workspace cannot be renamed or deleted."
    case "invalid_tab_title", "invalid_workspace_name", "invalid_pane_title":
      "Enter a valid title or name."
    case "cwd_unavailable", "invalid_location":
      "The folder or file location is unavailable."
    case "folder_missing":
      folderMissing()
    case "program_not_found":
      "That program isn't set up here."
    case "program_folder_missing":
      "The program's folder no longer exists."
    case "link_not_a_file", "link_not_found", "link_is_directory", "link_not_regular",
      "link_loop", "link_unresolvable", "link_unresolved", "link_timeout":
      "The link could not be opened as a file."
    case "link_folder_outside_root":
      "The folder is outside this pane's folder."
    case "stash_not_found":
      "The stash is no longer available."
    case "git_timeout", "git_unavailable", "invalid_diff":
      "The diff could not be opened."
    case "invalid_url", "browser_url_malformed":
      "The browser address is invalid or too long."
    case "profile_not_found", "invalid_profile", "stale_revision":
      "The profile is unavailable or has changed."
    case "ssh_reconnect_failed":
      SSHReconnectFailure.message
    case "relay_unavailable":
      "This page's port could not be reached from this Mac."
    case "ssh_pane_closed":
      "The SSH pane this address came from is closed, so its host cannot be reached."
    case "ssh_unavailable", "helper_unavailable":
      "The required connection service is unavailable."
    case "stale_context":
      "The workspace connection or source has changed."
    case "storage_unavailable", "storage_busy", "storage_schema_too_old", "storage_schema_too_new",
      "storage_invalid_ledger", "storage_filename_conflict":
      "Workspace storage is unavailable."
    // Server and transport failures with no sentence of their own. Local preconditions stay out.
    case "internal_error", "invalid_request", "invalid_layout", "unsupported_kind",
      "unsupported_operation", "not_a_browser_pane", "invalid_response", "command_failed":
      fallback
    default:
      nil
    }
  }
}
