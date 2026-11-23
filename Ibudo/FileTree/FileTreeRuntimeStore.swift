import Foundation
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import Observation

@MainActor
@Observable
final class FileTreeRuntimeStore {
  @ObservationIgnored var targetOverride: ((ActionContextSnapshot) -> FileTreeRuntimeTarget?)?
  @ObservationIgnored var serverFiles: ServerFilesService?
  @ObservationIgnored var serverActionMetadata: ServerFilesService.Metadata?
  private var models: [WorkspaceTabID: FileTreeRuntimeModel] = [:]
  @ObservationIgnored private var remoteLoader: RemoteFileTreeRuntimeLoader?
  @ObservationIgnored private var remoteSourceContext:
    (PaneContentID) -> TerminalLikeActionContext? = { _ in nil }
  @ObservationIgnored private var remotePreviewLocation: (PaneContentID) -> RemoteFileLocation? = {
    _ in nil
  }
  @ObservationIgnored private var remoteLaunchIdentity: (PaneContentID) -> SSHPaneLaunchIdentity? =
    { _ in nil }
  @ObservationIgnored private let loader: FileTreeRuntimeLoader
  @ObservationIgnored private let traceRecorder: RuntimeTraceRecorder?
  @ObservationIgnored private let listingFailureObserver: FileTreeRuntimeListingFailureObserver?

  init(
    service: LocalFileTreeService = LocalFileTreeService(),
    traceRecorder: RuntimeTraceRecorder?,
    listingFailureObserver: FileTreeRuntimeListingFailureObserver? = nil
  ) {
    self.loader = { request in
      await service.list(request)
    }
    self.traceRecorder = traceRecorder
    self.listingFailureObserver = listingFailureObserver
  }

  init(
    loader: @escaping FileTreeRuntimeLoader,
    traceRecorder: RuntimeTraceRecorder?,
    listingFailureObserver: FileTreeRuntimeListingFailureObserver? = nil
  ) {
    self.loader = loader
    self.traceRecorder = traceRecorder
    self.listingFailureObserver = listingFailureObserver
  }

  func configureRemote(
    loader: @escaping RemoteFileTreeRuntimeLoader,
    launchIdentity: @escaping (PaneContentID) -> SSHPaneLaunchIdentity?,
    previewLocation: @escaping (PaneContentID) -> RemoteFileLocation? = { _ in nil },
    sourceContext: @escaping (PaneContentID) -> TerminalLikeActionContext? = { _ in nil }
  ) {
    remoteLoader = loader
    remoteLaunchIdentity = launchIdentity
    remotePreviewLocation = previewLocation
    remoteSourceContext = sourceContext
    for model in models.values { model.remoteLoader = loader }
  }

  func model(for tabID: WorkspaceTabID) -> FileTreeRuntimeModel? {
    models[tabID]
  }

  func openPreview(
    _ target: FileTreeActionTarget,
    context: ActionContextSnapshot,
    openRemotePreview: ((RemoteFileLocation, ActionContextSnapshot) -> FilePreviewActionResult)? =
      nil,
    openFilePreview: (LocalFileLocation, ActionContextSnapshot) -> FilePreviewActionResult
  ) -> FileTreeActionResult {
    switch validatedTarget(target, context: context, requireExistingPath: true) {
    case .success(let validated):
      if validated.isDirectory {
        let isExpanded = validated.model.state.expandedEntryIDs.contains(validated.entryID)
        validated.model.toggleExpansion(validated.entryID)
        if !isExpanded, validated.model.shouldLoadExpandedDirectory(path: validated.path) {
          Task { @MainActor in
            await validated.model.refresh(path: validated.path)
          }
        }
        return .succeeded
      }
      do {
        if let remote = validated.model.target?.remoteContext {
          guard let launch = validated.model.target?.launchIdentity, let openRemotePreview else {
            return .unavailable(unavailableRuntimeState())
          }
          return filePreviewResult(
            openRemotePreview(
              try RemoteFileLocation(
                sourcePaneContentID: remote.paneContentID,
                launchIdentity: launch, rootPath: validated.rootPath, path: validated.path),
              remoteActionContext(context)))
        }
        return filePreviewResult(
          openFilePreview(
            try LocalFileLocation(path: validated.path, rootPath: validated.rootPath),
            context
          )
        )
      } catch {
        return failed(
          target.actionID, "File tree preview target is invalid.",
          "invalid_file_tree_action_payload")
      }
    case .failure(let result):
      return result
    }
  }

  func refresh(_ target: FileTreeActionTarget, context: ActionContextSnapshot)
    -> FileTreeActionResult
  {
    switch activeModel(context: context) {
    case .success(let model):
      guard let rootContext = model.state.rootContext,
        acceptsRemoteAction(target, rootContext: rootContext)
      else {
        return .unavailable(unavailableRuntimeState())
      }
      let path: String
      switch validatedDirectoryPath(
        target.path ?? rootContext.rootPath,
        rootPath: rootContext.rootPath,
        actionID: target.actionID,
        isRemote: rootContext.isRemote
      ) {
      case .success(let directoryPath):
        path = directoryPath
      case .failure(let result):
        return result
      }
      Task { @MainActor in
        if path == rootContext.rootPath {
          await model.revalidateRootAndExpandedDirectories()
        } else {
          await model.refresh(path: path)
        }
      }
      return .succeeded
    case .failure(let result):
      return result
    }
  }

  func copyPath(
    _ target: FileTreeActionTarget,
    context: ActionContextSnapshot,
    externalActions: FileTreeExternalActions
  ) -> FileTreeActionResult {
    switch validatedTarget(target, context: context, requireExistingPath: true) {
    case .success(let validated):
      return externalActions.copy(validated.path, actionID: target.actionID)
    case .failure(let result):
      return result
    }
  }

  func copyRelativePath(
    _ target: FileTreeActionTarget,
    context: ActionContextSnapshot,
    externalActions: FileTreeExternalActions
  ) -> FileTreeActionResult {
    switch validatedTarget(target, context: context, requireExistingPath: true) {
    case .success(let validated):
      guard target.rootPath == validated.rootPath else {
        return failed(
          target.actionID, "File tree root path does not match the active root.",
          "file_tree_root_mismatch")
      }
      do {
        let relativePath = try FileTreePolicy.relativePath(
          rootPath: validated.rootPath,
          absolutePath: validated.path
        )
        return externalActions.copy(relativePath, actionID: target.actionID)
      } catch {
        return failed(
          target.actionID, "File tree relative path is invalid.", "invalid_file_tree_action_payload"
        )
      }
    case .failure(let result):
      return result
    }
  }

  func revealInFinder(
    _ target: FileTreeActionTarget,
    context: ActionContextSnapshot,
    externalActions: FileTreeExternalActions
  ) -> FileTreeActionResult {
    switch validatedTarget(target, context: context, requireExistingPath: true) {
    case .success(let validated):
      guard validated.model.target?.remoteContext == nil else {
        return .unavailable(
          ActionUnavailable(
            reason: "This action is local only.", diagnosticCode: "remote_file_action_unavailable"))
      }
      return externalActions.reveal(validated.path, actionID: target.actionID)
    case .failure(let result):
      return result
    }
  }

  func openExternally(
    _ target: FileTreeActionTarget,
    context: ActionContextSnapshot,
    externalActions: FileTreeExternalActions
  ) -> FileTreeActionResult {
    switch validatedTarget(target, context: context, requireExistingPath: true) {
    case .success(let validated):
      guard validated.model.target?.remoteContext == nil else {
        return .unavailable(
          ActionUnavailable(
            reason: "This action is local only.", diagnosticCode: "remote_file_action_unavailable"))
      }
      return externalActions.open(validated.path, actionID: target.actionID)
    case .failure(let result):
      return result
    }
  }

  func toggleDotfiles(_ target: FileTreeActionTarget, context: ActionContextSnapshot)
    -> FileTreeActionResult
  {
    toggleFilters(target, context: context) { $0.toggleDotfiles() }
  }

  func toggleNoise(_ target: FileTreeActionTarget, context: ActionContextSnapshot)
    -> FileTreeActionResult
  {
    toggleFilters(target, context: context) { $0.toggleStaticNoise() }
  }

  func removeAll() { closeRemovedModels(liveTabIDs: []) }

  func reconcileSelectedTab(
    context: ActionContextSnapshot,
    liveTabIDs: Set<WorkspaceTabID>
  ) async {
    closeRemovedModels(liveTabIDs: liveTabIDs)

    guard
      let workspaceID = context.workspace?.id,
      let workspaceTabID = context.workspaceTab?.id
    else {
      return
    }

    let model = model(workspaceID: workspaceID, workspaceTabID: workspaceTabID)
    guard
      let target = target(from: context, workspaceID: workspaceID, workspaceTabID: workspaceTabID)
    else {
      model.markUnavailable(
        unavailableReason(from: context),
        workspaceID: workspaceID,
        workspaceTabID: workspaceTabID
      )
      return
    }

    guard model.retarget(target) else {
      return
    }
    await model.revalidateRootAndExpandedDirectories()
  }

  private func model(
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID
  ) -> FileTreeRuntimeModel {
    if let model = models[workspaceTabID] {
      return model
    }
    let model = FileTreeRuntimeModel(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      loader: loader,
      traceRecorder: traceRecorder,
      listingFailureObserver: listingFailureObserver
    )
    model.remoteLoader = remoteLoader
    models[workspaceTabID] = model
    return model
  }

  private struct ValidatedTarget {
    var model: FileTreeRuntimeModel
    var rootPath: String
    var path: String
    var entryID: FileTreeEntryID
    var isDirectory: Bool
  }

  private enum FileTreeActionValidation<Value> {
    case success(Value)
    case failure(FileTreeActionResult)
  }

  private func toggleFilters(
    _ target: FileTreeActionTarget,
    context: ActionContextSnapshot,
    mutate: (FileTreeRuntimeModel) -> Bool
  ) -> FileTreeActionResult {
    switch activePanelModel(context: context) {
    case .success(let model):
      guard mutate(model) else {
        return .unavailable(unavailableRuntimeState())
      }
      guard let rootContext = model.state.rootContext else {
        return .succeeded
      }
      let expandedDirectoryPaths = model.expandedDirectoryPathsForReload()
      model.invalidateLoadedChildDirectoryStates()
      if case .success = validatedCurrentRoot(rootContext, context: context) {
        let rootPath = rootContext.rootPath
        Task { @MainActor in
          await model.refresh(path: rootPath)
          guard case .loaded = model.state.directoryState else {
            return
          }
          for directoryPath in expandedDirectoryPaths
          where model.isExpandedDirectoryPath(directoryPath) {
            await model.refresh(path: directoryPath)
          }
        }
      }
      return .succeeded
    case .failure(let result):
      return result
    }
  }

  private func activeModel(context: ActionContextSnapshot) -> FileTreeActionValidation<
    FileTreeRuntimeModel
  > {
    guard context.activePanelMode == .files else {
      return .failure(
        .unavailable(
          ActionUnavailable(
            reason: "The Files panel is not active.",
            diagnosticCode: "inactive_file_tree_panel"
          )))
    }
    guard let tabID = context.workspaceTab?.id, let model = models[tabID], !model.isClosed else {
      return .failure(.unavailable(unavailableRuntimeState()))
    }
    guard let rootContext = model.state.rootContext else {
      return .failure(.unavailable(unavailableRuntimeState()))
    }
    switch validatedCurrentRoot(rootContext, context: context) {
    case .success:
      break
    case .failure(let result):
      return .failure(result)
    }
    return .success(model)
  }

  private func activePanelModel(context: ActionContextSnapshot) -> FileTreeActionValidation<
    FileTreeRuntimeModel
  > {
    guard context.activePanelMode == .files else {
      return .failure(
        .unavailable(
          ActionUnavailable(
            reason: "The Files panel is not active.",
            diagnosticCode: "inactive_file_tree_panel"
          )))
    }
    guard let tabID = context.workspaceTab?.id, let model = models[tabID], !model.isClosed else {
      return .failure(.unavailable(unavailableRuntimeState()))
    }
    return .success(model)
  }

  private func validatedCurrentRoot(
    _ rootContext: FileTreeRootContext,
    context: ActionContextSnapshot
  ) -> FileTreeActionValidation<Void> {
    guard
      context.workspace?.id == rootContext.workspaceID,
      context.workspaceTab?.id == rootContext.workspaceTabID,
      let target = target(
        from: context,
        workspaceID: rootContext.workspaceID,
        workspaceTabID: rootContext.workspaceTabID
      )
    else {
      return .failure(.unavailable(unavailableRuntimeState(from: context)))
    }

    let currentRootPath: String
    do {
      currentRootPath = try FileTreePolicy.validateLocalAbsolutePath(target.rootPath)
    } catch {
      return .failure(.unavailable(unavailableRuntimeState(from: context)))
    }

    guard
      currentRootPath == rootContext.rootPath,
      target.sourcePaneContentID == rootContext.sourcePaneContentID,
      models[rootContext.workspaceTabID]?.target?.hasSameRetargetIdentity(as: target) == true
    else {
      return .failure(
        .unavailable(
          ActionUnavailable(
            reason: "The Files panel root is stale.",
            diagnosticCode: "stale_file_tree_root"
          )))
    }

    return .success(())
  }

  private func existingModel(context: ActionContextSnapshot) -> FileTreeActionValidation<
    FileTreeRuntimeModel
  > {
    guard let tabID = context.workspaceTab?.id, let model = models[tabID], !model.isClosed else {
      return .failure(.unavailable(unavailableRuntimeState()))
    }
    guard let rootContext = model.state.rootContext else {
      return .failure(.unavailable(unavailableRuntimeState()))
    }
    switch validatedCurrentRoot(rootContext, context: context) {
    case .success:
      break
    case .failure(let result):
      return .failure(result)
    }
    return .success(model)
  }

  private func validatedTarget(
    _ target: FileTreeActionTarget,
    context: ActionContextSnapshot,
    requireExistingPath: Bool
  ) -> FileTreeActionValidation<ValidatedTarget> {
    guard target.path != nil else {
      return .failure(
        failed(
          target.actionID, "File tree action payload is invalid.",
          "invalid_file_tree_action_payload"))
    }
    switch activeModel(context: context) {
    case .success(let model):
      guard let rootContext = model.state.rootContext,
        acceptsRemoteAction(target, rootContext: rootContext)
      else {
        return .failure(.unavailable(unavailableRuntimeState()))
      }
      let candidatePath: String
      switch resolvedTargetPath(target, activeRootPath: rootContext.rootPath) {
      case .success(let path):
        candidatePath = path
      case .failure(let result):
        return .failure(result)
      }
      if rootContext.isRemote {
        return validatedRemoteTarget(
          target, path: candidatePath, rootContext: rootContext, model: model)
      }
      let normalizedPath: String
      switch validatedPath(candidatePath, rootPath: rootContext.rootPath, actionID: target.actionID)
      {
      case .success(let path):
        normalizedPath = path
      case .failure(let result):
        return .failure(result)
      }
      var isDirectory = ObjCBool(false)
      let exists: Bool
      if serverFiles != nil {
        // The command adapter supplies authoritative server metadata. Availability
        // uses the rendered snapshot and never probes the viewer filesystem.
        let entry = model.state.directoryStates.values.lazy.compactMap { state -> FileTreeEntry? in
          guard case .loaded(let listing, _) = state else { return nil }
          return listing.entries.first { $0.absolutePath == normalizedPath }
        }.first
        exists =
          serverActionMetadata != nil || entry != nil || normalizedPath == rootContext.rootPath
        isDirectory = ObjCBool(
          serverActionMetadata.map { $0.kind == "directory" }
            ?? (entry.map { FileTreePolicy.isContainerKind($0.kind) }
              ?? (normalizedPath == rootContext.rootPath)))
      } else {
        exists = FileManager.default.fileExists(atPath: normalizedPath, isDirectory: &isDirectory)
      }
      if requireExistingPath, !exists {
        return .failure(
          failed(target.actionID, "File tree path does not exist.", "file_tree_path_missing"))
      }
      let entryID: FileTreeEntryID
      do {
        entryID = try FileTreePolicy.entryID(
          rootPath: rootContext.rootPath, absolutePath: normalizedPath)
      } catch {
        return .failure(
          failed(
            target.actionID, "File tree action payload is invalid.",
            "invalid_file_tree_action_payload"))
      }
      return .success(
        ValidatedTarget(
          model: model,
          rootPath: rootContext.rootPath,
          path: normalizedPath,
          entryID: entryID,
          isDirectory: isDirectory.boolValue
        ))
    case .failure(let result):
      return .failure(result)
    }
  }

  private func acceptsRemoteAction(_ target: FileTreeActionTarget, rootContext: FileTreeRootContext)
    -> Bool
  {
    if let token = target.remoteRootID {
      return rootContext.isRemote && token == rootContext.remoteRootID
    }
    return !rootContext.isRemote || target.path == nil
  }

  private func validatedRemoteTarget(
    _ target: FileTreeActionTarget, path: String,
    rootContext: FileTreeRootContext, model: FileTreeRuntimeModel
  ) -> FileTreeActionValidation<ValidatedTarget> {
    guard (try? SSHRemoteFilesRequest(method: .stat, root: rootContext.rootPath, path: path)) != nil
    else {
      return .failure(.unavailable(unavailableRuntimeState()))
    }
    let entry = model.state.directoryStates.values.lazy.compactMap { state -> FileTreeEntry? in
      guard case .loaded(let listing, _) = state else { return nil }
      return listing.entries.first { SSHRemoteFilesRequest.pathsEqual($0.absolutePath, path) }
    }.first
    let isRoot = SSHRemoteFilesRequest.pathsEqual(path, rootContext.rootPath)
    guard isRoot || entry != nil else {
      return .failure(.unavailable(unavailableRuntimeState()))
    }
    return .success(
      ValidatedTarget(
        model: model, rootPath: rootContext.rootPath, path: path,
        entryID: entry?.id ?? FileTreeEntryID(""),
        isDirectory: isRoot || entry?.kind == .directory))
  }

  private func resolvedTargetPath(
    _ target: FileTreeActionTarget,
    activeRootPath: String
  ) -> FileTreeActionValidation<String> {
    guard let path = target.path else {
      return .failure(
        failed(
          target.actionID, "File tree action payload is invalid.",
          "invalid_file_tree_action_payload"))
    }

    guard let rootPath = target.rootPath else {
      return .success(path)
    }

    guard rootPath == activeRootPath else {
      return .failure(
        failed(
          target.actionID, "File tree root path does not match the active root.",
          "file_tree_root_mismatch"))
    }

    do {
      return .success(try LocalFileLocation(path: path, rootPath: rootPath).path)
    } catch {
      return .failure(
        failed(
          target.actionID, "File tree action payload is invalid.",
          "invalid_file_tree_action_payload"))
    }
  }

  private func validatedDirectoryPath(
    _ path: String,
    rootPath: String,
    actionID: ActionID,
    isRemote: Bool = false
  ) -> FileTreeActionValidation<String> {
    if isRemote {
      guard (try? SSHRemoteFilesRequest(method: .list, root: rootPath, path: path)) != nil else {
        return .failure(.unavailable(unavailableRuntimeState()))
      }
      return .success(path)
    }
    switch validatedPath(path, rootPath: rootPath, actionID: actionID) {
    case .success(let normalizedPath):
      if serverFiles != nil { return .success(normalizedPath) }
      var isDirectory = ObjCBool(false)
      guard FileManager.default.fileExists(atPath: normalizedPath, isDirectory: &isDirectory) else {
        return .failure(
          failed(actionID, "File tree path does not exist.", "file_tree_path_missing"))
      }
      guard isDirectory.boolValue else {
        return .failure(
          failed(actionID, "File tree path is not a directory.", "file_tree_path_not_directory"))
      }
      return .success(normalizedPath)
    case .failure(let result):
      return .failure(result)
    }
  }

  private func validatedPath(
    _ path: String,
    rootPath: String,
    actionID: ActionID
  ) -> FileTreeActionValidation<String> {
    let normalizedPath: String
    do {
      normalizedPath = try FileTreePolicy.validateLocalAbsolutePath(path)
      guard try FileTreePolicy.isLexicallyContained(path: normalizedPath, root: rootPath) else {
        return .failure(
          failed(actionID, "File tree path is outside its root.", "file_tree_path_outside_root"))
      }
    } catch {
      return .failure(
        failed(actionID, "File tree action payload is invalid.", "invalid_file_tree_action_payload")
      )
    }
    guard serverFiles != nil || resolvedPath(normalizedPath, isContainedIn: rootPath) else {
      return .failure(
        failed(actionID, "File tree path is outside its root.", "file_tree_path_outside_root"))
    }
    return .success(normalizedPath)
  }

  private func resolvedPath(_ path: String, isContainedIn rootPath: String) -> Bool {
    let resolvedPath = URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    let resolvedRoot = URL(fileURLWithPath: rootPath).resolvingSymlinksInPath().standardizedFileURL
      .path
    return resolvedRoot == "/" || resolvedPath == resolvedRoot
      || resolvedPath.hasPrefix(resolvedRoot + "/")
  }

  private func filePreviewResult(_ result: FilePreviewActionResult) -> FileTreeActionResult {
    switch result {
    case .succeeded:
      return .succeeded
    case .unavailable(let unavailable):
      return .unavailable(unavailable)
    case .failed(let failure):
      return .failed(failure)
    }
  }

  private func unavailableRuntimeState() -> ActionUnavailable {
    ActionUnavailable(
      reason: "File tree runtime is not available.",
      diagnosticCode: "missing_file_tree_runtime"
    )
  }

  private func unavailableRuntimeState(from context: ActionContextSnapshot) -> ActionUnavailable {
    if unavailableReason(from: context) == .remoteUnavailable {
      return ActionUnavailable(
        reason: "Authenticated remote context is unavailable. Focus the owning SSH pane and retry.",
        diagnosticCode: "remote_file_tree_unavailable"
      )
    }

    return unavailableRuntimeState()
  }

  private func failed(
    _ actionID: ActionID,
    _ message: String,
    _ diagnosticCode: String
  ) -> FileTreeActionResult {
    .failed(FileTreeActionHandlers.failure(actionID, message, diagnosticCode))
  }

  private func closeRemovedModels(liveTabIDs: Set<WorkspaceTabID>) {
    for tabID in models.keys where !liveTabIDs.contains(tabID) {
      models[tabID]?.close()
      models[tabID] = nil
    }
  }

  func actionAvailability(_ request: ActionRequest, context: ActionContextSnapshot)
    -> ActionAvailability
  {
    FileTreeActionHandlers.activeRootAvailability(request, remoteActionContext(context))
  }

  private func remoteActionContext(_ context: ActionContextSnapshot) -> ActionContextSnapshot {
    guard let selected = context.selectedPane, let preview = remotePreviewLocation(selected.id)
    else {
      return context
    }
    var resolved = context
    resolved.lastTerminalLikePane = remoteSourceContext(preview.sourcePaneContentID)
    return resolved
  }

  private func target(
    from context: ActionContextSnapshot,
    workspaceID: WorkspaceID,
    workspaceTabID: WorkspaceTabID
  ) -> FileTreeRuntimeTarget? {
    if let targetOverride { return targetOverride(context) }
    guard
      let pane = remoteActionContext(context).lastTerminalLikePane,
      let resolved = pane.resolvedTerminalContext
    else {
      return nil
    }
    if resolved.paneKind == .sshTerminal {
      let remote = resolved.contextTarget
      let preview = context.selectedPane.flatMap { remotePreviewLocation($0.id) }
      guard let root = preview?.rootPath ?? remote.path, SSHRemoteFilesRequest.isValidPath(root),
        remote.remoteCapabilitySessionID != nil, remote.remoteConnectionGeneration != nil,
        remote.remoteTool != nil || resolved.remoteCWD?.trust == .reported,
        let launch = remoteLaunchIdentity(pane.id)
      else { return nil }
      guard
        context.selectedPane?.id == pane.id
          || (preview?.sourcePaneContentID == pane.id && preview?.launchIdentity == launch)
      else { return nil }
      return FileTreeRuntimeTarget(
        workspaceID: workspaceID, workspaceTabID: workspaceTabID,
        sourcePaneContentID: pane.id, sourcePaneTitle: "SSH", sourcePaneIndex: pane.sourcePaneIndex,
        rootPath: root, providerGeneration: preview == nil ? resolved.resourceGeneration : nil,
        remoteContext: remote, launchIdentity: launch)
    }
    guard resolved.remoteCWD == nil else { return nil }
    guard let localCWD = resolved.localCWD else {
      return nil
    }

    return FileTreeRuntimeTarget(
      workspaceID: workspaceID,
      workspaceTabID: workspaceTabID,
      sourcePaneContentID: pane.id,
      sourcePaneTitle: boundedSourceTitle(pane.sourcePaneTitle),
      sourcePaneIndex: pane.sourcePaneIndex,
      sourcePaneHasNvimContext: resolved.nvim.status == .available,
      rootPath: localCWD,
      providerGeneration: resolved.resourceGeneration
    )
  }

  private func boundedSourceTitle(_ title: String?) -> String? {
    guard let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty
    else {
      return nil
    }
    return String(trimmed.prefix(80))
  }

  private func unavailableReason(from context: ActionContextSnapshot) -> FileTreeUnavailableReason {
    if context.selectedPane.flatMap({ remotePreviewLocation($0.id) }) != nil {
      return .remoteUnavailable
    }
    guard let pane = context.lastTerminalLikePane else {
      return .noTerminalContext
    }
    guard let resolved = pane.resolvedTerminalContext else {
      return .noTerminalContext
    }
    if resolved.paneKind == .sshTerminal || resolved.remoteCWD != nil {
      return .remoteUnavailable
    }
    return .noTerminalContext
  }
}
