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
  var selectedTabID: WorkspaceTabID
  var frame: CGRect?
  var isMiniaturized: Bool
  var isFullscreen: Bool
}

struct SessionRestorePlan: Equatable {
  var mode: SessionRestoreMode
  var window: RestoredSessionWindow?
  var selectedTabID: WorkspaceTabID?
  var tabs: [WorkspaceTabRecord]
  var restoredTerminalPaneIDs: [PaneContentID]
  var warnings: [SessionRestoreWarning]
  var preservesExistingRowsOnFreshStartup: Bool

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
      selectedTabID: nil,
      tabs: [],
      restoredTerminalPaneIDs: [],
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
    return SessionRestorePlan(
      mode: mode,
      window: nil,
      selectedTabID: store?.selectedTabID,
      tabs: store?.tabs ?? [],
      restoredTerminalPaneIDs: [],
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
