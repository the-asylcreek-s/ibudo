import Foundation
import IbudoCore

/// Where the server puts a new pane relative to its source pane.
public enum PaneCreatePlacement: String, Encodable, Sendable {
  case sameSlot
  case splitRight
  case splitBelow
}

extension ServerSessionCommands {
  private struct TerminalArguments: Encodable, Sendable {
    let workspaceTabID: String
    let sourcePaneID: String
    let placement: PaneCreatePlacement
    let cwd: String?
    let program: String?
    let kind = "terminal"
  }

  /// Asks the server for a new terminal next to `sourcePaneID`, in `cwd` or else the folder the
  /// server picks. `program` names one of the server's programs, which then decides the folder.
  /// Returns the new pane's id.
  public func createPane(
    tabID: String, sourcePaneID: String, placement: PaneCreatePlacement, cwd: String? = nil,
    program: String? = nil
  ) async throws -> String {
    let reply = try await command(
      "pane.create",
      arguments: TerminalArguments(
        workspaceTabID: tabID, sourcePaneID: sourcePaneID, placement: placement, cwd: cwd,
        program: program))
    let pane = try reply.createdPane()
    guard !pane.reused else { throw ServerServiceError.invalidResponse }
    return pane.paneID
  }

  private struct PreviewArguments: Encodable, Sendable {
    struct Location: Encodable, Sendable {
      let path: String
      let rootPath: String?
      let sshPaneID: String?
      let sourceName: String?
    }

    let workspaceTabID: String
    let sourcePaneID: String
    let placement = "sameSlot"
    let kind = "filePreview"
    let location: Location
  }

  /// Asks the server for a file preview in the slot of `sourcePaneID`. The server reuses a preview
  /// of the same file in the tab, and says so.
  public func createPreview(
    tabID: String, sourcePaneID: String, location: FilePreviewLocation
  ) async throws -> (paneID: String, reused: Bool) {
    let wire: PreviewArguments.Location
    switch location {
    case .local(let file):
      wire = .init(path: file.path, rootPath: file.rootPath, sshPaneID: nil, sourceName: nil)
    case .remote(let file):
      wire = .init(
        path: file.path, rootPath: file.rootPath, sshPaneID: file.sourcePaneContentID.rawValue,
        sourceName: file.sourceName)
    }
    let reply = try await command(
      "pane.create",
      arguments: PreviewArguments(
        workspaceTabID: tabID, sourcePaneID: sourcePaneID, location: wire))
    let pane = try reply.createdPane()
    return (pane.paneID, pane.reused)
  }
}
