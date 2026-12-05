import Foundation
import IbudoCommands
import IbudoCore
import IbudoServices

extension CommandRoutingLaunchBootstrap.ControllerBuilder {
  func addressedSearch(
    _ query: RootSearchQuery, capturedContext: ActionContextSnapshot, limit: Int
  ) async throws -> [RootSearchRow] {
    let captured = refreshedRemoteToolSearchContext(capturedContext)
    let context = RootSearchContext(
      capturedActionContext: captured,
      activeContexts: ActionContextDeriver.paletteContexts(for: captured),
      paletteOpen: false)
    let ready = nonFileRows(searchContext: context)
    let github = githubRows(capturedContext: captured, searchContext: context)
    let usage = inputs.usageScoreCache.scores
    let branchInput = CommandPaletteGitBranchInput.capture(
      runtime: inputs.runtimeReference.runtime, context: captured)
    // The palette cache cancels its previous preparation when the repository changes.
    let addressedBranchCache = CommandPaletteGitBranchCache()
    async let branches = addressedBranchCache.snapshot(for: branchInput)
    let files = await addressedFileSnapshot(captured, query: query)
    let snapshot = CommandPaletteRootSearchSnapshot(
      query: query, context: context, nonFileRows: [], usage: usage,
      fileRoot: files?.root, fileRecords: files?.records ?? [])
    let fileRows = try await CommandPaletteRootSearchEvaluator().fileRows(snapshot)
    let branchSnapshot = try await branches
    let sections = try await CommandPaletteRootSearchEvaluator.rank(
      query, rows: ready + (branchSnapshot?.candidates ?? []) + github + fileRows,
      usage: usage, context: context, limit: limit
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
  ) async -> (root: FileSearchRootIdentity, records: [FileSearchRecord])? {
    guard let workspaceID = context.workspace?.id, let tabID = context.workspaceTab?.id,
      let pane = context.selectedPane
    else { return nil }

    let cached = inputs.fileSearchRuntimeStore.currentRootSearchSnapshot(for: tabID)
    // Only the focused pane's folder is searched. A terminal has its own cwd; a preview or diff
    // has the folder the Files panel shows for it.
    guard pane.kind == .terminal, let cwd = pane.localCWD, pane.remoteCWD == nil else {
      return cached.flatMap { $0.records.isEmpty ? nil : ($0.root, $0.records) }
    }

    let root = try? FileTreePolicy.validateLocalAbsolutePath(cwd)
    if let cached, cached.root.rootPath == root, !cached.records.isEmpty {
      return (cached.root, cached.records)
    }

    guard !query.normalized.isEmpty else { return nil }
    let index = await inputs.fileSearchIndexer(
      LocalFileSearchIndexRequest(
        workspaceID: workspaceID, workspaceTabID: tabID, rootPath: cwd,
        sourcePaneContentID: pane.id,
        budget: FileSearchScannerBudget(maxRecordCount: 5_000, maxElapsedMilliseconds: 750)
      ))
    return index.rootIdentity.map { ($0, index.records) }
  }
}
