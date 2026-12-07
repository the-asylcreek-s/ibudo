import Foundation
import IbudoCore
import Testing

@testable import IbudoPaneRuntime

struct CapturedWorkspaceLifecycleEvent: Equatable {
  var name: String
  var workspaceID: WorkspaceID
  var index: Int?
  var selectedTabID: WorkspaceTabID?
}

final class CapturingWorkspaceLifecycleRecorder: WorkspaceLifecycleRecording {
  private(set) var events: [CapturedWorkspaceLifecycleEvent] = []

  func recordWorkspaceCreate(
    workspaceID: WorkspaceID,
    workspaceName: String,
    index: Int,
    selectedTabID: WorkspaceTabID?
  ) {
    record("create", workspaceID: workspaceID, index: index, selectedTabID: selectedTabID)
  }

  func recordWorkspaceSelect(
    workspaceID: WorkspaceID,
    workspaceName: String,
    index: Int,
    selectedTabID: WorkspaceTabID?
  ) {
    record("select", workspaceID: workspaceID, index: index, selectedTabID: selectedTabID)
  }

  func recordWorkspaceRename(
    workspaceID: WorkspaceID,
    workspaceName: String,
    index: Int,
    selectedTabID: WorkspaceTabID?
  ) {
    record("rename", workspaceID: workspaceID, index: index, selectedTabID: selectedTabID)
  }

  private func record(
    _ name: String,
    workspaceID: WorkspaceID,
    index: Int?,
    selectedTabID: WorkspaceTabID?
  ) {
    events.append(
      CapturedWorkspaceLifecycleEvent(
        name: name,
        workspaceID: workspaceID,
        index: index,
        selectedTabID: selectedTabID
      )
    )
  }
}

@MainActor
func restoredWorkspace(
  id: WorkspaceID,
  name: String,
  isDefault: Bool,
  displayIndex: Int,
  selectedTabID: WorkspaceTabID,
  tab: WorkspaceTabRecord,
  now: Date = Date(timeIntervalSince1970: 1)
) -> RestoredWorkspaceRecord {
  RestoredWorkspaceRecord(
    id: id,
    displayIndex: displayIndex,
    name: name,
    isDefault: isDefault,
    selectedTabID: selectedTabID,
    tabs: [tab],
    createdAt: now,
    updatedAt: now
  )
}

@MainActor
func restoredWorkspace(
  id: WorkspaceID,
  name: String,
  isDefault: Bool,
  displayIndex: Int,
  selectedTabID: WorkspaceTabID,
  tabs: [WorkspaceTabRecord],
  now: Date = Date(timeIntervalSince1970: 1)
) -> RestoredWorkspaceRecord {
  RestoredWorkspaceRecord(
    id: id,
    displayIndex: displayIndex,
    name: name,
    isDefault: isDefault,
    selectedTabID: selectedTabID,
    tabs: tabs,
    createdAt: now,
    updatedAt: now
  )
}

func restoredTab(
  tabID: WorkspaceTabID,
  paneID: PaneContentID,
  slotID: PaneSlotID,
  focusPaneID: PaneContentID? = nil,
  sidebar: RightSidebarTabState = RightSidebarTabState(),
  now: Date
) -> WorkspaceTabRecord {
  WorkspaceTabRecord(
    id: tabID,
    displayIndex: 1,
    fallbackTitle: "Tab \(tabID.rawValue)",
    layoutState: .initial(slotID: slotID, paneContentID: paneID, now: now),
    paneContents: [
      PaneContentRecord(
        id: paneID,
        displayIndex: 1,
        kind: .terminal,
        terminalContext: TerminalPaneContext(requestedCWD: "/repo"),
        fallbackTitle: "Terminal"
      )
    ],
    sidebarState: sidebar,
    focusState: WorkspaceTabFocusState(
      selectedPaneContentID: focusPaneID ?? paneID,
      lastFocusedTerminalLikePaneContentID: focusPaneID ?? paneID,
      focusHistory: [focusPaneID ?? paneID]
    ),
    createdAt: now,
    updatedAt: now
  )
}
