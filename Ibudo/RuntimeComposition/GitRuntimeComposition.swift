import Foundation
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoTerminalRuntime

@MainActor
struct GitRuntimeAssembly {
  let runtimeStore: GitFocusedRepoRuntimeStore
  let refreshCoordinator: GitRefreshCoordinator
  let changesRuntimeDependencies: ChangesPaneRuntimeDependencies
  let github: GitHubRuntimePersistenceAssembly
  let operationQueue: GitOperationQueue
  let remoteSyncWorkflowCoordinator: GitRemoteSyncWorkflowCoordinator
  let remoteSyncAuthority: GitRemoteSyncAuthorityAcquiring
  let githubHTTPExecutor: any GitHubHTTPExecuting
  let githubBackendProvider: GitHubBackendProvider
  let gitCommandRunner: any GitCommandRunning
}

@MainActor
enum GitRuntimeComposition {
  static func makeAssembly(
    inputs: RuntimeLaunchInputs.Git,
    presentation: RuntimeLaunchInputs.Presentation,
    foundation: RuntimeLaunchFoundationAssembly,
    terminalRegistry: TerminalRuntimeRegistry? = nil
  ) -> GitRuntimeAssembly {
    let usesBoundExecution =
      inputs.focusedRepoResolver == nil
      && inputs.mutationService == nil && inputs.stashMutationService == nil
      && inputs.repositoryRefresh == nil && inputs.capturedDiffAcquisition == nil
      && inputs.stageFile == nil && inputs.unstageFile == nil
      && inputs.stageFiles == nil && inputs.unstageFiles == nil
      && inputs.stageAll == nil && inputs.unstageAll == nil && inputs.commit == nil
    let repositoryStore = GitRepositoryStore(
      traceRecorder: AsyncServiceTraceRecorder(traceRecorder: foundation.traceRecorder)
    )
    let server =
      usesBoundExecution
      ? ServerGitService(
        client: ServerServiceClient(
          transport: UnixServerServiceTransport(socketPath: LocalTerminalServer.socketPath))) : nil
    if let server, !LocalTerminalServer.isRunningUnderXCTest {
      LocalServerStartup.shared.didRestart.append { [weak server] in server?.forgetServer() }
    }
    let gitCommandRunner: any GitCommandRunning =
      server.map { ServerGitCommandRunner(server: $0) }
      ?? GitProcessCommandRunner()
    let githubGitRunner = GitHubRoutingGitRunner(local: gitCommandRunner)
    let operationScope: GitOperationQueue.OperationScope?
    if let server {
      operationScope = { context, operation in
        try await server.operation(context, execute: operation)
      }
    } else {
      operationScope = nil
    }
    let operationQueue = GitOperationQueue(
      repositoryStore: repositoryStore, operationScope: operationScope)
    let executions = GitRepositoryExecutionRuntime(
      repositoryStore: repositoryStore, operationQueue: operationQueue,
      diagnostics: GitDiagnostics(traceRecorder: foundation.traceRecorder), server: server,
      captureRemote: { context in
        guard let terminalRegistry else { throw GitRemoteTransportError.unavailable }
        let source = try terminalRegistry.captureGitExecution(context: context)
        return .init(
          receipt: source.0,
          transport: GitObservedRemoteTransport(
            transport: source.1, recorder: foundation.traceRecorder),
          githubTransport: source.1 as? any GitHubRemoteTransporting,
          isCurrent: source.2)
      })
    executions.currentRemoteContext = { paneID in
      guard let owner = foundation.workspaceStore().workspace(containingPaneContentID: paneID),
        let tabID = owner.workspaceTabID
      else { return nil }
      return foundation.runtimeReference.runtime?.refreshedTerminalLikeContext(
        paneID: paneID, tabID: tabID)?.resolvedTerminalContext
    }
    executions.remoteRecoveryContexts = { endpoint in
      foundation.workspaceStore().workspaces.flatMap { workspace in
        workspace.tabStore.tabs.flatMap { tab in
          tab.paneContents.compactMap { pane in
            guard let launch = pane.sshTerminalContext?.launchIdentity,
              GitRepositoryEndpoint.ssh(launch) == endpoint
            else { return nil }
            return foundation.runtimeReference.runtime?.refreshedTerminalLikeContext(
              paneID: pane.id, tabID: tab.id)?.resolvedTerminalContext
          }
        }
      }
    }
    executions.didRecoverCapturedSource = { paneID, _, sourcePaneID in
      let span = foundation.traceRecorder.startSpan(
        name: "git.changes_pane.connection_recovered",
        category: .asyncService,
        attributes: [
          "pane.id": .string(paneID.rawValue),
          "source.pane.id": .string(sourcePaneID.rawValue),
        ])
      span.finish(status: .succeeded)
      _ = try? foundation.activityEventStore.append(
        ActivityEventDraft(
          category: .git, eventType: "git.changes_pane.connection_recovered", severity: .info,
          status: .succeeded,
          summary: "Remote Changes connection recovered.", attentionState: .none,
          context: ActivityEventContext(
            paneID: paneID, paneKind: .changes,
            scopeType: .pane, scopeID: paneID.rawValue),
          metadata: ["source_pane_id": .string(sourcePaneID.rawValue)]))
    }
    let refreshService = GitRepositoryRefreshService(
      repositoryStore: repositoryStore, commandRunner: gitCommandRunner)
    let mutationService =
      inputs.mutationService
      ?? GitRepositoryMutationService(
        commandRunner: gitCommandRunner, operationQueue: operationQueue,
        diagnostics: GitDiagnostics(traceRecorder: foundation.traceRecorder))
    let cleanupLocalAdapter = GitHubMergeCleanupLocalAdapter(
      mutationService: inputs.mutationService
        ?? GitRepositoryMutationService(
          commandRunner: githubGitRunner, operationQueue: operationQueue,
          diagnostics: GitDiagnostics(traceRecorder: foundation.traceRecorder)),
      validate: { binding in
        await validateCleanupBinding(
          binding,
          refreshService: GitRepositoryRefreshService(
            repositoryStore: repositoryStore, commandRunner: githubGitRunner))
      })
    let githubExecutor = GitHubRoutingHTTPExecutor(local: inputs.githubHTTPExecutor)
    let githubBackendProvider: GitHubBackendProvider = { repositoryID in
      await executions.githubBackend(for: repositoryID)
    }
    let github = GitHubRuntimePersistenceComposition.makeAssembly(
      inputs.githubPersistence, executor: githubExecutor, gitRunner: githubGitRunner,
      backendProvider: githubBackendProvider,
      cleanupLocalAdapter: cleanupLocalAdapter)
    let stashMutationService =
      inputs.stashMutationService
      ?? GitStashMutationService(
        commandRunner: gitCommandRunner, operationQueue: operationQueue,
        diagnostics: GitDiagnostics(traceRecorder: foundation.traceRecorder)
      )
    let diffService = GitChangesDiffService(
      commandRunner: gitCommandRunner,
      untrackedLoader: GitUntrackedDiffLoader(
        files: server.map { ServerGitRepositoryFiles(server: $0) }
          ?? GitLocalRepositoryFiles(commandRunner: gitCommandRunner)))
    let capturedDiffService = GitCapturedDiffService(commandRunner: gitCommandRunner)
    let capturedContextResolver = GitRepositoryResolver(commandRunner: gitCommandRunner)
    let traceRecorder = foundation.traceRecorder
    let refreshDiagnostics = GitRefreshDiagnostics(
      traceRecorder: traceRecorder,
      recordActivity: { activity in
        _ = try? foundation.activityEventStore.append(
          GitRuntimeComposition.activityDraft(for: activity)
        )
      }
    )
    let coordinatorReference = GitRefreshCoordinatorReference()
    let changesRefreshBridge = ChangesPaneSharedRefreshBridge()
    let coordinatedRefresh: GitFocusedRepoCoordinatedRefresh?
    if inputs.repositoryRefresh == nil {
      coordinatedRefresh = { repositoryID, effect, originatingReceipt, onResolvedSlices in
        guard let coordinator = coordinatorReference.coordinator else { return .unavailable }
        let materializedSlices = await repositoryStore.materializedSlices(for: repositoryID)
        let slices = effect.requestedSlices(materializedSlices: materializedSlices)
        let resolvedEffect = GitRepositoryRefreshEffect(
          repositorySlices: slices,
          invalidatedSlices: effect.invalidatedSlices,
          invalidatesActiveDiffs: effect.invalidatesActiveDiffs,
          operationIDs: effect.operationIDs,
          operationFamilies: effect.operationFamilies,
          triggers: effect.triggers,
          eventCount: effect.eventCount,
          requestCount: effect.requestCount
        )
        onResolvedSlices(slices)
        let before = await repositoryStore.model(for: repositoryID)
        if resolvedEffect.triggers.contains(.mutation),
          resolvedEffect.repositorySlices.contains(.workingTree)
        {
          await changesRefreshBridge.prepareForMutation(
            repositoryID: repositoryID,
            effect: resolvedEffect
          )
        }
        await coordinator.submitImmediate(
          repositoryID: repositoryID,
          effect: resolvedEffect,
          originatingReceipt: originatingReceipt
        )
        if let originatingReceipt,
          coordinator.publishableReceipts(
            [.sidebar(originatingReceipt)],
            repositoryID: repositoryID
          ).isEmpty
        {
          return .superseded
        }
        var after = await repositoryStore.model(for: repositoryID)
        var remainingSlices = unreconciledSlices(
          slices,
          before: before,
          after: after
        )
        if resolvedEffect.triggers.contains(.mutation),
          resolvedEffect.operationIDs.isEmpty == false,
          remainingSlices.isEmpty == false
        {
          await coordinator.submitImmediate(
            repositoryID: repositoryID,
            effect: GitRepositoryRefreshEffect(
              repositorySlices: remainingSlices,
              invalidatedSlices: resolvedEffect.invalidatedSlices.intersection(
                remainingSlices
              ),
              invalidatesActiveDiffs: resolvedEffect.invalidatesActiveDiffs
                && remainingSlices.contains(.workingTree),
              operationIDs: resolvedEffect.operationIDs,
              operationFamilies: resolvedEffect.operationFamilies,
              triggers: resolvedEffect.triggers,
              requestCount: 1
            ),
            originatingReceipt: originatingReceipt
          )
          if let originatingReceipt,
            coordinator.publishableReceipts(
              [.sidebar(originatingReceipt)],
              repositoryID: repositoryID
            ).isEmpty
          {
            return .superseded
          }
          after = await repositoryStore.model(for: repositoryID)
          remainingSlices = unreconciledSlices(
            slices,
            before: before,
            after: after
          )
        }
        return GitFocusedRepoRefreshAcceptance(
          accepted: remainingSlices.isEmpty,
          diagnosticCode: remainingSlices.isEmpty ? nil : "git_refresh_not_accepted"
        )
      }
    } else {
      coordinatedRefresh = nil
    }
    let beginCoordinatedMutation: GitFocusedRepoCoordinatedMutationBoundary?
    let endCoordinatedMutation: GitFocusedRepoCoordinatedMutationBoundary?
    if coordinatedRefresh != nil {
      beginCoordinatedMutation = { repositoryID, operationID in
        await coordinatorReference.coordinator?.beginMutation(
          repositoryID: repositoryID,
          operationID: operationID
        )
      }
      endCoordinatedMutation = { repositoryID, operationID in
        await coordinatorReference.coordinator?.endMutation(
          repositoryID: repositoryID,
          operationID: operationID
        )
      }
    } else {
      beginCoordinatedMutation = nil
      endCoordinatedMutation = nil
    }

    let bindChangesExecution:
      (@MainActor @Sendable (PaneContentID, ChangesPaneContext) -> GitRepositoryServiceBundle?)?
    if usesBoundExecution {
      bindChangesExecution = { paneID, context in
        executions.bindCapturedSource(for: context, paneID: paneID)
      }
    } else {
      bindChangesExecution = nil
    }
    let changesRuntimeDependencies = ChangesPaneRuntimeDependencies(
      fileOperationBoundary: { operationID, bundle in
        executions.bindOperation(operationID, bundle: bundle)
      },
      recordRemoteFileMutation: { action, operationID, completion, failureCode in
        var code = failureCode
        if case .failed(let error) = completion?.commandStartedDisposition {
          code = error.diagnosticCode
        }
        _ = try? foundation.activityEventStore.append(
          ActivityEventDraft(
            category: .git,
            eventType: "git.changes_pane.file_action.\(code == nil ? "succeeded" : "failed")",
            severity: code == nil ? .info : .error, status: code == nil ? .succeeded : .failed,
            summary: code == nil ? "Git file operation completed." : "Git file operation failed.",
            diagnosticCode: code, recovery: code == nil ? nil : .needsUserAction,
            attentionState: code == nil ? .none : .unread,
            context: ActivityEventContext(
              paneID: action.paneContentID, paneKind: .changes,
              scopeType: .pane, scopeID: action.paneContentID.rawValue),
            metadata: [
              "operation_id": .string(operationID.rawValue),
              "command_start_observed": .bool(
                completion?.commandStartObserved ?? (completion != nil)),
              "outcome_uncertain": .bool(completion?.outcomeUncertain ?? false),
            ]))
      },
      recordNativeMutationOutcome: {
        mutation, paneID, repositoryID, operationID, completion, error in
        guard
          let draft = NativeChangesMutationActivity.draft(
            for: mutation, paneID: paneID,
            repositoryID: repositoryID, operationID: operationID, completion: completion,
            error: error)
        else { return }
        if case .hunk = mutation {
          foundation.traceRecorder.startSpan(
            name: draft.eventType, category: .action,
            attributes: NativeChangesMutationActivity.traceAttributes(for: draft)
          )
          .finish(status: draft.status == .succeeded ? .succeeded : .failed)
        }
        _ = try? foundation.activityEventStore.append(draft)
      },
      isExecutionStarting: { context in
        guard case .ssh = context.repositoryID.endpoint,
          let owner = foundation.workspaceStore().workspace(
            containingPaneContentID: context.sourcePaneContentID),
          let source = owner.tabStore.tabs.lazy.flatMap(\.paneContents).first(where: {
            $0.id == context.sourcePaneContentID
          }),
          let launch = source.sshTerminalContext?.launchIdentity,
          GitRepositoryEndpoint.ssh(launch) == context.repositoryID.endpoint
        else { return false }
        return terminalRegistry?.sshStartupProgress(for: context.sourcePaneContentID)?.isRunning
          == true
      },
      executionIsCurrent: { executions.isCurrent($0) },
      operationExecution: { executions.operationBundle(for: $0) },
      resolveExecution: { await executions.resolveCapturedBundle(for: $0) },
      bindExecution: bindChangesExecution,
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
      acquireCapturedDiff: inputs.capturedDiffAcquisition
        ?? { request in try await capturedDiffService.acquire(request) },
      validateCapturedContext: { context in
        let resolution: GitRepositoryResolution
        if let server {
          resolution = await server.resolve(path: context.repoRoot)
        } else {
          resolution = await capturedContextResolver.resolve(
            path: context.repoRoot, requestID: GitRequestID(UUID().uuidString))
        }
        return resolution.availability.state == .available
          && resolution.repositoryID == context.repositoryID
          && resolution.repoRoot == context.repoRoot
      },
      resolveCurrentStashEntry: { repoRoot, objectID, requestID in
        try await capturedDiffService.currentStashEntry(
          repoRoot: repoRoot,
          objectID: objectID,
          requestID: requestID
        )
      },
      acquireFileDiff: { request, path in
        try await diffService.acquireFile(request, path: path)
      },
      mutateFile: { action, operationID, requestID in
        let request = GitFocusedRepoRuntimeFileMutationRequest(
          repoRoot: action.repoRoot,
          file: action.status,
          operationID: operationID,
          requestID: requestID
        )
        switch action.operation {
        case .stage:
          if let stageFile = inputs.stageFile {
            return try await stageFile(request)
          }
          return try await mutationService.stageFile(
            repoRoot: action.repoRoot,
            file: action.status,
            operationID: operationID,
            requestID: requestID)
        case .unstage:
          if let unstageFile = inputs.unstageFile {
            return try await unstageFile(request)
          }
          return try await mutationService.unstageFile(
            repoRoot: action.repoRoot,
            file: action.status,
            operationID: operationID,
            requestID: requestID)
        }
      },
      sharedRefreshBridge: changesRefreshBridge,
      reconcileSharedDemands: { demands, catchUp in
        await coordinatorReference.coordinator?.reconcileChangesPaneDemands(
          demands,
          catchUp: catchUp
        )
      },
      submitSharedRefresh: { repositoryID, effect, receipts in
        await coordinatorReference.coordinator?.submitImmediate(
          repositoryID: repositoryID,
          effect: effect,
          consumerReceipts: receipts
        )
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
      recordCapturedUserRead: { outcome in
        var attributes: [String: RuntimeTraceAttributeValue] = [
          "repository.identity": .string(outcome.intent.repositoryIdentity),
          "surface.receipt": .string(outcome.intent.surfaceReceipt),
          "source.kind": .string(outcome.intent.sourceKind),
          "opaque_source.fingerprint": .string(outcome.intent.opaqueSourceFingerprint),
          "operation.family": .string("read"),
          "request.id": .string(outcome.requestID.rawValue),
          "context.generation": .number(Double(outcome.intent.contextGeneration)),
          "duration.ms": .number(outcome.durationMilliseconds),
          "result": .string(outcome.result.rawValue),
        ]
        if let diagnosticCode = outcome.diagnosticCode {
          attributes["diagnostic.code"] = .string(diagnosticCode)
        }
        let span = traceRecorder.startSpan(
          name: "git.captured_read.\(outcome.result.rawValue)",
          category: .action,
          attributes: attributes
        )
        switch outcome.result {
        case .succeeded:
          span.finish(status: .succeeded)
        case .failed:
          span.finish(status: .failed)
        case .cancelled:
          span.cancel()
          return
        }
        let succeeded = outcome.result == .succeeded
        _ = try? foundation.activityEventStore.append(
          ActivityEventDraft(
            category: .git,
            eventType: "\(outcome.intent.actionID.rawValue).\(succeeded ? "succeeded" : "failed")",
            severity: succeeded ? .info : .error,
            status: succeeded ? .succeeded : .failed,
            summary: succeeded ? "Git diff loaded." : "Git diff could not be loaded.",
            actionID: outcome.intent.actionID,
            diagnosticCode: outcome.diagnosticCode,
            recovery: succeeded ? nil : .retryable,
            attentionState: succeeded ? .none : .unread,
            context: ActivityEventContext(
              workspaceID: outcome.intent.workspaceID,
              workspaceTabID: outcome.intent.workspaceTabID,
              paneID: outcome.intent.sourcePaneContentID,
              scopeType: .pane,
              scopeID: outcome.intent.surfaceReceipt
            ),
            metadata: [
              "repository_identity": .string(outcome.intent.repositoryIdentity),
              "surface_receipt": .string(outcome.intent.surfaceReceipt),
              "source_kind": .string(outcome.intent.sourceKind),
              "opaque_source_fingerprint": .string(
                outcome.intent.opaqueSourceFingerprint),
              "operation_family": .string("read"),
              "request_id": .string(outcome.requestID.rawValue),
              "context_generation": .number(Double(outcome.intent.contextGeneration)),
              "duration_ms": .number(outcome.durationMilliseconds),
              "result": .string(outcome.result.rawValue),
            ]
          )
        )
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

    let runtimeStore = GitFocusedRepoRuntimeStore(
      resolver: inputs.focusedRepoResolver
        ?? { path, requestID in
          if let server { return await server.resolve(path: path) }
          return await GitRepositoryResolver().resolve(path: path, requestID: requestID)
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
            requestID: request.requestID,
            amend: request.amend,
            expectedHead: request.expectedHead, expectedBranch: request.expectedBranch
          )
        },
      stashMutationService: stashMutationService,
      branchMutationService: mutationService,
      traceRecorder: foundation.traceRecorder,
      recordActivity: { draft in
        _ = try? foundation.activityEventStore.append(draft)
      },
      coordinatedRefresh: coordinatedRefresh,
      beginCoordinatedMutation: beginCoordinatedMutation,
      endCoordinatedMutation: endCoordinatedMutation
    )
    if usesBoundExecution { runtimeStore.executionRuntime = executions }
    executions.contextGeneration = { repositoryID in
      await MainActor.run { runtimeStore.currentRemoteSyncContextGeneration(for: repositoryID) }
    }
    executions.executionContextMatches = { context, repositoryID in
      await MainActor.run {
        runtimeStore.matchesRemoteSyncExecutionContext(context, repositoryID: repositoryID)
      }
    }
    let coalescer = GitRefreshCoalescer(
      repositoryStore: repositoryStore,
      allowsWatcherBranch: { repositoryID in
        await MainActor.run {
          coordinatorReference.coordinator?.allowsWatcherBranchAcquisition(repositoryID) ?? false
        }
      },
      acquire: { request in
        if let coordinatedRefresh = inputs.coordinatedRepositoryRefresh {
          return await coordinatedRefresh(request, repositoryStore)
        }
        if let injectedRefresh = inputs.repositoryRefresh,
          let sidebarReceipt = request.consumerReceipts.compactMap({
            receipt -> GitSidebarRefreshReceipt? in
            guard case .sidebar(let sidebar) = receipt else { return nil }
            return sidebar
          }).first
        {
          return await injectedRefresh(
            GitFocusedRepoRuntimeRefreshRequest(
              repoRoot: request.acquisition.repositoryID.root,
              slices: request.requestedSlices,
              operationID: request.effect.operationIDs.count == 1
                ? request.effect.operationIDs.first : nil,
              workspaceID: sidebarReceipt.workspaceID,
              workspaceTabID: sidebarReceipt.workspaceTabID,
              sourcePaneContentID: sidebarReceipt.sourcePaneContentID,
              panelMode: .git,
              diffSource: nil
            )
          )
        }
        if let bundle = await executions.bundle(for: request) {
          let outcome = await executions.refresh(request, using: bundle)
          return GitRepositoryRefreshOutcome(
            request: outcome.request, snapshot: outcome.snapshot,
            model: outcome.model, error: outcome.error, executionReceipt: bundle.receipt,
            successfulSlices: outcome.successfulSlices)
        }
        if server != nil || request.acquisition.repositoryID.endpoint != .local
          || request.effect.triggers.contains(.discovery)
        {
          return await executions.unavailableRefresh(for: request)
        }
        return await refreshService.refresh(request: request)
      },
      didComplete: { result in
        await MainActor.run {
          executions.publishRepositoryStatus(result)
          let receipts =
            coordinatorReference.coordinator?.publishableReceipts(
              result.request.consumerReceipts,
              repositoryID: result.request.acquisition.repositoryID
            ) ?? []
          runtimeStore.publishCoordinatedRefresh(
            result,
            consumerReceipts: receipts
          )
          changesRefreshBridge.publish(result, receipts: receipts)
        }
      },
      lifecycle: { diagnostic in
        await refreshDiagnostics.recordRefreshLifecycle(diagnostic)
      },
      classifyTerminal: { result in
        await MainActor.run {
          coordinatorReference.coordinator?.terminalReceiptPartition(
            result.request.consumerReceipts,
            repositoryID: result.request.acquisition.repositoryID
          )
            ?? GitRefreshTerminalReceiptPartition(
              currentReceipts: [],
              staleReceipts: result.request.consumerReceipts,
              staleReason: "refresh_coordinator_unavailable"
            )
        }
      }
    )
    if usesBoundExecution {
      executions.repositoryStatuses.refresh = { [weak executions, weak coalescer] repositoryID in
        guard let coalescer, executions?.repositoryStatuses.contains(repositoryID) == true else {
          return
        }
        await coalescer.submit(
          repositoryID: repositoryID,
          effect: GitRepositoryRefreshEffect(
            repositorySlices: [.branch, .workingTree],
            triggers: [.discovery], requestCount: 1))
        await coalescer.drain(repositoryID: repositoryID)
      }
    }
    let refreshCoordinator = GitRefreshCoordinator(
      resolveLayout: { repositoryID, requestID in
        if let resolveLayout = inputs.watchLayoutResolver {
          return try await resolveLayout(repositoryID, requestID)
        }
        return try await GitRepositoryWatchLayoutResolver(commandRunner: gitCommandRunner).resolve(
          repositoryID: repositoryID,
          requestID: requestID
        )
      },
      startWatching: { layout in
        if let startWatching = inputs.watchStarter {
          return await startWatching(layout)
        }
        if let server { return await server.startWatching(layout) }
        return await GitRepositoryWatchService().startWatching(layout)
      },
      submit: { repositoryID, effect, receipts in
        if effect.triggers.contains(.context) {
          await MainActor.run {
            runtimeStore.setCoordinatedRefreshActivity(
              true, consumerReceipts: receipts, slices: effect.repositorySlices)
          }
        }
        await coalescer.submit(
          repositoryID: repositoryID,
          effect: effect,
          consumerReceipts: receipts
        )
        if effect.triggers != [.watcher] {
          await coalescer.drain(repositoryID: repositoryID)
        }
        if effect.triggers.contains(.context) {
          await MainActor.run {
            runtimeStore.setCoordinatedRefreshActivity(
              false, consumerReceipts: receipts, slices: effect.repositorySlices)
          }
        }
      },
      removeAllDemand: { repositoryID in
        await coalescer.removeAllDemand(repositoryID: repositoryID)
        await coalescer.drain(repositoryID: repositoryID)
      },
      beginMutationGate: { repositoryID, operationID in
        await coalescer.beginMutation(
          repositoryID: repositoryID,
          operationID: operationID
        )
      },
      endMutationGate: { repositoryID, operationID in
        await coalescer.endMutation(
          repositoryID: repositoryID,
          operationID: operationID
        )
      },
      diagnostics: refreshDiagnostics
    )
    coordinatorReference.coordinator = refreshCoordinator

    let remoteSyncAuthority = GitRemoteSyncAuthorityService(
      commandRunner: gitCommandRunner)
    let remoteSyncService = GitRemoteSyncService(
      commandRunner: gitCommandRunner,
      operationQueue: operationQueue,
      authorityAcquirer: remoteSyncAuthority,
      contextGeneration: { repositoryID in
        await MainActor.run {
          runtimeStore.currentRemoteSyncContextGeneration(for: repositoryID)
        }
      },
      executionContextMatches: { executionContext, repositoryID in
        await MainActor.run {
          runtimeStore.matchesRemoteSyncExecutionContext(
            executionContext, repositoryID: repositoryID)
        }
      })
    let remoteSyncWorkflowCoordinator = GitRemoteSyncWorkflowCoordinator(
      service: remoteSyncService,
      currentGeneration: { repositoryID in
        runtimeStore.currentRemoteSyncContextGeneration(for: repositoryID)
      },
      refresh: { _, _ in .acceptedUnchanged },
      refreshGitHub: { repositoryID, effect in
        await foundation.runtimeReference.runtime?.gitHubWorkflowCoordinator
          .refreshAfterGitRemoteSync(
            localRepositoryID: repositoryID, effect: effect)
      },
      projectionChanged: { repositoryID, projection in
        runtimeStore.publishRemoteSync(
          repositoryID: repositoryID, projection: projection)
      },
      activityRecorder: GitRemoteSyncActivityRecorder(
        store: foundation.activityEventStore,
        traceRecorder: foundation.traceRecorder),
      clearProjections: {
        runtimeStore.clearRemoteSyncProjections()
      })

    remoteSyncWorkflowCoordinator.refreshWithOperation = {
      repositoryID, remoteEffect, operationID in
      let before = await repositoryStore.model(for: repositoryID)
      let effect = GitRepositoryRefreshEffect(
        repositorySlices: remoteEffect.repositorySlices,
        invalidatedSlices: remoteEffect.invalidatesActiveWorkingTreeDiffs
          ? [.workingTree] : [],
        invalidatesActiveDiffs: remoteEffect.invalidatesActiveWorkingTreeDiffs,
        operationIDs: [operationID],
        operationFamilies: [.remote],
        triggers: [.mutation],
        requestCount: 1)
      await refreshCoordinator.submitImmediate(
        repositoryID: repositoryID, effect: effect)
      let after = await repositoryStore.model(for: repositoryID)
      let remaining = unreconciledSlices(
        remoteEffect.repositorySlices, before: before, after: after)
      return GitRemoteSyncRefreshAcceptance(
        accepted: remaining.isEmpty,
        localHeadChanged: currentHeadObjectID(before) != currentHeadObjectID(after))
    }

    return GitRuntimeAssembly(
      runtimeStore: runtimeStore,
      refreshCoordinator: refreshCoordinator,
      changesRuntimeDependencies: changesRuntimeDependencies,
      github: github, operationQueue: operationQueue,
      remoteSyncWorkflowCoordinator: remoteSyncWorkflowCoordinator,
      remoteSyncAuthority: remoteSyncAuthority,
      githubHTTPExecutor: githubExecutor,
      githubBackendProvider: githubBackendProvider,
      gitCommandRunner: githubGitRunner
    )
  }

  private static func currentHeadObjectID(
    _ model: GitRepositoryStoreModel?
  ) -> GitObjectID? {
    model?.currentSnapshot.branches.first {
      $0.kind == .local && $0.isCurrent
    }?.objectID
  }

  private static func unreconciledSlices(
    _ slices: Set<GitRepositoryRefreshSlice>,
    before: GitRepositoryStoreModel?,
    after: GitRepositoryStoreModel?
  ) -> Set<GitRepositoryRefreshSlice> {
    guard let after else { return slices }
    return Set(
      slices.filter { slice in
        let previousGeneration = before?.refreshState(for: slice).refreshGeneration ?? -1
        let current = after.refreshState(for: slice)
        return current.refreshGeneration <= previousGeneration
          || current.lastError != nil
          || after.invalidatedSlices.contains(slice)
      }
    )
  }

  private static func validateCleanupBinding(
    _ binding: GitHubMergeCleanupStepBinding,
    refreshService: GitRepositoryRefreshService
  ) async -> Bool {
    let repositoryID: GitRepositoryID
    let target: GitHubLocalRefIdentity
    switch binding {
    case .switchBranch(let repository, let switchTarget, _):
      repositoryID = repository
      target = switchTarget
    case .deleteLocalHead(let repository, let head):
      repositoryID = repository
      target = head
    case .deleteRemoteHead:
      return false
    }
    let outcome = await refreshService.refresh(
      repoRoot: repositoryID.root, slices: [.branch])
    guard outcome.error == nil, let snapshot = outcome.snapshot else { return false }
    return snapshot.branches.contains {
      $0.kind == .local && $0.fullRefName == target.fullRef
        && $0.objectID == target.objectID
    }
  }

  nonisolated private static func activityDraft(
    for failure: GitRefreshFailureActivity
  ) -> ActivityEventDraft {
    let isWatcher = failure.kind == .watcher
    return ActivityEventDraft(
      category: .git,
      eventType: isWatcher ? "git.watch.failed" : "git.refresh.automatic.failed",
      severity: .error,
      status: .failed,
      summary: isWatcher
        ? "Git file watching is unavailable."
        : "Automatic Git refresh failed.",
      diagnosticCode: failure.diagnosticCode,
      recovery: .retryable,
      attentionState: .unread,
      context: activityContext(for: failure.consumerReceipts),
      metadata: ["failure_kind": .string(failure.kind.rawValue)]
    )
  }

  nonisolated private static func activityContext(
    for receipts: Set<GitRefreshConsumerReceipt>
  ) -> ActivityEventContext {
    let sidebarReceipts = receipts.compactMap {
      receipt -> GitSidebarRefreshReceipt? in
      guard case .sidebar(let sidebar) = receipt else { return nil }
      return sidebar
    }.sorted { $0.workspaceTabID.rawValue < $1.workspaceTabID.rawValue }
    if let sidebar = sidebarReceipts.first {
      return ActivityEventContext(
        workspaceID: sidebar.workspaceID,
        workspaceTabID: sidebar.workspaceTabID,
        paneID: sidebar.sourcePaneContentID,
        scopeType: .panel,
        scopeID: PanelModeID.git.rawValue
      )
    }
    let changesReceipts = receipts.compactMap {
      receipt -> GitChangesPaneRefreshReceipt? in
      guard case .changesPane(let changes) = receipt else { return nil }
      return changes
    }.sorted { $0.paneContentID.rawValue < $1.paneContentID.rawValue }
    if let changes = changesReceipts.first {
      return ActivityEventContext(
        paneID: changes.paneContentID,
        paneKind: .changes,
        scopeType: .pane,
        scopeID: changes.paneContentID.rawValue
      )
    }
    return ActivityEventContext(scopeType: .repo)
  }
}

@MainActor
private final class GitRefreshCoordinatorReference {
  weak var coordinator: GitRefreshCoordinator?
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
    if let fileIdentity { attributes["file.identity"] = .string(fileIdentity) }
    if let operationFamily {
      attributes["operation.family"] = .string(operationFamily.rawValue)
    }
    if let diagnosticCode {
      attributes["diagnostic.code"] = .string(diagnosticCode)
    }
    return attributes
  }
}
