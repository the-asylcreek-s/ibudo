import Foundation
import IbudoCore

public enum ShellActionContextFormatter {
  public static func format(
    _ context: ActionContextSnapshot, sshContext: SSHTerminalPaneContext? = nil, now: Date = Date()
  ) -> String {
    format(ActionContextDiagnosticsReport(context: context, sshContext: sshContext, now: now))
  }

  public static func format(_ report: ActionContextDiagnosticsReport) -> String {
    var lines = [
      "window: present=\(report.windowPresent)",
      "modal: present=\(report.modalPresent)",
      "config: present=\(report.configPresent)",
      "keymap: present=\(report.keymapPresent)",
      "workspace: present=\(report.workspacePresent)",
      "workspace_tab: present=\(report.workspaceTabPresent)",
      "keyboard_owner_pane: present=\(report.keyboardOwnerPresent)",
      "selected_pane: present=\(report.selectedPanePresent)",
      "delivery_target_pane: present=\(report.deliveryTargetPresent)",
      "last_terminal: present=\(report.lastTerminalPresent)",
      "keyboard_matches_selected: \(flag(report.keyboardMatchesSelected))",
      "keyboard_matches_delivery: \(flag(report.keyboardMatchesDelivery))",
      "selected_matches_delivery: \(flag(report.selectedMatchesDelivery))",
      "composer_focused: \(report.composerFocused)",
      "active_panel: present=\(report.panelPresent)",
      "selected_panel_item: present=\(report.panelSelectionPresent)",
      "repo: present=\(report.repositoryPresent) staged=\(report.stagedChanges) unstaged=\(report.unstagedChanges)",
    ]
    if let terminal = report.terminal {
      lines += [
        "terminal: \(terminal.paneKind.rawValue) cwd_source=\(terminal.cwdSource.rawValue)",
        "cwd: requested=\(terminal.requestedCWDPresent) reported=\(terminal.reportedCWDPresent) effective=\(terminal.effectiveCWDPresent)",
        "cwd_equality: requested_reported=\(flag(terminal.requestedMatchesReported)) requested_effective=\(flag(terminal.requestedMatchesEffective)) reported_effective=\(flag(terminal.reportedMatchesEffective))",
        "generations: connection=\(terminal.connectionGenerationPresent) helper=\(terminal.helperSessionPresent) provider=\(terminal.providerGenerationPresent) tool=\(terminal.toolGenerationPresent)",
        "remote_bridge: status=\(terminal.remoteBridgeStatus.rawValue) tools=\(terminal.registeredToolKinds.map(\.rawValue).joined(separator: ",")) count=\(terminal.registeredToolCount) selected=\(terminal.selectedToolKind?.rawValue ?? "none")",
        "ssh: state=\(terminal.sshCapabilityState?.rawValue ?? "unknown") diagnostic=\(terminal.sshCapabilityDiagnostic?.rawValue ?? "none")",
        "ssh_capabilities: \(terminal.sshCapabilities.map(\.rawValue).joined(separator: ","))",
        "capabilities: \(terminal.capabilities.map(\.rawValue).joined(separator: ","))",
        "unavailable_reasons: \(terminal.unavailableReasons.map(\.rawValue).joined(separator: ","))",
      ]
      lines += terminal.providerStatuses.map { "provider: \($0.kind.rawValue) status=\($0.status.rawValue)" }
    } else {
      lines.append("terminal: unavailable")
    }
    return String(lines.joined(separator: "\n").prefix(3_900))
  }

  private static func flag(_ value: Bool?) -> String {
    value.map(String.init) ?? "unknown"
  }
}
