import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices

extension CommandRoutingLaunchBootstrap.ControllerBuilder {
  func addressedSearch(
    _ query: RootSearchQuery, capturedContext: ActionContextSnapshot, limit: Int,
    scope: PaletteScope?
  ) async throws -> [RootSearchRow] {
    let captured = refreshedRemoteToolSearchContext(capturedContext)
    let context = RootSearchContext(
      capturedActionContext: captured,
      activeContexts: ActionContextDeriver.paletteContexts(for: captured),
      paletteOpen: false)
    let owner = LocalPaletteOwner(builder: self)
    let ready = nonFileRows(owner: owner, context: context)
    let github = githubRows(owner: owner, context: context)
    let usage = inputs.usageScoreCache.scores
    let branchInput = CommandPaletteGitBranchInput.capture(
      runtime: inputs.runtimeReference.runtime, context: captured)
    // The palette cache cancels its previous preparation when the repository changes.
    let addressedBranchCache = CommandPaletteGitBranchCache()
    async let branches = addressedBranchCache.snapshot(for: branchInput)
    // Indexed files only exist in the Files scope, so other searches never build the index.
    let files =
      scope?.kinds.contains(.file) == true
      ? try await addressedFileSnapshot(captured, query: query) : nil
    var snapshot = CommandPaletteRootSearchSnapshot(
      query: query, context: context, nonFileRows: [], usage: usage,
      fileRoot: files?.root, fileMirror: files?.mirror)
    snapshot.scope = scope
    let fileRows = try await CommandPaletteRootSearchEvaluator().fileRows(snapshot)
    let branchSnapshot = try await branches
    let sections = try await CommandPaletteRootSearchEvaluator.rank(
      query, rows: ready + (branchSnapshot?.candidates ?? []) + github + fileRows,
      usage: usage, context: context, limit: limit, scope: scope
    )
    return CommandPaletteGitBranchCache.materialize(
      sections, snapshot: branchSnapshot, context: captured,
      availability: { request, context in
        trace.commandRoutingRuntime.dispatcher.availability(request, context: context)
      }
    ).flatMap(\.rows)
  }

  private func addressedFileSnapshot(
    _ context: ActionContextSnapshot, query: RootSearchQuery
  ) async throws -> (root: FileSearchRootIdentity, mirror: FileSearchMirror)? {
    guard let workspaceID = context.workspace?.id, let tabID = context.workspaceTab?.id
    else { return nil }
    _ = await inputs.fileSearchRuntimeStore.model(for: tabID)?.settledMirror()
    let cached = inputs.fileSearchRuntimeStore.currentRootSearchSnapshot(for: tabID)
    let pane: PaneContentID
    let cwd: String
    switch AddressedFileSource(context) {
    case .none:
      return nil
    case .focusedPanel:
      guard let cached else { return nil }
      if cached.recordCount > 0 { return (cached.root, cached.mirror) }
      if cached.status.isSearchFailure { throw LocalControlSearchRefusal.indexFailed }
      return nil
    case .terminal(let id, let folder):
      pane = id
      cwd = folder
    }

    let root = try? FileTreePolicy.validateLocalAbsolutePath(cwd)
    if let cached, cached.root.rootPath == root, cached.recordCount > 0 {
      return (cached.root, cached.mirror)
    }

    guard !query.normalized.isEmpty else { return nil }
    let index = await inputs.fileSearchIndexer(
      LocalFileSearchIndexRequest(
        workspaceID: workspaceID, workspaceTabID: tabID, rootPath: cwd,
        sourcePaneContentID: pane, noise: inputs.fileSearchRuntimeStore.noiseNames(),
        budget: FileSearchScannerBudget(maxRecordCount: 5_000, maxElapsedMilliseconds: 750)
      ))
    if index.records.isEmpty, index.status.isSearchFailure {
      throw LocalControlSearchRefusal.indexFailed
    }
    return index.rootIdentity.map { ($0, FileSearchMirror(records: index.records)) }
  }

  /// Local control's forwarded `search.query`: the palette's search for the displayed tab's
  /// focused pane, read through the owner. Whatever it can't search it refuses, so a caller never
  /// mistakes "not searched" for "no matches".
  func addressedForwardedSearch(
    _ query: RootSearchQuery, graph: ForwardedWorkspaceGraph, addressed: ActionContextSnapshot,
    limit: Int, scope: PaletteScope?
  ) async -> LocalControlForwardedSearchOutcome {
    let owner = ForwardedPaletteOwner(graph: graph, actionSource: actionSource)
    let captured = owner.capturedContext()
    guard captured.workspaceTab?.id == addressed.workspaceTab?.id else {
      return .unavailable(Self.forwardedSearchNotDisplayed)
    }
    if let pane = addressed.deliveryTargetPane, pane.id != captured.selectedPane?.id {
      return .unavailable(Self.forwardedSearchNotFocusedPane)
    }
    var sections: [RootSearchSection] = []
    // Like `addressedSearch`: a fresh cache, so a racing query never cancels the palette's branches.
    let outcome = await search(
      owner: owner, query, scope: scope,
      run: PaletteSearchRun(
        sources: CommandPaletteSearchSources(), branchCache: CommandPaletteGitBranchCache(),
        retriesFailedScan: true,
        rootContext: {
          RootSearchContext(
            capturedActionContext: $0, activeContexts: ActionContextDeriver.paletteContexts(for: $0),
            paletteOpen: false)
        })
    ) { published, _ in
      sections = published
      return true
    }
    if sections.contains(where: {
      $0.rows.isEmpty && $0.note == SSHPaletteFileSource.unavailableNote
    }) {
      return .unavailable(Self.forwardedSearchRemoteFolder)
    }
    switch outcome {
    case .notRequested, .ran: break
    case .stale: return .unavailable(Self.forwardedSearchStale)
    case .emptyQuery: return .unavailable(Self.forwardedSearchQueryRequired)
    case .noRoot: return .unavailable(ForwardedFilesRuntime.unavailable)
    case .failed: return .unavailable(Self.forwardedSearchIndexFailed)
    }
    return .rows(Array(sections.flatMap(\.rows).prefix(limit)))
  }

  private static let forwardedSearchNotDisplayed = ActionUnavailable(
    reason: "Search is only available for the displayed tab of a remote workspace.",
    diagnosticCode: "forwarded_search_tab_not_displayed")
  private static let forwardedSearchNotFocusedPane = ActionUnavailable(
    reason: "Search on a remote workspace follows the displayed tab's focused pane.",
    diagnosticCode: "forwarded_search_pane_not_focused")
  private static let forwardedSearchStale = ActionUnavailable(
    reason: "The remote workspace changed during the search.",
    diagnosticCode: "forwarded_search_stale")
  private static let forwardedSearchRemoteFolder = ActionUnavailable(
    reason: SSHPaletteFileSource.unavailableNote,
    diagnosticCode: "forwarded_search_remote_folder_unavailable")

  private static let forwardedSearchQueryRequired = ActionUnavailable(
    reason: "Type a query to search files in a remote folder.",
    diagnosticCode: "forwarded_search_query_required")
  private static let forwardedSearchIndexFailed = ActionUnavailable(
    reason: "The owning server could not search this folder.",
    diagnosticCode: "forwarded_search_index_failed")
}

/// Where an addressed search looks: the addressed pane, never the last terminal.
enum AddressedFileSource: Equatable {
  case terminal(PaneContentID, cwd: String)
  /// A selected pane without its own local cwd uses the Files panel's folder, if it has one.
  case focusedPanel
  case none

  init(_ context: ActionContextSnapshot) {
    guard let pane = context.deliveryTargetPane ?? context.selectedPane else {
      self = .none
      return
    }
    if pane.kind == .terminal, let cwd = pane.localCWD, pane.remoteCWD == nil {
      self = .terminal(pane.id, cwd: cwd)
    } else {
      self = pane.id == context.selectedPane?.id ? .focusedPanel : .none
    }
  }
}
