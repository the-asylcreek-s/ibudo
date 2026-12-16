import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices

@MainActor
extension CommandRoutingLaunchBootstrap.ControllerBuilder {
  func forwardedReadySections(
    _ query: RootSearchQuery, graph: ForwardedWorkspaceGraph
  ) -> [RootSearchSection] {
    graph.files.tree.onRootChanged = { [weak controller = inputs.controllerReference.controller] in
      controller?.refreshResultsIfOpen()
    }
    graph.files.onSSHSearchContextChanged = graph.files.tree.onRootChanged
    graph.files.tree.onIndexChanged = graph.files.tree.onRootChanged
    graph.toolsDidChange = { [weak controller = inputs.controllerReference.controller] in
      controller?.refreshResultsIfOpen()
    }
    graph.tools.reconcile()
    graph.composerDidChange = { [weak controller = inputs.controllerReference.controller] in
      controller?.refreshResultsIfOpen()
    }
    graph.githubDidChange = { [weak controller = inputs.controllerReference.controller] in
      controller?.refreshResultsIfOpen(whenShowing: [.pullRequest, .action, .scope])
    }
    let captured = graph.actionContext(focusedWindowID: "main-window")
    let context = rootSearchContext(captured)
    let searchesSSH = isSSHFileSearchContext(captured, graph: graph)
    let sshFolder = searchesSSH ? graph.files.sshPaletteFolder(in: captured) : nil
    let waitsForFiles = !query.normalized.isEmpty && scopeSearchesFiles && (searchesSSH
      ? sshFolder != nil : forwardedIndexTabID(graph, context: captured) != nil)
    // Like `readySections`: the files the last owner search returned answer each keystroke at once.
    let retained = searchesSSH
      ? []
      : searchSources.retainedCandidates(
        context: captured, identity: forwardedSourceIdentity(graph))
    let sections = RootSearchEngine().search(
      query,
      rows: readyRows(forwardedRows(graph, context: context), waitingForFiles: waitsForFiles)
        + retained.filter { $0.kind == .file },
      usage: inputs.usageScoreCache.scores, context: context, limit: 50, scope: activeScope
    ).sections
    guard !query.normalized.isEmpty, searchesSSH, sshFolder == nil, scopeSearchesFiles
    else { return sections }
    return sections + [
      RootSearchSection(title: "Files", rows: [], note: SSHPaletteFileSource.unavailableNote)
    ]
  }

  func forwardedSearch(
    _ query: RootSearchQuery, graph: ForwardedWorkspaceGraph,
    publish: @escaping CommandPaletteSearchPublication
  ) async {
    let scope = activeScope
    // Like the local search: an open scope lists its rows before anything is typed.
    guard let runtime = inputs.runtimeReference.runtime, !query.normalized.isEmpty || scope != nil,
      let sessionID = inputs.controllerReference.controller?.searchSessionID
    else { return }
    let origin = runtime.paletteWorkspaceIdentity
    let captured = graph.actionContext(focusedWindowID: "main-window")
    let generation = searchSources.begin(
      context: captured, identity: forwardedSourceIdentity(graph))
    let result = await forwardedSections(
      query, graph: graph, captured: captured, scope: scope, paletteSessionID: sessionID,
      branchCache: branchCache, searchContext: { rootSearchContext(captured) },
      isCurrent: {
        !Task.isCancelled && runtime.paletteWorkspaceIdentity == origin
          && graph.actionContext(focusedWindowID: "main-window") == captured
      })
    guard case .sections(let sections, let phase, _) = result else { return }
    guard publish(sections, phase), searchSources.generation == generation,
      !isSSHFileSearchContext(captured, graph: graph)
    else { return }
    searchSources.publishedSlowRows = sections.flatMap(\.rows).filter(
      RootSearchEngine.isIndexedFileRow)
  }

  /// A forwarded palette's retained rows stay valid while the owner folder stays the same.
  private func forwardedSourceIdentity(_ graph: ForwardedWorkspaceGraph)
    -> CommandPaletteSourceIdentity
  {
    CommandPaletteSourceIdentity(
      repository: nil, fileRootPath: graph.files.tree.rootPath, filePane: nil)
  }

  /// Local control's forwarded `search.query`: the palette's search for the displayed tab's
  /// focused pane, read through the owner. Whatever it can't search it refuses, so a caller never
  /// mistakes "not searched" for "no matches".
  func addressedForwardedSearch(
    _ query: RootSearchQuery, graph: ForwardedWorkspaceGraph, addressed: ActionContextSnapshot,
    limit: Int, scope: PaletteScope?
  ) async -> LocalControlForwardedSearchOutcome {
    let captured = graph.actionContext(focusedWindowID: "main-window")
    guard captured.workspaceTab?.id == addressed.workspaceTab?.id else {
      return .unavailable(Self.forwardedSearchNotDisplayed)
    }
    if let pane = addressed.deliveryTargetPane, pane.id != captured.selectedPane?.id {
      return .unavailable(Self.forwardedSearchNotFocusedPane)
    }
    let searchContext = RootSearchContext(
      capturedActionContext: captured,
      activeContexts: ActionContextDeriver.paletteContexts(for: captured), paletteOpen: false)
    // Like `addressedSearch`: a fresh cache, so a racing query never cancels the palette's branches.
    let result = await forwardedSections(
      query, graph: graph, captured: captured, scope: scope, paletteSessionID: nil,
      retryingFailedScan: true, branchCache: CommandPaletteGitBranchCache(),
      searchContext: { searchContext }, isCurrent: { !Task.isCancelled })
    let searchesFiles = scope?.kinds.contains(.file) == true
    switch result {
    case .stale:
      return .unavailable(Self.forwardedSearchStale)
    case .noSlowSources:
      // Nothing is read through the owner; the palette shows these rows first.
      guard !searchesFiles else { return .unavailable(ForwardedFilesRuntime.unavailable) }
      let sections = RootSearchEngine().search(
        query, rows: forwardedRows(graph, context: searchContext),
        usage: inputs.usageScoreCache.scores, context: searchContext, limit: 50, scope: scope
      ).sections
      return .rows(Array(sections.flatMap(\.rows).prefix(limit)))
    case .sections(let sections, _, let fileSearch):
      if sections.contains(where: {
        $0.rows.isEmpty && $0.note == SSHPaletteFileSource.unavailableNote
      }) {
        return .unavailable(Self.forwardedSearchRemoteFolder)
      }
      switch fileSearch {
      case .notRequested, .ran: break
      case .emptyQuery: return .unavailable(Self.forwardedSearchQueryRequired)
      case .noRoot: return .unavailable(ForwardedFilesRuntime.unavailable)
      case .failed: return .unavailable(Self.forwardedSearchIndexFailed)
      }
      return .rows(Array(sections.flatMap(\.rows).prefix(limit)))
    }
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

  /// What became of the file search the scope asked for.
  enum ForwardedFileSearch {
    case notRequested
    case ran
    /// An SSH folder is only read for a typed query.
    case emptyQuery
    /// No owner-side index to read.
    case noRoot
    /// The owner's scan failed.
    case failed
  }

  enum ForwardedSectionsResult {
    case sections([RootSearchSection], phase: String, fileSearch: ForwardedFileSearch)
    /// Nothing slow to search; the synchronous rows are the whole answer.
    case noSlowSources
    case stale
  }

  /// One forwarded search. The viewer decides from its own focus; files are one read through the
  /// owner. Only local control retries a failed scan; the palette's session logic owns that.
  private func forwardedSections(
    _ query: RootSearchQuery, graph: ForwardedWorkspaceGraph, captured: ActionContextSnapshot,
    scope: PaletteScope?, paletteSessionID: Int?, retryingFailedScan: Bool = false,
    branchCache: CommandPaletteGitBranchCache,
    searchContext: @MainActor () -> RootSearchContext, isCurrent stillCurrent: @MainActor () -> Bool
  ) async -> ForwardedSectionsResult {
    let searchesFiles = scope?.kinds.contains(.file) == true
    let searchesSSH = isSSHFileSearchContext(captured, graph: graph)
    let sshFolder = graph.files.sshPaletteFolder(in: captured)
    let focusRevision = graph.focusRevision
    let remoteSection: RootSearchSection? =
      if searchesSSH, searchesFiles {
        await graph.files.searchSSHFiles(
          query, context: captured, folder: sshFolder, paletteSessionID: paletteSessionID)
      } else {
        nil
      }
    let index: ForwardedFilesTree.SearchIndex? =
      if !searchesSSH, searchesFiles,
        let tabID = forwardedIndexTabID(graph, context: captured)
      {
        await graph.files.tree.index(
          for: tabID, paletteSessionID: paletteSessionID, retryingFailedScan: retryingFailedScan)
      } else {
        nil
      }
    func isCurrent() -> Bool {
      let current = graph.actionContext(focusedWindowID: "main-window")
      return stillCurrent()
        && (!searchesSSH
          || (graph.focusRevision == focusRevision
            && graph.files.sshPaletteFolder(in: current) == sshFolder))
    }

    let branchInput = CommandPaletteGitBranchInput.capture(store: graph.git?.store, context: captured)
    guard index != nil || searchesSSH || graph.git?.github != nil || branchInput != nil
    else { return .noSlowSources }
    guard isCurrent() else { return .stale }
    let branches = try? await branchCache.snapshot(for: branchInput)
    let context = searchContext()
    let snapshot = CommandPaletteRootSearchSnapshot(
      query: query, context: context,
      nonFileRows: forwardedRows(graph, context: context) + (branches?.candidates ?? []),
      usage: inputs.usageScoreCache.scores, fileRoot: index?.root,
      fileMirror: index?.mirror, allowsViewerPaths: false,
      forwardedNvimPayload: searchesSSH ? nil : graph.tools.nvimFilePayload(in: captured),
      separatelyRankedFiles: remoteSection?.rows ?? [], scope: scope)
    guard let result = try? await CommandPaletteRootSearchEvaluator().evaluate(snapshot),
      isCurrent(),
      paletteSessionID == nil || index.map({ graph.files.tree.holds($0) }) ?? true,
      CommandPaletteGitBranchInput.searchIsCurrent(
        branchInput, CommandPaletteGitBranchInput.capture(store: graph.git?.store, context: captured))
    else { return .stale }
    let materialized = CommandPaletteGitBranchCache.materialize(
      result.sections, snapshot: branches, context: captured,
      availability: ActionDispatcher(registry: graph.actionRegistry).availability)
    var sections = addingFileSearchNote(
      to: materialized, query: query, status: index?.status,
      rootPath: index?.root?.rootPath)
    if let remoteSection { sections.append(remoteSection) }
    let fileSearch: ForwardedFileSearch =
      if !searchesFiles {
        .notRequested
      } else if searchesSSH {
        query.normalized.isEmpty ? .emptyQuery : .ran
      } else if let index {
        index.searchFailed ? .failed : .ran
      } else {
        .noRoot
      }
    return .sections(
      sections, phase: index != nil || searchesSSH ? "files" : graph.git?.github != nil ? "github" : "git",
      fileSearch: fileSearch)
  }

  func forwardedIndexTabID(
    _ graph: ForwardedWorkspaceGraph, context: ActionContextSnapshot
  ) -> WorkspaceTabID? {
    guard graph.files.supports(ForwardedFilesRuntime.searchMethods),
      graph.files.supports(ForwardedFilesRuntime.previewMethods),
      graph.files.tree.rootPath != nil
    else { return nil }
    return context.workspaceTab?.id
  }

  private func readyRows(
    _ rows: [RootSearchRow], waitingForFiles: Bool
  ) -> [RootSearchRow] {
    guard waitingForFiles else { return rows }
    return rows.filter { $0.primaryAction.actionID != RemoteToolActions.openNvim }
  }

  private func forwardedRows(
    _ graph: ForwardedWorkspaceGraph, context: RootSearchContext
  ) -> [RootSearchRow] {
    let panels = graph.panels
    var rows =
      workspaceSwitcherRows() + remoteServerRows()
      + actionSource.usingPaletteOptions(from: graph.actionRegistry).rows(context: context)
    if panels.supports(ForwardedWorkspacePanels.snippetReadMethods) {
      rows += SnippetRootSearchSource(
        snippets: panels.snippets.snippets, editRefusal: panels.actionRefusal("snippet.edit"),
        availability: ActionDispatcher(registry: graph.actionRegistry).availability
      ).rows(context: context)
    }
    if panels.supports(ForwardedWorkspacePanels.profileListMethods),
      case .loaded(let snapshot) = panels.profiles.snapshot
    {
      func refusal(_ id: ActionID) -> ActionUnavailable? {
        guard graph.actionRegistry.contains(id: id) else {
          return ActionUnavailable(
            reason: "Not available on this server.", diagnosticCode: "remote_workspace_unsupported")
        }
        return graph.actionRefusal(id)
      }
      rows += SSHProfileRootSearchSource(
        profiles: snapshot.validProfiles, connectRefusal: refusal("ssh.connect_profile"),
        editRefusal: refusal("ssh.edit_profile"), deleteRefusal: refusal("ssh.delete_profile")
      ).rows(context: context)
    }
    if graph.actionRefusal("composer.toggle") == nil,
      let tabID = context.capturedActionContext.workspaceTab?.id,
      let projection = graph.composerProjection(for: tabID)
    {
      rows += ComposerRootSearchSource().rows(
        tabID: tabID, comments: projection.composerDraft.sourceComments, context: context,
        sourceAvailable: { graph.composerCommentSourceIsAvailable($0, tabID: tabID) })
    }
    return rows + graph.tools.rows(context: context) + forwardedGitHubRows(graph, context: context)
  }

  private func forwardedGitHubRows(
    _ graph: ForwardedWorkspaceGraph, context: RootSearchContext
  ) -> [RootSearchRow] {
    let captured = context.capturedActionContext
    guard context.activeContexts.contains(.gitPanel),
      let projection = graph.git?.store.currentActionGitHubProjection(context: captured)
    else { return [] }
    let dispatcher = ActionDispatcher(registry: graph.actionRegistry)
    return Self.githubRows(
      projection: projection, idPrefix: "github:\(graph.serverID)", context: context,
      availability: dispatcher.availability)
      + Self.gitScopeRows(
        model: graph.git?.store.currentActionModel(context: captured), kinds: activeScopeKinds,
        context: context, availability: dispatcher.availability)
  }

  static func githubRows(
    projection: GitFocusedRepoGitHubProjection, idPrefix: String, context: RootSearchContext,
    availability: @escaping @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability
  ) -> [RootSearchRow] {
    let source = GitHubActionRootSearchSource(
      repositoryTargetID: projection.repositoryTargetID,
      currentPullRequestTargetID: projection.currentPullRequestTargetID,
      availability: availability)
    let list = projection.repository.flatMap { $0.lists[$0.selectedList]?.value } ?? []
    return source.rows(context: context)
      + source.pullRequestRows(
        list, targetIDs: projection.pullRequestTargetIDs, idPrefix: idPrefix, context: context)
  }

  func sourceIdentity() -> CommandPaletteSourceIdentity {
    let context = inputs.controllerReference.controller?.openedContext ?? ActionContextSnapshot()
    let repository = inputs.runtimeReference.runtime?.gitFocusedRepoRuntimeStore
      .currentActionModel(context: context)?.state.resolvedContext?.repositoryID
    let root = paletteFileSearchTabID(context).flatMap {
      inputs.fileSearchRuntimeStore.model(for: $0)?.rootIdentity
    }
    let remote = sshPaletteFolder(in: refreshedRemoteToolSearchContext(context))
    return CommandPaletteSourceIdentity(
      repository: repository, fileRootPath: remote?.root ?? root?.rootPath,
      filePane: remote?.target.paneContentID ?? root?.sourcePaneContentID)
  }

  func readySections(_ query: RootSearchQuery) -> [RootSearchSection] {
    let captured = refreshedRemoteToolSearchContext(
      inputs.controllerReference.controller?.openedContext ?? ActionContextSnapshot())
    let context = rootSearchContext(captured)
    let retained = searchSources.retainedCandidates(
      context: captured, identity: sourceIdentity())
    let fileSnapshot = paletteFileSearchTabID(captured).flatMap {
      inputs.fileSearchRuntimeStore.currentRootSearchSnapshot(for: $0)
    }
    let waitsForFiles = !query.normalized.isEmpty && scopeSearchesFiles
      && (fileSnapshot != nil || sshPaletteFolder(in: captured) != nil)
    let sections = RootSearchEngine().search(
      query,
      rows: readyRows(cachedNonFileRows(captured: captured, searchContext: context), waitingForFiles: waitsForFiles)
        + searchSources.branchCandidates(
          for: CommandPaletteGitBranchInput.capture(
            store: inputs.runtimeReference.runtime?.gitFocusedRepoRuntimeStore, context: captured))
        + cachedGithubRows(captured: captured, searchContext: context)
        + retained.filter { $0.kind == .file },
      usage: inputs.usageScoreCache.scores, context: context, limit: 50, scope: activeScope
    ).sections
    let materialized = CommandPaletteGitBranchCache.materialize(
      sections, snapshot: searchSources.branches, context: captured,
      availability: { request, context in
        trace.commandRoutingRuntime.dispatcher.availability(request, context: context)
      })
    return addingFileSearchNote(
      to: materialized, query: query, status: fileSnapshot?.status,
      rootPath: fileSnapshot.map { ($0.root.rootPath as NSString).abbreviatingWithTildeInPath })
  }

  /// Only the focused pane decides; an SSH pane that was merely the last terminal does not.
  /// A focused SSH diff or preview searches its remote folder, never local files.
  func isSSHFileSearchContext(
    _ context: ActionContextSnapshot, graph: ForwardedWorkspaceGraph? = nil
  ) -> Bool {
    if context.selectedPane?.kind == .sshTerminal || context.keyboardOwnerPane?.kind == .sshTerminal {
      return true
    }
    let record = graph.map { $0.files.selectedPaneRecord(in: context) }
      ?? selectedPaneRecord(in: context)
    return SSHPaletteFileSource.remoteLocation(of: record) != nil
  }

  private func paletteFileSearchTabID(_ context: ActionContextSnapshot) -> WorkspaceTabID? {
    isSSHFileSearchContext(context) ? nil : context.workspaceTab?.id
  }

  /// Typing can only wait on a file or forwarded search; branch rows come from the last git phase.
  func expectsSlowSearchSource() -> Bool {
    scopeSearchesFiles || inputs.runtimeReference.runtime?.workspaceServices.isLocal == false
  }

  func hasPendingFileIndex() -> Bool {
    guard scopeSearchesFiles,
      inputs.runtimeReference.runtime?.workspaceServices.isLocal != false,
      let context = inputs.controllerReference.controller?.openedContext,
      let tabID = paletteFileSearchTabID(context),
      let status = inputs.fileSearchRuntimeStore.model(for: tabID)?.status,
      status.isAwaitingIndex
    else { return false }
    // An unrequested root stays idle; nothing is building it.
    if case .idle = status { return inputs.fileSearchRuntimeStore.isIndexWanted(tabID: tabID) }
    return true
  }

  private func addingFileSearchNote(
    to sections: [RootSearchSection], query: RootSearchQuery,
    status: FileSearchIndexStatus? = nil, rootPath: String? = nil
  ) -> [RootSearchSection] {
    guard !query.normalized.isEmpty, scopeSearchesFiles else { return sections }
    let rows = sections.flatMap(\.rows)
    guard case .limited(let summary) = status,
      rows.isEmpty || rows.contains(where: { $0.kind == .file })
    else { return sections }
    let folder = rootPath.map { " in \($0)" } ?? ""
    return sections + [
      RootSearchSection(
        title: "Files", rows: [],
        note: "Searched \(summary.indexedCount.formatted()) items\(folder), nearest folders first. "
          + "Open a project folder to search everything.")
    ]
  }

  func recordSearchPublication(
    trigger: CommandPaletteSearchTrigger, phase: String, result: String, count: Int,
    elapsed: Double
  ) {
    trace.runtimeTraceRecorder.startSpan(
      name: "palette.search.publication", category: .action,
      attributes: [
        "search.trigger": .string(trigger.rawValue), "search.phase": .string(phase),
        "search.result": .string(result), "search.result_count": .number(Double(count)),
        "search.elapsed_ms": .number(elapsed),
      ]
    ).finish(status: .succeeded)
  }

  func searchRowsAsync(
    _ query: RootSearchQuery, trigger: CommandPaletteSearchTrigger,
    publish: @escaping CommandPaletteSearchPublication
  ) async {
    guard !Task.isCancelled else { return }
    let span = trace.runtimeTraceRecorder.startSpan(
      name: query.normalized.isEmpty ? "palette.search.initial" : "palette.search",
      category: .action,
      attributes: [
        "query.length": .number(Double(query.rawValue.count)),
        "search.trigger": .string(trigger.rawValue),
      ]
    )
    let clock = ContinuousClock()
    let start = clock.now
    let captured = refreshedRemoteToolSearchContext(
      inputs.controllerReference.controller?.openedContext ?? ActionContextSnapshot())
    let context = rootSearchContext(captured)
    let identity = sourceIdentity()
    let generation = searchSources.begin(context: captured, identity: identity)
    let ready = cachedNonFileRows(captured: captured, searchContext: context)
    let github = cachedGithubRows(captured: captured, searchContext: context)
    let usage = inputs.usageScoreCache.scores
    let scope = activeScope
    let searchesFiles = scopeSearchesFiles
    let branchInput = CommandPaletteGitBranchInput.capture(
      store: inputs.runtimeReference.runtime?.gitFocusedRepoRuntimeStore, context: captured)
    let searchesSSH = isSSHFileSearchContext(captured)
    let fileTabID = paletteFileSearchTabID(captured)
    // Entering the Files scope builds the index so it is ready by the first keystroke.
    if let fileTabID, searchesFiles {
      inputs.fileSearchRuntimeStore.requestIndex(
        tabID: fileTabID, paletteSessionID: inputs.controllerReference.controller?.searchSessionID)
    }
    // A snapshot published a moment ago may still be on its way into the mirror.
    if let fileTabID { _ = await inputs.fileSearchRuntimeStore.model(for: fileTabID)?.settledMirror() }
    let fileSnapshot = fileTabID.flatMap {
      inputs.fileSearchRuntimeStore.currentRootSearchSnapshot(for: $0)
    }
    let waitsForFiles = !query.normalized.isEmpty && scopeSearchesFiles
      && (fileSnapshot != nil || sshPaletteFolder(in: captured) != nil)
    let snapshot = CommandPaletteRootSearchSnapshot(
      query: query, context: context, nonFileRows: [], usage: usage,
      fileRoot: fileSnapshot?.root, fileMirror: fileSnapshot?.mirror,
      fileRecordCount: fileSnapshot?.recordCount ?? 0,
      forwardedNvimPayload: inputs.runtimeReference.runtime?.ordinaryTerminalTools?.nvimFilePayload(
        in: captured),
      scope: scope)
    let snapshotMilliseconds = milliseconds(from: start, to: clock.now)
    let preparationCount = branchCache.preparationCount
    var finalSections: [RootSearchSection] = []
    var remoteFileSection: RootSearchSection?
    var filesCompleted = false
    var fileMilliseconds = 0.0
    var rankMilliseconds = 0.0
    var branchMilliseconds = 0.0
    var materializeMilliseconds = 0.0
    var outcome = "completed"
    let branchCache = self.branchCache
    // A new snapshot in the mirror makes the answer stale; the palette refreshes when one lands.
    let fileSourceIsCurrent: @MainActor () -> Bool = { [inputs] in
      let model = fileTabID.flatMap { inputs.fileSearchRuntimeStore.model(for: $0) }
      return model?.rootIdentity == fileSnapshot?.root
        && model?.mirrorRevision == fileSnapshot?.revision
    }
    let searchFiles: @Sendable () async throws -> CommandPaletteFileSearchResult = {
      if searchesSSH { return await searchSSHFiles(query, context: captured) }
      return try await CommandPaletteFileSearchResult(
        rows: CommandPaletteRootSearchEvaluator().fileRows(snapshot))
    }
    await CommandPaletteSearchSources.enrich(
      git: { try await branchCache.snapshot(for: branchInput) },
      files: searchesFiles ? searchFiles : nil
    ) { completion in
      @MainActor func discard() {
        outcome = "discarded"
        recordSearchPublication(
          trigger: trigger, phase: completion.phase, result: "discarded", count: 0,
          elapsed: milliseconds(from: start, to: clock.now))
      }
      guard !Task.isCancelled, searchSources.generation == generation,
        sourceIdentity() == identity
      else {
        discard()
        return false
      }
      switch completion {
      case .cancelled, .failed:
        let result: String
        if case .failed = completion { result = "failed" } else { result = "cancelled" }
        outcome = result
        recordSearchPublication(
          trigger: trigger, phase: completion.phase, result: result,
          count: 0, elapsed: milliseconds(from: start, to: clock.now))
        return true
      case .git(let branches, let duration):
        guard
          CommandPaletteGitBranchInput.searchIsCurrent(
            branchInput,
            CommandPaletteGitBranchInput.capture(
              store: inputs.runtimeReference.runtime?.gitFocusedRepoRuntimeStore, context: captured))
        else {
          discard()
          return true
        }
        searchSources.setBranches(branches, input: branchInput)
        branchMilliseconds = duration
      case .files(let files, let duration):
        guard fileSourceIsCurrent() else {
          discard()
          return true
        }
        filesCompleted = true
        searchSources.files = files.rows
        remoteFileSection = files.remoteSection
        fileMilliseconds = duration
      }
      let rows = readyRows(ready, waitingForFiles: waitsForFiles && !filesCompleted)
        + (searchSources.branches?.candidates ?? []) + github + searchSources.files
      let rankStart = clock.now
      let sections = try? await CommandPaletteRootSearchEvaluator.rank(
        query, rows: rows, usage: usage, context: context, limit: 50,
        separatelyRankedFiles: remoteFileSection?.rows ?? [], scope: scope)
      rankMilliseconds += milliseconds(from: rankStart, to: clock.now)
      let sourceIsCurrent: Bool
      if completion.phase == "git" {
        sourceIsCurrent = CommandPaletteGitBranchInput.searchIsCurrent(
          branchInput,
          CommandPaletteGitBranchInput.capture(
            store: inputs.runtimeReference.runtime?.gitFocusedRepoRuntimeStore, context: captured))
      } else {
        sourceIsCurrent = fileSourceIsCurrent()
      }
      guard let sections, !Task.isCancelled, searchSources.generation == generation,
        sourceIdentity() == identity, sourceIsCurrent
      else {
        discard()
        return true
      }
      let materializeStart = clock.now
      let materializedSections = CommandPaletteGitBranchCache.materialize(
        sections, snapshot: searchSources.branches, context: captured,
        availability: { request, context in
          trace.commandRoutingRuntime.dispatcher.availability(request, context: context)
        })
      var materialized = addingFileSearchNote(
        to: materializedSections, query: query, status: fileSnapshot?.status,
        rootPath: fileSnapshot.map { ($0.root.rootPath as NSString).abbreviatingWithTildeInPath })
      if let remoteFileSection { materialized.append(remoteFileSection) }
      materializeMilliseconds += milliseconds(from: materializeStart, to: clock.now)
      if publish(materialized, completion.phase) {
        finalSections = materialized
        searchSources.publishedSlowRows = materialized.flatMap(\.rows).filter {
          !searchesSSH && RootSearchEngine.isIndexedFileRow($0)
        }
      } else {
        outcome = "discarded"
        return false
      }
      return true
    }
    finishSearchSpan(
      span, sections: finalSections, result: outcome,
      snapshotMilliseconds: snapshotMilliseconds,
      evaluation: CommandPaletteRootSearchEvaluation(
        sections: finalSections, fileMilliseconds: fileMilliseconds,
        rankMilliseconds: rankMilliseconds, fileRecordCount: snapshot.fileRecordCount),
      branchCacheHit: branchCache.preparationCount == preparationCount,
      branchCandidateCount: searchSources.branches?.candidates.count ?? 0,
      branchPreparationMilliseconds: branchMilliseconds,
      branchMaterializeMilliseconds: materializeMilliseconds)
  }

  /// The open palette scope; nil outside a scope.
  var activeScope: PaletteScope? { inputs.controllerReference.controller?.activeScope }

  /// Kinds the open palette scope shows; nil outside a scope.
  var activeScopeKinds: Set<RootSearchResultKind>? { activeScope?.kinds }

  /// Files are searched only inside the Files scope, so the unscoped palette never builds the index.
  var scopeSearchesFiles: Bool { activeScope?.kinds.contains(.file) == true }

  func refreshedRemoteToolSearchContext(_ captured: ActionContextSnapshot)
    -> ActionContextSnapshot
  {
    let runtime = inputs.runtimeReference.runtime
    guard let paneID = RemoteToolPaletteContext.owningPaneID(in: captured) else {
      return runtime?.ordinaryTerminalTools?.resolve(captured) ?? captured
    }
    let current = runtime?.terminalContextProviderSnapshot().remoteToolProvider(for: paneID)
    return RemoteToolPaletteContext.refreshing(captured, current: current)
  }

  private func rowCacheKey(_ captured: ActionContextSnapshot) -> CommandPaletteRowCacheKey {
    let controller = inputs.controllerReference.controller
    let runtime = inputs.runtimeReference.runtime
    let composerDraft = captured.workspaceTab.flatMap { tabContext in
      runtime?.tabStore(containing: tabContext.id)?.tabs
        .first(where: { $0.id == tabContext.id })?.composerState.composerDraft
    }
    return CommandPaletteRowCacheKey(
      session: controller?.searchSessionID ?? 0, revision: controller?.searchRowsRevision ?? 0,
      context: captured, scopeID: activeScope?.id, composerDraft: composerDraft,
      remoteServersRevision: runtime?.remoteServers.snapshotRevision ?? 0)
  }

  /// Typing reuses these; opening the palette or any source refresh rebuilds them.
  func cachedNonFileRows(
    captured: ActionContextSnapshot, searchContext: RootSearchContext
  ) -> [RootSearchRow] {
    searchSources.nonFileRows(key: rowCacheKey(captured)) { nonFileRows(searchContext: searchContext) }
  }

  func cachedGithubRows(
    captured: ActionContextSnapshot, searchContext: RootSearchContext
  ) -> [RootSearchRow] {
    searchSources.githubRows(key: rowCacheKey(captured)) {
      githubRows(capturedContext: captured, searchContext: searchContext)
    }
  }

  func nonFileRows(
    searchContext: RootSearchContext
  ) -> [RootSearchRow] {
    workspaceSwitcherRows() + remoteServerRows() + actionSource.rows(context: searchContext)
      + composerRows(context: searchContext)
      + remoteToolRows(context: searchContext)
      + SnippetRootSearchSource(
        snippets: snippets(),
        availability: { request, context in
          trace.commandRoutingRuntime.dispatcher.availability(request, context: context)
        }
      ).rows(context: searchContext)
      + SSHProfileRootSearchSource(profiles: inputs.sshProfilesProvider()).rows(
        context: searchContext)
  }

  func remoteServerRows() -> [RootSearchRow] {
    guard let servers = inputs.runtimeReference.runtime?.remoteServers.snapshot?.servers else {
      return []
    }
    let nameCounts = Dictionary(
      servers.map { ($0.displayName.lowercased(), 1) }, uniquingKeysWith: +)
    return servers.map { row in
      let turningOff = row.isEnabled
      let actionID: ActionID = turningOff ? "servers.turn_off" : "servers.turn_on"
      let verb = turningOff ? "Turn Off" : "Turn On"
      let rowPrefix = turningOff ? "turn_off" : "turn_on"
      let detail: String? =
        (nameCounts[row.displayName.lowercased()] ?? 0) > 1
        ? [row.target, row.profileLabel, row.hostname]
          .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
          .first(where: { !$0.isEmpty }) ?? String(row.installationID.prefix(8))
        : nil
      let subtitle = ["Remote server", detail, row.status.title].compactMap { $0 }
        .joined(separator: " · ")
      return RootSearchRow(
        id: "server:\(rowPrefix):\(row.id.uuidString)",
        kind: .action,
        title: "\(verb) \(row.displayName)",
        subtitle: subtitle,
        category: "Server",
        typeLabel: "Server",
        actionID: nil,
        primaryAction: RootSearchAction(
          title: verb,
          actionID: actionID,
          payload: ["server": .string(row.id.uuidString)],
          enabled: true),
        secondaryActions: [])
    }
  }

  func workspaceSwitcherRows() -> [RootSearchRow] {
    guard let runtime = inputs.runtimeReference.runtime else { return [] }
    return Self.workspaceSwitcherSections(runtime).flatMap { section in
      section.workspaces.map { workspace in
        let payload: [String: ActionPayload] = [
          "workspace_id": .string(workspace.id.rawValue), "server": .string(section.id),
        ]
        // The default workspace is protected, so it has no Rename or Delete.
        let secondaryActions =
          workspace.isDefault
          ? []
          : [
            RootSearchAction(
              title: "Rename", actionID: "workspace.open_rename_modal", payload: payload,
              enabled: true),
            RootSearchAction(
              title: "Delete", actionID: "workspace.delete", payload: payload, enabled: true),
          ]
        return RootSearchRow(
          id: "workspace:\(section.id):\(workspace.id.rawValue)",
          kind: .action, title: "Switch to \(workspace.name)", subtitle: "Workspace on \(section.name)",
          category: "Workspace", typeLabel: "Workspace", actionID: nil,
          primaryAction: RootSearchAction(
            title: "Switch", actionID: "workspace.select", payload: payload, enabled: true),
          secondaryActions: secondaryActions)
      }
    }
  }

  private static func workspaceSwitcherSections(_ runtime: IbudoRuntime) -> [WorkspaceSwitcherSection] {
    runtime.remoteServers.connectedWorkspaceSections(local: runtime.workspaceStore)
  }

  private static func observedPaletteSections(_ runtime: IbudoRuntime) -> [WorkspaceSwitcherSection] {
    [runtime.workspaceStore.workspaceSwitcherModel().local] + runtime.remoteServers.workspaceSections
  }

  static func observeWorkspaceSwitcher(
    controller: CommandPaletteController, runtimeReference: RuntimeReference
  ) {
    let tracked = controller.isOpen
      ? runtimeReference.runtime.map {
        (sections: observedPaletteSections($0), snapshotRevision: $0.remoteServers.snapshotRevision)
      } : nil
    withObservationTracking {
      if controller.isOpen, let runtime = runtimeReference.runtime {
        _ = observedPaletteSections(runtime)
        _ = runtime.remoteServers.snapshotRevision
      }
    } onChange: { [weak controller, weak runtimeReference] in
      Task { @MainActor in
        guard let controller, let runtimeReference else { return }
        observeWorkspaceSwitcher(controller: controller, runtimeReference: runtimeReference)
        if let tracked, let runtime = runtimeReference.runtime, controller.isOpen,
          observedPaletteSections(runtime) != tracked.sections
            || runtime.remoteServers.snapshotRevision != tracked.snapshotRevision
        {
          controller.refreshResultsIfOpen()
        }
      }
    }
  }

  func remoteToolRows(context: RootSearchContext) -> [RootSearchRow] {
    let captured = context.capturedActionContext
    if let ordinary = inputs.runtimeReference.runtime?.ordinaryTerminalTools?.rows(context: context),
      !ordinary.isEmpty
    {
      return ordinary
    }
    let paneID = RemoteToolPaletteContext.owningPaneID(in: captured)
    let tab = captured.workspaceTab.flatMap { tabContext in
      inputs.runtimeReference.runtime?.tabStore(containing: tabContext.id)?.tabs
        .first { $0.id == tabContext.id }
    }
    let identity = tab?.paneContents.first { $0.id == paneID }?.sshTerminalContext?.launchIdentity
    return RemoteToolRootSearchSource(endpoint: identity.map { .ssh($0) }).rows(context: context)
  }

  func composerRows(context: RootSearchContext) -> [RootSearchRow] {
    guard let runtime = inputs.runtimeReference.runtime,
      let tabID = context.capturedActionContext.workspaceTab?.id,
      let tab = runtime.tabStore(containing: tabID)?.tabs.first(where: { $0.id == tabID })
    else { return [] }
    return ComposerRootSearchSource().rows(
      tabID: tabID, comments: tab.composerState.composerDraft.sourceComments, context: context,
      sourceAvailable: { runtime.composerCommentSourceIsAvailable($0, tabID: tabID) })
  }

  func rootSearchContext(_ capturedContext: ActionContextSnapshot) -> RootSearchContext {
    let controller = inputs.controllerReference.controller
    return RootSearchContext(
      capturedActionContext: capturedContext,
      activeContexts: CommandPaletteSurfaceContextDeriver.activeContexts(
        capturedOwner: controller?.openedCapturedOwner, context: capturedContext
      ),
      paletteOpen: controller?.isOpen == true
    )
  }

  func snippets() -> [Snippet] {
    inputs.snippetsProvider()
  }

  func githubRows(
    capturedContext: ActionContextSnapshot,
    searchContext: RootSearchContext
  ) -> [RootSearchRow] {
    guard searchContext.activeContexts.contains(.gitPanel),
      let store = inputs.runtimeReference.runtime?.gitFocusedRepoRuntimeStore,
      let projection = store.currentActionGitHubProjection(context: capturedContext)
    else { return [] }
    let availability: @Sendable (ActionRequest, ActionContextSnapshot) -> ActionAvailability = {
      request, context in
      trace.commandRoutingRuntime.dispatcher.availability(request, context: context)
    }
    return Self.githubRows(
      projection: projection, idPrefix: "github:local", context: searchContext,
      availability: availability)
      + Self.gitScopeRows(
        model: store.currentActionModel(context: capturedContext), kinds: activeScopeKinds,
        context: searchContext, availability: availability)
  }

  func finishSearchSpan(
    _ span: RuntimeTraceSpan,
    sections: [RootSearchSection],
    result: String,
    snapshotMilliseconds: Double,
    evaluation: CommandPaletteRootSearchEvaluation?,
    branchCacheHit: Bool = false,
    branchCandidateCount: Int = 0,
    branchPreparationMilliseconds: Double = 0,
    branchMaterializeMilliseconds: Double = 0
  ) {
    let rowCount = sections.reduce(0) { $0 + $1.rows.count }
    span.finish(
      status: result == "failed" ? .failed : .succeeded,
      attributes: [
        "search.result": .string(result),
        "search.branch_cache_hit": .bool(branchCacheHit),
        "search.branch_candidate_count": .number(Double(branchCandidateCount)),
        "search.branch_prepare_ms": .number(branchPreparationMilliseconds),
        "search.branch_materialized_count": .number(
          Double(
            sections.flatMap(\.rows).filter { $0.kind == .gitBranch }.count)),
        "search.branch_materialize_ms": .number(branchMaterializeMilliseconds),
        "search.snapshot_ms": .number(snapshotMilliseconds),
        "search.file_ms": .number(evaluation?.fileMilliseconds ?? 0),
        "search.rank_ms": .number(evaluation?.rankMilliseconds ?? 0),
        "search.file_record_count": .number(Double(evaluation?.fileRecordCount ?? 0)),
        "search.result_count": .number(Double(rowCount)),
      ]
    )
  }

  func milliseconds(
    from start: ContinuousClock.Instant,
    to end: ContinuousClock.Instant
  ) -> Double {
    let components = start.duration(to: end).components
    return Double(components.seconds) * 1_000
      + Double(components.attoseconds) / 1_000_000_000_000_000
  }

}
