import IbudoCore
import Observation

/// Bridges `workspace.open_rename_modal` to the workspace switcher, which owns the rename sheet.
@MainActor
@Observable
public final class WorkspaceRenameIntentState {
  public private(set) var requested: ServerResourceReference?

  public init() {}

  public func request(_ workspace: ServerResourceReference) {
    requested = workspace
  }

  public func clear() {
    requested = nil
  }
}
