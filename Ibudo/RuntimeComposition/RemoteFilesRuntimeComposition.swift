import Foundation
import IbudoCore
import IbudoPaneRuntime
import IbudoTerminalRuntime

@MainActor
enum RemoteFilesRuntimeComposition {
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
    files.treeStore.configureRemote(
      loader: { target, request in
        await RemoteFileTreeLoader.list(target: target, request: request) { target, rpc in
          guard let runtime = runtimeReference.runtime else {
            throw SSHRemoteFilesError.unavailable
          }
          let context = runtime.currentActionContextSnapshot()
          if context.selectedPane?.id == target.paneContentID {
            guard
              let owner = workspaceStore().workspace(
                containingPaneContentID: target.paneContentID),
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
            return try await registry.readSelectedRemoteFiles(
              target: target, request: rpc,
              authorization: SSHSelectedRemoteFilesAuthorization(
                sourceIdentity: try registry.captureRemotePreviewSource(target: target),
                selectionRevision: revision,
                currentSelectionRevision: currentSelectionRevision))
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
    previewStore.remoteRuntime = RemoteFilePreviewRuntime(
      capture: { location, target in
        guard target.paneContentID == location.sourcePaneContentID,
          launchIdentity(location.sourcePaneContentID) == location.launchIdentity
        else { throw SSHRemoteFilesError.staleContext }
        let sourceIdentity = try registry.captureRemoteResourceSource(target: target, root: location.rootPath)
        let makeReader: @MainActor (UInt64?) -> RemoteFilePreviewRuntime.Reader = {
          pinnedRevision in
          { request, rpc in
            let currentFocusRevision: @MainActor @Sendable (PaneContentID) -> UInt64? = { paneID in
              guard let runtime = runtimeReference.runtime,
                rpc.method == .list || previewStore.model(for: paneID)?.accepts(request) == true,
                runtime.currentActionContextSnapshot().selectedPane?.id == paneID,
                let owner = workspaceStore().workspace(containingPaneContentID: paneID),
                owner.workspaceID == request.identity.workspaceID,
                owner.workspaceTabID == request.identity.tabID,
                let tab = owner.tabStore.tabs.first(where: { $0.id == owner.workspaceTabID }),
                tab.paneContents.first(where: { $0.id == paneID })?.filePreviewContext?.location
                  == .remote(location),
                launchIdentity(location.sourcePaneContentID) == location.launchIdentity
              else { return nil }
              return runtime.focusTransitionCoordinator.transitionRevision
            }
            guard let focusRevision = currentFocusRevision(request.identity.paneID),
              pinnedRevision == nil || pinnedRevision == focusRevision
            else {
              throw SSHRemoteFilesError.staleContext
            }
            return try await registry.readCapturedRemotePreview(
              target: target, request: rpc,
              authorization: SSHCapturedPreviewReadAuthorization(
                previewPaneContentID: request.identity.paneID,
                sourceLaunchIdentity: location.launchIdentity,
                sourceIdentity: sourceIdentity,
                focusRevision: focusRevision,
                currentFocusRevision: currentFocusRevision))
          }
        }
        return RemoteFilePreviewRuntime.Binding(
          reader: makeReader(nil),
          isCurrent: {
            launchIdentity(location.sourcePaneContentID) == location.launchIdentity
              && registry.isCurrentRemotePreviewSource(sourceIdentity)
          },
          readerForLoad: { _ in
            guard let runtime = runtimeReference.runtime else {
              return { _, _ in throw SSHRemoteFilesError.unavailable }
            }
            return makeReader(runtime.focusTransitionCoordinator.transitionRevision)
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
      })
  }
}
