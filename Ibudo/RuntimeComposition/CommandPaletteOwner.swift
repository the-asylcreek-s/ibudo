import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices

/// What a palette search reads a root's files through: the mirror to rank in, and where the scan stands.
struct PaletteFileSnapshot: Sendable {
  let root: FileSearchRootIdentity?
  let mirror: FileSearchMirror
  let status: FileSearchIndexStatus
  let recordCount: Int
  /// The folder the "searched N items" note names.
  let rootLabel: String?
  /// False once the owner holds a newer snapshot, which makes an answer ranked from this one stale.
  let isCurrent: @MainActor @Sendable () -> Bool
}

/// What became of the file search the scope asked for.
enum FileSearchOutcome {
  case notRequested
  case ran
  /// An SSH folder is only read for a typed query.
  case emptyQuery
  /// No owner-side index to read.
  case noRoot
  /// The owner's scan failed.
  case failed
  /// A source changed under the search, or it was cancelled.
  case stale
}

/// One palette search: the state it keeps, and whether it is the open palette's.
struct PaletteSearchRun {
  let sources: CommandPaletteSearchSources
  let branchCache: CommandPaletteGitBranchCache
  /// Nil outside the open palette, as for local control.
  var sessionID: Int?
  /// Only a caller with no palette session to retire a failed scan asks for a fresh one.
  var retriesFailedScan = false
  /// Nil records no trace.
  var trigger: CommandPaletteSearchTrigger?
  let rootContext: @MainActor (ActionContextSnapshot) -> RootSearchContext
}

/// The workspace a palette searches: this Mac's own, or another Mac's server seen through the viewer.
@MainActor
protocol CommandPaletteOwner: Sendable {
  /// The context every search reads; a forwarded workspace uses the viewer's own focus.
  func capturedContext() -> ActionContextSnapshot
  /// Nil for this Mac, the server's installation ID for a forwarded workspace.
  /// Item usage and cached rows are kept apart per owner, since two Macs can share paths and branch names.
  var usageOwner: String? { get }
  /// Retained rows stay valid while this stays the same.
  func sourceIdentity() -> CommandPaletteSourceIdentity
  /// What the controller compares to drop a queued Enter that no longer belongs to the results.
  func controllerSourceIdentity() -> AnyHashable

  var availability: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability { get }
  func actionRows(context: RootSearchContext) -> [RootSearchRow]
  func snippetRows(context: RootSearchContext) -> [RootSearchRow]
  func programRows(context: RootSearchContext) -> [RootSearchRow]
  func profileRows(context: RootSearchContext) -> [RootSearchRow]
  func composerRows(context: RootSearchContext) -> [RootSearchRow]
  func toolRows(context: RootSearchContext) -> [RootSearchRow]
  var tools: ForwardedToolsRuntime? { get }

  var gitStore: GitFocusedRepoRuntimeStore? { get }
  var githubIDPrefix: String { get }
  /// Whether file rows offer paths of this Mac, which a forwarded workspace's files are not.
  var allowsViewerPaths: Bool { get }

  func selectedPaneRecord(in context: ActionContextSnapshot) -> PaneContentRecord?
  func sshFolder(in context: ActionContextSnapshot) -> SSHPaletteFolder?
  func searchSSHFiles(
    _ query: RootSearchQuery, context: ActionContextSnapshot, paletteSessionID: Int?
  ) async -> RootSearchSection?

  /// The tab whose index a search reads; nil when the focused pane searches a remote folder instead.
  func fileTabID(in context: ActionContextSnapshot) -> WorkspaceTabID?
  /// The index as it stands, with no waiting.
  func currentFiles(_ tabID: WorkspaceTabID) -> PaletteFileSnapshot?
  /// Asks for the index and returns what is searchable once there is something to search.
  func readyFiles(
    _ tabID: WorkspaceTabID, paletteSessionID: Int?, retriesFailedScan: Bool
  ) async -> PaletteFileSnapshot?
  func hasPendingFileIndex() -> Bool
}

extension CommandPaletteOwner {
  /// Only the focused pane decides; an SSH pane that was merely the last terminal does not.
  /// A focused SSH diff or preview searches its remote folder, never local files.
  func searchesSSHFiles(in context: ActionContextSnapshot) -> Bool {
    if context.selectedPane?.kind == .sshTerminal || context.keyboardOwnerPane?.kind == .sshTerminal {
      return true
    }
    return SSHPaletteFileSource.remoteLocation(of: selectedPaneRecord(in: context)) != nil
  }

  func hasFileSource(in context: ActionContextSnapshot) -> Bool {
    if searchesSSHFiles(in: context) { return sshFolder(in: context) != nil }
    return fileTabID(in: context).flatMap(currentFiles) != nil
  }
}

@MainActor
extension CommandRoutingLaunchBootstrap.ControllerBuilder {
  /// Nil while the workspace's server is unavailable.
  func paletteOwner() -> (any CommandPaletteOwner)? {
    switch inputs.runtimeReference.runtime?.workspaceServices ?? .local {
    case .local: LocalPaletteOwner(builder: self)
    case .forwarded(let graph): ForwardedPaletteOwner(graph: graph, actionSource: actionSource)
    case .unavailable: nil
    }
  }

  func nonFileRows(owner: any CommandPaletteOwner, context: RootSearchContext) -> [RootSearchRow] {
    // The switcher, pane and server rows name their server in their IDs and are the same in every
    // workspace.
    workspaceSwitcherRows() + paneRows() + remoteServerRows()
      + (owner.actionRows(context: context) + owner.composerRows(context: context)
        + owner.toolRows(context: context) + owner.snippetRows(context: context)
        + owner.programRows(context: context) + owner.profileRows(context: context))
      .scopingUsage(toOwner: owner.usageOwner)
  }

  func githubRows(owner: any CommandPaletteOwner, context: RootSearchContext) -> [RootSearchRow] {
    let captured = context.capturedActionContext
    guard context.activeContexts.contains(.gitPanel), let store = owner.gitStore,
      let projection = store.currentActionGitHubProjection(context: captured)
    else { return [] }
    return (Self.githubRows(
      projection: projection, idPrefix: owner.githubIDPrefix, context: context,
      availability: owner.availability)
      + Self.gitScopeRows(
        model: store.currentActionModel(context: captured), kinds: activeScopeKinds,
        context: context, availability: owner.availability))
      .scopingUsage(toOwner: owner.usageOwner)
  }
}
