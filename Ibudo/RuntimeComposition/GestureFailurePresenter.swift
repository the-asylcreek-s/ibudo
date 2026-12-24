import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore

@MainActor
final class GestureFailurePresenter {
  private static let shared = GestureFailurePresenter { title, message in
    guard !LocalTerminalServer.isRunningUnderXCTest else { return }
    Task { await ImagePasteNotificationService.shared.notifyGestureFailure(title: title, message: message) }
  }

  @TaskLocal static var override: GestureFailurePresenter?
  @TaskLocal static var isSuppressed = false

  private static let sources: Set<String> = [
    "menu", "shortcut", "workspace_switcher", "workspace_tab_strip", "native_tab_button",
    "pane_surface", "browser_pane", "git_panel", "file_preview_pane",
  ]
  private static let actions: Set<ActionID> = [
    "workspace.create", "workspace.rename", "workspace_tab.create", "workspace_tab.rename",
    "workspace_tab.clear_title", "workspace_tab.reorder", "terminal.new_pane", "pane.split_right",
    "pane.split_down", "pane.move_left", "pane.move_right", "pane.move_up", "pane.move_down",
    "pane.reorder_in_slot", "pane.move_to_slot", "pane.split_with_pane", "pane.rename",
    "pane.clear_title", "file_preview.open",
    "file_preview.open_remote_sibling", "browser.open_url", "git.open_diff_pane", "git.open_commit_diff", "git.open_stash_diff",
    "ssh.connect_profile",
  ]

  private let now: () -> ContinuousClock.Instant
  private let deliver: @MainActor (_ title: String, _ message: String) -> Void
  private var shown: [String: ContinuousClock.Instant] = [:]

  init(
    now: @escaping () -> ContinuousClock.Instant = { .now },
    deliver: @escaping @MainActor (_ title: String, _ message: String) -> Void
  ) {
    self.now = now
    self.deliver = deliver
  }

  static func reportDispatch(
    _ result: ActionDispatchResult, action: ActionID, source: String, reportsRemoteRefusal: Bool
  ) {
    guard sources.contains(source), actions.contains(action) else { return }
    if reportsRemoteRefusal, case .unavailable(let refusal) = result, refusal.isRemoteWorkspaceRefusal {
      return
    }
    report(result)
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

  private static let fallback = "The action could not be completed."

  static let folderMissing =
    "That folder no longer exists. If it was a worktree, run git worktree prune."

  static func report(_ code: String, _ sentence: String) {
    guard !isSuppressed, !Task.isCancelled else { return }
    switch code {
    case "cancelled", "requires_confirmation", "last_pane_rejected", "last_workspace_tab": return
    // The server may still have done these, so they are not called failures.
    case "timeout", "disconnected", "stale_identity", "pane_not_arrived", "tab_not_arrived":
      (override ?? shared).show(sentence, title: "Action not confirmed")
    default: (override ?? shared).show(sentence, title: "Action failed")
    }
  }

  private func show(_ message: String, title: String) {
    let instant = now()
    if let previous = shown[message], instant - previous < .seconds(3) { return }
    shown[message] = instant
    deliver(title, message)
  }

  private static func sentence(for code: String) -> String? {
    switch code {
    case "session_unavailable", "disconnected", "remote_workspace_offline":
      "The workspace connection is unavailable."
    case "timeout":
      "The server did not confirm the action in time. It may still finish."
    case "pane_not_arrived", "tab_not_arrived":
      "The new item has not appeared yet. It may still arrive."
    case "pane_not_found", "source_pane_not_found", "source_pane_not_in_tab", "tab_not_found",
      "workspace_not_found", "window_not_found", "slot_not_found", "branch_not_found":
      "The item you acted on is no longer available."
    case "protected_default_workspace":
      "The default workspace is protected."
    case "invalid_tab_title", "invalid_workspace_name", "invalid_pane_title":
      "Enter a valid title or name."
    case "cwd_unavailable", "invalid_location":
      "The folder or file location is unavailable."
    case "folder_missing":
      folderMissing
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
    case "relay_unavailable":
      "This page's port could not be reached from this Mac."
    case "ssh_unavailable", "helper_unavailable":
      "The required connection service is unavailable."
    case "stale_context", "stale_identity":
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
