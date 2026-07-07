import Foundation
import IbudoCore

public enum PaneContentLifecycleState: String, Equatable, Sendable {
  case recorded
  case mounted
  case focused
  case closing
  case closed
  case destroyed
  case failed
}

public enum PaneContentClosePolicyResult: Equatable, Sendable {
  case allowed
  case rejected(String)
}

public enum PaneContentCloseResult: Equatable, Sendable {
  case closed(closedPaneContentID: PaneContentID, selectedPaneContentID: PaneContentID?)
  case lastPaneRejected
  case paneNotFound(PaneContentID)
  case tabNotFound(WorkspaceTabID)
}

public enum PaneContentReplaceResult: Equatable, Sendable {
  case replaced(oldPaneContentID: PaneContentID, newPaneContentID: PaneContentID)
  case paneNotFound(PaneContentID)
  case duplicatePaneContentID(PaneContentID)
  case tabNotFound(WorkspaceTabID)
}

public enum WorkspaceTabTerminalReplacementResult: Equatable, Sendable {
  case replaced(oldPaneContentID: PaneContentID, newPaneContentID: PaneContentID)
  case paneNotFound(PaneContentID)
  case notTerminal(PaneContentID)
}

public enum PaneContentMoveResult: Equatable, Sendable {
  case moved(paneContentID: PaneContentID, targetSlotID: PaneSlotID)
  case paneNotFound(PaneContentID)
  case slotNotFound(PaneSlotID)
  case tabNotFound(WorkspaceTabID)
}

public protocol PaneContentLifecycleRegistry: AnyObject {
  func state(for paneID: PaneContentID) -> PaneContentLifecycleState?
  func markCreated(_ pane: PaneContentRecord, at date: Date)
  func markMounted(_ paneID: PaneContentID, at date: Date)
  func markFocused(_ paneID: PaneContentID, at date: Date)
  func requestClose(_ paneID: PaneContentID, at date: Date) -> PaneContentClosePolicyResult
  func destroy(_ paneID: PaneContentID, at date: Date)
}

public struct PaneContentLifecycleContext: Equatable, Sendable {
  public var workspaceTabID: WorkspaceTabID
  public var paneKind: PaneKind?
  public var previousFocusedPaneContentID: PaneContentID?
  public var selectedSlotID: PaneSlotID?
  public var diagnosticCode: String?

  public init(
    workspaceTabID: WorkspaceTabID,
    paneKind: PaneKind? = nil,
    previousFocusedPaneContentID: PaneContentID? = nil,
    selectedSlotID: PaneSlotID? = nil,
    diagnosticCode: String? = nil
  ) {
    self.workspaceTabID = workspaceTabID
    self.paneKind = paneKind
    self.previousFocusedPaneContentID = previousFocusedPaneContentID
    self.selectedSlotID = selectedSlotID
    self.diagnosticCode = diagnosticCode
  }
}

public protocol PaneContentLifecycleRecording: AnyObject {
  func recordMount(paneID: PaneContentID, context: PaneContentLifecycleContext, at date: Date)
  func recordFocus(paneID: PaneContentID, context: PaneContentLifecycleContext, at date: Date)
  func recordClose(paneID: PaneContentID, context: PaneContentLifecycleContext, at date: Date)
  func recordFailure(paneID: PaneContentID?, context: PaneContentLifecycleContext, at date: Date)
}
