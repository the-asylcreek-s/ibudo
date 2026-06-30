import CoreGraphics
import Foundation
import IbudoCore
import IbudoPaneRuntime

enum SessionRestoreMode: Equatable {
  case restored
  case emptyDefault
  case disabled
  case recoveredDefault
}

struct SessionRestoreWarning: Equatable {
  var code: String
  var message: String
  var recordID: String?
}

struct RestoredSessionWindow: Equatable {
  var id: String
  var frame: CGRect?
  var isMiniaturized: Bool
  var isFullscreen: Bool
}

struct RestoredSessionWorkspace: Equatable {
  var id: WorkspaceID
  var displayIndex: Int
  var name: String
  var isDefault: Bool
  var selectedTabID: WorkspaceTabID?
  var tabs: [WorkspaceTabRecord]
  var warnings: [SessionRestoreWarning]
  var createdAt: Date
  var updatedAt: Date
}

struct SessionRestorePlan: Equatable {
  var mode: SessionRestoreMode
  var window: RestoredSessionWindow?
  var selectedWorkspaceID: WorkspaceID?
  var workspaces: [RestoredSessionWorkspace]
  var restoredTerminalPaneIDs: [PaneContentID]
  var restoredSSHTerminalPaneIDs: [PaneContentID]
  var warnings: [SessionRestoreWarning]
  var preservesExistingRowsOnFreshStartup: Bool

  var selectedTabID: WorkspaceTabID? {
    selectedWorkspace?.selectedTabID
  }

  var tabs: [WorkspaceTabRecord] {
    selectedWorkspace?.tabs ?? []
  }

  private var selectedWorkspace: RestoredSessionWorkspace? {
    guard let selectedWorkspaceID else {
      return nil
    }
    return workspaces.first { $0.id == selectedWorkspaceID } ?? workspaces.first
  }

  var containsRestorableStructure: Bool {
    switch mode {
    case .restored, .recoveredDefault:
      true
    case .emptyDefault, .disabled:
      false
    }
  }

  static func disabledPlan(warnings: [SessionRestoreWarning] = []) -> SessionRestorePlan {
    SessionRestorePlan(
      mode: .disabled,
      window: nil,
      selectedWorkspaceID: nil,
      workspaces: [],
      restoredTerminalPaneIDs: [],
      restoredSSHTerminalPaneIDs: [],
      warnings: warnings,
      preservesExistingRowsOnFreshStartup: false
    )
  }

  @MainActor
  static func defaultPlan(
    defaultTerminalCWD: String,
    mode: SessionRestoreMode = .emptyDefault,
    warnings: [SessionRestoreWarning] = []
  ) -> SessionRestorePlan {
    let store =
      mode == .recoveredDefault
      ? WorkspaceTabStore(defaultTerminalCWD: defaultTerminalCWD)
      : nil
    let workspace = store.map {
      RestoredSessionWorkspace(
        id: WorkspaceStore.defaultWorkspaceID,
        displayIndex: 1,
        name: "base",
        isDefault: true,
        selectedTabID: $0.selectedTabID,
        tabs: $0.tabs,
        warnings: warnings,
        createdAt: Date(timeIntervalSince1970: 0),
        updatedAt: Date(timeIntervalSince1970: 0)
      )
    }
    return SessionRestorePlan(
      mode: mode,
      window: nil,
      selectedWorkspaceID: workspace?.id,
      workspaces: workspace.map { [$0] } ?? [],
      restoredTerminalPaneIDs: [],
      restoredSSHTerminalPaneIDs: [],
      warnings: warnings,
      preservesExistingRowsOnFreshStartup: false
    )
  }

  @MainActor
  static func recoveredDefaultPlan(
    defaultTerminalCWD: String,
    warnings: [SessionRestoreWarning]
  ) -> SessionRestorePlan {
    defaultPlan(defaultTerminalCWD: defaultTerminalCWD, mode: .recoveredDefault, warnings: warnings)
  }
}
