import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore

@MainActor
final class GestureFailurePresenter {
  private static let shared = GestureFailurePresenter { message in
    guard !LocalTerminalServer.isRunningUnderXCTest else { return }
    Task { await ImagePasteNotificationService.shared.notifyGestureFailure(message: message) }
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
    "pane.reorder_in_slot", "pane.move_to_slot", "pane.split_with_pane", "file_preview.open",
    "file_preview.open_remote_sibling", "browser.open_url", "git.open_diff_pane", "git.open_commit_diff", "git.open_stash_diff",
    "ssh.connect_profile",
  ]

  private let now: () -> ContinuousClock.Instant
  private let deliver: @MainActor (String) -> Void
  private var shown: [String: ContinuousClock.Instant] = [:]

  init(
    now: @escaping () -> ContinuousClock.Instant = { .now },
    deliver: @escaping @MainActor (String) -> Void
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

  static func report(_ result: ActionDispatchResult) {
    switch result {
    case .unavailable(let refusal): report(refusal.diagnosticCode)
    case .failed(let failure): report(failure.diagnostic.diagnosticCode)
    case .succeeded, .requiresConfirmation: break
    }
  }

  static func report(_ code: String) {
    guard !isSuppressed, !Task.isCancelled else { return }
    switch code {
    case "cancelled", "requires_confirmation", "last_pane_rejected", "last_workspace_tab": return
    default: (override ?? shared).show(message(for: code))
    }
  }

  private func show(_ message: String) {
    let instant = now()
    if let previous = shown[message], instant - previous < .seconds(3) { return }
    shown[message] = instant
    deliver(message)
  }

  private static func message(for code: String) -> String {
    switch code {
    case "session_unavailable", "disconnected", "remote_workspace_offline":
      "The workspace connection is unavailable."
    case "timeout":
      "The server did not confirm the action in time."
    case "pane_not_arrived", "tab_not_arrived":
      "The server replied, but the new item did not appear."
    case "pane_not_found", "source_pane_not_found", "source_pane_not_in_tab", "tab_not_found",
      "workspace_not_found", "window_not_found", "slot_not_found", "branch_not_found",
      "missing_workspace_tab", "missing_focused_pane", "pane_adjacent_target_missing",
      "missing_pane_target_slot":
      "The item you acted on is no longer available."
    case "protected_default_workspace":
      "The default workspace is protected."
    case "invalid_tab_title", "invalid_workspace_name", "invalid_pane_title":
      "Enter a valid title or name."
    case "cwd_unavailable", "invalid_location":
      "The folder or file location is unavailable."
    case "link_not_a_file", "link_not_found", "link_is_directory", "link_not_regular",
      "link_loop", "link_unresolvable", "link_unresolved", "link_timeout":
      "The link could not be opened as a file."
    case "stash_not_found":
      "The stash is no longer available."
    case "git_timeout", "git_unavailable", "invalid_diff":
      "The diff could not be opened."
    case "invalid_url", "browser_url_malformed":
      "The browser address is invalid."
    case "profile_not_found", "invalid_profile", "stale_revision":
      "The profile is unavailable or has changed."
    case "ssh_unavailable", "helper_unavailable":
      "The required connection service is unavailable."
    case "stale_context", "stale_identity":
      "The workspace connection or source has changed."
    case "storage_unavailable", "storage_busy":
      "Workspace storage is unavailable."
    default:
      "The action could not be completed."
    }
  }
}
