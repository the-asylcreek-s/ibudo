import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoTerminalRuntime
import os

@MainActor
final class WorkspaceStoreReference {
  let connection: ServerConnection
  var workspaceStore: WorkspaceStore?

  init(connection: ServerConnection) {
    self.connection = connection
  }

  func resolved() -> WorkspaceStore {
    guard let workspaceStore else {
      preconditionFailure("Workspace store is not initialized.")
    }
    return workspaceStore
  }
}

@MainActor
final class RuntimeReference: @unchecked Sendable {
  nonisolated let remoteDisplayed = OSAllocatedUnfairLock(initialState: false)
  weak var runtime: IbudoRuntime?
}

@MainActor
final class SessionPersistenceSchedulingReference {
  var coordinator: SessionPersistenceCoordinator?
}

@MainActor
final class SessionPersistenceDiagnosticReference {
  weak var coordinator: SessionPersistenceCoordinator?
}

@MainActor
final class CommandPaletteControllerReference {
  weak var controller: CommandPaletteController?
  var sshProfileObservation: SSHProfileRuntimeObservation?
}

@MainActor
final class LocalControlEndpointReference {
  var endpoint: LocalControlEndpointLifecycle?
}

@MainActor
final class FocusTabActionContextProvider {
  var lookup: @MainActor (WorkspaceTabID, String?) -> ActionContextSnapshot? = { _, _ in nil }

  func context(tabID: WorkspaceTabID, focusedWindowID: String?) -> ActionContextSnapshot? {
    lookup(tabID, focusedWindowID)
  }
}
