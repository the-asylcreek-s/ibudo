import Foundation
import IbudoCore
import Testing

@testable import IbudoCommands

struct FileSearchDiagnosticActionSwiftPMTests {
  @Test
  func descriptorsUseScopedDiagnosticsContract() throws {
    let registry = try ActionRegistry.builtIns()

    let rebuild = try #require(registry.descriptor(for: "diagnostics.rebuild_indexes"))
    let reset = try #require(registry.descriptor(for: "diagnostics.reset_file_search_index"))

    for descriptor in [rebuild, reset] {
      expectEqual(descriptor.category, .diagnostics)
      expectEqual(descriptor.context, .workspaceTab)
      expectEqual(descriptor.payloadSchema, .empty)
      expectFalse(descriptor.requiresConfirmation)
      expectNil(descriptor.confirmationPrompt)
      expectTrue(descriptor.recordsActivity)
    }
  }

  @Test
  func diagnosticsRequireCurrentLocalFilesRoot() throws {
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        fileSearchDiagnosticActions: FileSearchDiagnosticActionHandlers(
          rebuildIndexes: { _, _ in .succeeded },
          resetFileSearchIndex: { _, _ in .succeeded }
        )
      )
    )

    expectEqual(
      dispatcher.dispatch(
        ActionRequest(id: "diagnostics.rebuild_indexes"),
        context: actionContext(remote: true)
      ),
      .unavailable(
        ActionUnavailable(
          reason: "File search diagnostics are not available for remote terminal contexts.",
          diagnosticCode: "remote_file_search_unavailable"
        ))
    )
    expectEqual(
      dispatcher.dispatch(
        ActionRequest(id: "diagnostics.reset_file_search_index"),
        context: actionContext(localCWD: nil)
      ),
      .unavailable(
        ActionUnavailable(
          reason: "No local Files panel root is available for file search diagnostics.",
          diagnosticCode: "missing_file_search_root"
        ))
    )
    expectEqual(
      dispatcher.dispatch(
        ActionRequest(id: "diagnostics.reset_file_search_index"),
        context: actionContext(localCWD: "relative")
      ),
      .unavailable(
        ActionUnavailable(
          reason: "The selected Files panel root is not a valid local absolute path.",
          diagnosticCode: "invalid_file_search_root"
        ))
    )
  }

  @Test
  func diagnosticsReportUnavailableStorageBeforeDispatch() throws {
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        fileSearchDiagnosticActions: FileSearchDiagnosticActionHandlers(
          storageAvailability: { _, _ in
            .unavailable(
              ActionUnavailable(
                reason: "File search storage is not available.",
                diagnosticCode: "missing_file_search_storage"
              ))
          },
          rebuildIndexes: { _, _ in .succeeded },
          resetFileSearchIndex: { _, _ in .succeeded }
        )
      )
    )

    let result = dispatcher.dispatch(
      ActionRequest(id: "diagnostics.rebuild_indexes"),
      context: actionContext()
    )

    expectEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "File search storage is not available.",
          diagnosticCode: "missing_file_search_storage"
        ))
    )
  }

  @Test
  func diagnosticsDispatchSelectedLocalRootWithoutPayload() throws {
    let recorder = FileSearchDiagnosticTargetRecorder()
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        fileSearchDiagnosticActions: FileSearchDiagnosticActionHandlers(
          rebuildIndexes: { target, _ in
            recorder.appendRebuild(target)
            return .succeeded
          },
          resetFileSearchIndex: { target, _ in
            recorder.appendReset(target)
            return .succeeded
          }
        )
      )
    )

    expectEqual(
      dispatcher.dispatch(ActionRequest(id: "diagnostics.rebuild_indexes"), context: actionContext()),
      .succeeded(ActionDispatchReceipt(actionID: "diagnostics.rebuild_indexes"))
    )
    expectEqual(
      dispatcher.dispatch(
        ActionRequest(id: "diagnostics.reset_file_search_index"),
        context: actionContext()
      ),
      .succeeded(ActionDispatchReceipt(actionID: "diagnostics.reset_file_search_index"))
    )

    expectEqual(recorder.rebuildTargets(), [
      FileSearchDiagnosticActionTarget(
        actionID: "diagnostics.rebuild_indexes",
        rootPath: "/workspace"
      )
    ])
    expectEqual(recorder.resetTargets(), [
      FileSearchDiagnosticActionTarget(
        actionID: "diagnostics.reset_file_search_index",
        rootPath: "/workspace"
      )
    ])
  }

  @Test
  func diagnosticsDispatchFromNonFilesPanelWhenLocalRootIsAvailable() throws {
    let recorder = FileSearchDiagnosticTargetRecorder()
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        fileSearchDiagnosticActions: FileSearchDiagnosticActionHandlers(
          rebuildIndexes: { target, _ in
            recorder.appendRebuild(target)
            return .succeeded
          },
          resetFileSearchIndex: { target, _ in
            recorder.appendReset(target)
            return .succeeded
          }
        )
      )
    )

    expectEqual(
      dispatcher.dispatch(
        ActionRequest(id: "diagnostics.rebuild_indexes"),
        context: actionContext(activePanelMode: .snippets)
      ),
      .succeeded(ActionDispatchReceipt(actionID: "diagnostics.rebuild_indexes"))
    )
    expectEqual(
      dispatcher.dispatch(
        ActionRequest(id: "diagnostics.reset_file_search_index"),
        context: actionContext(activePanelMode: nil)
      ),
      .succeeded(ActionDispatchReceipt(actionID: "diagnostics.reset_file_search_index"))
    )

    expectEqual(recorder.rebuildTargets().map(\.rootPath), ["/workspace"])
    expectEqual(recorder.resetTargets().map(\.rootPath), ["/workspace"])
  }

  @Test
  func diagnosticsMapHandlerFailuresToFileTreeDiagnosticDomain() throws {
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        fileSearchDiagnosticActions: FileSearchDiagnosticActionHandlers(
          rebuildIndexes: { target, _ in
            .failed(
              FileSearchDiagnosticActionHandlers.failure(
                target.actionID,
                "File search rebuild failed.",
                "file_search_rebuild_failed"
              ))
          },
          resetFileSearchIndex: { _, _ in .succeeded }
        )
      )
    )

    let result = dispatcher.dispatch(
      ActionRequest(id: "diagnostics.rebuild_indexes"),
      context: actionContext()
    )

    guard case .failed(let failure) = result else {
      Issue.record("Expected failed result, got \(result)")
      return
    }
    expectEqual(failure.diagnostic.domain, .fileTree)
    expectEqual(failure.diagnostic.diagnosticCode, "file_search_rebuild_failed")
  }
}

private final class FileSearchDiagnosticTargetRecorder: @unchecked Sendable {
  private let lock = NSLock()
  private var rebuild: [FileSearchDiagnosticActionTarget] = []
  private var reset: [FileSearchDiagnosticActionTarget] = []

  func appendRebuild(_ target: FileSearchDiagnosticActionTarget) {
    lock.withLock {
      rebuild.append(target)
    }
  }

  func appendReset(_ target: FileSearchDiagnosticActionTarget) {
    lock.withLock {
      reset.append(target)
    }
  }

  func rebuildTargets() -> [FileSearchDiagnosticActionTarget] {
    lock.withLock { rebuild }
  }

  func resetTargets() -> [FileSearchDiagnosticActionTarget] {
    lock.withLock { reset }
  }
}

private func actionContext(
  localCWD: String? = "/workspace",
  remote: Bool = false,
  activePanelMode: PanelModeID? = .files
) -> ActionContextSnapshot {
  let terminalContext = ResolvedTerminalContextSnapshot(
    workspaceID: "workspace-1",
    workspaceTabID: "tab-1",
    paneContentID: "pane-1",
    paneKind: remote ? .sshTerminal : .terminal,
    resolvedAt: Date(),
    localCWD: remote ? nil : localCWD,
    remoteCWD: remote ? RemoteLocation(authority: "prod", path: "/srv/app", trust: .reported) : nil
  )
  let pane = TerminalLikeActionContext(
    id: "pane-1",
    sourcePaneTitle: "Terminal",
    sourcePaneIndex: 0,
    localCWD: remote ? nil : localCWD,
    remoteCWD: remote ? "/srv/app" : nil,
    resolvedTerminalContext: terminalContext
  )
  return ActionContextSnapshot(
    workspace: WorkspaceActionContext(id: "workspace-1", index: 0, name: "Workspace"),
    workspaceTab: WorkspaceTabContext(id: "tab-1", index: 0, title: "Main"),
    lastTerminalLikePane: pane,
    activePanelMode: activePanelMode
  )
}
