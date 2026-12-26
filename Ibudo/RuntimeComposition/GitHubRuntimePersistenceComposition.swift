import Foundation
import IbudoCore
import IbudoServices
import IbudoStorage

struct GitHubRuntimePersistenceAssembly {
  let repositoryStore: GitHubRepositoryStore
  let operationCoordinator: GitHubOperationCoordinator
  let restoration: Task<Void, Error>
  let reconcileUnresolved: GitHubWorkflowCoordinator.ReconcileUnresolved
  let runCleanup: GitHubPullRequestMutationService.RunCleanup
}

enum GitHubRuntimePersistenceComposition {
  static func make(
    _ configuration: ConfigurationBootstrapResult?, _ database: AppDatabase,
    installationID: String?, usesLegacyJournal: Bool = true
  ) -> GitHubPersistenceAdapter {
    let ttl =
      TimeInterval(
        configuration?.config.storage.githubCacheTTLMinutes
          ?? IbudoConfig.defaults.storage.githubCacheTTLMinutes) * 60
    let cache = GitHubCacheStore(database: database, installationID: installationID, ttl: ttl)
    return GitHubPersistenceAdapter(
      loadRepository: { localRepositoryID, repositoryID in
        try cache.loadQuery(
          GitHubRepositoryMetadata.self,
          for: .repository(
            localRepositoryID: localRepositoryID, repositoryID: repositoryID)
        ).map { GitHubCachedProjection(value: $0.value, freshness: $0.freshness) }
      },
      saveRepository: { localRepositoryID, metadata in
        try cache.saveQuery(
          metadata,
          for: .repository(
            localRepositoryID: localRepositoryID,
            repositoryID: metadata.repositoryID))
      },
      loadCurrent: { localRepositoryID, identity in
        try cache.loadQuery(
          GitHubPullRequestSummary?.self,
          for: .current(localRepositoryID: localRepositoryID, identity: identity)
        ).map { GitHubCachedProjection(value: $0.value, freshness: $0.freshness) }
      },
      saveCurrent: { localRepositoryID, identity, summary in
        try cache.saveQuery(
          summary,
          for: .current(localRepositoryID: localRepositoryID, identity: identity))
      },
      loadList: { localRepositoryID, query in
        try cache.loadQuery(
          [GitHubPullRequestSummary].self,
          for: .list(
            localRepositoryID: localRepositoryID, repositoryID: query.repositoryID,
            selection: query.selection)
        ).map { GitHubCachedProjection(value: $0.value, freshness: $0.freshness) }
      },
      saveList: { localRepositoryID, query, summaries in
        try cache.saveQuery(
          summaries,
          for: .list(
            localRepositoryID: localRepositoryID, repositoryID: query.repositoryID,
            selection: query.selection))
      },
      loadChecks: { localRepositoryID, repositoryID in
        try cache.loadQuery(
          [GitHubPullRequestID: GitHubCheckSummary].self,
          for: .checks(localRepositoryID: localRepositoryID, repositoryID: repositoryID))?.value
      },
      saveChecks: { localRepositoryID, repositoryID, checks in
        try cache.saveQuery(
          checks, for: .checks(localRepositoryID: localRepositoryID, repositoryID: repositoryID))
      },
      expirePullRequests: { try cache.expirePullRequests(repositoryID: $0) },
      loadUnresolved: { usesLegacyJournal ? try cache.loadUnresolved() : [] },
      saveUnresolved: { if usesLegacyJournal { try cache.saveUnresolved($0) } },
      deleteUnresolved: { if usesLegacyJournal { try cache.deleteUnresolved(repositoryID: $0) } },
      loadBinding: { localRepositoryID in
        try cache.loadQuery(
          GitHubRepositoryID.self,
          for: .binding(localRepositoryID: localRepositoryID))?.value
      },
      saveBinding: { localRepositoryID, repositoryID in
        try cache.saveQuery(
          repositoryID, for: .binding(localRepositoryID: localRepositoryID))
      },
      loadCurrentQuery: { localRepositoryID in
        try cache.loadQuery(
          GitHubPersistedCurrentQuery.self,
          for: .currentBinding(localRepositoryID: localRepositoryID))?.value
      },
      saveCurrentQuery: { localRepositoryID, current in
        try cache.saveQuery(
          current, for: .currentBinding(localRepositoryID: localRepositoryID))
      })
  }

  static func makeAssembly(
    _ persistence: GitHubPersistenceAdapter?, readers: GitHubRepositoryReaders? = nil,
    executor: any GitHubHTTPExecuting = GitHubRoutingHTTPExecutor(),
    gitRunner: any GitCommandRunning = GitHubRoutingGitRunner(),
    backendProvider: @escaping GitHubBackendProvider = { _ in nil },
    cleanupLocalAdapter: (any GitHubMergeCleanupLocalAdapting)? = nil,
    liveRemoteHead: GitHubMergeCleanupService.LiveRemoteHead? = nil
  )
    -> GitHubRuntimePersistenceAssembly
  {
    let service = GitHubService(executor: executor, gitRunner: gitRunner)
    let repositoryStore = GitHubRepositoryStore(
      readers: readers ?? productionReaders(service: service), persistence: persistence)
    let operationCoordinator = GitHubOperationCoordinator(
      loadUnresolved: { try await persistence?.loadUnresolved() ?? [] },
      saveUnresolved: { try await persistence?.saveUnresolved($0) },
      deleteUnresolved: { try await persistence?.deleteUnresolved($0) })
    let resolvedLiveRemoteHead: GitHubMergeCleanupService.LiveRemoteHead
    if let liveRemoteHead {
      resolvedLiveRemoteHead = liveRemoteHead
    } else {
      resolvedLiveRemoteHead = { head in
        try await service.liveHeadIfPresent(
          repository: head.repositoryID, fullRef: head.fullRef)
      }
    }
    let cleanupService = cleanupLocalAdapter.map { localAdapter in
      GitHubMergeCleanupService(
        executor: executor, localAdapter: localAdapter,
        liveRemoteHead: resolvedLiveRemoteHead,
        persistProgress: { current, updated in
          do {
            try await operationCoordinator.updateActive(current, as: updated)
            return true
          } catch {
            return false
          }
        })
    }
    let runCleanup: GitHubPullRequestMutationService.RunCleanup
    if let cleanupService {
      runCleanup = { record in
        guard
          let repositoryID = record.workingRepositoryID ?? record.cleanupBindings?.localRepositoryID
        else { return await cleanupService.run(record) }
        return await GitHubEnvironmentScope.withRepository(
          repositoryID, backend: await backendProvider(repositoryID)
        ) {
          await cleanupService.run(record)
        }
      }
    } else {
      runCleanup = { record in
        let progress =
          record.cleanup
          ?? (try? GitHubMergeCleanupProgress(requested: [], completed: []))!
        return GitHubMergeCleanupReport(progress: progress, steps: [])
      }
    }
    let pullRequestMutationService = GitHubPullRequestMutationService(
      executor: executor, coordinator: operationCoordinator,
      readPresentation: { id in
        try GitHubPullRequestPresentationIdentity(
          summary: await service.pullRequest(id), acceptedTargetID: "reconciliation",
          contextGeneration: 0)
      },
      readDetail: service.pullRequestDetail,
      readAuthority: { id in
        let repository = try await service.resolveRepository(id.repositoryID)
        return try await service.mergeAuthority(repository: repository, number: id.number)
      }, runCleanup: cleanupService == nil ? nil : runCleanup)
    let reconciliationService = GitHubMutationReconciliationService(
      coordinator: operationCoordinator, createConsequence: service.createConsequence,
      reconcilePullRequest: { record in
        let result = await pullRequestMutationService.reconcile(record)
        return result.failure == nil ? result.outcome ?? .unresolved : .unresolved
      })
    let restoration = Task { try await operationCoordinator.restoreUnresolved() }
    return GitHubRuntimePersistenceAssembly(
      repositoryStore: repositoryStore, operationCoordinator: operationCoordinator,
      restoration: restoration,
      reconcileUnresolved: { record in
        guard
          let repositoryID = record.workingRepositoryID ?? record.cleanupBindings?.localRepositoryID
        else { return nil }
        // Cleanup can follow, so this takes the repository even when a refresh, which only reads, asks.
        return await GitHubEnvironmentScope.withRepository(
          repositoryID, backend: await backendProvider(repositoryID), fresh: true
        ) {
          await reconciliationService.reconcile(record)
        }
      },
      runCleanup: runCleanup)
  }

  private static func productionReaders(
    service: GitHubService = GitHubService()
  ) -> GitHubRepositoryReaders {
    GitHubRepositoryReaders(
      metadata: { binding in
        let resolved = try await service.resolveRepository(
          at: binding.localRepositoryID.root, candidateHost: binding.repositoryID.host)
        guard resolved.id == binding.repositoryID else {
          throw GitHubServiceError.repositoryUnresolved
        }
        return try GitHubRepositoryMetadata(
          repositoryID: resolved.id, url: resolved.url, defaultBranch: resolved.defaultBranch)
      },
      current: service.currentPullRequest,
      list: service.pullRequests,
      checks: service.checks, checksBatch: service.checksBatch)
  }
}
