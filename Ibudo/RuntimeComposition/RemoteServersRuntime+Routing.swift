import Foundation
import IbudoCommands
import IbudoCore

/// Which workspace an action acts on, and the route into a forwarded one.
extension RemoteServersRuntime {
  enum WorkspaceServices: Sendable {
    case local
    case forwarded(ForwardedWorkspaceGraph)
    case unavailable(serverID: String)

    nonisolated var isLocal: Bool {
      if case .local = self { return true }
      return false
    }

    func isSameOwner(as other: WorkspaceServices?) -> Bool {
      switch (self, other) {
      case (.local, .local): true
      case (.forwarded(let graph), .forwarded(let otherGraph)): graph === otherGraph
      case (.unavailable(let serverID), .unavailable(let otherServerID)): serverID == otherServerID
      default: false
      }
    }
  }

  typealias ActionTarget = WorkspaceServices
  @TaskLocal nonisolated static var actionTarget: ActionTarget?

  nonisolated static let appWideActionIDs: Set<ActionID> = Set<ActionID>([
    "command_palette.open", "settings.open", "settings.get", "settings.set", "settings.reset",
    "servers.add", "servers.turn_on", "servers.turn_off", "usage.show_report",
    "terminal.reload_config", "workspace.open_rename_modal", "workspace_tab.focus_sidebar",
    "program.edit", "updates.check", "pane.reveal_next_attention", "popup.open", "popup.put_back",
    "popup.minimise", "terminal.new_floating_pane", "terminal.close_floating_pane",
    "terminal.dock_floating_pane",
    "terminal.dock_floating_pane_as_pane", "terminal.dock_floating_pane_right",
    "terminal.dock_floating_pane_down", "terminal.dock_floating_pane_as_tab",
  ]).union(PaletteScopes.all.map(\.actionID))

  /// With a `server` payload these run on this app and reach that machine themselves.
  nonisolated static let serverRoutedWorkspaceActionIDs: Set<ActionID> = [
    "workspace.select", "workspace.rename", "workspace.delete", "pane.reveal",
  ]

  var workspaceServices: WorkspaceServices {
    guard let activeServerID else { return .local }
    guard let graph = connectedGraph(for: activeServerID) else {
      return .unavailable(serverID: activeServerID)
    }
    return .forwarded(graph)
  }

  // The retained view can still select tabs and panes while its services are offline.
  var workspaceActionTarget: ActionTarget {
    if let activeGraph { return .forwarded(activeGraph) }
    return workspaceServices
  }

  var routedActionTarget: ActionTarget { Self.actionTarget ?? workspaceActionTarget }

  func actionRoute(
    _ request: ActionRequest, context: ActionContextSnapshot
  ) -> ActionDispatcher.Route? {
    guard !Self.appWideActionIDs.contains(request.id),
      !(Self.serverRoutedWorkspaceActionIDs.contains(request.id)
        && request.payload["server"] != nil)
    else { return nil }
    let offline = ForwardedWorkspaceGraph.offlineAction
    let graph: ForwardedWorkspaceGraph
    switch routedActionTarget {
    case .local: return nil
    case .unavailable:
      return ActionDispatcher.Route(
        dispatch: { _ in .unavailable(offline) },
        dispatchAsync: { _ in .unavailable(offline) },
        availability: { .unavailable(offline) })
    case .forwarded(let captured): graph = captured
    }
    let connection = graph.connectionID
    return ActionDispatcher.Route(
      dispatch: { confirmation in
        MainActor.assumeIsolated {
          guard self.canRoute(request.id, on: graph, since: connection) else {
            return .unavailable(offline)
          }
          return graph.dispatch(request, context: context, confirmation: confirmation)
        }
      },
      dispatchAsync: { confirmation in
        guard self.canRoute(request.id, on: graph, since: connection) else {
          return .unavailable(offline)
        }
        let result = try await graph.dispatchAsync(
          request, context: context, confirmation: confirmation)
        // A finished action keeps its own result even if the link dropped since.
        guard case .requiresConfirmation = result else { return result }
        return self.canRoute(request.id, on: graph, since: connection)
          ? result : .unavailable(offline)
      },
      availability: {
        MainActor.assumeIsolated {
          guard self.canRoute(request.id, on: graph, since: connection) else {
            return .unavailable(offline)
          }
          guard graph.actionRegistry.contains(id: request.id) else {
            return .unavailable(ForwardedWorkspaceGraph.unsupportedAction)
          }
          return ActionDispatcher(registry: graph.actionRegistry).availability(
            request, context: context)
        }
      })
  }

  private func canRoute(
    _ id: ActionID, on graph: ForwardedWorkspaceGraph, since connection: UUID
  ) -> Bool {
    (isCurrent(graph) && graph.connectionID == connection)
      || (self.graph(for: graph.serverID) === graph && graph.allowsOfflineNavigation(id))
  }
}
