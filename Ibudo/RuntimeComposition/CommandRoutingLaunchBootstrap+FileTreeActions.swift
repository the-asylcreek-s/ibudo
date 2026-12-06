import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage

@MainActor
struct RuntimeLaunchFileTreeActionAssembly {
  let actions: FileTreeActionHandlers
  let traceResult:
    @MainActor @Sendable (
      FileTreeActionResult,
      FileTreeActionTarget,
      ActionContextSnapshot
    ) -> Void
}

@MainActor
private struct FileTreeHandlerInputs {
  let workspaceStoreReference: WorkspaceStoreReference
  let runtimeStore: FileTreeRuntimeStore
  let searchRuntimeStore: FileSearchRuntimeStore
  let previewActions: FilePreviewActionHandlers
  let openRemotePreview:
    @MainActor @Sendable (RemoteFileLocation, Int?, ActionContextSnapshot) -> FilePreviewActionResult
  let externalActions: FileTreeExternalActions
  let recordResult:
    @MainActor @Sendable (
      FileTreeActionResult,
      FileTreeActionTarget,
      ActionContextSnapshot
    ) -> FileTreeActionResult
}

@MainActor
extension CommandRoutingLaunchBootstrap {
  static func makeFileTreeActions(
    _ inputs: RuntimeLaunchFileActionInputs,
    previewActions: FilePreviewActionHandlers
  ) -> RuntimeLaunchFileTreeActionAssembly {
    let pasteboardCopyResult = inputs.inputs.presentation.pasteboardCopyResult
    let fileTreeRevealInFinder = inputs.inputs.files.treeRevealInFinder
    let fileTreeOpenExternally = inputs.inputs.files.treeOpenExternally
    let workspaceStoreReference = inputs.foundation.workspaceStoreReference
    let runtimeTraceRecorder = inputs.foundation.traceRecorder
    let activityEventStore = inputs.foundation.activityEventStore
    let fileTreeRuntimeStore = inputs.filesRuntime.previewTree.treeStore
    let fileSearchRuntimeStore = inputs.filesRuntime.searchStore
    let externalActions = FileTreeExternalActions(
      copyToPasteboard: pasteboardCopyResult,
      revealInFinder: fileTreeRevealInFinder,
      openExternally: fileTreeOpenExternally
    )
    let traceResult = makeFileTreeActionTracer(runtimeTraceRecorder: runtimeTraceRecorder)
    let recordResult = makeFileTreeActionRecorder(
      traceResult: traceResult,
      activityEventStore: activityEventStore
    )
    let actions = makeFileTreeActionHandlers(
      FileTreeHandlerInputs(
        workspaceStoreReference: workspaceStoreReference,
        runtimeStore: fileTreeRuntimeStore,
        searchRuntimeStore: fileSearchRuntimeStore,
        previewActions: previewActions,
        openRemotePreview: makeRemoteFilePreviewCreationHandler(inputs),
        externalActions: externalActions,
        recordResult: recordResult
      )
    )
    return RuntimeLaunchFileTreeActionAssembly(actions: actions, traceResult: traceResult)
  }

  private static func makeFileTreeActionHandlers(
    _ inputs: FileTreeHandlerInputs
  ) -> FileTreeActionHandlers {
    let runtimeStore = inputs.runtimeStore
    let previewActions = inputs.previewActions
    let externalActions = inputs.externalActions
    let recordResult = inputs.recordResult
    return FileTreeActionHandlers(
      availability: { request, context in
        MainActor.assumeIsolated { runtimeStore.actionAvailability(request, context: context) }
      },
      refresh: makeFileTreeRefreshHandler(inputs),
      openPreview: { target, context in
        runtimeStore.performServerAction(target, context: context, followsLinkedFiles: true) {
          let result = runtimeStore.openPreview(
            target,
            context: context,
            openRemotePreview: { location, context in inputs.openRemotePreview(location, nil, context) }
          ) { location, previewContext in
            var payload: [String: ActionPayload] = [
              "path": .string(location.path)
            ]
            if let rootPath = location.rootPath {
              payload["root_path"] = .string(rootPath)
            }
            let request = ActionRequest(id: target.actionID, payload: payload)
            return previewActions.open(request, previewContext).filePreviewActionResult
          }
          switch result {
          case .unavailable(let refusal) where !refusal.isRemoteWorkspaceRefusal:
            GestureFailurePresenter.report(result: refusal.diagnosticCode)
          case .failed(let failure): GestureFailurePresenter.report(result: failure.diagnostic.diagnosticCode)
          case .succeeded, .unavailable: break
          }
          return recordResult(result, target, context)
        }
      },
      copyPath: { target, context in
        runtimeStore.performServerAction(target, context: context) {
          let result = runtimeStore.copyPath(
            target,
            context: context,
            externalActions: externalActions
          )
          return recordResult(result, target, context)
        }
      },
      copyRelativePath: { target, context in
        runtimeStore.performServerAction(target, context: context) {
          let result = runtimeStore.copyRelativePath(
            target,
            context: context,
            externalActions: externalActions
          )
          return recordResult(result, target, context)
        }
      },
      revealInFinder: { target, context in
        runtimeStore.performServerAction(target, context: context) {
          let result = runtimeStore.revealInFinder(
            target,
            context: context,
            externalActions: externalActions
          )
          return recordResult(result, target, context)
        }
      },
      openExternally: { target, context in
        runtimeStore.performServerAction(target, context: context) {
          let result = runtimeStore.openExternally(
            target,
            context: context,
            externalActions: externalActions
          )
          return recordResult(result, target, context)
        }
      },
      toggleDotfiles: { target, context in
        let result = runtimeStore.toggleDotfiles(target, context: context)
        return recordResult(result, target, context)
      },
      toggleNoise: { target, context in
        let result = runtimeStore.toggleNoise(target, context: context)
        return recordResult(result, target, context)
      }
    )
  }

  private static func makeFileTreeRefreshHandler(
    _ inputs: FileTreeHandlerInputs
  )
    -> @MainActor @Sendable (
      FileTreeActionTarget,
      ActionContextSnapshot
    ) -> FileTreeActionResult
  {
    let workspaceStoreReference = inputs.workspaceStoreReference
    let runtimeStore = inputs.runtimeStore
    let searchRuntimeStore = inputs.searchRuntimeStore
    let recordResult = inputs.recordResult
    return { target, context in
      let result = runtimeStore.refresh(target, context: context)
      if case .succeeded = result,
        let tabID = context.workspaceTab?.id,
        let treeState = runtimeStore.model(for: tabID)?.state,
        let rootContext = treeState.rootContext, !rootContext.isRemote,
        target.path == nil || target.path == rootContext.rootPath
      {
        searchRuntimeStore.retryFailedActiveRoot(
          rootContext: rootContext,
          context: context,
          fileTreePanelState: treeState,
          liveTabIDs: Set(
            workspaceStoreReference.workspaceStore?.workspaces.flatMap {
              $0.tabStore.tabs.map(\.id)
            } ?? [tabID]
          )
        )
      }
      return recordResult(result, target, context)
    }
  }

  private static func makeFileTreeActionTracer(
    runtimeTraceRecorder: RuntimeTraceRecorder
  )
    -> @MainActor @Sendable (
      FileTreeActionResult,
      FileTreeActionTarget,
      ActionContextSnapshot
    ) -> Void
  {
    { result, target, context in
      guard target.remoteRootID == nil, context.selectedPane?.kind != .sshTerminal
      else { return }
      let resultStatus: String
      let traceStatus: RuntimeTraceStatus
      let diagnosticCode: String?
      switch result {
      case .succeeded:
        resultStatus = "succeeded"
        traceStatus = .succeeded
        diagnosticCode = nil
      case .unavailable(let unavailable):
        resultStatus = "unavailable"
        traceStatus = .succeeded
        diagnosticCode = unavailable.diagnosticCode
      case .failed(let failure):
        resultStatus = "failed"
        traceStatus = .failed
        diagnosticCode = failure.diagnostic.diagnosticCode
      }

      var attributes: [String: RuntimeTraceAttributeValue] = [
        "action.id": .string(target.actionID.rawValue),
        "file_tree.action_result": .string(resultStatus),
        "panel.mode": .string(context.activePanelMode?.rawValue ?? "none"),
      ]
      if let workspaceID = context.workspace?.id {
        attributes["workspace.id"] = .string(workspaceID.rawValue)
      }
      if let workspaceTabID = context.workspaceTab?.id {
        attributes["workspace_tab.id"] = .string(workspaceTabID.rawValue)
      }
      if let paneID = context.selectedPane?.id {
        attributes["pane.id"] = .string(paneID.rawValue)
      }
      if let path = target.path {
        attributes["path"] = .string(LocalFileTreeDiagnostics.displayPath(path))
      }
      if let rootPath = target.rootPath {
        attributes["root.path"] = .string(LocalFileTreeDiagnostics.displayPath(rootPath))
      }
      if let diagnosticCode {
        attributes["diagnostic.code"] = .string(diagnosticCode)
      }
      runtimeTraceRecorder.startSpan(
        name: "file.tree.action_dispatch_result",
        category: .action,
        attributes: attributes
      ).finish(status: traceStatus)
    }
  }

  private static func makeFileTreeActionRecorder(
    traceResult:
      @escaping @MainActor @Sendable (
        FileTreeActionResult,
        FileTreeActionTarget,
        ActionContextSnapshot
      ) -> Void,
    activityEventStore: any ActivityEventSink
  )
    -> @MainActor @Sendable (
      FileTreeActionResult,
      FileTreeActionTarget,
      ActionContextSnapshot
    ) -> FileTreeActionResult
  {
    { result, target, context in
      traceResult(result, target, context)
      guard target.remoteRootID == nil, context.selectedPane?.kind != .sshTerminal,
        case .failed(let failure) = result
      else {
        return result
      }
      try? activityEventStore.submit(
        ActivityEventDraft(
          category: .fileTree,
          eventType: "file_tree.action.failed",
          severity: .error,
          status: .failed,
          summary: failure.message,
          message: failure.diagnostic.message,
          actionID: target.actionID,
          diagnosticCode: failure.diagnostic.diagnosticCode,
          recovery: failure.diagnostic.recovery,
          attentionState: .unread,
          context: ActivityEventContext(
            workspaceID: context.workspace?.id,
            workspaceTabID: context.workspaceTab?.id,
            paneID: context.selectedPane?.id,
            cwd: target.rootPath.map(LocalFileTreeDiagnostics.displayPath),
            scopeType: .panel,
            scopeID: PanelModeID.files.rawValue
          ),
          metadata: target.path.map {
            ["path": .string(LocalFileTreeDiagnostics.displayPath($0))]
          }
            ?? [:]
        ))
      return result
    }
  }
}
