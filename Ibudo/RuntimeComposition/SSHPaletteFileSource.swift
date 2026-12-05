import Foundation
import IbudoCommands
import IbudoCore
import IbudoTerminalRuntime

enum SSHPaletteFileSource {
  static let unavailableNote = "File search is unavailable in this SSH pane."
  static let previewAction: ActionID = "palette.open_ssh_preview"
  static let previewUnavailable = ActionDispatchResult.unavailable(
    ActionUnavailable(
      reason: "SSH file context changed. Search again.",
      diagnosticCode: "remote_preview_stale_context"))

  static func target(in context: ActionContextSnapshot) -> TerminalContextTarget? {
    guard let resolved = selectedSSHContext(in: context) else { return nil }
    let snapshot = RemoteToolActions.snapshot(in: context)
    return target(from: resolved, nvim: localNvimRegistration(in: snapshot, resolved: resolved))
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

  static func target(
    from context: ResolvedTerminalContextSnapshot,
    nvim: (snapshot: RemoteToolProviderSnapshot, registration: RemoteToolRegistration)?
  ) -> TerminalContextTarget? {
    var resolved = context
    let now = Date()
    if let (snapshot, registration) = nvim, snapshot.isFresh(at: now),
      let root = registration.cwd, SSHRemoteFilesRequest.isValidPath(root),
      registration.address.paneContentID == resolved.paneContentID.rawValue,
      registration.address.remoteCapabilitySessionID == resolved.remoteCapabilitySessionID
    {
      // The registry authorizes the root against the registration carried by the target.
      resolved.remoteCWD = RemoteLocation(
        authority: resolved.remoteCWD?.authority ?? resolved.ssh.remoteCWD?.authority ?? "",
        path: root, trust: .reported)
      resolved.cwdSource = .nvimPlugin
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

  @MainActor
  static func search(
    _ query: RootSearchQuery, target: TerminalContextTarget?, nvimPayload: [String: ActionPayload]?,
    read: (TerminalContextTarget, SSHRemoteFilesRequest) async throws -> SSHRemoteFilesResponse
  ) async -> RootSearchSection? {
    guard !query.normalized.isEmpty else { return nil }
    let unavailable = RootSearchSection(
      title: "Files", rows: [], note: unavailableNote)
    guard let target, let root = target.path,
      let request = try? SSHRemoteFilesRequest(
        method: .search, root: root, path: root, query: query.normalized),
      case .search(let paths, let limited) = try? await read(target, request),
      !Task.isCancelled
    else { return unavailable }

    let rows = paths.map {
      row(path: $0, root: root, target: target, nvimPayload: nvimPayload, query: query)
    }.sorted {
      if $0.score != $1.score { return $0.score > $1.score }
      return $0.id.localizedStandardCompare($1.id) == .orderedAscending
    }
    guard !rows.isEmpty || limited else { return nil }
    return RootSearchSection(
      title: "Files", rows: Array(rows.prefix(50)),
      note: limited ? "Search stopped early in \(root). Open a project folder to search everything." : nil)
  }

  private static func localNvimRegistration(
    in snapshot: RemoteToolProviderSnapshot?, resolved: ResolvedTerminalContextSnapshot
  ) -> (snapshot: RemoteToolProviderSnapshot, registration: RemoteToolRegistration)? {
    guard let snapshot else { return nil }
    let registrations = snapshot.registrations.filter {
      $0.address.session == snapshot.address
        && $0.address.paneContentID == resolved.paneContentID.rawValue
        && $0.address.remoteCapabilitySessionID == resolved.remoteCapabilitySessionID
        && $0.address.toolKind == .nvim && $0.isCurrent && $0.capabilities.contains("nvim.open")
    }
    guard registrations.count == 1, let registration = registrations.first else { return nil }
    return (snapshot, registration)
  }

  static func localNvimPayload(in context: ActionContextSnapshot) -> [String: ActionPayload]? {
    guard let resolved = selectedSSHContext(in: context),
      let nvim = localNvimRegistration(in: RemoteToolActions.snapshot(in: context), resolved: resolved)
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
    let actions: [RootSearchAction] =
      nvimPayload.map { payload in
        let actions = RemoteToolRootSearchSource.nvimOpenActions(
          payload: payload.merging(["remote_path": .string(path)]) { _, path in path })
        return [actions.primary] + Array(actions.splits.prefix(1))
      } ?? []
    let row = RootSearchRow(
      id: "ssh-file:\(target.paneContentID.rawValue):\(path)", kind: .file, title: name,
      subtitle: path,
      category: "Files", typeLabel: "File", actionID: nil,
      primaryAction: preview, secondaryActions: actions)
    let match = RootSearchFuzzy.match(query: query.normalized, row: row)
    return row.scored(
      match?.score ?? 0, matchedRanges: match?.ranges ?? [],
      subtitleRanges: RootSearchFuzzy.subtitleRanges(query: query.normalized, row: row))
  }
}

@MainActor
extension CommandRoutingLaunchBootstrap.ControllerBuilder {
  func searchSSHFiles(
    _ query: RootSearchQuery, context: ActionContextSnapshot
  ) async -> CommandPaletteFileSearchResult {
    let section = await SSHPaletteFileSource.search(
      query, target: SSHPaletteFileSource.target(in: context),
      nvimPayload: SSHPaletteFileSource.localNvimPayload(in: context)
    ) { target, request in
      guard let runtime = inputs.runtimeReference.runtime else { throw SSHRemoteFilesError.unavailable }
      let registry = runtime.terminalRuntimeRegistry
      let source = try registry.captureRemotePreviewSource(target: target)
      let currentSelectionRevision: @MainActor @Sendable () -> UInt64? = { [weak runtime] in
        guard let runtime, runtime.workspaceServices.isLocal else { return nil }
        let current = runtime.currentActionContextSnapshot(focusedWindowID: context.focusedWindowID)
        guard current.workspace?.id == context.workspace?.id,
          current.workspaceTab?.id == context.workspaceTab?.id,
          SSHPaletteFileSource.target(in: current) == target
        else { return nil }
        return runtime.focusTransitionCoordinator.transitionRevision
      }
      guard let revision = currentSelectionRevision() else { throw SSHRemoteFilesError.staleContext }
      return try await registry.readSelectedRemoteFiles(
        target: target, request: request,
        authorization: SSHSelectedRemoteFilesAuthorization(
          sourceIdentity: source, selectionRevision: revision,
          currentSelectionRevision: currentSelectionRevision))
    }
    return CommandPaletteFileSearchResult(remoteSection: section)
  }

  func openSSHSearchPreview(
    _ request: ActionRequest, context: ActionContextSnapshot
  ) -> ActionDispatchResult {
    guard let runtime = inputs.runtimeReference.runtime, runtime.workspaceServices.isLocal,
      let target = SSHPaletteFileSource.target(in: context),
      let tabID = context.workspaceTab?.id,
      case .string(let paneID) = request.payload["pane_id"], paneID == target.paneContentID.rawValue,
      case .string(let session) = request.payload["session_id"],
      session == target.remoteCapabilitySessionID,
      case .string(let root) = request.payload["root_path"],
      target.path.map({ SSHRemoteFilesRequest.pathsEqual($0, root) }) == true,
      case .string(let path) = request.payload["path"],
      let launch = runtime.tabStore(containing: tabID)?.tabs.first(where: { $0.id == tabID })?
        .paneContents.first(where: { $0.id == target.paneContentID })?.sshTerminalContext?.launchIdentity,
      let location = try? RemoteFileLocation(
        sourcePaneContentID: target.paneContentID, launchIdentity: launch, rootPath: root, path: path),
      let open = runtime.openToolSSHPreview
    else { return SSHPaletteFileSource.previewUnavailable }
    let current = runtime.currentActionContextSnapshot(focusedWindowID: context.focusedWindowID)
    guard current.workspace?.id == context.workspace?.id, current.workspaceTab?.id == tabID,
      SSHPaletteFileSource.target(in: current) == target,
      (try? runtime.terminalRuntimeRegistry.captureRemotePreviewSource(target: target)) != nil
    else { return SSHPaletteFileSource.previewUnavailable }
    switch open(location, nil, context) {
    case .succeeded: return .succeeded(ActionDispatchReceipt(actionID: request.id))
    case .unavailable(let reason): return .unavailable(reason)
    case .failed(let failure): return .failed(failure)
    }
  }
}
