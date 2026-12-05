import Bonsplit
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
  let runtimeTraceRecorder: RuntimeTraceRecorder
  let surfaceRegistry: BonsplitWorkspaceTabSurfaceRegistry
  let runtimeStore: FilePreviewRuntimeStore
  let workspaceTabStoreForContext: @MainActor (ActionContextSnapshot) -> WorkspaceTabStore?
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
      runtimeTraceRecorder: inputs.foundation.traceRecorder,
      surfaceRegistry: inputs.foundation.surfaceRegistry,
      runtimeStore: inputs.filesRuntime.previewTree.previewStore,
      workspaceTabStoreForContext: inputs.earlyHandlers.workspaceTabStore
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
          await runtimeStore.refresh(paneID: model.paneID)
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
      }
    )
  }

  static func makeRemoteFilePreviewCreationHandler(
    _ inputs: RuntimeLaunchFileActionInputs
  ) -> @MainActor @Sendable (RemoteFileLocation, Int?, ActionContextSnapshot) -> FilePreviewActionResult {
    let builderInputs = FilePreviewBuilderInputs(
      localFilePreviewChooser: inputs.inputs.files.localPreviewChooser,
      defaultTerminalCWD: inputs.inputs.terminal.defaultCWD,
      runtimeReference: inputs.foundation.runtimeReference,
      resolvedWorkspaceStore: inputs.foundation.workspaceStore,
      runtimeTraceRecorder: inputs.foundation.traceRecorder,
      surfaceRegistry: inputs.foundation.surfaceRegistry,
      runtimeStore: inputs.filesRuntime.previewTree.previewStore,
      workspaceTabStoreForContext: inputs.earlyHandlers.workspaceTabStore)
    builderInputs.runtimeStore.openCapturedComment = { location, context in
      makeFilePreviewCreationHandler(builderInputs)(location, nil, context)
    }
    return { location, line, context in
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
      let target: TerminalContextTarget?
      if ToolOpenRuntime.sourcePaneID == location.sourcePaneContentID,
        let resource = runtime.terminalRuntimeRegistry.managedSSHResource(for: location.sourcePaneContentID)
      {
        target = runtime.terminalRuntimeRegistry.managedSSHPreviewContext(
          location, resource: resource, workspaceID: owner.workspaceID, tabID: sourceTabID)?.contextTarget
      } else {
        target = runtime.refreshedTerminalLikeContext(
          paneID: location.sourcePaneContentID, tabID: sourceTabID)?.resolvedTerminalContext?.contextTarget
      }
      guard let target else {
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
      return makeFilePreviewCreationHandler(builderInputs)(.remote(location), line, context)
    }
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
    let resolvedWorkspaceStore = inputs.resolvedWorkspaceStore
    let runtimeTraceRecorder = inputs.runtimeTraceRecorder
    let surfaceRegistry = inputs.surfaceRegistry
    let runtimeStore = inputs.runtimeStore
    let workspaceTabStoreForContext = inputs.workspaceTabStoreForContext
    return { location, line, context in
      guard location.local == nil || !localFilePreviewPathIsDirectory(location.path) else {
        return .unavailable(
          ActionUnavailable(
            reason: "Directories cannot be opened as file previews.",
            diagnosticCode: "file_preview_directory_unsupported"
          ))
      }
      let store =
        workspaceTabStoreForContext(context) ?? resolvedWorkspaceStore().selectedTabStore
      let targetTabID = context.workspaceTab?.id ?? store.selectedTabID
      let actionContext = context
      let previewContext = FilePreviewPaneContext(location: location)
      let result: WorkspaceTabLocalFilePreviewCreateResult
      if let surface = surfaceRegistry.surface(for: targetTabID) {
        if let existing = store.tabs.first(where: { $0.id == targetTabID })?.paneContents.first(
          where: {
            $0.kind == .filePreview
              && $0.filePreviewContext?.location.matchesSameFile(location) == true
          })
        {
          result = .focusedExisting(existing.id)
        } else if let paneContent = store.reserveLocalFilePreviewPaneContent(
          context: previewContext,
          in: targetTabID
        ) {
          switch surface.performAppendPaneContent(
            paneContent, inSplitContaining: ToolOpenRuntime.sourcePaneID)
          {
          case .succeeded:
            result = .created(paneContent.id)
          case .unavailable(let reason), .rejected(let reason):
            result = .layoutRejected(reason)
          }
        } else {
          result = .tabNotFound(targetTabID)
        }
      } else {
        result = store.createOrFocusLocalFilePreviewPane(
          context: previewContext,
          in: targetTabID,
          inSplitContaining: ToolOpenRuntime.sourcePaneID
        )
      }
      switch result {
      case .created(let paneID), .focusedExisting(let paneID):
        if let line { runtimeStore.requestReveal(line: line, in: paneID) }
        _ = runtimeReference.runtime?.focusPaneKeyboardOwner(
          paneID,
          tabID: targetTabID,
          context: actionContext,
          reason: .paneFocusAction,
          scheduleFileWatchReconcile: false
        )
      case .invalidContext, .tabNotFound, .layoutRejected:
        break
      }
      return handleFilePreviewCreateResult(
        result,
        runtimeStore: runtimeStore,
        workspaceStore: resolvedWorkspaceStore(),
        runtimeTraceRecorder: runtimeTraceRecorder
      )
    }
  }
  static func handleFilePreviewCreateResult(
    _ result: WorkspaceTabLocalFilePreviewCreateResult,
    runtimeStore: FilePreviewRuntimeStore,
    workspaceStore: WorkspaceStore,
    runtimeTraceRecorder: RuntimeTraceRecorder
  ) -> FilePreviewActionResult {
    switch result {
    case .created(let paneID):
      recordPaneEvent(
        "file.preview.open", paneID: paneID, runtimeTraceRecorder: runtimeTraceRecorder)
      scheduleReconcile(runtimeStore: runtimeStore, workspaceStore: workspaceStore)
      return .succeeded
    case .focusedExisting(let paneID):
      recordPaneEvent(
        "file.preview.focus_existing", paneID: paneID,
        runtimeTraceRecorder: runtimeTraceRecorder)
      scheduleReconcile(runtimeStore: runtimeStore, workspaceStore: workspaceStore)
      return .succeeded
    case .tabNotFound:
      return .unavailable(
        ActionUnavailable(
          reason: "Workspace tab is no longer available.",
          diagnosticCode: "missing_workspace_tab"
        ))
    case .invalidContext:
      return .unavailable(
        ActionUnavailable(
          reason: "File preview context is invalid.",
          diagnosticCode: "invalid_file_preview_context"
        ))
    case .layoutRejected(let reason):
      return .unavailable(
        ActionUnavailable(
          reason: "File preview pane layout was rejected.",
          diagnosticCode: reason
        ))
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

  private static func scheduleReconcile(
    runtimeStore: FilePreviewRuntimeStore,
    workspaceStore: WorkspaceStore
  ) {
    Task { @MainActor in
      await runtimeStore.reconcile(workspaceStore: workspaceStore)
    }
  }

  private static func recordPaneEvent(
    _ name: String,
    paneID: PaneContentID,
    runtimeTraceRecorder: RuntimeTraceRecorder
  ) {
    runtimeTraceRecorder.startSpan(
      name: name,
      category: .paneLifecycle,
      attributes: ["pane.id": .string(paneID.rawValue)]
    ).finish(status: .succeeded)
  }
}
