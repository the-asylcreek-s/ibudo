import IbudoCore
import IbudoDiagnostics
import IbudoServices

@MainActor
struct GitRuntimeAssembly {
  let runtimeStore: GitFocusedRepoRuntimeStore
  let changesRuntimeDependencies: ChangesPaneRuntimeDependencies
}

@MainActor
enum GitRuntimeComposition {
  static func makeAssembly(
    inputs: RuntimeLaunchInputs.Git,
    presentation: RuntimeLaunchInputs.Presentation,
    foundation: RuntimeLaunchFoundationAssembly
  ) -> GitRuntimeAssembly {
    let repositoryStore = GitRepositoryStore(
      traceRecorder: AsyncServiceTraceRecorder(traceRecorder: foundation.traceRecorder)
    )
    let operationQueue = GitOperationQueue(repositoryStore: repositoryStore)
    let refreshService = GitRepositoryRefreshService(repositoryStore: repositoryStore)
    let mutationService = GitRepositoryMutationService(operationQueue: operationQueue)
    let diffService = GitChangesDiffService()
    let traceRecorder = foundation.traceRecorder

    let changesRuntimeDependencies = ChangesPaneRuntimeDependencies(
      refreshStatus: { repoRoot, operationID in
        let outcome = await refreshService.refresh(
          repoRoot: repoRoot,
          slices: [.workingTree],
          operationID: operationID,
          panelMode: "git",
          diffSource: "changes_pane")
        if let error = outcome.error { throw error }
        guard let snapshot = outcome.snapshot else { throw GitChangesDiffError.commandFailed }
        return snapshot
      },
      acquireDiff: { request in
        try await diffService.acquireMetadata(request)
      },
      acquireFileDiff: { request, path in
        try await diffService.acquireFile(request, path: path)
      },
      mutateFile: { action, operationID, requestID in
        switch action.operation {
        case .stage:
          _ = try await mutationService.stageFile(
            repoRoot: action.repoRoot,
            file: action.status,
            operationID: operationID,
            requestID: requestID)
        case .unstage:
          _ = try await mutationService.unstageFile(
            repoRoot: action.repoRoot,
            file: action.status,
            operationID: operationID,
            requestID: requestID)
        }
      },
      copyText: presentation.pasteboardCopyResult,
      recordFileActionFailure: {
        _ = try? foundation.activityEventStore.append(
          ActivityEventDraft(
            category: .git,
            eventType: "git.changes_pane.file_action.failed",
            severity: .error,
            status: .failed,
            summary: "A Changes pane file action failed.",
            diagnosticCode: "git_changes_file_action_failed",
            recovery: .retryable,
            attentionState: .unread))
      },
      recordAcquisitionFailure: {
        _ = try? foundation.activityEventStore.append(
          ActivityEventDraft(
            category: .git,
            eventType: "git.changes_pane.refresh.failed",
            severity: .error,
            status: .failed,
            summary: "A Changes pane refresh failed.",
            diagnosticCode: "git_changes_refresh_failed",
            recovery: .retryable,
            attentionState: .unread))
      },
      recordDiagnostic: { diagnostic in
        let span = traceRecorder.startSpan(
          name: "git.changes_pane.\(diagnostic.phase.rawValue)",
          category: .asyncService,
          attributes: diagnostic.traceAttributes)
        switch diagnostic.result {
        case .started, .succeeded:
          span.finish(status: .succeeded)
        case .failed:
          span.finish(status: .failed)
        case .cancelled:
          span.cancel()
        }
      })

    return GitRuntimeAssembly(
      runtimeStore: GitFocusedRepoRuntimeStore(
        resolver: inputs.focusedRepoResolver
          ?? { path, requestID in
            await GitRepositoryResolver().resolve(path: path, requestID: requestID)
          },
        cacheLookup: inputs.repositoryCacheLookup
          ?? { repoRoot in await repositoryStore.model(for: repoRoot) },
        refresher: inputs.repositoryRefresh
          ?? { request in
            await refreshService.refresh(
              repoRoot: request.repoRoot,
              slices: request.slices,
              operationID: request.operationID,
              workspaceID: request.workspaceID,
              workspaceTabID: request.workspaceTabID,
              paneContentID: request.sourcePaneContentID,
              panelMode: request.panelMode.rawValue,
              diffSource: request.diffSource
            )
          },
        stageFile: inputs.stageFile
          ?? { request in
            try await mutationService.stageFile(
              repoRoot: request.repoRoot,
              file: request.file,
              operationID: request.operationID,
              requestID: request.requestID
            )
          },
        unstageFile: inputs.unstageFile
          ?? { request in
            try await mutationService.unstageFile(
              repoRoot: request.repoRoot,
              file: request.file,
              operationID: request.operationID,
              requestID: request.requestID
            )
          },
        stageFiles: inputs.stageFiles
          ?? { request in
            try await mutationService.stageFiles(
              repoRoot: request.repoRoot,
              files: request.files,
              operationID: request.operationID,
              requestID: request.requestID
            )
          },
        unstageFiles: inputs.unstageFiles
          ?? { request in
            try await mutationService.unstageFiles(
              repoRoot: request.repoRoot,
              files: request.files,
              operationID: request.operationID,
              requestID: request.requestID
            )
          },
        stageAll: inputs.stageAll
          ?? { request in
            try await mutationService.stageAll(
              repoRoot: request.repoRoot,
              operationID: request.operationID,
              requestID: request.requestID
            )
          },
        unstageAll: inputs.unstageAll
          ?? { request in
            try await mutationService.unstageAll(
              repoRoot: request.repoRoot,
              operationID: request.operationID,
              requestID: request.requestID
            )
          },
        commit: inputs.commit
          ?? { request in
            try await mutationService.commit(
              repoRoot: request.repoRoot,
              message: request.message,
              operationID: request.operationID,
              requestID: request.requestID
            )
          },
        traceRecorder: foundation.traceRecorder,
        recordActivity: { draft in
          _ = try? foundation.activityEventStore.append(draft)
        }
      ),
      changesRuntimeDependencies: changesRuntimeDependencies
    )
  }
}

extension ChangesPaneRuntimeDiagnostic {
  fileprivate var traceAttributes: [String: RuntimeTraceAttributeValue] {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "pane.id": .string(paneID),
      "repository.identity": .string(repositoryIdentity),
      "diff.mode": .string(sourceMode.rawValue),
      "diff.generation": .number(Double(generation)),
      "operation.result": .string(result.rawValue),
    ]
    if let requestID { attributes["request.id"] = .string(requestID) }
    if let documentID { attributes["document.id"] = .string(documentID) }
    if let operationFamily {
      attributes["operation.family"] = .string(operationFamily.rawValue)
    }
    if let diagnosticCode {
      attributes["diagnostic.code"] = .string(diagnosticCode)
    }
    return attributes
  }
}
