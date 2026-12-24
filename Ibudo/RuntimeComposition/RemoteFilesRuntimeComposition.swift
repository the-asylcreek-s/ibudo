import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoTerminalRuntime

@MainActor
enum RemoteFilesRuntimeComposition {
  /// What reads the repository root of the selected SSH diff pane through its source pane's session.
  /// The root is the diff pane's own, never the request's, and the read stops being authorised
  /// as soon as another pane is selected.
  private static func diffRootAuthorization(
    pane diffID: PaneContentID, target: TerminalContextTarget, root: String,
    registry: TerminalRuntimeRegistry, workspaceStore: @escaping @MainActor () -> WorkspaceStore,
    runtimeReference: RuntimeReference,
    launchIdentity: @escaping @MainActor (PaneContentID) -> SSHPaneLaunchIdentity?
  ) throws -> SSHCapturedPreviewReadAuthorization {
    func selectedLocation() -> RemoteFileLocation? {
      guard let runtime = runtimeReference.runtime,
        runtime.currentActionContextSnapshot().selectedPane?.id == diffID,
        let owner = workspaceStore().workspace(containingPaneContentID: diffID),
        owner.workspaceID == workspaceStore().selectedWorkspaceID,
        owner.workspaceTabID == workspaceStore().selectedTabStore.selectedTabID,
        let record = owner.tabStore.tabs.first(where: { $0.id == owner.workspaceTabID })?
          .paneContents.first(where: { $0.id == diffID }),
        case .remoteDiff(let location) = FocusedPaneFolder.resolve(record),
        launchIdentity(location.sourcePaneContentID) == location.launchIdentity
      else { return nil }
      return location
    }
    guard let location = selectedLocation(), location.sourcePaneContentID == target.paneContentID,
      SSHRemoteFilesRequest.pathsEqual(location.rootPath, root),
      let runtime = runtimeReference.runtime
    else { throw SSHRemoteFilesError.staleContext }
    let currentRevision: @MainActor @Sendable (PaneContentID) -> UInt64? = { _ in
      guard let runtime = runtimeReference.runtime, selectedLocation() == location else { return nil }
      return runtime.focusTransitionCoordinator.transitionRevision
    }
    return SSHCapturedPreviewReadAuthorization(
      previewPaneContentID: diffID, sourceLaunchIdentity: location.launchIdentity,
      sourceIdentity: try registry.captureRemoteResourceSource(target: target, root: location.rootPath),
      focusRevision: runtime.focusTransitionCoordinator.transitionRevision,
      requiresStableTerminalFocus: false, currentFocusRevision: currentRevision)
  }

  /// Lists the repository root of the selected SSH diff pane.
  private static func readSelectedDiffRoot(
    pane diffID: PaneContentID, target: TerminalContextTarget, request: SSHRemoteFilesRequest,
    registry: TerminalRuntimeRegistry, workspaceStore: @escaping @MainActor () -> WorkspaceStore,
    runtimeReference: RuntimeReference,
    launchIdentity: @escaping @MainActor (PaneContentID) -> SSHPaneLaunchIdentity?
  ) async throws -> SSHRemoteFilesResponse {
    guard request.method == .list || request.method == .resolve else {
      throw SSHRemoteFilesError.staleContext
    }
    return try await registry.readCapturedRemotePreview(
      target: target, request: request,
      authorization: try diffRootAuthorization(
        pane: diffID, target: target, root: request.root, registry: registry,
        workspaceStore: workspaceStore, runtimeReference: runtimeReference,
        launchIdentity: launchIdentity))
  }

  private enum WatchAuthorization {
    case selected(SSHSelectedRemoteFilesAuthorization)
    case captured(SSHCapturedPreviewReadAuthorization)
  }

  /// One poll of a remote tree root, for the tree's current target in `files`.
  @MainActor
  private static func pollTree(
    _ scope: LocalFileTreeWatchScope, after: UInt64, files: FilesPreviewTreeAssembly,
    registry: TerminalRuntimeRegistry, runtimeReference: RuntimeReference,
    authorize: @MainActor (TerminalContextTarget) throws -> WatchAuthorization
  ) async throws -> SSHFileWatchChanges {
    guard let target = files.treeStore.model(for: scope.workspaceTabID)?.target,
      let remote = target.remoteContext, target.rootPath == scope.rootPath,
      target.sourcePaneContentID == scope.sourcePaneContentID
    else { throw SSHRemoteFilesError.staleContext }
    let request = SSHFileIndexRequest.watch(
      root: scope.rootPath, after: after, noise: files.treeStore.filesSettings().noise)
    let response: SSHFileIndexResponse
    switch try authorize(remote) {
    case .selected(let authorization):
      response = try await registry.readRemoteIndex(
        target: remote, request: request, selected: authorization)
    case .captured(let authorization):
      response = try await registry.readRemoteIndex(
        target: remote, request: request, captured: authorization)
    }
    guard case .watched(let changes) = response else { throw SSHRemoteFilesError.protocolFailure }
    return changes
  }

  static func configure(
    _ files: FilesPreviewTreeAssembly, registry: TerminalRuntimeRegistry,
    foundation: RuntimeLaunchFoundationAssembly
  ) {
    let workspaceStore = foundation.workspaceStore
    let runtimeReference = foundation.runtimeReference
    let previewStore = files.previewStore
    let launchIdentity: @MainActor (PaneContentID) -> SSHPaneLaunchIdentity? = { paneID in
      guard let owner = workspaceStore().workspace(containingPaneContentID: paneID),
        let tab = owner.tabStore.tabs.first(where: { $0.id == owner.workspaceTabID })
      else { return nil }
      return tab.paneContents.first(where: { $0.id == paneID })?.sshTerminalContext?.launchIdentity
    }
    /// The selected SSH terminal pane reads its own folder; the read stops being authorised when the
    /// selection or the pane's launch moves.
    let selectedAuthorization:
      @MainActor @Sendable (TerminalContextTarget) throws -> SSHSelectedRemoteFilesAuthorization = {
        target in
        guard let owner = workspaceStore().workspace(containingPaneContentID: target.paneContentID),
          let tabID = owner.workspaceTabID,
          let launch = launchIdentity(target.paneContentID)
        else { throw SSHRemoteFilesError.staleContext }
        let currentSelectionRevision: @MainActor @Sendable () -> UInt64? = {
          guard let runtime = runtimeReference.runtime,
            runtime.currentActionContextSnapshot().selectedPane?.id == target.paneContentID,
            workspaceStore().selectedWorkspaceID == owner.workspaceID,
            workspaceStore().selectedTabStore.selectedTabID == tabID,
            let currentOwner = workspaceStore().workspace(
              containingPaneContentID: target.paneContentID),
            currentOwner.workspaceID == owner.workspaceID,
            currentOwner.workspaceTabID == tabID,
            launchIdentity(target.paneContentID) == launch
          else { return nil }
          return runtime.focusTransitionCoordinator.transitionRevision
        }
        guard let revision = currentSelectionRevision() else {
          throw SSHRemoteFilesError.staleContext
        }
        return SSHSelectedRemoteFilesAuthorization(
          sourceIdentity: try registry.captureRemotePreviewSource(target: target),
          selectionRevision: revision, currentSelectionRevision: currentSelectionRevision)
      }
    // The tree's listing and the open of a link row read through the same authority.
    let readTree:
      @MainActor @Sendable (TerminalContextTarget, SSHRemoteFilesRequest) async throws
      -> SSHRemoteFilesResponse = { target, rpc in
      guard let runtime = runtimeReference.runtime else {
        throw SSHRemoteFilesError.unavailable
      }
      let context = runtime.currentActionContextSnapshot()
      if context.selectedPane?.id == target.paneContentID {
        return try await registry.readSelectedRemoteFiles(
          target: target, request: rpc, authorization: try selectedAuthorization(target))
      }
      if let pane = context.selectedPane, pane.kind == .diff {
        return try await readSelectedDiffRoot(
          pane: pane.id, target: target, request: rpc, registry: registry,
          workspaceStore: workspaceStore, runtimeReference: runtimeReference,
          launchIdentity: launchIdentity)
      }
      guard let pane = context.selectedPane, pane.kind == .filePreview,
        let owner = workspaceStore().workspace(containingPaneContentID: pane.id),
        let tabID = owner.workspaceTabID,
        let tab = owner.tabStore.tabs.first(where: { $0.id == tabID }),
        let location = tab.paneContents.first(where: { $0.id == pane.id })?
          .filePreviewContext?.location.remote,
        location.sourcePaneContentID == target.paneContentID,
        SSHRemoteFilesRequest.pathsEqual(location.rootPath, rpc.root),
        launchIdentity(location.sourcePaneContentID) == location.launchIdentity,
        let remoteRuntime = previewStore.remoteRuntime
      else { throw SSHRemoteFilesError.staleContext }
      return try await remoteRuntime.readForTree(
        target: target, request: rpc,
        previewRequest: FilePreviewRuntimeLoadRequest(
          requestID: UUID().uuidString,
          identity: FilePreviewRequestIdentity(
            workspaceID: owner.workspaceID, tabID: tabID,
            paneID: pane.id, location: .remote(location), generation: .initial)))
    }
    files.treeStore.configureRemote(
      loader: { target, request in
        await RemoteFileTreeLoader.list(target: target, request: request, read: readTree)
      },
      resolver: { target, rpc in
        guard rpc.method == .resolve else { throw SSHRemoteFilesError.staleContext }
        return try await readTree(target, rpc)
      },
      launchIdentity: launchIdentity,
      previewLocation: { paneID in
        guard let owner = workspaceStore().workspace(containingPaneContentID: paneID),
          let tab = owner.tabStore.tabs.first(where: { $0.id == owner.workspaceTabID })
        else { return nil }
        return tab.paneContents.first(where: { $0.id == paneID })?.filePreviewContext?.location
          .remote
      },
      sourceContext: { paneID in
        guard let owner = workspaceStore().workspace(containingPaneContentID: paneID),
          let tabID = owner.workspaceTabID
        else { return nil }
        return runtimeReference.runtime?.refreshedTerminalLikeContext(paneID: paneID, tabID: tabID)
      })
    // The Files tree follows its remote folder through the helper's watch: only while the folder's
    // terminal pane or the diff of its repository is selected, as with its listings.
    files.treeStore.remoteWatchPoll = { scope, after in
      try await Self.pollTree(
        scope, after: after, files: files, registry: registry,
        runtimeReference: runtimeReference, authorize: { target in
          let context = runtimeReference.runtime?.currentActionContextSnapshot()
          if context?.selectedPane?.id == target.paneContentID {
            return .selected(try selectedAuthorization(target))
          }
          guard let pane = context?.selectedPane, pane.kind == .diff else {
            throw SSHRemoteFilesError.staleContext
          }
          return .captured(
            try diffRootAuthorization(
              pane: pane.id, target: target, root: scope.rootPath, registry: registry,
              workspaceStore: workspaceStore, runtimeReference: runtimeReference,
              launchIdentity: launchIdentity))
        })
    }
    files.treeStore.configurePanes { paneID in
      guard let owner = workspaceStore().workspace(containingPaneContentID: paneID),
        let tab = owner.tabStore.tabs.first(where: { $0.id == owner.workspaceTabID })
      else { return nil }
      return tab.paneContents.first { $0.id == paneID }
    }
    let isPreviewVisible: @MainActor @Sendable (FilePreviewRequestIdentity) -> Bool = { identity in
      let workspace = workspaceStore().selectedWorkspace
      let tab = workspace?.tabStore.selectedTab
      return workspace?.id == identity.workspaceID && tab?.id == identity.tabID
        && tab?.isPaneVisible(identity.paneID) == true
    }
    previewStore.remoteRuntime = RemoteFilePreviewRuntime(
      capture: { location, target in
        guard target.paneContentID == location.sourcePaneContentID,
          launchIdentity(location.sourcePaneContentID) == location.launchIdentity
        else { throw SSHRemoteFilesError.staleContext }
        let sourceIdentity = try registry.captureRemoteResourceSource(target: target, root: location.rootPath)
        return RemoteFilePreviewRuntime.Binding(
          reader: { request, rpc in
            let currentRevision: @MainActor @Sendable (PaneContentID) -> UInt64? = { paneID in
              guard let runtime = runtimeReference.runtime,
                let owner = workspaceStore().workspace(containingPaneContentID: paneID),
                owner.workspaceID == request.identity.workspaceID,
                owner.workspaceTabID == request.identity.tabID,
                let tab = owner.tabStore.tabs.first(where: { $0.id == owner.workspaceTabID }),
                tab.paneContents.first(where: { $0.id == paneID })?.filePreviewContext?.location == .remote(location),
                launchIdentity(location.sourcePaneContentID) == location.launchIdentity
              else { return nil }
              if rpc.method == .list || rpc.method == .resolve {
                return runtime.currentActionContextSnapshot().selectedPane?.id == paneID
                  ? runtime.focusTransitionCoordinator.transitionRevision : nil
              }
              guard isPreviewVisible(request.identity),
                previewStore.model(for: paneID)?.accepts(request) == true
              else { return nil }
              return 0
            }
            guard let revision = currentRevision(request.identity.paneID)
            else { throw SSHRemoteFilesError.staleContext }
            return try await registry.readCapturedRemotePreview(
              target: target, request: rpc,
              authorization: SSHCapturedPreviewReadAuthorization(
                previewPaneContentID: request.identity.paneID, sourceLaunchIdentity: location.launchIdentity,
                sourceIdentity: sourceIdentity, focusRevision: revision, requiresStableTerminalFocus: rpc.method == .list || rpc.method == .resolve,
                currentFocusRevision: currentRevision))
          },
          isCurrent: {
            launchIdentity(location.sourcePaneContentID) == location.launchIdentity
              && registry.isCurrentRemotePreviewSource(sourceIdentity)
          },
          pollWatch: { scope, after in
            let identity = FilePreviewRequestIdentity(
              workspaceID: scope.workspaceID, tabID: scope.workspaceTabID, paneID: scope.paneID,
              location: .remote(location), generation: .initial)
            let current: @MainActor @Sendable (PaneContentID) -> UInt64? = { paneID in
              guard isPreviewVisible(identity),
                let owner = workspaceStore().workspace(containingPaneContentID: paneID),
                let tab = owner.tabStore.tabs.first(where: { $0.id == owner.workspaceTabID }),
                tab.paneContents.first(where: { $0.id == paneID })?.filePreviewContext?.location
                  == .remote(location),
                launchIdentity(location.sourcePaneContentID) == location.launchIdentity
              else { return nil }
              return 0
            }
            guard current(scope.paneID) != nil else { throw SSHRemoteFilesError.staleContext }
            let response = try await registry.readRemoteIndex(
              target: target,
              request: .watchPaths(
                root: scope.recoveryRootPath, after: after,
                noise: previewStore.filesSettings().noise),
              captured: SSHCapturedPreviewReadAuthorization(
                previewPaneContentID: scope.paneID, sourceLaunchIdentity: location.launchIdentity,
                sourceIdentity: try registry.captureRemoteResourceSource(
                  target: target, root: scope.recoveryRootPath),
                focusRevision: 0, requiresStableTerminalFocus: false, currentFocusRevision: current)
            )
            guard case .watched(let changes) = response else {
              throw SSHRemoteFilesError.protocolFailure
            }
            return changes
          })
      },
      restoredShellTarget: { location in
        guard launchIdentity(location.sourcePaneContentID) == location.launchIdentity,
          let owner = workspaceStore().workspace(
            containingPaneContentID: location.sourcePaneContentID),
          let tabID = owner.workspaceTabID
        else { return nil }
        if let resource = registry.managedSSHResource(for: location.sourcePaneContentID) {
          return registry.managedSSHPreviewContext(
            location, resource: resource, workspaceID: owner.workspaceID, tabID: tabID)?.contextTarget
        }
        return runtimeReference.runtime?.refreshedTerminalLikeContext(
          paneID: location.sourcePaneContentID, tabID: tabID)?.resolvedTerminalContext?.contextTarget
      },
      recoveryCandidates: { location in
        workspaceStore().workspaces.flatMap { workspace in
          workspace.tabStore.tabs.flatMap { tab in
            tab.paneContents.compactMap { pane in
              guard let launch = pane.sshTerminalContext?.launchIdentity,
                let target = runtimeReference.runtime?.refreshedTerminalLikeContext(
                  paneID: pane.id, tabID: tab.id)?.resolvedTerminalContext?.contextTarget,
                target.cwdSource == .sshRemote, target.remoteTool == nil,
                let recovered = location.reconnecting(
                  sourcePaneContentID: pane.id, launchIdentity: launch, rootPath: location.rootPath)
              else { return nil }
              return RemoteFilePreviewRuntime.RecoveryCandidate(location: recovered, target: target)
            }
          }
        }
      },
      isPreviewVisible: isPreviewVisible)
  }
}
