import Foundation
import IbudoAppShell
import IbudoCore
import IbudoDiagnostics
import IbudoPaneRuntime
import IbudoServices
import IbudoStorage
import IbudoTerminalRuntime

@MainActor
struct WorkspaceGitRuntimeAssembly {
  let runtimeStore: GitFocusedRepoRuntimeStore
  let refreshCoordinator: GitRefreshCoordinator
  let diffPaneRuntimeDependencies: DiffPaneRuntimeDependencies
  let operationQueue: GitOperationQueue
  let remoteSyncWorkflowCoordinator: GitRemoteSyncWorkflowCoordinator
  let remoteSyncAuthority: GitRemoteSyncAuthorityAcquiring
  let commandRunner: any GitCommandRunning
  let repositoryStore: GitRepositoryStore
  let executions: GitRepositoryExecutionRuntime
}

@MainActor
enum GitRuntimeComposition {
  /// Set by the app at launch. Nil in unhosted tests, where the system notification center aborts.
  static var remoteSyncNotifier: (any GitRemoteSyncNotifying)?
  /// For actions that stay in the repository. Fetch, pull, push and publish use the one above.
  static var notices: ImagePasteNotificationService?

  static func makeWorkspaceAssembly(
    server: ServerGitService?,
    gitCommandRunner: any GitCommandRunning,
    inputs: RuntimeLaunchInputs.Git? = nil,
    workspaceStore: @escaping @MainActor @Sendable () -> WorkspaceStore,
    traceRecorder: RuntimeTraceRecorder,
    activityEventStore: (any ActivityEventSink)? = nil,
    terminalRegistry: TerminalRuntimeRegistry,
    currentTerminalContext: @escaping @MainActor (PaneContentID, WorkspaceTabID)
      -> ResolvedTerminalContextSnapshot?,
    /// The managed SSH session a source pane's previews and diffs read through; the registry's own
    /// unless the caller must vouch for it.
    managedSSHResource: (@MainActor (PaneContentID) -> ServerSSHConnectionResource?)? = nil,
    isCurrent: @escaping @MainActor @Sendable () -> Bool = { true },
    allowsViewerFiles: Bool = true,
    copyText: @escaping DiffPaneRuntimeDependencies.CopyText,
    refreshGitHub: @escaping @MainActor (GitRepositoryID, GitRemoteSyncGitHubRefreshEffect) async -> Void
      = { _, _ in }
  ) -> WorkspaceGitRuntimeAssembly {
    let usesBoundExecution = server != nil
    let repositoryStore = GitRepositoryStore(
      traceRecorder: AsyncServiceTraceRecorder(traceRecorder: traceRecorder)
    )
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
      diagnostics: GitDiagnostics(traceRecorder: traceRecorder), server: server,
      isActive: isCurrent,
      captureRemote: { context in
        let source = try terminalRegistry.captureGitExecution(context: context)
        return .init(
          receipt: source.0,
          transport: GitObservedRemoteTransport(
            transport: source.1, recorder: traceRecorder),
          githubTransport: source.1 as? any GitHubRemoteTransporting,
          watchStarter: source.1 as? any GitRepositoryWatchStarting,
          isCurrent: source.2)
      })
    executions.currentRemoteContext = { paneID in
      guard let owner = workspaceStore().workspace(containingPaneContentID: paneID),
        let tabID = owner.workspaceTabID
      else { return nil }
      return currentTerminalContext(paneID, tabID)
    }
    // A caller-supplied lookup is authoritative: the viewer's owner check must not fall back.
    let resolveSSHResource = managedSSHResource ?? { terminalRegistry.managedSSHResource(for: $0) }
    executions.remoteRootContext = { location in
      let paneID = location.sourcePaneContentID
      guard let owner = workspaceStore().workspace(containingPaneContentID: paneID),
        let tabID = owner.workspaceTabID,
        let resource = resolveSSHResource(paneID)
      else { return nil }
      return terminalRegistry.managedSSHPreviewContext(
        location, resource: resource, workspaceID: owner.workspaceID, tabID: tabID)
    }
    executions.remoteRecoveryContexts = { endpoint in
      workspaceStore().workspaces.flatMap { workspace in
        workspace.tabStore.tabs.flatMap { tab in
          tab.paneContents.compactMap { pane in
            guard let launch = pane.sshTerminalContext?.launchIdentity,
              GitRepositoryEndpoint.ssh(launch) == endpoint
            else { return nil }
            return currentTerminalContext(pane.id, tab.id)
          }
        }
      }
    }
    executions.didRecoverCapturedSource = { paneID, _, sourcePaneID in
      let span = traceRecorder.startSpan(
        name: "git.diff_pane.connection_recovered",
        category: .asyncService,
        attributes: [
          "pane.id": .string(paneID.rawValue),
          "source.pane.id": .string(sourcePaneID.rawValue),
        ])
      span.finish(status: .succeeded)
      try? activityEventStore?.submit(
        ActivityEventDraft(
          category: .git, eventType: "git.diff_pane.connection_recovered", severity: .info,
          status: .succeeded,
          summary: "Remote Diff connection recovered.", attentionState: .none,
          context: ActivityEventContext(
            paneID: paneID, paneKind: .diff,
            scopeType: .pane, scopeID: paneID.rawValue),
          metadata: ["source_pane_id": .string(sourcePaneID.rawValue)]))
    }
    let refreshService = GitRepositoryRefreshService(
      repositoryStore: repositoryStore, commandRunner: gitCommandRunner)
    let mutationService =
      inputs?.mutationService
      ?? GitRepositoryMutationService(
        commandRunner: gitCommandRunner, operationQueue: operationQueue,
        diagnostics: GitDiagnostics(traceRecorder: traceRecorder))
    let stashMutationService =
      inputs?.stashMutationService
      ?? GitStashMutationService(
        commandRunner: gitCommandRunner, operationQueue: operationQueue,
        diagnostics: GitDiagnostics(traceRecorder: traceRecorder)
      )
    let repositoryFiles: any GitRepositoryFiles = server.map { ServerGitRepositoryFiles(server: $0) }
      ?? GitLocalRepositoryFiles(commandRunner: gitCommandRunner)
    let diffService = GitWorkingTreeDiffService(
      commandRunner: gitCommandRunner, untrackedLoader: GitUntrackedDiffLoader(files: repositoryFiles))
    let capturedDiffService = GitCapturedDiffService(commandRunner: gitCommandRunner, files: repositoryFiles)
    let capturedContextResolver = GitRepositoryResolver(commandRunner: gitCommandRunner)
    let refreshDiagnostics = GitRefreshDiagnostics(
      traceRecorder: traceRecorder,
      recordActivity: { activity in
        try? activityEventStore?.submit(
          GitRuntimeComposition.activityDraft(for: activity)
        )
      }
    )
    let coordinatorReference = GitRefreshCoordinatorReference()
    let diffRefreshBridge = DiffPaneSharedRefreshBridge()
    let coordinatedRefresh: GitFocusedRepoCoordinatedRefresh?
    if inputs?.repositoryRefresh == nil {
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
          await diffRefreshBridge.prepareForMutation(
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

    let bindDiffExecution:
      (@MainActor @Sendable (PaneContentID, DiffPaneContext) -> GitRepositoryServiceBundle?)?
    if usesBoundExecution {
      bindDiffExecution = { paneID, context in
        executions.bindCapturedSource(for: context, paneID: paneID)
      }
    } else {
      bindDiffExecution = nil
    }
    let fallbackCapturedDiff: DiffPaneRuntimeDependencies.CapturedDiffAcquisition = {
      try await capturedDiffService.acquire($0)
    }
    let diffPaneRuntimeDependencies = DiffPaneRuntimeDependencies(
      allowsViewerFiles: allowsViewerFiles,
      fileOperationBoundary: { operationID, bundle in
        executions.bindOperation(operationID, bundle: bundle)
      },
      recordRemoteFileMutation: { action, operationID, completion, failureCode in
        var code = failureCode
        if case .failed(let error) = completion?.commandStartedDisposition {
          code = error.diagnosticCode
        }
        try? activityEventStore?.submit(
          ActivityEventDraft(
            category: .git,
            eventType: "git.diff_pane.file_action.\(code == nil ? "succeeded" : "failed")",
            severity: code == nil ? .info : .error, status: code == nil ? .succeeded : .failed,
            summary: code == nil ? "Git file operation completed." : "Git file operation failed.",
            diagnosticCode: code, recovery: code == nil ? nil : .needsUserAction,
            attentionState: code == nil ? .none : .unread,
            context: ActivityEventContext(
              paneID: action.paneContentID, paneKind: .diff,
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
          let draft = NativeDiffMutationActivity.draft(
            for: mutation, paneID: paneID,
            repositoryID: repositoryID, operationID: operationID, completion: completion,
            error: error)
        else { return }
        if case .hunk = mutation {
          traceRecorder.startSpan(
            name: draft.eventType, category: .action,
            attributes: NativeDiffMutationActivity.traceAttributes(for: draft)
          )
          .finish(status: draft.status == .succeeded ? .succeeded : .failed)
        }
        try? activityEventStore?.submit(draft)
      },
      isExecutionStarting: { context in
        guard case .ssh = context.repositoryID.endpoint,
          let owner = workspaceStore().workspace(
            containingPaneContentID: context.sourcePaneContentID),
          let source = owner.tabStore.tabs.lazy.flatMap(\.paneContents).first(where: {
            $0.id == context.sourcePaneContentID
          }),
          let launch = source.sshTerminalContext?.launchIdentity,
          GitRepositoryEndpoint.ssh(launch) == context.repositoryID.endpoint
        else { return false }
        return terminalRegistry.sshStartupProgress(for: context.sourcePaneContentID)?.isRunning
          == true
      },
      executionIsCurrent: { executions.isCurrent($0) },
      operationExecution: { executions.operationBundle(for: $0) },
      resolveExecution: { await executions.resolveCapturedBundle(for: $0) },
      bindExecution: bindDiffExecution,
      refreshStatus: { repoRoot, operationID in
        let outcome = await refreshService.refresh(
          repoRoot: repoRoot,
          slices: [.workingTree],
          operationID: operationID,
          panelMode: "git",
          diffSource: "diff_pane")
        if let error = outcome.error { throw error }
        guard let snapshot = outcome.snapshot else { throw GitWorkingTreeDiffError.commandFailed }
        return snapshot
      },
      acquireDiff: { request in
        try await diffService.acquireMetadata(request)
      },
      acquireCapturedDiff: inputs?.capturedDiffAcquisition ?? fallbackCapturedDiff,
      readRecentHistory: { repoRoot, requestID in
        try await refreshService.recentHistory(repoRoot: repoRoot, requestID: requestID).get()
      },
      readBranches: { repoRoot, requestID in
        try await refreshService.branches(repoRoot: repoRoot, requestID: requestID).get()
      },
      validateCapturedContext: { context in
        let resolution: GitRepositoryResolution
        if let server {
          resolution = await server.resolve(path: context.repoRoot)
        } else {
          resolution = await capturedContextResolver.resolve(
            path: context.repoRoot, requestID: GitRequestID(UUID().uuidString))
        }
        // These say Git could not answer, not that the source is gone.
        if let error = resolution.error,
          [.remoteGitUnavailable, .gitUnavailable, .operationBusy, .timeout].contains(error.code)
        {
          throw error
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
        try await diffService.acquireFiles(request, path: path)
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
          if let stageFile = inputs?.stageFile {
            return try await stageFile(request)
          }
          return try await mutationService.stageFile(
            repoRoot: action.repoRoot,
            file: action.status,
            operationID: operationID,
            requestID: requestID)
        case .unstage:
          if let unstageFile = inputs?.unstageFile {
            return try await unstageFile(request)
          }
          return try await mutationService.unstageFile(
            repoRoot: action.repoRoot,
            file: action.status,
            operationID: operationID,
            requestID: requestID)
        }
      },
      sharedRefreshBridge: diffRefreshBridge,
      reconcileSharedDemands: { demands, catchUp in
        // A hidden pane may never have been told it disappeared.
        await coordinatorReference.coordinator?.reconcileDiffPaneDemands(
          isCurrent() ? demands : [],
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
      copyText: copyText,
      recordFileActionFailure: {
        try? activityEventStore?.submit(
          ActivityEventDraft(
            category: .git,
            eventType: "git.diff_pane.file_action.failed",
            severity: .error,
            status: .failed,
            summary: "A Diff pane file action failed.",
            diagnosticCode: "git_diff_file_action_failed",
            recovery: .retryable,
            attentionState: .unread))
      },
      recordAcquisitionFailure: {
        try? activityEventStore?.submit(
          ActivityEventDraft(
            category: .git,
            eventType: "git.diff_pane.refresh.failed",
            severity: .error,
            status: .failed,
            summary: "A Diff pane refresh failed.",
            diagnosticCode: "git_diff_refresh_failed",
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
        try? activityEventStore?.submit(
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
          name: "git.diff_pane.\(diagnostic.phase.rawValue)",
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

    let fallbackResolver: GitFocusedRepoRuntimeResolver = { path, requestID in
      if let server { return await server.resolve(path: path) }
      return await GitRepositoryResolver().resolve(path: path, requestID: requestID)
    }
    let fallbackCacheLookup: GitFocusedRepoRuntimeCacheLookup = { repositoryID in
      await repositoryStore.model(for: repositoryID)
    }
    let fallbackRefresher: GitFocusedRepoRuntimeRefresher = { request in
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
    }
    let fallbackStageFile: GitFocusedRepoRuntimeFileMutation = { request in
      try await mutationService.stageFile(
        repoRoot: request.repoRoot,
        file: request.file,
        operationID: request.operationID,
        requestID: request.requestID
      )
    }
    let fallbackUnstageFile: GitFocusedRepoRuntimeFileMutation = { request in
      try await mutationService.unstageFile(
        repoRoot: request.repoRoot,
        file: request.file,
        operationID: request.operationID,
        requestID: request.requestID
      )
    }
    let fallbackStageFiles: GitFocusedRepoRuntimeFileBatchMutation = { request in
      try await mutationService.stageFiles(
        repoRoot: request.repoRoot,
        files: request.files,
        operationID: request.operationID,
        requestID: request.requestID
      )
    }
    let fallbackUnstageFiles: GitFocusedRepoRuntimeFileBatchMutation = { request in
      try await mutationService.unstageFiles(
        repoRoot: request.repoRoot,
        files: request.files,
        operationID: request.operationID,
        requestID: request.requestID
      )
    }
    let fallbackStageAll: GitFocusedRepoRuntimeBulkMutation = { request in
      try await mutationService.stageAll(
        repoRoot: request.repoRoot,
        operationID: request.operationID,
        requestID: request.requestID
      )
    }
    let fallbackUnstageAll: GitFocusedRepoRuntimeBulkMutation = { request in
      try await mutationService.unstageAll(
        repoRoot: request.repoRoot,
        operationID: request.operationID,
        requestID: request.requestID
      )
    }
    let fallbackCommit: GitFocusedRepoRuntimeCommitMutation = { request in
      try await mutationService.commit(
        repoRoot: request.repoRoot,
        message: request.message,
        operationID: request.operationID,
        requestID: request.requestID,
        amend: request.amend,
        expectedHead: request.expectedHead, expectedBranch: request.expectedBranch
      )
    }
    let runtimeStore = GitFocusedRepoRuntimeStore(
      resolver: inputs?.focusedRepoResolver ?? fallbackResolver,
      cacheLookup: inputs?.repositoryCacheLookup ?? fallbackCacheLookup,
      refresher: inputs?.repositoryRefresh ?? fallbackRefresher,
      stageFile: inputs?.stageFile ?? fallbackStageFile,
      unstageFile: inputs?.unstageFile ?? fallbackUnstageFile,
      stageFiles: inputs?.stageFiles ?? fallbackStageFiles,
      unstageFiles: inputs?.unstageFiles ?? fallbackUnstageFiles,
      stageAll: inputs?.stageAll ?? fallbackStageAll,
      unstageAll: inputs?.unstageAll ?? fallbackUnstageAll,
      commit: inputs?.commit ?? fallbackCommit,
      stashMutationService: stashMutationService,
      branchMutationService: mutationService,
      traceRecorder: traceRecorder,
      recordActivity: { draft in
        try? activityEventStore?.submit(draft)
      },
      coordinatedRefresh: coordinatedRefresh,
      beginCoordinatedMutation: beginCoordinatedMutation,
      endCoordinatedMutation: endCoordinatedMutation
    )
    if usesBoundExecution { runtimeStore.executionRuntime = executions }
    runtimeStore.allowsViewerFiles = allowsViewerFiles
    runtimeStore.paneRecord = { paneID in
      guard let owner = workspaceStore().workspace(containingPaneContentID: paneID),
        let tab = owner.tabStore.tabs.first(where: { $0.id == owner.workspaceTabID })
      else { return nil }
      return tab.paneContents.first { $0.id == paneID }
    }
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
        if let coordinatedRefresh = inputs?.coordinatedRepositoryRefresh {
          return await coordinatedRefresh(request, repositoryStore)
        }
        if let injectedRefresh = inputs?.repositoryRefresh,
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
          guard isCurrent() else { return }
          coordinatorReference.coordinator?.recordCompletedRefresh(result)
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
          diffRefreshBridge.publish(result, receipts: receipts)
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
      startWatching: { repositoryID, scope in
        if let startWatching = inputs?.watchStarter {
          return await startWatching(repositoryID, scope)
        }
        if case .ssh = repositoryID.endpoint {
          // An SSH repository is followed on its host, through the connection its bundle runs on.
          guard let starter = await MainActor.run(body: { executions.watchStarter(for: repositoryID) })
          else { return FailedGitRepositoryWatchSubscription(diagnosticCode: gitWatchUnavailableCode) }
          return await starter.startWatching(repositoryID, scope: scope)
        }
        if let server { return await server.startWatching(repositoryID, scope: scope) }
        return IdleGitRepositoryWatchSubscription()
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
      refreshGitHub: refreshGitHub,
      projectionChanged: { repositoryID, projection in
        runtimeStore.publishRemoteSync(
          repositoryID: repositoryID, projection: projection)
      },
      activityRecorder: GitRemoteSyncActivityRecorder(
        store: activityEventStore,
        traceRecorder: traceRecorder),
      notifier: remoteSyncNotifier,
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
        localHeadChanged: currentHeadObjectID(before) != currentHeadObjectID(after),
        snapshot: after?.currentSnapshot)
    }

    return WorkspaceGitRuntimeAssembly(
      runtimeStore: runtimeStore, refreshCoordinator: refreshCoordinator,
      diffPaneRuntimeDependencies: diffPaneRuntimeDependencies, operationQueue: operationQueue,
      remoteSyncWorkflowCoordinator: remoteSyncWorkflowCoordinator,
      remoteSyncAuthority: remoteSyncAuthority, commandRunner: gitCommandRunner,
      repositoryStore: repositoryStore, executions: executions)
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
    let diffReceipts = receipts.compactMap {
      receipt -> GitDiffPaneRefreshReceipt? in
      guard case .diffPane(let changes) = receipt else { return nil }
      return changes
    }.sorted { $0.paneContentID.rawValue < $1.paneContentID.rawValue }
    if let changes = diffReceipts.first {
      return ActivityEventContext(
        paneID: changes.paneContentID,
        paneKind: .diff,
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

extension DiffPaneRuntimeDiagnostic {
  fileprivate var traceAttributes: [String: RuntimeTraceAttributeValue] {
    var attributes: [String: RuntimeTraceAttributeValue] = [
      "pane.id": .string(paneID),
      "repository.identity": .string(repositoryIdentity),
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

/// Fallback for tests that set runtime seams without a watch starter and no server; production
/// always has a server. Starts fine and yields nothing until stopped.
private struct IdleGitRepositoryWatchSubscription: GitRepositoryWatchSubscription {
  let items: AsyncStream<GitRepositoryWatchItem>
  let startOutcome = GitRepositoryWatchStartOutcome.started(at: Date())
  private let continuation: AsyncStream<GitRepositoryWatchItem>.Continuation

  init() {
    (items, continuation) = AsyncStream.makeStream()
  }

  func stop() { continuation.finish() }
}
