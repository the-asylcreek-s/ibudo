import Foundation
import IbudoCore

public struct ActionContextDiagnosticsReport: Equatable, Sendable {
  public let windowPresent: Bool
  public let modalPresent: Bool
  public let configPresent: Bool
  public let keymapPresent: Bool
  public let workspacePresent: Bool
  public let workspaceTabPresent: Bool
  public let keyboardOwnerPresent: Bool
  public let selectedPanePresent: Bool
  public let deliveryTargetPresent: Bool
  public let lastTerminalPresent: Bool
  public let keyboardMatchesSelected: Bool?
  public let keyboardMatchesDelivery: Bool?
  public let selectedMatchesDelivery: Bool?
  public let composerFocused: Bool
  public let panelPresent: Bool
  public let panelSelectionPresent: Bool
  public let repositoryPresent: Bool
  public let stagedChanges: Bool
  public let unstagedChanges: Bool
  public let terminal: TerminalDiagnosticsReport?

  /// sshContext must belong to the delivery target, or the last terminal when no target resolves.
  public init(
    context: ActionContextSnapshot, sshContext: SSHTerminalPaneContext? = nil, now: Date = Date()
  ) {
    windowPresent = context.focusedWindowID != nil
    modalPresent = context.modalState != nil
    configPresent = context.configState != nil
    keymapPresent = context.keymapState != nil
    workspacePresent = context.workspace != nil
    workspaceTabPresent = context.workspaceTab != nil
    keyboardOwnerPresent = context.keyboardOwnerPane != nil
    selectedPanePresent = context.selectedPane != nil
    deliveryTargetPresent = context.deliveryTargetPane != nil
    lastTerminalPresent = context.lastTerminalLikePane != nil
    keyboardMatchesSelected = Self.matches(context.keyboardOwnerPane?.id, context.selectedPane?.id)
    keyboardMatchesDelivery = Self.matches(context.keyboardOwnerPane?.id, context.deliveryTargetPane?.id)
    selectedMatchesDelivery = Self.matches(context.selectedPane?.id, context.deliveryTargetPane?.id)
    composerFocused = context.composerFocused
    panelPresent = context.activePanelMode != nil
    panelSelectionPresent = context.selectedPanelItemID != nil
    repositoryPresent = context.repo != nil
    stagedChanges = context.repo?.hasStagedChanges ?? false
    unstagedChanges = context.repo?.hasUnstagedChanges ?? false
    terminal = (context.deliveryTargetPane?.resolvedTerminalContext
      ?? context.lastTerminalLikePane?.resolvedTerminalContext).map {
        TerminalDiagnosticsReport(resolved: $0, sshContext: sshContext, now: now)
      }
  }

  private static func matches(_ lhs: PaneContentID?, _ rhs: PaneContentID?) -> Bool? {
    guard let lhs, let rhs else { return nil }
    return lhs == rhs
  }
}
