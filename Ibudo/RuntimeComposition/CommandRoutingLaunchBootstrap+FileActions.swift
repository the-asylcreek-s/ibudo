import Foundation
import IbudoCommands
import IbudoServices

@MainActor
struct RuntimeLaunchFileActionAssembly {
  let previewActions: FilePreviewActionHandlers
  let treeActions: FileTreeActionHandlers
  let searchDiagnosticActions: FileSearchDiagnosticActionHandlers
  let traceTreeActionResult:
    @MainActor @Sendable (
      FileTreeActionResult,
      FileTreeActionTarget,
      ActionContextSnapshot
    ) -> Void
}

@MainActor
struct RuntimeLaunchFileActionInputs {
  let inputs: RuntimeLaunchInputs
  let foundation: RuntimeLaunchFoundationAssembly
  let filesRuntime: FilesRuntimeAssembly
  let earlyHandlers: RuntimeLaunchEarlyActionHandlerAssembly
}

@MainActor
extension CommandRoutingLaunchBootstrap {
  static func makeFileActions(
    inputs: RuntimeLaunchInputs,
    foundation: RuntimeLaunchFoundationAssembly,
    filesRuntime: FilesRuntimeAssembly,
    earlyHandlers: RuntimeLaunchEarlyActionHandlerAssembly
  ) -> RuntimeLaunchFileActionAssembly {
    let builderInputs = RuntimeLaunchFileActionInputs(
      inputs: inputs,
      foundation: foundation,
      filesRuntime: filesRuntime,
      earlyHandlers: earlyHandlers
    )
    let previewActions = makeFilePreviewActions(builderInputs)
    let treeAssembly = makeFileTreeActions(builderInputs, previewActions: previewActions)
    let searchDiagnosticActions = makeFileSearchDiagnosticActions(
      fileSearchRuntimeStore: filesRuntime.searchStore
    )
    return RuntimeLaunchFileActionAssembly(
      previewActions: previewActions,
      treeActions: treeAssembly.actions,
      searchDiagnosticActions: searchDiagnosticActions,
      traceTreeActionResult: treeAssembly.traceResult
    )
  }

  private static func makeFileSearchDiagnosticActions(
    fileSearchRuntimeStore: FileSearchRuntimeStore
  ) -> FileSearchDiagnosticActionHandlers {
    FileSearchDiagnosticActionHandlers(
      rebuildIndexes: { target, context in
        guard Thread.isMainThread else {
          return .failed(
            FileSearchDiagnosticActionHandlers.failure(
              target.actionID,
              "File search diagnostics must run on the main thread.",
              "file_search_diagnostics_off_main_thread"
            ))
        }
        return MainActor.assumeIsolated {
          fileSearchRuntimeStore.rebuildCurrentRoot(
            actionID: target.actionID,
            target: target,
            context: context
          )
        }
      },
      resetFileSearchIndex: { target, context in
        guard Thread.isMainThread else {
          return .failed(
            FileSearchDiagnosticActionHandlers.failure(
              target.actionID,
              "File search diagnostics must run on the main thread.",
              "file_search_diagnostics_off_main_thread"
            ))
        }
        return MainActor.assumeIsolated {
          fileSearchRuntimeStore.resetCurrentRoot(
            actionID: target.actionID,
            target: target,
            context: context
          )
        }
      }
    )
  }
}
