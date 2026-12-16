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
      ? await addressedFileSnapshot(captured, query: query) : nil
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
  ) async -> (root: FileSearchRootIdentity, mirror: FileSearchMirror)? {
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
      return cached.flatMap { $0.recordCount == 0 ? nil : ($0.root, $0.mirror) }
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
        sourcePaneContentID: pane,
        budget: FileSearchScannerBudget(maxRecordCount: 5_000, maxElapsedMilliseconds: 750)
      ))
    return index.rootIdentity.map { ($0, FileSearchMirror(records: index.records)) }
  }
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
