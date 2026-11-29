import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoTerminalRuntime

@MainActor
extension CommandRoutingLaunchBootstrap {
  static func makeSnippetActions(
    inputs: RuntimeLaunchInputs,
    foundation: RuntimeLaunchFoundationAssembly,
    terminalRegistry: TerminalRuntimeRegistry,
    workspaceTabStore: @escaping RuntimeLaunchWorkspaceTabStoreLookup
  ) -> SnippetActionHandlers {
    let snippetStore = foundation.snippetStore
    let runtimeReference = foundation.runtimeReference
    let openSnippetEditor = inputs.presentation.openSnippetEditor
    let openSnippetCreateEditor = inputs.presentation.openSnippetCreateEditor
    let copyToPasteboard = inputs.presentation.copyToPasteboard
    let makeEffects: @MainActor @Sendable (Snippet?) -> SnippetActionHandlers = { canonical in
      SnippetActionHandlers(
        snippet: { id in
          if let canonical { return canonical.id == id ? canonical : nil }
          if let snippetStore { return try snippetStore.snippet(id: id) }
          return MainActor.assumeIsolated {
            guard foundation.serverSnippets?.loadState == .idle else { return nil }
            return foundation.serverSnippets?.snippets.first { $0.id == id }
          }
        },
        create: { draft in
          guard let snippetStore else { throw ServerServiceError.invalidResponse }
          let snippet = try snippetStore.create(
            id: SnippetID(UUID().uuidString),
            draft: draft,
            at: Date()
          )
          runSnippetOnMainActor { runtimeReference.runtime?.refreshSnippets() }
          return snippet
        },
        openCreateModal: {
          runSnippetOnMainActor(openSnippetCreateEditor)
        },
        edit: { id in
          guard let snippet = try canonical ?? snippetStore?.snippet(id: id) else {
            return
          }
          runSnippetOnMainActor {
            guard let runtime = runtimeReference.runtime else {
              openSnippetEditor(snippet)
              return
            }
            runtime.openSnippetEditor(snippet, sendIntent: openSnippetEditor)
          }
        },
        update: { id, draft in
          guard let snippetStore else { throw ServerServiceError.invalidResponse }
          let snippet = try snippetStore.update(id: id, draft: draft, at: Date())
          runSnippetOnMainActor { runtimeReference.runtime?.refreshSnippets() }
          return snippet
        },
        delete: { id in
          guard let snippetStore else { throw ServerServiceError.invalidResponse }
          let didDelete = try snippetStore.delete(id: id)
          if didDelete {
            runSnippetOnMainActor { runtimeReference.runtime?.refreshSnippets() }
          }
          return didDelete
        },
        copyBody: { text in
          runSnippetOnMainActor { copyToPasteboard(text) }
        },
        pasteIntoComposer: { context, body in
          MainActor.assumeIsolated {
            guard let tabID = context.workspaceTab?.id,
              let store = workspaceTabStore(context),
              let tab = store.tabs.first(where: { $0.id == tabID })
            else {
              return .unavailable(
                ActionUnavailable(
                  reason: "The focused composer is no longer available.",
                  diagnosticCode: "missing_composer_target"
                ))
            }
            _ = store.updateComposerDraftBody(
              tab.composerState.composerDraft.bodyText + body,
              for: tabID
            )
            runtimeReference.runtime?.refreshActionContextProjection()
            return .succeeded
          }
        },
        pasteSnippet: { paneContentID, body in
          MainActor.assumeIsolated {
            guard runtimeReference.runtime?.paneOwner(for: paneContentID) != nil else {
              return .unavailable(
                ActionUnavailable(
                  reason: "The original terminal is no longer available.",
                  diagnosticCode: "missing_terminal_like_target"))
            }
            return snippetPasteResult(from: terminalRegistry.pasteText(body, to: paneContentID))
          }
        }
      )
    }
    var handlers = makeEffects(nil)
    if let server = foundation.serverSnippets {
      let updateAvailability = handlers.updateAvailability
      let deleteAvailability = handlers.deleteAvailability
      handlers.updateAvailability = { request, context in
        MainActor.assumeIsolated {
          server.hasPendingMutation ? .available : updateAvailability(request, context)
        }
      }
      handlers.deleteAvailability = { request, context in
        MainActor.assumeIsolated {
          server.hasPendingMutation ? .available : deleteAvailability(request, context)
        }
      }
      handlers.asyncHandler = { request, context, confirmation, _ in
        if request.id == "snippet.edit" {
          let owner = runtimeReference.runtime?.workspaceServicesIdentity
          let originalTab = context.workspaceTab?.id
          let originalWorkspace = context.workspace?.id
          let result = await server.dispatch(request, context: context, confirmation: confirmation)
          { snippet in
            guard let runtime = runtimeReference.runtime,
              runtime.workspaceServicesIdentity == owner
            else { return .unavailable }
            let current = runtime.currentActionContext()
            guard current.workspaceTab?.id == originalTab,
              current.workspace?.id == originalWorkspace
            else { return .unavailable }
            return makeEffects(snippet)
          }
          return result
        }
        return await server.dispatch(
          request, context: context, confirmation: confirmation,
          currentTerminalTarget: { paneID in
            guard let runtime = runtimeReference.runtime,
              let owner = runtime.paneOwner(for: paneID), let tabID = owner.workspaceTabID
            else { return nil }
            return runtime.refreshedTerminalLikeContext(
              paneID: paneID, tabID: tabID)?.resolvedTerminalContext?.contextTarget
          }, effects: makeEffects)
      }
    }
    return handlers
  }
  private nonisolated static func runSnippetOnMainActor(
    _ operation: @escaping @MainActor @Sendable () -> Void
  ) {
    if Thread.isMainThread {
      MainActor.assumeIsolated(operation)
    } else {
      Task { @MainActor in operation() }
    }
  }
  nonisolated static func snippetPasteResult(
    from result: TerminalPasteDeliveryResult
  ) -> SnippetPasteResult {
    switch result {
    case .delivered:
      return .succeeded
    case .unavailable(_, let reason, let code):
      return .unavailable(ActionUnavailable(reason: reason, diagnosticCode: code))
    case .failed(_, let message, let code),
      .deliveredWithPasteboardRestoreFailure(_, let message, let code):
      return .failed(
        ActionDispatchFailure(
          message: message,
          diagnostic: ActionDispatchDiagnostic(
            actionID: "snippet.paste",
            domain: .terminal,
            severity: .error,
            recovery: .retryable,
            message: message,
            diagnosticCode: code
          )
        ))
    }
  }

}

@MainActor
func makeAsyncSnippetPanelDispatcher(
  runtime: IbudoRuntime?, recorder: AppLifecycleRecording
) -> SnippetsPanelAsyncActionDispatch {
  let owner = runtime?.workspaceServicesIdentity
  let target = runtime?.remoteServers.routedActionTarget
  let workspace = runtime?.remoteServers.activeGraph?.workspaceStore.selectedWorkspaceID
  let panelGeneration = runtime?.forwardedPanels?.generation
  return { request, context, confirmation, completion in
    guard let runtime else {
      completion(
        .unavailable(
          ActionUnavailable(
            reason: "Snippet runtime is unavailable.", diagnosticCode: "missing_snippet_runtime"
          )))
      return
    }
    let isCurrent = {
      runtime.workspaceServicesIdentity == owner
        && runtime.forwardedPanels?.generation == panelGeneration
        && runtime.remoteServers.activeGraph?.workspaceStore.selectedWorkspaceID == workspace
    }
    Task { @MainActor in
      guard isCurrent() else { return }
      let result: ActionDispatchResult
      do {
        result = try await RemoteServersRuntime.$actionTarget.withValue(target) {
          try await RuntimeLaunchBootstrap.dispatchWithTraceAsync(
            request, context: context, runtime: runtime.commandRoutingRuntime,
            source: "snippets_panel", confirmation: confirmation,
            tracing: appActionTraceContext(runtime: runtime, recorder: recorder))
        }
      } catch {
        result = .unavailable(
          ActionUnavailable(
            reason: "The snippet server is unavailable.",
            diagnosticCode: "snippet_server_unavailable"))
      }
      guard isCurrent() else { return }
      if target?.isLocal != false {
        observeRuntimePostDispatch(runtime: runtime, request: request, result: result)
      }
      completion(result)
    }
  }
}

@MainActor
func makeSnippetPanelDispatcher(
  runtime: IbudoRuntime?, recorder: AppLifecycleRecording
)
  -> @MainActor @Sendable (ActionRequest, ActionContextSnapshot, ActionDispatchConfirmation) ->
  ActionDispatchResult
{
  { request, context, confirmation in
    guard let runtime else {
      return .unavailable(
        ActionUnavailable(
          reason: "Snippet runtime is not available.",
          diagnosticCode: "missing_snippet_runtime"
        )
      )
    }
    let result = RuntimeLaunchBootstrap.dispatchWithTrace(
      request,
      context: context,
      runtime: runtime.commandRoutingRuntime,
      source: "snippets_panel",
      confirmation: confirmation,
      tracing: appActionTraceContext(runtime: runtime, recorder: recorder)
    )
    observeRuntimePostDispatch(runtime: runtime, request: request, result: result)
    return result
  }
}
