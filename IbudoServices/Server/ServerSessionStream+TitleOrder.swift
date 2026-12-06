import Foundation

extension ServerSessionCommands {
  private struct PaneArguments: Encodable, Sendable {
    let paneID: String
    var title: String?
  }

  private struct TabArguments: Encodable, Sendable {
    let workspaceTabID: String
    var title: String?
    var beforeWorkspaceTabID: String?
  }

  private struct WorkspaceArguments: Encodable, Sendable {
    let workspaceID: String
    let name: String
  }

  public func renamePane(_ paneID: String, title: String) async throws {
    _ = try await command("pane.rename", arguments: PaneArguments(paneID: paneID, title: title))
  }

  public func clearPaneTitle(_ paneID: String) async throws {
    _ = try await command("pane.clear_title", arguments: PaneArguments(paneID: paneID))
  }

  public func renameTab(_ tabID: String, title: String) async throws {
    _ = try await command("tab.rename", arguments: TabArguments(workspaceTabID: tabID, title: title))
  }

  public func clearTabTitle(_ tabID: String) async throws {
    _ = try await command("tab.clear_title", arguments: TabArguments(workspaceTabID: tabID))
  }

  /// Moves the tab before `beforeTabID`, or to the end of its workspace when nil.
  public func reorderTab(_ tabID: String, before beforeTabID: String?) async throws {
    _ = try await command(
      "tab.reorder",
      arguments: TabArguments(workspaceTabID: tabID, beforeWorkspaceTabID: beforeTabID))
  }

  public func renameWorkspace(_ workspaceID: String, name: String) async throws {
    _ = try await command(
      "workspace.rename", arguments: WorkspaceArguments(workspaceID: workspaceID, name: name))
  }
}
