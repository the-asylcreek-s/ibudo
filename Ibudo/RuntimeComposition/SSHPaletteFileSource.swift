import Foundation
import IbudoCommands
import IbudoCore
import IbudoTerminalRuntime

enum SSHPaletteFileSource {
  static let previewAction: ActionID = "palette.open_ssh_preview"
  static let previewUnavailable = ActionDispatchResult.unavailable(
    ActionUnavailable(
      reason: "SSH file context changed. Search again.",
      diagnosticCode: "remote_preview_stale_context"))

  static func target(in context: ActionContextSnapshot) -> TerminalContextTarget? {
    guard let pane = context.lastTerminalLikePane,
      context.selectedPane?.id == pane.id, context.selectedPane?.kind == .sshTerminal,
      var resolved = pane.resolvedTerminalContext, resolved.paneKind == .sshTerminal,
      resolved.paneContentID == pane.id, resolved.remoteCapabilitySessionID != nil,
      resolved.remoteConnectionGeneration != nil,
      let cwd = resolved.ssh.remoteCWD, cwd.trust == .reported,
      let root = cwd.path, SSHRemoteFilesRequest.isValidPath(root)
    else { return nil }

    // Tool registrations may supply another directory. Search the reported shell directory.
    resolved.remoteCWD = cwd
    resolved.cwdSource = .sshRemote
    resolved.remoteTools = nil
    return resolved.contextTarget
  }

  @MainActor
  static func search(
    _ query: RootSearchQuery, context: ActionContextSnapshot,
    read: (TerminalContextTarget, SSHRemoteFilesRequest) async throws -> SSHRemoteFilesResponse
  ) async -> RootSearchSection? {
    guard !query.normalized.isEmpty else { return nil }
    let unavailable = RootSearchSection(
      title: "Files", rows: [], note: "File search is unavailable in this SSH pane.")
    guard let target = target(in: context), let root = target.path,
      let request = try? SSHRemoteFilesRequest(
        method: .search, root: root, path: root, query: query.normalized),
      case .search(let paths, let limited) = try? await read(target, request),
      !Task.isCancelled
    else { return unavailable }

    let snapshot = RemoteToolActions.snapshot(in: context)
    let registrations = snapshot?.registrations.filter {
      $0.address.session == snapshot?.address
        && $0.address.paneContentID == target.paneContentID.rawValue
        && $0.address.remoteCapabilitySessionID == target.remoteCapabilitySessionID
        && $0.address.toolKind == .nvim && $0.isCurrent && $0.capabilities.contains("nvim.open")
    } ?? []
    let nvim = registrations.count == 1 ? registrations.first : nil
    let rows = paths.map {
      row(path: $0, root: root, paneID: target.paneContentID, nvim: nvim, query: query)
    }.sorted {
      if $0.score != $1.score { return $0.score > $1.score }
      return $0.id.localizedStandardCompare($1.id) == .orderedAscending
    }
    guard !rows.isEmpty || limited else { return nil }
    return RootSearchSection(
      title: "Files", rows: Array(rows.prefix(50)),
      note: limited ? "Index limited in \(root). Some files were not searched." : nil)
  }

  private static func row(
    path: String, root: String, paneID: PaneContentID, nvim: RemoteToolRegistration?,
    query: RootSearchQuery
  ) -> RootSearchRow {
    let name = path.split(separator: "/").last.map(String.init) ?? path
    let preview = RootSearchAction(
      title: "Open Preview", actionID: previewAction,
      payload: ["path": .string(path), "root_path": .string(root), "pane_id": .string(paneID.rawValue)],
      enabled: true)
    let actions: [RootSearchAction] = nvim.map { registration in
      [
        (RemoteNvimOpenMode.currentWindow, "Open in nvim - Current Window"),
        (.verticalSplit, "Open in nvim - Vertical Split"),
      ].map { mode, title in
        RootSearchAction(
          title: title, actionID: RemoteToolActions.openNvim,
          payload: [
            "registration_id": .string(registration.registrationID),
            "remote_path": .string(path), "open_mode": .string(mode.rawValue),
          ], enabled: true)
      }
    } ?? []
    let row = RootSearchRow(
      id: "ssh-file:\(paneID.rawValue):\(path)", kind: .file, title: name, subtitle: path,
      category: "Files", typeLabel: "File", actionID: nil, shortcutLabel: nil,
      primaryAction: preview, secondaryActions: actions)
    let match = RootSearchFuzzy.match(query: query.normalized, row: row)
    return row.scored(match?.score ?? 0, matchedRanges: match?.ranges ?? [])
  }
}

@MainActor
extension CommandRoutingLaunchBootstrap.ControllerBuilder {
  func searchSSHFiles(
    _ query: RootSearchQuery, context: ActionContextSnapshot
  ) async -> CommandPaletteFileSearchResult {
    let section = await SSHPaletteFileSource.search(query, context: context) { target, request in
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
    switch open(location, context) {
    case .succeeded: return .succeeded(ActionDispatchReceipt(actionID: request.id))
    case .unavailable(let reason): return .unavailable(reason)
    case .failed(let failure): return .failed(failure)
    }
  }
}
