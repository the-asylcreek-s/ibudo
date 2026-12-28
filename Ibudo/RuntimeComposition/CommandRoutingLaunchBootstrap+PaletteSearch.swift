import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices

@MainActor
extension CommandRoutingLaunchBootstrap.ControllerBuilder {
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

  func readySections(owner: any CommandPaletteOwner, _ query: RootSearchQuery) -> [RootSearchSection] {
    let captured = owner.capturedContext()
    let context = rootSearchContext(captured)
    let retained = searchSources.retainedCandidates(identity: owner.sourceIdentity())
    let files = owner.fileTabID(in: captured).flatMap { owner.currentFiles($0) }
    let sections = RootSearchEngine().search(
      query,
      rows: cachedNonFileRows(
        owner: owner, captured: captured, searchContext: context, sources: searchSources)
        + searchSources.branchCandidates(
          for: CommandPaletteGitBranchInput.capture(store: owner.gitStore, context: captured),
          owner: owner.usageOwner)
        + cachedGithubRows(owner: owner, captured: captured, searchContext: context, sources: searchSources)
        + retained.filter { $0.kind == .file },
      usage: inputs.usageScoreCache.scores, context: context, limit: 50, scope: activeScope
    ).sections
    let materialized = CommandPaletteGitBranchCache.materialize(
      sections, snapshot: searchSources.branches, context: captured, availability: owner.availability)
    let noted = addingFileSearchNote(
      to: materialized, query: query, searchesFiles: scopeSearchesFiles, status: files?.status,
      rootPath: files?.rootLabel)
    let unavailable = sshUnavailableSection(
      owner: owner, captured: captured, query: query, searchesFiles: scopeSearchesFiles)
    return noted + [unavailable].compactMap { $0 }
  }

  /// An SSH terminal without a folder cannot search files; every publication says so.
  private func sshUnavailableSection(
    owner: any CommandPaletteOwner, captured: ActionContextSnapshot, query: RootSearchQuery,
    searchesFiles: Bool
  ) -> RootSearchSection? {
    guard !query.normalized.isEmpty, searchesFiles, owner.searchesSSHFiles(in: captured),
      owner.sshFolder(in: captured) == nil
    else { return nil }
    return RootSearchSection(title: "Files", rows: [], note: SSHPaletteFileSource.unavailableNote)
  }

  /// Typing can only wait on a file search; branch rows come from the last git phase.
  func expectsSlowSearchSource() -> Bool { scopeSearchesFiles }

  func hasPendingFileIndex() -> Bool { paletteOwner()?.hasPendingFileIndex() ?? false }

  private func addingFileSearchNote(
    to sections: [RootSearchSection], query: RootSearchQuery, searchesFiles: Bool,
    status: FileSearchIndexStatus? = nil, rootPath: String? = nil
  ) -> [RootSearchSection] {
    guard !query.normalized.isEmpty, searchesFiles else { return sections }
    let rows = sections.flatMap(\.rows)
    if rows.isEmpty, status?.isSearchFailure == true {
      return sections + [
        RootSearchSection(
          title: "Files", rows: [], emptyMessage: "This folder could not be searched.")
      ]
    }
    guard case .limited(let summary) = status,
      rows.isEmpty || rows.contains(where: { $0.kind == .file })
    else { return sections }
    let folder = rootPath.map { " in \($0)" } ?? ""
    return sections + [
      RootSearchSection(
        title: "Files", rows: [],
        note: "Searched \(summary.indexedCount.formatted()) items\(folder), nearest folders first. "
          + "Open a smaller folder to search everything.")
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

  /// One search of the palette's owner, published a phase at a time as its sources answer.
  /// Typing reuses the cached rows; opening the palette or any source refresh rebuilds them.
  @discardableResult
  func search(
    owner: any CommandPaletteOwner, _ query: RootSearchQuery, scope: PaletteScope?,
    run: PaletteSearchRun, publish: @escaping CommandPaletteSearchPublication
  ) async -> FileSearchOutcome {
    guard !Task.isCancelled else { return .stale }
    let span = run.trigger.map {
      trace.runtimeTraceRecorder.startSpan(
        name: query.normalized.isEmpty ? "palette.search.initial" : "palette.search",
        category: .action,
        attributes: [
          "query.length": .number(Double(query.rawValue.count)),
          "search.trigger": .string($0.rawValue),
        ]
      )
    }
    let clock = ContinuousClock()
    let start = clock.now
    let captured = owner.capturedContext()
    let context = run.rootContext(captured)
    let identity = owner.sourceIdentity()
    let sources = run.sources
    let generation = sources.begin(identity: identity)
    let usageOwner = owner.usageOwner
    let ready = cachedNonFileRows(
      owner: owner, captured: captured, searchContext: context, sources: sources)
    let github = cachedGithubRows(
      owner: owner, captured: captured, searchContext: context, sources: sources)
    let usage = inputs.usageScoreCache.scores
    let searchesFiles = scope?.kinds.contains(.file) == true
    let branchInput = CommandPaletteGitBranchInput.capture(store: owner.gitStore, context: captured)
    let searchesSSH = owner.searchesSSHFiles(in: captured)
    let fileTabID = owner.fileTabID(in: captured)
    let nvimPayload = owner.tools?.nvimFilePayload(in: captured)
    let allowsViewerPaths = owner.allowsViewerPaths
    let sessionID = run.sessionID
    let retriesFailedScan = run.retriesFailedScan
    let branchCache = run.branchCache
    let preparationCount = branchCache.preparationCount
    var finalSections: [RootSearchSection] = []
    var remoteFileSection = sshUnavailableSection(
      owner: owner, captured: captured, query: query, searchesFiles: searchesFiles)
    // The git phase keeps the previous file rows, so it keeps their index note too.
    var fileSnapshot = fileTabID.flatMap(owner.currentFiles)
    // The palette searches again when the index moves; a search without a session gets no retry.
    let dropsMovedIndex = sessionID != nil
    var fileOutcome: FileSearchOutcome = searchesFiles ? .stale : .notRequested
    var fileMilliseconds = 0.0
    var rankMilliseconds = 0.0
    var branchMilliseconds = 0.0
    var materializeMilliseconds = 0.0
    var outcome = "completed"
    func record(phase: String, result: String, count: Int) {
      guard let trigger = run.trigger else { return }
      recordSearchPublication(
        trigger: trigger, phase: phase, result: result, count: count,
        elapsed: milliseconds(from: start, to: clock.now))
    }
    let searchFiles: @Sendable () async throws -> CommandPaletteFileSearchResult = {
      if searchesSSH {
        return await CommandPaletteFileSearchResult(
          remoteSection: owner.searchSSHFiles(query, context: captured, paletteSessionID: sessionID)?
            .scopingUsage(toOwner: usageOwner))
      }
      guard let fileTabID,
        let files = await owner.readyFiles(
          fileTabID, paletteSessionID: sessionID, retriesFailedScan: retriesFailedScan)
      else { return CommandPaletteFileSearchResult() }
      let snapshot = CommandPaletteRootSearchSnapshot(
        query: query, context: context, nonFileRows: [], usage: usage, fileRoot: files.root,
        fileMirror: files.mirror, fileRecordCount: files.recordCount,
        allowsViewerPaths: allowsViewerPaths, forwardedNvimPayload: nvimPayload, scope: scope,
        usageOwner: usageOwner)
      return try await CommandPaletteFileSearchResult(
        rows: CommandPaletteRootSearchEvaluator().fileRows(snapshot), snapshot: files)
    }
    await CommandPaletteSearchSources.enrich(
      git: { try await branchCache.snapshot(for: branchInput) },
      files: searchesFiles ? searchFiles : nil
    ) { completion in
      @MainActor func discard() {
        outcome = "discarded"
        record(phase: completion.phase, result: "discarded", count: 0)
      }
      guard !Task.isCancelled, sources.generation == generation, owner.sourceIdentity() == identity
      else {
        discard()
        return false
      }
      switch completion {
      case .cancelled, .failed:
        let result: String
        if case .failed = completion { result = "failed" } else { result = "cancelled" }
        outcome = result
        record(phase: completion.phase, result: result, count: 0)
        return true
      case .git(let branches, let duration):
        guard
          CommandPaletteGitBranchInput.searchIsCurrent(
            branchInput,
            CommandPaletteGitBranchInput.capture(store: owner.gitStore, context: captured))
        else {
          discard()
          return true
        }
        sources.setBranches(branches, input: branchInput)
        branchMilliseconds = duration
      case .files(let files, let duration):
        guard !dropsMovedIndex || files.snapshot?.isCurrent() ?? true else {
          discard()
          return true
        }
        fileSnapshot = files.snapshot
        fileOutcome = Self.fileOutcome(
          query: query, searchesSSH: searchesSSH, snapshot: files.snapshot)
        sources.files = files.rows
        remoteFileSection = files.remoteSection
        fileMilliseconds = duration
      }
      let rows = ready + sources.branchCandidates(for: branchInput, owner: usageOwner) + github + sources.files
      let rankStart = clock.now
      let sections = try? await CommandPaletteRootSearchEvaluator.rank(
        query, rows: rows, usage: usage, context: context, limit: 50,
        separatelyRankedFiles: remoteFileSection?.rows ?? [], scope: scope)
      rankMilliseconds += milliseconds(from: rankStart, to: clock.now)
      let sourceIsCurrent: Bool
      if completion.phase == "git" {
        sourceIsCurrent = CommandPaletteGitBranchInput.searchIsCurrent(
          branchInput,
          CommandPaletteGitBranchInput.capture(store: owner.gitStore, context: captured))
      } else {
        sourceIsCurrent = !dropsMovedIndex || fileSnapshot?.isCurrent() ?? true
      }
      guard let sections, !Task.isCancelled, sources.generation == generation,
        owner.sourceIdentity() == identity, sourceIsCurrent
      else {
        discard()
        return true
      }
      let materializeStart = clock.now
      let materializedSections = CommandPaletteGitBranchCache.materialize(
        sections, snapshot: sources.branches, context: captured, availability: owner.availability)
      var materialized = addingFileSearchNote(
        to: materializedSections, query: query, searchesFiles: searchesFiles,
        status: fileSnapshot?.status,
        rootPath: fileSnapshot?.rootLabel)
      if let remoteFileSection {
        // An open buffer's folder row already shows in the buffer's place.
        let shownIDs = Set(materialized.flatMap(\.rows).map(\.id))
        let rows = remoteFileSection.rows.filter { !shownIDs.contains($0.id) }
        if !rows.isEmpty || remoteFileSection.rows.isEmpty || remoteFileSection.note != nil {
          materialized.append(
            RootSearchSection(
              title: remoteFileSection.title, rows: rows, note: remoteFileSection.note,
              emptyMessage: remoteFileSection.emptyMessage))
        }
      }
      materializeMilliseconds += milliseconds(from: materializeStart, to: clock.now)
      if publish(materialized, completion.phase) {
        finalSections = materialized
        sources.publishedSlowRows = materialized.flatMap(\.rows).filter {
          !searchesSSH && RootSearchEngine.isIndexedFileRow($0)
        }
      } else {
        outcome = "discarded"
        return false
      }
      return true
    }
    if let span {
      finishSearchSpan(
        span, sections: finalSections, result: outcome,
        snapshotMilliseconds: 0,
        evaluation: CommandPaletteRootSearchEvaluation(
          sections: finalSections, fileMilliseconds: fileMilliseconds,
          rankMilliseconds: rankMilliseconds, fileRecordCount: fileSnapshot?.recordCount ?? 0),
        branchCacheHit: branchCache.preparationCount == preparationCount,
        branchCandidateCount: sources.branches?.candidates.count ?? 0,
        branchPreparationMilliseconds: branchMilliseconds,
        branchMaterializeMilliseconds: materializeMilliseconds)
    }
    return outcome == "completed" ? fileOutcome : .stale
  }

  private static func fileOutcome(
    query: RootSearchQuery, searchesSSH: Bool, snapshot: PaletteFileSnapshot?
  ) -> FileSearchOutcome {
    if searchesSSH { return query.normalized.isEmpty ? .emptyQuery : .ran }
    guard let snapshot else { return .noRoot }
    return snapshot.status.isSearchFailure ? .failed : .ran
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

  private func rowCacheKey(
    _ captured: ActionContextSnapshot, owner: any CommandPaletteOwner
  ) -> CommandPaletteRowCacheKey {
    let controller = inputs.controllerReference.controller
    let runtime = inputs.runtimeReference.runtime
    let composerDraft = captured.workspaceTab.flatMap { tabContext in
      runtime?.displayedWorkspaceStore?.workspace(containingTabID: tabContext.id)?.tabStore.tabs
        .first(where: { $0.id == tabContext.id })?.composerState.composerDraft
    }
    return CommandPaletteRowCacheKey(
      owner: owner.usageOwner, session: controller?.searchSessionID ?? 0, revision: controller?.searchRowsRevision ?? 0,
      context: captured, scopeID: activeScope?.id, composerDraft: composerDraft,
      remoteServersRevision: runtime?.remoteServers.snapshotRevision ?? 0)
  }

  /// Typing reuses these; opening the palette or any source refresh rebuilds them.
  func cachedNonFileRows(
    owner: any CommandPaletteOwner, captured: ActionContextSnapshot,
    searchContext: RootSearchContext, sources: CommandPaletteSearchSources
  ) -> [RootSearchRow] {
    sources.nonFileRows(key: rowCacheKey(captured, owner: owner)) {
      nonFileRows(owner: owner, context: searchContext)
    }
  }

  func cachedGithubRows(
    owner: any CommandPaletteOwner, captured: ActionContextSnapshot,
    searchContext: RootSearchContext, sources: CommandPaletteSearchSources
  ) -> [RootSearchRow] {
    sources.githubRows(key: rowCacheKey(captured, owner: owner)) {
      githubRows(owner: owner, context: searchContext)
    }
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

  func paneRows() -> [RootSearchRow] {
    guard let runtime = inputs.runtimeReference.runtime else { return [] }
    let remoteServers = runtime.remoteServers
    let local = runtime.workspaceStore
    var machines = [
      (server: "local", name: local.workspaceSwitcherModel().local.name, store: local)
    ]
    machines += remoteServers.workspaceSections.compactMap { section in
      remoteServers.connectedGraph(for: section.id).map {
        (server: section.id, name: section.name, store: $0.workspaceStore)
      }
    }
    var workspaces = machines.flatMap { machine in
      machine.store.workspaces.map { (machine: machine, workspace: $0) }
    }
    let shownServer = remoteServers.activeServerID ?? "local"
    var currentPaneID: PaneContentID?
    if let index = workspaces.firstIndex(where: {
      $0.machine.server == shownServer && $0.workspace.id == $0.machine.store.selectedWorkspaceID
    }) {
      let shown = workspaces.remove(at: index)
      workspaces.insert(shown, at: 0)
      currentPaneID = shown.workspace.tabStore.selectedTab?.focusState.selectedPaneContentID
    }
    return workspaces.enumerated().flatMap { position, entry in
      let (machine, workspace) = entry
      let tabs = workspace.tabStore.tabs
      return tabs.flatMap { tab in
        let place = [
          machine.server == "local" ? nil : machine.name, workspace.name,
          tabs.count > 1 ? tab.effectiveTitle : nil,
        ].compactMap { $0 }.joined(separator: " › ")
        return Self.onScreenPanes(tab).map { pane in
          // Only the first, shown workspace can hold the current pane: two Macs can share pane IDs.
          Self.paneRow(
            pane, server: machine.server, place: place,
            isCurrent: position == 0 && pane.id == currentPaneID,
            searched: [machine.name, workspace.name, tab.userTitleOverride])
        }
      }
    }
  }

  private static func onScreenPanes(_ tab: WorkspaceTabRecord) -> [PaneContentRecord] {
    let panes = Dictionary(tab.paneContents.map { ($0.id, $0) }) { first, _ in first }
    let slots = Dictionary(tab.layoutState.slotRecords.map { ($0.id, $0) }) { first, _ in first }
    return tab.layoutState.root.leafSlotIDs
      .flatMap { slots[$0]?.contentIDs ?? [] }
      .compactMap { panes[$0] }
  }

  private static func paneRow(
    _ pane: PaneContentRecord, server: String, place: String, isCurrent: Bool, searched: [String?]
  ) -> RootSearchRow {
    let ssh = pane.kind == .sshTerminal ? pane.sshTerminalContext : nil
    // SSH programs mostly title the pane `~`, which names no host.
    let title = ssh.map { pane.titleOverride ?? $0.resolvedDisplayLabel } ?? pane.effectiveTitle
    let detail = paneDetail(pane).flatMap { $0 == title ? nil : $0 }
    return RootSearchRow(
      id: "pane:\(server):\(pane.id.rawValue)",
      kind: .pane,
      title: title,
      subtitle: [isCurrent ? "Current pane" : nil, place, detail].compactMap { $0 }
        .joined(separator: " · "),
      category: paneCategory(pane.kind),
      typeLabel: RootSearchResultKind.pane.typeLabel,
      actionID: nil,
      primaryAction: RootSearchAction(
        title: "Go to Pane", actionID: "pane.reveal",
        payload: ["pane_id": .string(pane.id.rawValue), "server": .string(server)],
        enabled: true),
      secondaryActions: [],
      searchableText: (searched + [ssh?.resolvedDisplayLabel, pane.effectiveTitle, detail])
        .compactMap { $0 }
        .joined(separator: " "),
      paneKind: pane.kind)
  }

  private static func paneCategory(_ kind: PaneKind) -> String {
    switch kind {
    case .terminal: ActionCategory.terminal.rawValue
    case .sshTerminal: ActionCategory.ssh.rawValue
    case .browser: ActionCategory.browser.rawValue
    case .filePreview: ActionCategory.filePreview.rawValue
    case .diff: "Diff"
    case .capturedPanel: "Captured Panel"
    }
  }

  /// `homeDirectory` belongs to the Mac running the pane, so a remote path is never shortened.
  private static func paneDetail(_ pane: PaneContentRecord) -> String? {
    func abbreviated(_ path: String) -> String {
      let home = pane.homeDirectory
      if path == home { return "~" }
      return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
    let detail: String? =
      switch pane.kind {
      case .terminal: pane.terminalContext.map { abbreviated($0.effectiveCWD) }
      case .sshTerminal: pane.sshTerminalContext?.effectiveRemoteCWD?.path
      case .browser: pane.browserContext?.currentURL.map { $0.host ?? $0.absoluteString }
      case .filePreview:
        pane.filePreviewContext.map {
          $0.location.remote == nil ? abbreviated($0.location.path) : $0.location.path
        }
      case .diff:
        pane.diffContext.map {
          $0.repositoryID.endpoint == .local ? abbreviated($0.repoRoot) : $0.repoRoot
        }
      case .capturedPanel: nil
      }
    return detail?.isEmpty == false ? detail : nil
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
