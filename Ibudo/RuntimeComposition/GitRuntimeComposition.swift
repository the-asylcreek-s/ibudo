import IbudoDiagnostics
import IbudoServices

@MainActor
struct GitRuntimeAssembly {
  let runtimeStore: GitFocusedRepoRuntimeStore
}

@MainActor
enum GitRuntimeComposition {
  static func makeAssembly(
    inputs: RuntimeLaunchInputs.Git,
    foundation: RuntimeLaunchFoundationAssembly
  ) -> GitRuntimeAssembly {
    let repositoryStore = GitRepositoryStore(
      traceRecorder: AsyncServiceTraceRecorder(traceRecorder: foundation.traceRecorder)
    )
    let operationQueue = GitOperationQueue(repositoryStore: repositoryStore)
    let refreshService = GitRepositoryRefreshService(repositoryStore: repositoryStore)
    let mutationService = GitRepositoryMutationService(operationQueue: operationQueue)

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
      )
    )
  }
}
