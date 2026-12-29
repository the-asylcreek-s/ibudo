import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime

@MainActor
private struct FilePreviewBuilderInputs {
  let localFilePreviewChooser: LocalFilePreviewChooser
  let defaultTerminalCWD: String
  let runtimeReference: RuntimeReference
  let resolvedWorkspaceStore: @MainActor () -> WorkspaceStore
  let runtimeStore: FilePreviewRuntimeStore
}

@MainActor
extension CommandRoutingLaunchBootstrap {
  static func makeFilePreviewActions(
    _ inputs: RuntimeLaunchFileActionInputs
  ) -> FilePreviewActionHandlers {
    let builderInputs = FilePreviewBuilderInputs(
      localFilePreviewChooser: inputs.inputs.files.localPreviewChooser,
      defaultTerminalCWD: inputs.inputs.terminal.defaultCWD,
      runtimeReference: inputs.foundation.runtimeReference,
      resolvedWorkspaceStore: inputs.foundation.workspaceStore,
      runtimeStore: inputs.filesRuntime.previewTree.previewStore
    )
    let externalActions = FilePreviewExternalActions(
      modelLookup: builderInputs.runtimeStore.model(for:),
      serverFiles: inputs.inputs.files.localPreviewLoader == nil
        ? inputs.inputs.files.services.server : nil,
      copyToPasteboard: inputs.inputs.presentation.pasteboardCopyResult
    )
    let runtimeStore = builderInputs.runtimeStore
    return FilePreviewActionHandlers(
      openChooser: makeFilePreviewChooserHandler(builderInputs),
      createOrFocusPreview: { location, line, context in
        makeFilePreviewCreationHandler(builderInputs)(.local(location), line, context)
      },
      createOrFocusPreviewAsync: { location, line, context in
        guard !localFilePreviewPathIsDirectory(location.path) else { return directoryUnavailable }
        guard let runtime = builderInputs.runtimeReference.runtime else {
          return .unavailable(unavailableRuntime)
        }
        return await runtime.filePreviewOpener().open(.local(location), line: line, context: context)
      },
      refresh: { target in
        guard let model = runtimeStore.model(for: PaneContentID(target.paneID)) else {
          return .failed(
            ActionDispatchFailure(
              message: "File preview model is not available.",
              diagnostic: ActionDispatchDiagnostic(
                actionID: target.actionID,
                domain: .fileTree,
                severity: .error,
                recovery: .retryable,
                message: "File preview model is not available.",
                diagnosticCode: "file_preview_model_missing"
              )
            ))
        }
        Task { @MainActor in
          await runtimeStore.refresh(paneID: model.paneID, isUserAction: true)
        }
        return .succeeded
      },
      copyPath: externalActions.copyPath,
      copySelectionAvailability: externalActions.copySelectionAvailability,
      copySelection: externalActions.copySelection,
      localActionAvailability: externalActions.localActionAvailability,
      revealInFinder: externalActions.reveal,
      openExternally: externalActions.open,
      openRemoteSibling: { target, path, context in
        // The host comes from the clicked pane's own location; the payload only names a path.
        guard
          let sibling = runtimeStore.model(for: PaneContentID(target.paneID))?.context.location
            .remote?.sibling(at: path),
          let open = builderInputs.runtimeReference.runtime?.openToolSSHPreview
        else {
          return .unavailable(
            ActionUnavailable(
              reason: "Remote preview is unavailable.", diagnosticCode: "remote_preview_unavailable"))
        }
        return open(sibling, nil, context)
      },
      downloadAvailability: { target in
        let model = runtimeStore.model(for: PaneContentID(target.paneID))
        return FilePreviewDownloadService.availability(
          of: model?.context.location, forwarded: false, state: model?.state ?? .idle)
      },
      download: { [runtimeReference = builderInputs.runtimeReference] target in
        guard let runtime = runtimeReference.runtime,
          let remote = runtimeStore.model(for: PaneContentID(target.paneID))?.context.location.remote
        else { return .unavailable(FilePreviewDownloadService.unavailable) }
        return runtime.filePreviewDownloads.download(.remote(remote), serverID: nil) {
          try await runtime.filePreviewDownloadReader(remote)
        }
      },
      textToggleAvailability: runtimeStore.textToggleAvailability,
      toggleText: runtimeStore.toggleText
    )
  }

  static func makeRemoteFilePreviewCreationHandler(
    _ inputs: RuntimeLaunchFileActionInputs
  ) -> @MainActor @Sendable (RemoteFileLocation, Int?, ActionContextSnapshot) -> FilePreviewActionResult {
    let (builderInputs, prepare) = remoteFilePreviewPreparation(inputs)
    return { location, line, context in
      switch prepare(location, context) {
      case .unavailable(let unavailable): return .unavailable(unavailable)
      case .ready(let ready):
        return makeFilePreviewCreationHandler(builderInputs)(.remote(ready), line, context)
      }
    }
  }

  /// Returns once the preview is open, for the caller that must run after it holds the keyboard.
  static func makeRemoteFilePreviewAsyncHandler(
    _ inputs: RuntimeLaunchFileActionInputs
  ) -> @MainActor @Sendable (RemoteFileLocation, Int?, ActionContextSnapshot) async
    -> FilePreviewActionResult
  {
    let (builderInputs, prepare) = remoteFilePreviewPreparation(inputs)
    return { location, line, context in
      switch prepare(location, context) {
      case .unavailable(let unavailable): return .unavailable(unavailable)
      case .ready(let ready):
        guard let runtime = builderInputs.runtimeReference.runtime else {
          return .unavailable(unavailableRuntime)
        }
        return await runtime.filePreviewOpener().open(
          .remote(ready), line: line, context: context, from: ToolOpenRuntime.sourcePaneID)
      }
    }
  }

  private enum RemotePreviewPreparation {
    case ready(RemoteFileLocation)
    case unavailable(ActionUnavailable)
  }

  /// What both ways of opening a remote preview check and capture before they ask the server.
  private static func remoteFilePreviewPreparation(
    _ inputs: RuntimeLaunchFileActionInputs
  ) -> (
    FilePreviewBuilderInputs,
    @MainActor (RemoteFileLocation, ActionContextSnapshot) -> RemotePreviewPreparation
  ) {
    let builderInputs = FilePreviewBuilderInputs(
      localFilePreviewChooser: inputs.inputs.files.localPreviewChooser,
      defaultTerminalCWD: inputs.inputs.terminal.defaultCWD,
      runtimeReference: inputs.foundation.runtimeReference,
      resolvedWorkspaceStore: inputs.foundation.workspaceStore,
      runtimeStore: inputs.filesRuntime.previewTree.previewStore)
    builderInputs.runtimeStore.openCapturedComment = { location, context in
      makeFilePreviewCreationHandler(builderInputs)(location, nil, context)
    }
    builderInputs.runtimeStore.openCapturedCommentAsync = { location, context in
      guard let runtime = builderInputs.runtimeReference.runtime else {
        return .unavailable(unavailableRuntime)
      }
      return await runtime.filePreviewOpener().open(
        location, line: nil, context: context, from: ToolOpenRuntime.sourcePaneID)
    }
    let prepare: @MainActor (RemoteFileLocation, ActionContextSnapshot) -> RemotePreviewPreparation = {
      location, _ in
      let profiles = inputs.inputs.ssh.profileSnapshot()
      let location = SSHProfilePaneNames.resolve(
        location,
        readProfile: { id in profiles.first { $0.id == id }.map(SSHProfileReadResult.valid) })
      guard
        let owner = builderInputs.resolvedWorkspaceStore().workspace(
          containingPaneContentID: location.sourcePaneContentID),
        let sourceTabID = owner.workspaceTabID,
        let runtime = builderInputs.runtimeReference.runtime,
        let remoteRuntime = builderInputs.runtimeStore.remoteRuntime
      else {
        return .unavailable(
          ActionUnavailable(
            reason: "Remote preview is unavailable.",
            diagnosticCode: "remote_preview_unavailable"))
      }
      guard
        let target = runtime.refreshedTerminalLikeContext(
          paneID: location.sourcePaneContentID, tabID: sourceTabID)?.resolvedTerminalContext?.contextTarget
      else {
        return .unavailable(
          ActionUnavailable(
            reason: "Remote preview context changed. Retry from Files.",
            diagnosticCode: "remote_preview_stale_context"))
      }
      let liveLocations = Set(
        builderInputs.resolvedWorkspaceStore().workspaces
          .flatMap { $0.tabStore.tabs }.flatMap { $0.paneContents }
          .compactMap { $0.filePreviewContext?.location.remote })
      let commentLocations = Set(
        builderInputs.resolvedWorkspaceStore().workspaces
          .flatMap { $0.tabStore.tabs }.flatMap {
            $0.composerState.composerDraft.sourceComments.compactMap { $0.location.remote }
          })
      remoteRuntime.retainLocations(liveLocations.union(commentLocations))
      do {
        try remoteRuntime.capture(location, target: target)
      } catch {
        return .unavailable(
          ActionUnavailable(
            reason: "Remote preview context changed. Retry from Files.",
            diagnosticCode: "remote_preview_stale_context"))
      }
      return .ready(location)
    }
    return (builderInputs, prepare)
  }

  private static func makeFilePreviewChooserHandler(
    _ inputs: FilePreviewBuilderInputs
  ) -> @MainActor @Sendable (ActionContextSnapshot) -> FilePreviewActionResult {
    let localFilePreviewChooser = inputs.localFilePreviewChooser
    let defaultTerminalCWD = inputs.defaultTerminalCWD
    let runtimeReference = inputs.runtimeReference
    return { dispatchContext in
      guard let runtime = runtimeReference.runtime else {
        return .unavailable(
          ActionUnavailable(
            reason: "File preview runtime is not available.",
            diagnosticCode: "missing_file_preview_runtime"
          ))
      }
      Task { @MainActor in
        let context = await runtime.contextForCwdSensitiveAction(from: dispatchContext)
        guard runtime.remoteServers.activeGraph == nil else { return }
        let initialDirectory =
          context.lastTerminalLikePane?.localCWD.map {
            URL(fileURLWithPath: $0, isDirectory: true)
          } ?? URL(fileURLWithPath: defaultTerminalCWD, isDirectory: true)
        let chooseRequest = ActionRequest(id: "file_preview.choose_local_file")
        switch localFilePreviewChooser(initialDirectory) {
        case .cancelled:
          return
        case .selected(let location):
          let request = ActionRequest(
            id: "file_preview.open",
            payload: ["path": .string(location.path)]
          )
          let result = runtime.actionDispatcher.dispatch(request, context: context)
          runtime.postDispatchObserver?(request, result)
        case .unavailable(let unavailable):
          recordFilePreviewChooserCompletion(
            .unavailable(unavailable),
            request: chooseRequest,
            context: context,
            runtime: runtime
          )
        case .failed(let failure):
          recordFilePreviewChooserCompletion(
            .failed(failure),
            request: chooseRequest,
            context: context,
            runtime: runtime
          )
        }
      }
      return .succeeded
    }
  }

  private static let directoryUnavailable = FilePreviewActionResult.unavailable(
    ActionUnavailable(
      reason: "Directories cannot be opened as file previews.",
      diagnosticCode: "file_preview_directory_unsupported"))

  private static let unavailableRuntime = ActionUnavailable(
    reason: "File preview runtime is not available.",
    diagnosticCode: "missing_file_preview_runtime")

  private static func makeFilePreviewCreationHandler(
    _ inputs: FilePreviewBuilderInputs
  )
    -> @MainActor @Sendable (
      FilePreviewLocation,
      Int?,
      ActionContextSnapshot
    ) -> FilePreviewActionResult
  {
    let runtimeReference = inputs.runtimeReference
    return { location, line, context in
      guard location.local == nil || !localFilePreviewPathIsDirectory(location.path) else {
        return directoryUnavailable
      }
      guard let runtime = runtimeReference.runtime else { return .unavailable(unavailableRuntime) }
      // An app-local Neovim open names the pane it came from; the preview opens next to it.
      return runtime.filePreviewOpener().start(
        location, line: line, context: context, from: ToolOpenRuntime.sourcePaneID)
    }
  }

  static func recordFilePreviewChooserCompletion(
    _ result: ActionDispatchResult,
    request: ActionRequest,
    context: ActionContextSnapshot,
    runtime: IbudoRuntime
  ) {
    let span = runtime.runtimeTraceRecorder.startSpan(
      name: "file_preview.choose_local_file.completion",
      category: .action,
      attributes: RuntimeLaunchBootstrap.dispatchSpanAttributes(
        request: request,
        source: "file_preview_chooser",
        context: context
      )
    )
    _ = ActivityLaunchRecorder.record(
      result,
      request: request,
      context: context,
      store: runtime.activityEventStore,
      traceContext: span.context,
      runtimeTraceRecorder: runtime.runtimeTraceRecorder
    )
    span.finish(status: result.traceStatus, attributes: result.traceAttributes)
  }
}
