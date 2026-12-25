import Foundation
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import IbudoServices
import IbudoTerminalRuntime

/// The remote folder the palette searches, reached through one SSH pane's managed session.
struct SSHPaletteFolder: Equatable, Sendable {
  /// A focused SSH diff or preview: that pane, and the remote folder its record names.
  struct Origin: Equatable, Sendable {
    let paneID: PaneContentID
    let location: RemoteFileLocation
  }

  let target: TerminalContextTarget
  let root: String
  /// Nil when the focused pane is the SSH terminal itself.
  let origin: Origin?
}

enum SSHPaletteFileSource {
  static let unavailableNote = "File search is unavailable for this remote folder."
  static let previewAction: ActionID = "palette.open_ssh_preview"
  static let previewUnavailable = ActionDispatchResult.unavailable(
    ActionUnavailable(
      reason: "SSH file context changed. Search again.",
      diagnosticCode: "remote_preview_stale_context"))

  static func target(in context: ActionContextSnapshot) -> TerminalContextTarget? {
    guard let resolved = selectedSSHContext(in: context) else { return nil }
    let snapshot = RemoteToolActions.snapshot(in: context)
    return target(
      from: resolved, nvim: localRegistration(.nvim, in: snapshot, resolved: resolved),
      tmux: localRegistration(.tmux, in: snapshot, resolved: resolved))
  }

  static func folder(in context: ActionContextSnapshot) -> SSHPaletteFolder? {
    guard let target = target(in: context), let root = target.path else { return nil }
    return SSHPaletteFolder(target: target, root: root, origin: nil)
  }

  /// The remote folder a focused SSH diff or preview names; nil for any other pane.
  static func remoteLocation(of pane: PaneContentRecord?) -> RemoteFileLocation? {
    switch FocusedPaneFolder.resolve(pane) {
    case .remoteDiff(let location), .remotePreview(let location): location
    default: nil
    }
  }

  /// The folder of the focused SSH diff or preview, through its source pane's live session.
  static func folder(
    of pane: PaneContentRecord?, sourceTarget: (RemoteFileLocation) -> TerminalContextTarget?
  ) -> SSHPaletteFolder? {
    guard let pane, let location = remoteLocation(of: pane), let target = sourceTarget(location)
    else { return nil }
    return SSHPaletteFolder(
      target: target, root: location.rootPath, origin: .init(paneID: pane.id, location: location))
  }

  /// One request for the folder's file index. A diff or preview reads through the pane's own root and
  /// only while it is focused; the terminal reads its own folder.
  @MainActor
  static func readIndex(
    _ folder: SSHPaletteFolder, _ request: SSHFileIndexRequest, registry: TerminalRuntimeRegistry,
    currentRevision: @escaping @MainActor @Sendable () -> UInt64?
  ) async throws -> SSHFileIndexResponse {
    guard let revision = currentRevision() else { throw SSHRemoteFilesError.staleContext }
    guard let origin = folder.origin else {
      return try await registry.readRemoteIndex(
        target: folder.target, request: request,
        selected: SSHSelectedRemoteFilesAuthorization(
          sourceIdentity: try registry.captureRemotePreviewSource(target: folder.target),
          selectionRevision: revision, currentSelectionRevision: currentRevision))
    }
    return try await registry.readRemoteIndex(
      target: folder.target, request: request,
      captured: SSHCapturedPreviewReadAuthorization(
        previewPaneContentID: origin.paneID, sourceLaunchIdentity: origin.location.launchIdentity,
        sourceIdentity: try registry.captureRemoteResourceSource(
          target: folder.target, root: folder.root),
        focusRevision: revision, requiresStableTerminalFocus: false,
        currentFocusRevision: { _ in currentRevision() }))
  }

  private static func selectedSSHContext(
    in context: ActionContextSnapshot
  ) -> ResolvedTerminalContextSnapshot? {
    guard let pane = context.lastTerminalLikePane,
      context.selectedPane?.id == pane.id, context.selectedPane?.kind == .sshTerminal,
      let resolved = pane.resolvedTerminalContext, resolved.paneKind == .sshTerminal,
      resolved.paneContentID == pane.id, resolved.remoteCapabilitySessionID != nil,
      resolved.remoteConnectionGeneration != nil
    else { return nil }
    return resolved
  }

  typealias ToolRegistration = (
    snapshot: RemoteToolProviderSnapshot, registration: RemoteToolRegistration
  )

  /// Folder precedence follows the terminal context: nvim, tmux active pane, shell-reported cwd.
  static func target(
    from context: ResolvedTerminalContextSnapshot, nvim: ToolRegistration?, tmux: ToolRegistration?
  ) -> TerminalContextTarget? {
    var resolved = context
    let now = Date()
    let tools: [(ToolRegistration?, TerminalContextCWDSource)] = [
      (nvim, .nvimPlugin), (tmux, .tmuxActivePane),
    ]
    for case (let tool?, let source) in tools {
      let (snapshot, registration) = tool
      guard let root = registration.cwd, SSHRemoteFilesRequest.isValidPath(root),
        registration.address.paneContentID == resolved.paneContentID.rawValue,
        registration.address.remoteCapabilitySessionID == resolved.remoteCapabilitySessionID
      else { continue }
      // The registry authorizes the root against the registration carried by the target.
      resolved.remoteCWD = RemoteLocation(
        authority: resolved.remoteCWD?.authority ?? resolved.ssh.remoteCWD?.authority ?? "",
        path: root, trust: .reported)
      resolved.cwdSource = source
      resolved.resolvedAt = now
      resolved.remoteTools = RemoteToolProviderSnapshot(
        address: snapshot.address, revision: snapshot.revision,
        registrations: [registration], receivedAt: snapshot.receivedAt)
      return resolved.contextTarget
    }
    guard let cwd = resolved.ssh.remoteCWD, cwd.trust == .reported,
      let root = cwd.path, SSHRemoteFilesRequest.isValidPath(root)
    else { return nil }
    resolved.remoteCWD = cwd
    resolved.cwdSource = .sshRemote
    resolved.remoteTools = nil
    return resolved.contextTarget
  }

  /// The folder's index, asked for: the host that holds it and the rebuild running or started.
  struct IndexRequest {
    let host: SSHFileSearchIndexHost
    let rebuild: Task<Void, Never>?
  }

  /// Ranks the folder's files from the index mirror, the way local search does. An open palette
  /// (`warmsBeforeTyping`) asks for the index before a query is typed, so the first keystroke finds
  /// it warm; warm typing then sends nothing to the remote host. A caller with no palette reads the
  /// folder only for a typed query.
  @MainActor
  static func search(
    _ query: RootSearchQuery, folder: SSHPaletteFolder?, nvimPayload: [String: ActionPayload]?,
    warmsBeforeTyping: Bool, index: (SSHPaletteFolder) -> IndexRequest?
  ) async -> RootSearchSection? {
    let requested = query.normalized.isEmpty && !warmsBeforeTyping ? nil : folder.flatMap(index)
    guard !query.normalized.isEmpty else { return nil }
    let unavailable = RootSearchSection(
      title: "Files", rows: [], note: unavailableNote)
    guard let folder, let requested else { return unavailable }
    let host = requested.host
    // The first scan has nothing to serve yet; a refresh serves the index it holds meanwhile.
    if let rebuild = requested.rebuild, host.revision == 0 { await rebuild.value }
    guard !Task.isCancelled else { return unavailable }
    switch host.status {
    case .failed, .unavailable: return unavailable
    default: break
    }
    let fileQuery = FileSearchQuery(rawText: query.rawValue, includeHidden: false)
    guard
      let ranked = try? await host.mirror.query(
        fileQuery, limit: FileSearchPolicy.defaultQueryLimit, filesOnly: true),
      !Task.isCancelled
    else { return unavailable }

    let root = folder.root
    // Neovim belongs to the terminal's session; a diff or preview only offers the preview.
    let nvimPayload = folder.origin == nil ? nvimPayload : nil
    let rows = ranked.results.map {
      row(path: $0.record.absolutePath, root: root, target: folder.target, nvimPayload: nvimPayload, query: query)
    }.sorted {
      if $0.score != $1.score { return $0.score > $1.score }
      return $0.id.localizedStandardCompare($1.id) == .orderedAscending
    }
    var limited = false
    if case .limited = host.status { limited = true }
    guard !rows.isEmpty || limited else { return nil }
    return RootSearchSection(
      title: "Files", rows: Array(rows.prefix(50)),
      note: limited ? "Search stopped early in \(root). Open a smaller folder to search everything." : nil)
  }

  private static func localRegistration(
    _ kind: RemoteToolKind, in snapshot: RemoteToolProviderSnapshot?,
    resolved: ResolvedTerminalContextSnapshot
  ) -> ToolRegistration? {
    guard let snapshot else { return nil }
    let registrations = snapshot.registrations.filter {
      $0.address.session == snapshot.address
        && $0.address.paneContentID == resolved.paneContentID.rawValue
        && $0.address.remoteCapabilitySessionID == resolved.remoteCapabilitySessionID
        && $0.address.toolKind == kind && $0.isCurrent
        && (kind != .nvim || $0.capabilities.contains("nvim.open"))
    }
    guard registrations.count == 1, let registration = registrations.first else { return nil }
    return (snapshot, registration)
  }

  static func localNvimPayload(in context: ActionContextSnapshot) -> [String: ActionPayload]? {
    guard let resolved = selectedSSHContext(in: context),
      let nvim = localRegistration(
        .nvim, in: RemoteToolActions.snapshot(in: context), resolved: resolved)
    else { return nil }
    return ["registration_id": .string(nvim.registration.registrationID)]
  }

  private static func row(
    path: String, root: String, target: TerminalContextTarget,
    nvimPayload: [String: ActionPayload]?,
    query: RootSearchQuery
  ) -> RootSearchRow {
    let name = path.split(separator: "/").last.map(String.init) ?? path
    let preview = RootSearchAction(
      title: "Open Preview", actionID: previewAction,
      payload: [
        "path": .string(path), "root_path": .string(root),
        "pane_id": .string(target.paneContentID.rawValue),
        "session_id": .string(target.remoteCapabilitySessionID ?? ""),
      ],
      enabled: true)
    // With nvim open, Enter opens the file there, as the buffer row of the same file does.
    var primary = preview
    var secondaries: [RootSearchAction] = []
    if let nvimPayload {
      let nvim = RemoteToolRootSearchSource.nvimOpenActions(
        payload: nvimPayload.merging(["remote_path": .string(path)]) { _, path in path })
      primary = nvim.primary
      secondaries = Array(nvim.splits.prefix(1)) + [preview]
    }
    let row = RootSearchRow(
      id: RootSearchRow.fileRowID(path: path), kind: .file, title: name,
      subtitle: path,
      category: "Files", typeLabel: "File", actionID: nil,
      primaryAction: primary, secondaryActions: secondaries,
      // The ID this row had before rows were shared with nvim buffers, so its history carries over.
      usageID: RootSearchRow.itemUsageID("ssh-file:\(target.paneContentID.rawValue):\(path)"))
    let match = RootSearchFuzzy.match(query: query.normalized, row: row)
    return row.scored(
      match?.score ?? 0, matchedRanges: match?.ranges ?? [],
      subtitleRanges: RootSearchFuzzy.subtitleRanges(query: query.normalized, row: row))
  }
}

extension SSHFileSearchIndexStore {
  /// Asks for the folder's index through its pane's managed session. Nil when the pane has no
  /// managed connection or session.
  @MainActor
  func request(
    _ folder: SSHPaletteFolder, paletteSessionID: Int?, registry: TerminalRuntimeRegistry,
    noise: [String], currentRevision: @escaping @MainActor @Sendable () -> UInt64?
  ) -> SSHPaletteFileSource.IndexRequest? {
    guard let resource = registry.managedSSHResource(for: folder.target.paneContentID),
      let sessionID = folder.target.remoteCapabilitySessionID,
      let host = host(
        for: Key(
          connectionID: resource.connectionID, generation: resource.generation,
          sessionID: sessionID, root: folder.root, noise: noise))
    else { return nil }
    let rebuild = host.requestIndex(paletteSessionID: paletteSessionID) { request in
      try await SSHPaletteFileSource.readIndex(
        folder, request, registry: registry, currentRevision: currentRevision)
    }
    return SSHPaletteFileSource.IndexRequest(host: host, rebuild: rebuild)
  }
}

extension SSHPaletteFileSource {
  /// The remote folder the focused pane searches: an SSH terminal's own, or the root of the
  /// focused SSH diff or preview through its source pane. Only the focused pane decides.
  @MainActor
  static func folder(
    in context: ActionContextSnapshot, runtime: IbudoRuntime?
  ) -> SSHPaletteFolder? {
    if let folder = folder(in: context) { return folder }
    guard let runtime, runtime.workspaceServices.isLocal,
      let record = selectedPaneRecord(in: context, runtime: runtime)
    else { return nil }
    let store = runtime.workspaceStore
    let registry = runtime.terminalRuntimeRegistry
    return folder(of: record) { location in
      // Every SSH pane the app runs is managed; the target's path is the pane's own root, so a
      // `cd` in the source terminal cannot move it. The source may be in any tab or workspace:
      // a preview recovered to another SSH pane keeps reading through it.
      guard let source = store.workspace(containingPaneContentID: location.sourcePaneContentID),
        let tabID = source.workspaceTabID,
        source.tabStore.tabs.first(where: { $0.id == tabID })?.paneContents
          .first(where: { $0.id == location.sourcePaneContentID })?.sshTerminalContext?
          .launchIdentity == location.launchIdentity,
        let resource = registry.managedSSHResource(for: location.sourcePaneContentID),
        let target = registry.managedSSHPreviewContext(
          location, resource: resource, workspaceID: source.workspaceID, tabID: tabID)?
          .contextTarget,
        (try? registry.captureRemoteResourceSource(target: target, root: location.rootPath)) != nil
      else { return nil }
      return target
    }
  }

  /// The selected pane's record, only while its tab is the selected one.
  @MainActor
  static func selectedPaneRecord(
    in context: ActionContextSnapshot, runtime: IbudoRuntime?
  ) -> PaneContentRecord? {
    guard let paneID = context.selectedPane?.id,
      let store = runtime?.workspaceStore,
      let owner = store.workspace(containingPaneContentID: paneID),
      owner.workspaceID == store.selectedWorkspaceID,
      owner.workspaceTabID == store.selectedTabStore.selectedTabID,
      owner.workspaceID == context.workspace?.id, owner.workspaceTabID == context.workspaceTab?.id
    else { return nil }
    return owner.tabStore.tabs.first(where: { $0.id == owner.workspaceTabID })?.paneContents
      .first(where: { $0.id == paneID })
  }

  /// The owner's index request, for palette and panel alike: its reads stay authorised only while
  /// `context`'s workspace and tab still focus this folder.
  @MainActor
  static func requestOwnerIndex(
    _ folder: SSHPaletteFolder, paletteSessionID: Int?, context: ActionContextSnapshot,
    indexes: SSHFileSearchIndexStore, runtimeReference: RuntimeReference
  ) -> IndexRequest? {
    guard let runtime = runtimeReference.runtime else { return nil }
    return indexes.request(
      folder, paletteSessionID: paletteSessionID, registry: runtime.terminalRuntimeRegistry,
      noise: runtime.filesSettings.noise
    ) { [weak runtime] in
      guard let runtime, runtime.workspaceServices.isLocal else { return nil }
      let current = runtime.currentActionContextSnapshot(focusedWindowID: context.focusedWindowID)
      guard current.workspace?.id == context.workspace?.id,
        current.workspaceTab?.id == context.workspaceTab?.id,
        self.folder(in: current, runtime: runtime) == folder
      else { return nil }
      return runtime.focusTransitionCoordinator.transitionRevision
    }
  }
}

@MainActor
extension CommandRoutingLaunchBootstrap.ControllerBuilder {
  func searchSSHFiles(
    _ query: RootSearchQuery, context: ActionContextSnapshot, paletteSessionID: Int?
  ) async -> RootSearchSection? {
    await SSHPaletteFileSource.search(
      query, folder: sshPaletteFolder(in: context),
      nvimPayload: SSHPaletteFileSource.localNvimPayload(in: context),
      warmsBeforeTyping: paletteSessionID != nil
    ) { folder in
      SSHPaletteFileSource.requestOwnerIndex(
        folder, paletteSessionID: paletteSessionID, context: context, indexes: sshIndexes,
        runtimeReference: inputs.runtimeReference)
    }
  }

  func sshPaletteFolder(in context: ActionContextSnapshot) -> SSHPaletteFolder? {
    SSHPaletteFileSource.folder(in: context, runtime: inputs.runtimeReference.runtime)
  }

  func selectedPaneRecord(in context: ActionContextSnapshot) -> PaneContentRecord? {
    SSHPaletteFileSource.selectedPaneRecord(in: context, runtime: inputs.runtimeReference.runtime)
  }

  /// The Files panel searches SSH folders through the palette's indexes, so each folder has one.
  func connectPanelSearch(_ panel: SSHPanelSearch) {
    let reference = inputs.runtimeReference
    let indexes = sshIndexes
    panel.folder = {
      guard let runtime = reference.runtime, runtime.workspaceServices.isLocal else { return nil }
      let context = runtime.currentActionContextSnapshot()
      guard context.activePanelMode == .files else { return nil }
      return SSHPaletteFileSource.folder(in: context, runtime: runtime)
    }
    panel.requestIndex = { folder, sessionID in
      guard let runtime = reference.runtime else { return nil }
      return SSHPaletteFileSource.requestOwnerIndex(
        folder, paletteSessionID: sessionID, context: runtime.currentActionContextSnapshot(),
        indexes: indexes, runtimeReference: reference)
    }
    // A followed SSH folder changed: both rank again, with no keystroke.
    let palette = inputs.controllerReference
    indexes.onIndexChanged = { [weak palette, weak panel] in
      palette?.controller?.refreshResultsIfOpenKeepingRows()
      panel?.indexDidChange()
    }
    indexes.onFollowingEnded = { [weak panel] in panel?.followingDidEnd($0) }
  }

  func openSSHSearchPreview(
    _ request: ActionRequest, context: ActionContextSnapshot
  ) async -> ActionDispatchResult {
    guard let runtime = inputs.runtimeReference.runtime, runtime.workspaceServices.isLocal,
      let folder = sshPaletteFolder(in: context), case let target = folder.target,
      let tabID = context.workspaceTab?.id,
      case .string(let paneID) = request.payload["pane_id"], paneID == target.paneContentID.rawValue,
      case .string(let session) = request.payload["session_id"],
      session == target.remoteCapabilitySessionID,
      case .string(let root) = request.payload["root_path"],
      SSHRemoteFilesRequest.pathsEqual(folder.root, root),
      case .string(let path) = request.payload["path"],
      let launch = runtime.tabStore(containing: tabID)?.tabs.first(where: { $0.id == tabID })?
        .paneContents.first(where: { $0.id == target.paneContentID })?.sshTerminalContext?.launchIdentity,
      let location = try? RemoteFileLocation(
        sourcePaneContentID: target.paneContentID, launchIdentity: launch, rootPath: root, path: path),
      let open = runtime.openToolSSHPreviewAsync
    else { return SSHPaletteFileSource.previewUnavailable }
    let current = runtime.currentActionContextSnapshot(focusedWindowID: context.focusedWindowID)
    guard current.workspace?.id == context.workspace?.id, current.workspaceTab?.id == tabID,
      sshPaletteFolder(in: current) == folder,
      folder.origin != nil
        || (try? runtime.terminalRuntimeRegistry.captureRemotePreviewSource(target: target)) != nil
    else { return SSHPaletteFileSource.previewUnavailable }
    switch await open(location, nil, context) {
    case .succeeded: return .succeeded(ActionDispatchReceipt(actionID: request.id))
    case .unavailable(let reason): return .unavailable(reason)
    case .failed(let failure): return .failed(failure)
    }
  }
}
