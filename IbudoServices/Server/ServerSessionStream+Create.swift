import Foundation
import IbudoCore

/// What the server made for `tab.create` and `workspace.create`. `workspaceID` is nil for a tab.
public struct SessionCreatedTab: Sendable, Equatable {
  public let workspaceID: String?
  public let tabID: String
  public let paneID: String
}

extension ServerSessionCommands {
  private struct TabCreateArguments: Encodable, Sendable {
    let sourcePaneID: String
    let program: String?
    let tabID: String?
  }

  private struct WorkspaceCreateArguments: Encodable, Sendable {
    let name: String
  }

  private struct WorkspaceDeleteArguments: Encodable, Sendable {
    let workspaceID: String
    let acknowledged: Bool
  }

  /// Asks the server for a new tab at the end of the source pane's workspace. The server picks
  /// the terminal's folder from the source pane, unless `program` names one of its programs. A
  /// sender that must know the tab before the reply names it with `tabID`, an upper-case UUID.
  public func createTab(sourcePaneID: String, program: String? = nil, tabID: String? = nil)
    async throws -> SessionCreatedTab
  {
    let reply = try await command(
      "tab.create",
      arguments: TabCreateArguments(sourcePaneID: sourcePaneID, program: program, tabID: tabID))
    return try created(reply, workspace: false)
  }

  /// Asks the server for a new workspace with one tab. A blank `name` gets the server's default.
  public func createWorkspace(name: String) async throws -> SessionCreatedTab {
    let reply = try await command(
      "workspace.create", arguments: WorkspaceCreateArguments(name: name))
    return try created(reply, workspace: true)
  }

  /// Asks the server to delete the workspace with its tabs and panes. It answers
  /// `requires_confirmation` (as a thrown `ServerServiceError.remote`) until `acknowledged` is
  /// true.
  public func deleteWorkspace(id: String, acknowledged: Bool) async throws {
    _ = try await command(
      "workspace.delete",
      arguments: WorkspaceDeleteArguments(workspaceID: id, acknowledged: acknowledged))
  }

  private func created(_ reply: SessionCommandReply, workspace: Bool) throws -> SessionCreatedTab {
    let workspaceID = reply.created["workspaceID"]
    guard let tabID = reply.created["tabID"], let paneID = reply.created["paneID"],
      !workspace || workspaceID != nil
    else { throw ServerServiceError.invalidResponse }
    return SessionCreatedTab(workspaceID: workspaceID, tabID: tabID, paneID: paneID)
  }
}
