import Foundation
import IbudoBrowserRuntime
import IbudoCommands
import IbudoCore
import IbudoDiagnostics
import IbudoServices
import IbudoStorage
import XCTest

@testable import IbudoAppShell

@MainActor
final class RuntimeLaunchBootstrapGitHubTests: XCTestCase {
  func testRuntimeRegistersOnlyStableGitHubActions() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: try StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in })

    XCTAssertEqual(
      runtime.actionDispatcher.registry.allDescriptors().map(\.id).filter {
        $0.rawValue.hasPrefix("github.")
      },
      [
        "github.refresh_pull_requests",
        "github.open_create_pull_request_modal",
        "github.create_pull_request",
        "github.open_pull_request",
        "github.checkout_pull_request",
        "github.close_pull_request",
        "github.open_merge_pull_request_modal",
        "github.merge_pull_request",
      ])
  }

  func testRuntimeInstallsEveryProductionGitHubWorkflowHook() throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: try StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in })

    XCTAssertEqual(
      runtime.gitHubWorkflowCoordinator.installedWorkflowRoutesForTesting,
      Set(GitHubWorkflowCoordinator.WorkflowHooks.Route.allCases))
  }

  func testRemoteContextRejectsEveryGitHubActionBeforeRuntimeDispatch() throws {
    let remotePane = PaneActionContext(
      id: "ssh-pane", index: 0, kind: .sshTerminal, title: "SSH",
      remoteCWD: "/private/repo")
    let context = ActionContextSnapshot(
      selectedPane: remotePane,
      lastTerminalLikePane: TerminalLikeActionContext(
        id: remotePane.id, sourcePaneIndex: 0, remoteCWD: "/private/repo"))
    let registry = try ActionRegistry.builtIns(
      gitHubActions: GitHubActionHandlers(availability: { _, _ in .available }))

    for descriptor in registry.allDescriptors().filter({ $0.id.rawValue.hasPrefix("github.") }) {
      let request = ActionRequest(
        id: descriptor.id, payload: Self.payload(for: descriptor))
      XCTAssertEqual(
        descriptor.availability(request, context),
        .unavailable(GitHubActionHandlers.remoteUnavailable()))
    }
  }

  func testPrivateGitHubDispatchTraceOmitsRepositoryPath() throws {
    let traceLines = GitHubTraceLineProbe()
    let recorder = InMemoryLifecycleRecorder()
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: try StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: traceLines.append),
      copyToPasteboard: { _ in })
    let sentinel = "/private/owner/repository"
    let context = ActionContextSnapshot(
      repo: RepoActionContext(root: sentinel, contextGeneration: 1))

    _ = RuntimeLaunchBootstrap.dispatchWithTrace(
      ActionRequest(
        id: "github.refresh_pull_requests",
        payload: ["target_id": .string("opaque-target")]),
      context: context, runtime: runtime.commandRoutingRuntime, source: "test",
      tracing: appActionTraceContext(runtime: runtime, recorder: recorder))

    XCTAssertFalse(traceLines.text.contains(sentinel))
  }

  func testProductionRegistryRoutesWorkflowActionsThroughCoordinatorHooks() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try makeRuntime(
      defaultTerminalCWD: directory.path,
      gitFocusedRepoResolver: { path, _ in
        .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
      })
    await runtime.reconcileGitFocusedRepoRuntime()
    let focusedContext = try resolvedContext(in: runtime)
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let prepared = try await prepareAuthority(
      runtime: runtime, context: focusedContext, repositoryID: repositoryID,
      current: nil)
    let summary = try Self.pullRequest(repositoryID: repositoryID)
    let probe = GitHubWorkflowHookProbe()
    runtime.installGitHubWorkflowHooks(probe.hooks)
    let createRequests: [ActionRequest] = [
      ActionRequest(
        id: "github.open_create_pull_request_modal",
        payload: ["target_id": .string(prepared.targetID)]),
      ActionRequest(
        id: "github.create_pull_request",
        payload: ["target_id": .string(prepared.targetID), "form_id": .string("form")]),
    ]
    for request in createRequests {
      try await dispatch(request, context: Self.actionContext(prepared.context), runtime: runtime)
    }

    try await acceptCurrent(summary, prepared: prepared, runtime: runtime)
    _ = runtime.gitHubWorkflowCoordinator.captureLocalContext(prepared.context)
    let projected = await waitUntilGitContext {
      runtime.gitFocusedRepoRuntimeStore.model(for: prepared.context.workspaceTabID)?
        .gitHubProjection.currentPullRequestTargetID != nil
    }
    XCTAssertTrue(projected)
    let pullRequestTargetID = try XCTUnwrap(
      runtime.gitFocusedRepoRuntimeStore.model(for: prepared.context.workspaceTabID)?
        .gitHubProjection.currentPullRequestTargetID)
    let pullRequestRequests: [ActionRequest] = [
      ActionRequest(
        id: "github.checkout_pull_request",
        payload: ["target_id": .string(pullRequestTargetID)]),
      ActionRequest(
        id: "github.close_pull_request",
        payload: ["target_id": .string(pullRequestTargetID)]),
      ActionRequest(
        id: "github.open_merge_pull_request_modal",
        payload: ["target_id": .string(pullRequestTargetID)]),
      ActionRequest(
        id: "github.merge_pull_request",
        payload: [
          "target_id": .string(pullRequestTargetID), "form_id": .string("merge-form"),
        ]),
    ]
    for request in pullRequestRequests {
      let result = try await dispatchResult(
        request, context: Self.actionContext(prepared.context), runtime: runtime)
      if ["github.close_pull_request", "github.merge_pull_request"].contains(request.id) {
        let prompt = try Self.confirmationPrompt(result)
        _ = try await dispatchResult(
          request, context: Self.actionContext(prepared.context), runtime: runtime,
          confirmation: .confirmed(prompt.id))
      }
    }

    let requests = createRequests + pullRequestRequests
    XCTAssertEqual(probe.actionIDs, requests.map(\.id))
    XCTAssertTrue(probe.authorities.allSatisfy { $0.binding == prepared.binding })
    XCTAssertTrue(probe.authorities.allSatisfy { $0.currentQuery == prepared.query })
    XCTAssertTrue(
      probe.authorities.allSatisfy { $0.workspaceTabID == prepared.context.workspaceTabID })
    XCTAssertTrue(
      probe.authorities.allSatisfy { $0.localFullRef == prepared.query.localFullRef })
    XCTAssertTrue(
      probe.authorities.allSatisfy {
        $0.localHeadObjectID == prepared.query.localHeadObjectID
      })
    XCTAssertEqual(
      probe.authorities.prefix(2).map(\.publishedUpstream?.remoteName), ["team", "team"])
    let activity = try runtime.activityEventStore.recent(
      limit: 10, filter: ActivityEventFilter(category: .github))
    XCTAssertEqual(activity.count, 4)
    XCTAssertEqual(
      Set(activity.map(\.draft.actionID)),
      Set(
        [
          "github.create_pull_request",
          "github.checkout_pull_request",
          "github.close_pull_request",
          "github.merge_pull_request",
        ] as [ActionID]))
    XCTAssertTrue(activity.allSatisfy { $0.draft.status == .succeeded })
    XCTAssertTrue(
      activity.allSatisfy {
        Set($0.draft.metadata.keys) == ["operation_id", "result"]
      })

    let closed = try Self.pullRequest(repositoryID: repositoryID, state: .closed)
    try await acceptCurrent(closed, prepared: prepared, runtime: runtime)
    _ = runtime.gitHubWorkflowCoordinator.captureLocalContext(prepared.context)
    let closedProjected = await waitUntilGitContext {
      runtime.gitFocusedRepoRuntimeStore.model(for: prepared.context.workspaceTabID)?
        .gitHubProjection.repository?.current.value??.state == .closed
    }
    XCTAssertTrue(closedProjected)
    let closedTargetID = try XCTUnwrap(
      runtime.gitFocusedRepoRuntimeStore.model(for: prepared.context.workspaceTabID)?
        .gitHubProjection.currentPullRequestTargetID)
    XCTAssertEqual(
      runtime.gitHubWorkflowCoordinator.availability(
        ActionRequest(
          id: "github.checkout_pull_request",
          payload: ["target_id": .string(pullRequestTargetID)]),
        context: Self.actionContext(prepared.context)),
      .unavailable(
        ActionUnavailable(
          reason: "The captured GitHub authority is stale.",
          diagnosticCode: "stale_github_authority")))
    XCTAssertEqual(
      runtime.gitHubWorkflowCoordinator.availability(
        ActionRequest(
          id: "github.open_pull_request",
          payload: ["target_id": .string(closedTargetID)]),
        context: Self.actionContext(prepared.context)), .available)
    XCTAssertNotEqual(
      runtime.gitHubWorkflowCoordinator.availability(
        ActionRequest(
          id: "github.close_pull_request",
          payload: ["target_id": .string(closedTargetID)]),
        context: Self.actionContext(prepared.context)), .available)

    let deletedFork = try Self.pullRequest(
      repositoryID: repositoryID, includeHeadRepository: false)
    try await acceptCurrent(deletedFork, prepared: prepared, runtime: runtime)
    _ = runtime.gitHubWorkflowCoordinator.captureLocalContext(prepared.context)
    let deletedForkProjected = await waitUntilGitContext {
      guard
        let projection = runtime.gitFocusedRepoRuntimeStore.model(
          for: prepared.context.workspaceTabID)?.gitHubProjection
      else { return false }
      return projection.repository?.current.value??.state == .open
        && projection.repository?.current.value??.headRepositoryID == nil
        && projection.currentPullRequestTargetID != closedTargetID
    }
    XCTAssertTrue(deletedForkProjected)
    let deletedForkTargetID = try XCTUnwrap(
      runtime.gitFocusedRepoRuntimeStore.model(for: prepared.context.workspaceTabID)?
        .gitHubProjection.currentPullRequestTargetID)
    XCTAssertEqual(
      runtime.gitHubWorkflowCoordinator.availability(
        ActionRequest(
          id: "github.open_pull_request",
          payload: ["target_id": .string(deletedForkTargetID)]),
        context: Self.actionContext(prepared.context)), .available)
    XCTAssertEqual(
      runtime.gitHubWorkflowCoordinator.availability(
        ActionRequest(
          id: "github.close_pull_request",
          payload: [
            "target_id": .string(deletedForkTargetID),
            "confirmation_id": .string("close"),
          ]),
        context: Self.actionContext(prepared.context)), .available)
    for actionID in [
      "github.checkout_pull_request", "github.open_merge_pull_request_modal",
      "github.merge_pull_request",
    ] as [ActionID] {
      XCTAssertNotEqual(
        runtime.gitHubWorkflowCoordinator.availability(
          ActionRequest(id: actionID, payload: ["target_id": .string(deletedForkTargetID)]),
          context: Self.actionContext(prepared.context)), .available)
    }
  }

  func testUnresolvedMutationReclassifiesTheSameActivityRow() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try makeRuntime(
      defaultTerminalCWD: directory.path,
      gitFocusedRepoResolver: { path, _ in
        .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
      })
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let prepared = try await prepareAuthority(
      runtime: runtime, context: context, repositoryID: repositoryID, current: nil)
    let probe = GitHubWorkflowHookProbe(mutationOutcome: .unresolved)
    runtime.installGitHubWorkflowHooks(probe.hooks)
    let request = ActionRequest(
      id: "github.create_pull_request",
      payload: ["target_id": .string(prepared.targetID), "form_id": .string("form")])

    _ = try await RuntimeLaunchBootstrap.dispatchWithTraceAsync(
      request, context: Self.actionContext(prepared.context),
      runtime: runtime.commandRoutingRuntime, source: "test",
      tracing: appActionTraceContext(runtime: runtime, recorder: InMemoryLifecycleRecorder()))
    let unresolved = try XCTUnwrap(
      runtime.activityEventStore.recent(
        limit: 10, filter: ActivityEventFilter(category: .github)
      ).first)
    let operationID = try XCTUnwrap(probe.mutationInvocations.first?.operationID)
    XCTAssertEqual(unresolved.draft.id, operationID)
    XCTAssertEqual(unresolved.draft.status, .blocked)
    XCTAssertEqual(unresolved.draft.metadata["result"], .string("unresolved"))

    runtime.gitHubWorkflowCoordinator.reclassifyMutationActivity(
      operationID: operationID, actionID: "github.create_pull_request", outcome: .applied)

    let reclassified = try XCTUnwrap(
      runtime.activityEventStore.recent(
        limit: 10, filter: ActivityEventFilter(category: .github)
      ).first)
    XCTAssertEqual(reclassified.draft.id, operationID)
    XCTAssertEqual(reclassified.draft.status, .succeeded)
    XCTAssertEqual(reclassified.draft.metadata["result"], .string("applied"))
    XCTAssertEqual(
      try runtime.activityEventStore.count(
        filter: ActivityEventFilter(category: .github)), 1)
  }

  func testBranchHeadAToBToARejectsEverySupersededTargetGeneration() async throws {
    let runtime = try RuntimeLaunchBootstrap.runtime(
      configuration: nil, database: try StorageTestFixture.migratedDatabase(),
      runtimeTraceRecorder: RuntimeTraceRecorder(lineSink: { _ in }),
      copyToPasteboard: { _ in })
    let restored = await runtime.gitHubWorkflowCoordinator.waitUntilRestored()
    XCTAssertTrue(restored)
    let localRepositoryID = GitRepositoryID(root: "/private/repository")
    let tabID = WorkspaceTabID("generation-tab")
    let first = Self.gitContext(
      localRepositoryID: localRepositoryID, tabID: tabID, generation: 1)
    let firstTargetID = runtime.gitHubWorkflowCoordinator.captureLocalContext(first)
    let second = Self.gitContext(
      localRepositoryID: localRepositoryID, tabID: tabID, generation: 2)
    let secondTargetID = runtime.gitHubWorkflowCoordinator.captureLocalContext(second)
    let third = Self.gitContext(
      localRepositoryID: localRepositoryID, tabID: tabID, generation: 3)
    let thirdTargetID = runtime.gitHubWorkflowCoordinator.captureLocalContext(third)
    let thirdTargetReady = await runtime.gitHubWorkflowCoordinator.waitUntilTargetReady(
      thirdTargetID)
    XCTAssertTrue(thirdTargetReady)

    XCTAssertEqual(
      runtime.gitHubWorkflowCoordinator.availability(
        Self.refreshRequest(targetID: firstTargetID), context: Self.actionContext(first)),
      .unavailable(Self.staleTarget()))
    XCTAssertEqual(
      runtime.gitHubWorkflowCoordinator.availability(
        Self.refreshRequest(targetID: secondTargetID), context: Self.actionContext(second)),
      .unavailable(Self.staleTarget()))
    XCTAssertEqual(
      runtime.gitHubWorkflowCoordinator.availability(
        Self.refreshRequest(targetID: thirdTargetID), context: Self.actionContext(third)),
      .available)
  }

  func testRefreshUsesProductionAttachedHeadQueryForCurrentSync() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try makeRuntime(
      defaultTerminalCWD: directory.path,
      gitFocusedRepoResolver: { path, _ in
        .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
      })
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let attached = Self.gitContext(
      localRepositoryID: context.repositoryID, tabID: context.workspaceTabID,
      generation: context.contextGeneration,
      localObjectID: String(repeating: "b", count: 40),
      remoteObjectID: String(repeating: "a", count: 40))
    let restoredRepositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/previous")
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let headRepositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "fork/repository")
    let summary = try Self.pullRequest(
      repositoryID: repositoryID, headRepositoryID: headRepositoryID)
    let probe = GitHubCurrentQueryProbe()
    let persistence = GitHubPersistenceAdapter(
      cacheTTL: 300,
      loadRepository: { _, _ in nil }, saveRepository: { _, _ in },
      loadCurrent: { _, _ in nil }, saveCurrent: { _, _, _ in },
      loadList: { _, _ in nil }, saveList: { _, _, _ in },
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in },
      loadBinding: { _ in restoredRepositoryID }, saveBinding: { _, _ in })
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { binding in
          try GitHubRepositoryMetadata(
            repositoryID: binding.repositoryID,
            url: URL(string: "https://github.com/owner/repository")!,
            defaultBranch: "main")
        },
        current: { query in
          await probe.record(query)
          return summary
        },
        list: { _ in [] }),
      persistence: persistence)
    let operations = GitHubOperationCoordinator(
      loadUnresolved: persistence.loadUnresolved,
      saveUnresolved: persistence.saveUnresolved,
      deleteUnresolved: persistence.deleteUnresolved)
    let restoration = Task { try await operations.restoreUnresolved() }
    let coordinator = GitHubWorkflowCoordinator(
      repositoryStore: store, focusedRepoStore: runtime.gitFocusedRepoRuntimeStore,
      operationCoordinator: operations, restoration: restoration,
      activityEventStore: runtime.activityEventStore,
      traceRecorder: runtime.runtimeTraceRecorder,
      resolveRepository: { _ in
        try GitHubResolvedRepository(
          id: repositoryID,
          url: URL(string: "https://github.com/owner/repository")!,
          defaultBranch: "main", allowedMergeMethods: [.mergeCommit],
          defaultMergeMethod: .mergeCommit)
      },
      resolvePublishedHead: { localRepositoryID, upstream in
        XCTAssertEqual(localRepositoryID, context.repositoryID)
        XCTAssertEqual(upstream.remoteName, "team")
        XCTAssertEqual(upstream.remoteTrackingFullRef, "refs/remotes/team/main")
        XCTAssertEqual(
          upstream.remoteTrackingObjectID.rawValue, String(repeating: "a", count: 40))
        return try GitHubHeadRefIdentity(
          repositoryID: headRepositoryID, fullRef: "refs/heads/main",
          objectID: upstream.remoteTrackingObjectID)
      },
      browserHandoff: {
        GitHubBrowserHandoff(
          destination: .systemBrowser, externalOpen: { _ in .accepted },
          embeddedOpen: { _, _ in true })
      })
    let operationStateRestored = await coordinator.waitUntilRestored()
    XCTAssertTrue(operationStateRestored)
    let targetID = coordinator.captureLocalContext(attached)
    let targetReady = await coordinator.waitUntilTargetReady(targetID)
    XCTAssertTrue(targetReady)

    let refreshResult = await coordinator.refresh(targetID: targetID)
    XCTAssertEqual(refreshResult, .succeeded)
    let reboundRepositoryID = await store.model(
      for: context.repositoryID)?.binding.repositoryID
    XCTAssertEqual(reboundRepositoryID, repositoryID)
    let capturedQuery = await probe.query()
    let query = try XCTUnwrap(capturedQuery)
    XCTAssertEqual(query.repositoryID, repositoryID)
    XCTAssertEqual(query.localFullRef, "refs/heads/main")
    XCTAssertEqual(query.localHeadObjectID.rawValue, String(repeating: "b", count: 40))
    XCTAssertEqual(query.head.repositoryID, headRepositoryID)
    XCTAssertEqual(query.head.fullRef, "refs/heads/main")
    XCTAssertEqual(query.head.objectID?.rawValue, String(repeating: "a", count: 40))
    XCTAssertNotEqual(query.head.objectID, query.localHeadObjectID)
    XCTAssertEqual(query.generation, context.contextGeneration)
  }

  func testRefreshWithoutUpstreamNeverResolvesOrReadsCurrentPullRequest() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try makeRuntime(
      defaultTerminalCWD: directory.path,
      gitFocusedRepoResolver: { path, _ in
        .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
      })
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let attached = Self.gitContext(
      localRepositoryID: context.repositoryID, tabID: context.workspaceTabID,
      generation: context.contextGeneration, remoteObjectID: nil,
      upstreamRemoteName: nil)
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let listSummary = try Self.pullRequest(repositoryID: repositoryID)
    let prohibitedReads = GitHubNetworkReadProbe()
    let selectedQuery = GitHubCurrentQueryProbe()
    let persistence = GitHubPersistenceAdapter(
      cacheTTL: 300,
      loadRepository: { _, _ in nil }, saveRepository: { _, _ in },
      loadCurrent: { _, _ in
        await prohibitedReads.record()
        throw GitHubRuntimeTestError.unexpectedRead
      },
      saveCurrent: { _, _, _ in },
      loadList: { _, _ in nil }, saveList: { _, _, _ in },
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    let store = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { binding in
          try GitHubRepositoryMetadata(
            repositoryID: binding.repositoryID,
            url: URL(string: "https://github.com/owner/repository")!,
            defaultBranch: "main")
        },
        current: { query in await selectedQuery.read(query) },
        list: { _ in [listSummary] }),
      persistence: persistence)
    let operations = GitHubOperationCoordinator(
      loadUnresolved: persistence.loadUnresolved,
      saveUnresolved: persistence.saveUnresolved,
      deleteUnresolved: persistence.deleteUnresolved)
    let coordinator = GitHubWorkflowCoordinator(
      repositoryStore: store, focusedRepoStore: runtime.gitFocusedRepoRuntimeStore,
      operationCoordinator: operations,
      restoration: Task { try await operations.restoreUnresolved() },
      activityEventStore: runtime.activityEventStore,
      traceRecorder: runtime.runtimeTraceRecorder,
      resolveRepository: { _ in
        try GitHubResolvedRepository(
          id: repositoryID,
          url: URL(string: "https://github.com/owner/repository")!,
          defaultBranch: "main", allowedMergeMethods: [.mergeCommit],
          defaultMergeMethod: .mergeCommit)
      },
      observeCreateHead: { selected in
        let objectID: GitObjectID?
        switch selected.remote.remoteName {
        case "absent": objectID = nil
        case "equal": objectID = try GitObjectID(String(repeating: "b", count: 40))
        case "different": objectID = try GitObjectID(String(repeating: "c", count: 40))
        default: throw GitHubRuntimeTestError.unexpectedRead
        }
        return try GitHubCreateHeadObservation(
          repositoryID: repositoryID, fullRef: selected.headFullRef,
          objectID: objectID, ownerKind: .user, ownerLogin: "owner")
      },
      browserHandoff: {
        GitHubBrowserHandoff(
          destination: .systemBrowser, externalOpen: { _ in .accepted },
          embeddedOpen: { _, _ in true })
      })
    let operationStateRestored = await coordinator.waitUntilRestored()
    XCTAssertTrue(operationStateRestored)
    let targetID = coordinator.captureLocalContext(attached)
    let targetReady = await coordinator.waitUntilTargetReady(targetID)
    XCTAssertTrue(targetReady)

    let result = await coordinator.refresh(targetID: targetID)
    XCTAssertEqual(result, .succeeded)
    let prohibitedReadCount = await prohibitedReads.readCount()
    XCTAssertEqual(prohibitedReadCount, 0)
    let restoredModel = await coordinator.model(for: context.repositoryID)
    let model = try XCTUnwrap(restoredModel)
    XCTAssertNil(model.current.source)
    XCTAssertEqual(model.current.refreshState, .idle)
    XCTAssertNil(model.current.value ?? nil)
    XCTAssertTrue(
      runtime.gitFocusedRepoRuntimeStore.model(for: context.workspaceTabID)?
        .gitHubProjection.requiresRemoteSelection == true)
    let listTargetID = try XCTUnwrap(
      runtime.gitFocusedRepoRuntimeStore.model(for: context.workspaceTabID)?
        .gitHubProjection.pullRequestTargetIDs[listSummary.id])
    let checkoutProbe = GitHubWorkflowHookProbe()
    coordinator.installWorkflowHooks(checkoutProbe.hooks)
    let checkoutResult = await coordinator.checkoutPullRequest(
      targetID: listTargetID, confirmation: .none,
      context: Self.actionContext(attached))
    XCTAssertEqual(
      checkoutResult,
      .succeeded(ActionDispatchReceipt(actionID: "github.checkout_pull_request")))
    let checkoutAuthority = try XCTUnwrap(checkoutProbe.authorities.last)
    XCTAssertNil(checkoutAuthority.currentQuery)
    XCTAssertEqual(checkoutAuthority.localFullRef, "refs/heads/main")
    XCTAssertEqual(
      checkoutAuthority.localHeadObjectID?.rawValue,
      String(repeating: "b", count: 40))
    XCTAssertFalse(checkoutAuthority.workingTreeDirty)
    XCTAssertEqual(
      coordinator.availability(
        ActionRequest(
          id: "github.open_create_pull_request_modal",
          payload: ["target_id": .string(targetID)]),
        context: Self.actionContext(attached)),
      .available)

    let equalObjectID = try GitObjectID(String(repeating: "b", count: 40))
    let differentObjectID = try GitObjectID(String(repeating: "c", count: 40))
    let selectedRemotes = [
      GitHubWorkflowCoordinator.WorkflowCreateRemoteSelection(
        remote: GitHubCreateRemoteObservation(
          remoteName: "absent", repositoryID: repositoryID,
          remoteTrackingFullRef: "refs/remotes/absent/main", objectID: nil),
        headFullRef: "refs/heads/main"),
      GitHubWorkflowCoordinator.WorkflowCreateRemoteSelection(
        remote: GitHubCreateRemoteObservation(
          remoteName: "equal", repositoryID: repositoryID,
          remoteTrackingFullRef: "refs/remotes/equal/main", objectID: equalObjectID),
        headFullRef: "refs/heads/main"),
      GitHubWorkflowCoordinator.WorkflowCreateRemoteSelection(
        remote: GitHubCreateRemoteObservation(
          remoteName: "different", repositoryID: repositoryID,
          remoteTrackingFullRef: "refs/remotes/different/main", objectID: nil),
        headFullRef: "refs/heads/main"),
    ]
    var selectionIndex = 0
    var submittedAuthorities: [GitHubWorkflowCoordinator.WorkflowAuthority] = []
    var submitCount = 0
    var invalidatedForms: [String] = []
    coordinator.installWorkflowHooks(
      GitHubWorkflowCoordinator.WorkflowHooks(
        resolveCreateSubmission: { invocation in
          XCTAssertEqual(invocation.formID, "form")
          let selection = selectedRemotes[min(selectionIndex, selectedRemotes.count - 1)]
          selectionIndex += 1
          return selection
        },
        invalidateCreateSubmission: { invalidatedForms.append($0) },
        submitCreate: { invocation in
          submitCount += 1
          submittedAuthorities.append(invocation.authority)
          return GitHubWorkflowCoordinator.WorkflowMutationResult(
            dispatchResult: .succeeded, outcome: .applied)
        }))
    var createTargetID = targetID
    var createResults: [GitActionResult] = []
    for index in selectedRemotes.indices {
      createResults.append(
        await coordinator.createPullRequest(targetID: createTargetID, formID: "form"))
      guard index < selectedRemotes.index(before: selectedRemotes.endIndex) else { continue }
      let changed = Self.gitContext(
        localRepositoryID: context.repositoryID, tabID: context.workspaceTabID,
        generation: context.contextGeneration, remoteObjectID: nil,
        upstreamRemoteName: nil, workingTreeDirty: true)
      let changedTargetID = coordinator.captureLocalContext(changed)
      let changedReady = await coordinator.waitUntilTargetReady(changedTargetID)
      XCTAssertTrue(changedReady)
      createTargetID = coordinator.captureLocalContext(attached)
      let createReady = await coordinator.waitUntilTargetReady(createTargetID)
      XCTAssertTrue(createReady)
      let refreshedCreateTarget = await coordinator.refresh(targetID: createTargetID)
      XCTAssertEqual(refreshedCreateTarget, .succeeded)
    }
    XCTAssertEqual(createResults[0], .succeeded)
    XCTAssertEqual(createResults[1], .succeeded)
    XCTAssertNotEqual(createResults[2], .succeeded)
    let capturedQuery = await selectedQuery.query()
    XCTAssertEqual(capturedQuery?.head.objectID, differentObjectID)
    let expectedLiveObjectIDs: [GitObjectID?] = [nil, equalObjectID, differentObjectID]
    XCTAssertEqual(submittedAuthorities.count, 2)
    for index in submittedAuthorities.indices {
      guard
        case .confirmedNoCurrent(let query, let selectedRemote, let liveHead)? =
          submittedAuthorities[index].createCapability
      else {
        XCTFail("Expected exact no-current create authority")
        continue
      }
      XCTAssertEqual(query.head.objectID, expectedLiveObjectIDs[index])
      XCTAssertEqual(selectedRemote, selectedRemotes[index].remote)
      XCTAssertEqual(
        liveHead,
        try GitHubCreateHeadObservation(
          repositoryID: repositoryID, fullRef: selectedRemotes[index].headFullRef,
          objectID: expectedLiveObjectIDs[index], ownerKind: .user,
          ownerLogin: "owner"))
    }

    await selectedQuery.setResult(try Self.pullRequest(repositoryID: repositoryID))
    let secondRefresh = await coordinator.refresh(targetID: createTargetID)
    XCTAssertEqual(secondRefresh, .succeeded)
    let rejectedCreate = await coordinator.createPullRequest(
      targetID: createTargetID, formID: "form")
    XCTAssertNotEqual(rejectedCreate, .succeeded)
    XCTAssertEqual(submitCount, 2)
    XCTAssertEqual(invalidatedForms, ["form"])
    let existingProjection = try XCTUnwrap(
      runtime.gitFocusedRepoRuntimeStore.model(for: context.workspaceTabID)?
        .gitHubProjection)
    XCTAssertEqual(existingProjection.repository?.current.value.flatMap { $0 }?.id.number, 12)
    XCTAssertNotNil(existingProjection.currentPullRequestTargetID)
    XCTAssertFalse(existingProjection.requiresRemoteSelection)
  }

  func testRestoreRejectsPersistedCurrentQueryWhenTrackingHeadChanged() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try makeRuntime(
      defaultTerminalCWD: directory.path,
      gitFocusedRepoResolver: { path, _ in
        .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
      })
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let attached = Self.gitContext(
      localRepositoryID: context.repositoryID, tabID: context.workspaceTabID,
      generation: context.contextGeneration)
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let staleQuery = try GitHubCurrentBranchQueryIdentity(
      repositoryID: repositoryID, localFullRef: "refs/heads/main",
      localHeadObjectID: GitObjectID(String(repeating: "b", count: 40)),
      head: GitHubHeadRefIdentity(
        repositoryID: repositoryID, fullRef: "refs/heads/main",
        objectID: GitObjectID(String(repeating: "c", count: 40))),
      generation: context.contextGeneration)
    let persistedCurrent = GitHubPersistedCurrentQuery(
      query: staleQuery,
      upstream: try GitHubPublishedUpstream(
        remoteName: "team", remoteTrackingFullRef: "refs/remotes/team/main",
        headFullRef: "refs/heads/main",
        remoteTrackingObjectID: GitObjectID(String(repeating: "c", count: 40))))
    let cachedSummary = try Self.pullRequest(repositoryID: repositoryID)
    let prohibitedReads = GitHubNetworkReadProbe()
    let persistence = GitHubPersistenceAdapter(
      cacheTTL: 300,
      loadRepository: { _, _ in
        GitHubCachedProjection(
          value: try GitHubRepositoryMetadata(
            repositoryID: repositoryID,
            url: URL(string: "https://github.com/owner/repository")!,
            defaultBranch: "main"),
          freshness: .fresh)
      }, saveRepository: { _, _ in },
      loadCurrent: { _, _ in
        await prohibitedReads.record()
        throw GitHubRuntimeTestError.unexpectedRead
      },
      saveCurrent: { _, _, _ in },
      loadList: { _, _ in
        GitHubCachedProjection(value: [cachedSummary], freshness: .fresh)
      }, saveList: { _, _, _ in },
      loadUnresolved: { [] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in },
      loadBinding: { _ in repositoryID }, saveBinding: { _, _ in },
      loadCurrentQuery: { _ in persistedCurrent }, saveCurrentQuery: { _, _ in })
    let store = GitHubRepositoryStore(persistence: persistence)
    let operations = GitHubOperationCoordinator(
      loadUnresolved: persistence.loadUnresolved,
      saveUnresolved: persistence.saveUnresolved,
      deleteUnresolved: persistence.deleteUnresolved)
    let coordinator = GitHubWorkflowCoordinator(
      repositoryStore: store, focusedRepoStore: runtime.gitFocusedRepoRuntimeStore,
      operationCoordinator: operations,
      restoration: Task { try await operations.restoreUnresolved() },
      activityEventStore: runtime.activityEventStore,
      traceRecorder: runtime.runtimeTraceRecorder,
      resolveRepository: { _ in
        await prohibitedReads.record()
        throw GitHubRuntimeTestError.unexpectedRead
      },
      resolvePublishedHead: { _, _ in
        await prohibitedReads.record()
        throw GitHubRuntimeTestError.unexpectedRead
      },
      browserHandoff: {
        GitHubBrowserHandoff(
          destination: .systemBrowser, externalOpen: { _ in .accepted },
          embeddedOpen: { _, _ in true })
      })
    let operationStateRestored = await coordinator.waitUntilRestored()
    XCTAssertTrue(operationStateRestored)
    let targetID = coordinator.captureLocalContext(attached)
    let targetReady = await coordinator.waitUntilTargetReady(targetID)
    XCTAssertTrue(targetReady)
    let prohibitedReadCount = await prohibitedReads.readCount()
    XCTAssertEqual(prohibitedReadCount, 0)
    let restoredModel = await coordinator.model(for: context.repositoryID)
    let model = try XCTUnwrap(restoredModel)
    XCTAssertEqual(model.metadata.source, .cache(.fresh))
    XCTAssertEqual(model.lists[.open]?.source, .cache(.fresh))
    XCTAssertEqual(model.lists[.open]?.value?.map(\.id), [cachedSummary.id])
    XCTAssertNil(model.current.source)
    XCTAssertNil(model.current.value ?? nil)
  }

  func testRestoredUnresolvedOwnershipReprojectsFromBoundCacheWithoutNetwork() async throws {
    let directory = try runtimeTemporaryDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let runtime = try makeRuntime(
      defaultTerminalCWD: directory.path,
      gitFocusedRepoResolver: { path, _ in
        .resolved(root: path, originalPath: path, pathKind: .repositoryRoot)
      })
    await runtime.reconcileGitFocusedRepoRuntime()
    let context = try resolvedContext(in: runtime)
    let attachedContext = Self.gitContext(
      localRepositoryID: context.repositoryID, tabID: context.workspaceTabID,
      generation: context.contextGeneration,
      localObjectID: String(repeating: "c", count: 40),
      remoteObjectID: String(repeating: "a", count: 40))
    let repositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "owner/repository")
    let headRepositoryID = try GitHubRepositoryID(
      host: "github.com", nameWithOwner: "fork/repository")
    let binding = try GitHubRepositoryBinding(
      localRepositoryID: context.repositoryID, repositoryID: repositoryID,
      contextGeneration: context.contextGeneration)
    let currentQuery = try GitHubCurrentBranchQueryIdentity(
      repositoryID: repositoryID, localFullRef: "refs/heads/main",
      localHeadObjectID: GitObjectID(String(repeating: "c", count: 40)),
      head: GitHubHeadRefIdentity(
        repositoryID: headRepositoryID, fullRef: "refs/heads/main",
        objectID: GitObjectID(String(repeating: "b", count: 40))),
      generation: context.contextGeneration)
    let persistedCurrent = GitHubPersistedCurrentQuery(
      query: currentQuery,
      upstream: try GitHubPublishedUpstream(
        remoteName: "team", remoteTrackingFullRef: "refs/remotes/team/main",
        headFullRef: "refs/heads/main",
        remoteTrackingObjectID: GitObjectID(String(repeating: "a", count: 40))))
    let summary = try Self.pullRequest(
      repositoryID: repositoryID, headRepositoryID: headRepositoryID,
      headObjectID: GitObjectID(String(repeating: "b", count: 40)))
    let record = try GitHubDurableUnresolvedMutation(
      operationID: "restored-operation", kind: .close,
      target: .pullRequest(GitHubPullRequestID(repositoryID: repositoryID, number: 12)),
      intendedConsequence: .close)
    let network = GitHubNetworkReadProbe()
    let persistence = GitHubPersistenceAdapter(
      cacheTTL: 300,
      loadRepository: { _, _ in
        GitHubCachedProjection(
          value: try GitHubRepositoryMetadata(
            repositoryID: repositoryID,
            url: URL(string: "https://github.com/owner/repository")!,
            defaultBranch: "main"),
          freshness: .fresh)
      },
      saveRepository: { _, _ in },
      loadCurrent: { _, query in
        XCTAssertEqual(query, currentQuery)
        return GitHubCachedProjection(value: summary, freshness: .fresh)
      },
      saveCurrent: { _, _, _ in },
      loadList: { _, _ in GitHubCachedProjection(value: [], freshness: .fresh) },
      saveList: { _, _, _ in },
      loadUnresolved: { [record] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in },
      loadBinding: { localRepositoryID in
        XCTAssertEqual(localRepositoryID, context.repositoryID)
        return repositoryID
      },
      saveBinding: { _, _ in },
      loadCurrentQuery: { _ in persistedCurrent }, saveCurrentQuery: { _, _ in })
    let repositoryStore = GitHubRepositoryStore(
      readers: GitHubRepositoryReaders(
        metadata: { _ in
          await network.record()
          throw GitHubRuntimeTestError.unexpectedRead
        },
        current: { _ in
          await network.record()
          throw GitHubRuntimeTestError.unexpectedRead
        },
        list: { _ in
          await network.record()
          throw GitHubRuntimeTestError.unexpectedRead
        }),
      persistence: persistence)
    let operationCoordinator = GitHubOperationCoordinator(
      loadUnresolved: { [record] }, saveUnresolved: { _ in }, deleteUnresolved: { _ in })
    let syncOrder = GitHubSyncOrderProbe()
    let restoration = Task { try await operationCoordinator.restoreUnresolved() }
    let coordinator = GitHubWorkflowCoordinator(
      repositoryStore: repositoryStore,
      focusedRepoStore: runtime.gitFocusedRepoRuntimeStore,
      operationCoordinator: operationCoordinator,
      restoration: restoration,
      activityEventStore: runtime.activityEventStore,
      traceRecorder: runtime.runtimeTraceRecorder,
      resolveRepository: { _ in
        await syncOrder.record("resolve")
        await network.record()
        throw GitHubRuntimeTestError.unexpectedRead
      },
      reconcileUnresolved: { restoredRecord in
        await syncOrder.record("reconcile")
        guard await operationCoordinator.beginReconciliation(restoredRecord) else {
          return nil
        }
        try? await operationCoordinator.completeReconciliation(
          restoredRecord, outcome: .notApplied)
        return .notApplied
      },
      browserHandoff: {
        GitHubBrowserHandoff(
          destination: .systemBrowser, externalOpen: { _ in .accepted },
          embeddedOpen: { _, _ in true })
      })
    let restored = await coordinator.waitUntilRestored()
    XCTAssertTrue(restored)

    let targetID = coordinator.captureLocalContext(attachedContext)
    let projected = await waitUntilGitContext {
      runtime.gitFocusedRepoRuntimeStore.model(for: context.workspaceTabID)?
        .gitHubProjection.operationOwnership?.operationID == record.operationID
    }

    XCTAssertTrue(projected)
    let projection = try XCTUnwrap(
      runtime.gitFocusedRepoRuntimeStore.model(for: context.workspaceTabID)?.gitHubProjection)
    XCTAssertEqual(projection.repository?.binding, binding)
    XCTAssertEqual(projection.repository?.current.value??.id, summary.id)
    XCTAssertEqual(projection.repositoryTargetID, targetID)
    XCTAssertEqual(projection.operationOwnership?.state, .unresolved)
    XCTAssertEqual(
      coordinator.availability(
        ActionRequest(
          id: "github.open_create_pull_request_modal",
          payload: ["target_id": .string(targetID)]),
        context: Self.actionContext(context)),
      .unavailable(
        ActionUnavailable(
          reason: "GitHub mutations are blocked by an unfinished operation.",
          diagnosticCode: "github_mutation_excluded")))
    let networkCount = await network.readCount()
    XCTAssertEqual(networkCount, 0)
    let refresh = await coordinator.refresh(targetID: targetID)
    guard case .unavailable = refresh else {
      return XCTFail("Expected injected repository resolution failure")
    }
    let order = await syncOrder.snapshot()
    let releasedOwnership = await operationCoordinator.ownership(for: repositoryID)
    XCTAssertEqual(order, ["reconcile", "resolve"])
    XCTAssertNil(releasedOwnership)
  }

  func prepareAuthority(
    runtime: IbudoRuntime, context: GitFocusedRepoContext,
    repositoryID: GitHubRepositoryID, current: GitHubPullRequestSummary?,
    workingTreeDirty: Bool = false
  ) async throws -> GitHubPreparedAuthority {
    let attached = Self.gitContext(
      localRepositoryID: context.repositoryID, tabID: context.workspaceTabID,
      generation: context.contextGeneration, workingTreeDirty: workingTreeDirty)
    let binding = try GitHubRepositoryBinding(
      localRepositoryID: context.repositoryID, repositoryID: repositoryID,
      contextGeneration: context.contextGeneration)
    let objectID = try GitObjectID(String(repeating: "b", count: 40))
    let remoteObjectID = try GitObjectID(String(repeating: "a", count: 40))
    let branch = attached.snapshot?.branch.currentName ?? "main"
    let query = try GitHubCurrentBranchQueryIdentity(
      repositoryID: repositoryID, localFullRef: "refs/heads/\(branch)",
      localHeadObjectID: objectID,
      head: GitHubHeadRefIdentity(
        repositoryID: repositoryID, fullRef: "refs/heads/\(branch)",
        objectID: remoteObjectID),
      generation: context.contextGeneration)
    await runtime.gitHubRepositoryStore.persistBinding(binding)
    await runtime.gitHubRepositoryStore.persistCurrentQuery(
      GitHubPersistedCurrentQuery(
        query: query,
        upstream: try GitHubPublishedUpstream(
          remoteName: "team",
          remoteTrackingFullRef: "refs/remotes/team/\(branch)",
          headFullRef: "refs/heads/\(branch)",
          remoteTrackingObjectID: remoteObjectID)),
      localRepositoryID: context.repositoryID)
    let prepared = GitHubPreparedAuthority(
      context: attached, binding: binding, query: query,
      targetID: runtime.gitHubWorkflowCoordinator.captureLocalContext(attached))
    let targetReady = await runtime.gitHubWorkflowCoordinator.waitUntilTargetReady(
      prepared.targetID)
    XCTAssertTrue(targetReady)
    await runtime.gitHubRepositoryStore.bind(binding)
    let capturedMetadataToken = await runtime.gitHubRepositoryStore.beginMetadataRead(
      binding: binding)
    let metadataToken = try XCTUnwrap(capturedMetadataToken)
    let metadataAccepted = await runtime.gitHubRepositoryStore.acceptMetadata(
      try GitHubRepositoryMetadata(
        repositoryID: repositoryID,
        url: URL(string: "https://github.com/owner/repository")!,
        defaultBranch: "main"),
      for: metadataToken, source: .runtime)
    XCTAssertTrue(metadataAccepted)
    try await acceptCurrent(current, prepared: prepared, runtime: runtime)
    let projectedTargetID = runtime.gitHubWorkflowCoordinator.captureLocalContext(attached)
    let projected = await runtime.gitHubWorkflowCoordinator.waitUntilTargetReady(
      projectedTargetID)
    XCTAssertTrue(projected)
    return prepared
  }

  private func acceptCurrent(
    _ current: GitHubPullRequestSummary?, prepared: GitHubPreparedAuthority,
    runtime: IbudoRuntime
  ) async throws {
    let capturedToken = await runtime.gitHubRepositoryStore.beginCurrentRead(
      binding: prepared.binding, query: prepared.query)
    let token = try XCTUnwrap(capturedToken)
    let accepted = await runtime.gitHubRepositoryStore.acceptCurrent(
      current, for: token, source: .runtime)
    XCTAssertTrue(accepted)
  }

  private func dispatch(
    _ request: ActionRequest, context: ActionContextSnapshot, runtime: IbudoRuntime
  ) async throws {
    _ = try await dispatchResult(request, context: context, runtime: runtime)
  }

  private func dispatchResult(
    _ request: ActionRequest, context: ActionContextSnapshot, runtime: IbudoRuntime,
    confirmation: ActionDispatchConfirmation = .none
  ) async throws -> ActionDispatchResult {
    if runtime.actionDispatcher.requiresAsyncDispatch(request) {
      return try await RuntimeLaunchBootstrap.dispatchWithTraceAsync(
        request, context: context, runtime: runtime.commandRoutingRuntime,
        source: "test", confirmation: confirmation,
        tracing: appActionTraceContext(
          runtime: runtime, recorder: InMemoryLifecycleRecorder()))
    } else {
      return RuntimeLaunchBootstrap.dispatchWithTrace(
        request, context: context, runtime: runtime.commandRoutingRuntime,
        source: "test", confirmation: confirmation,
        tracing: appActionTraceContext(
          runtime: runtime, recorder: InMemoryLifecycleRecorder()))
    }
  }

}
