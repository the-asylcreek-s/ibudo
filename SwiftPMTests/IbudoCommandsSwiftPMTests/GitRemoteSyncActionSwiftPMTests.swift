import Foundation
import IbudoCore
import Testing

@testable import IbudoCommands

@Suite("GitRemoteSyncActionSwiftPMTests")
struct GitRemoteSyncActionSwiftPMTests {
  @Test
  func descriptorsExposeExactStableContracts() throws {
    let registry = try ActionRegistry.builtIns(remoteSyncActions: .unavailable)
    let expected: [(ActionID, String, ActionPayloadSchema)] = [
      (
        "git.fetch", "Fetch",
        ActionPayloadSchema(fields: ["remote": ActionPayloadField(.string, required: false)])
      ),
      ("git.pull", "Pull", .empty),
      ("git.push", "Push", .empty),
      (
        "git.publish", "Publish",
        ActionPayloadSchema(fields: ["remote": ActionPayloadField(.string, required: false)])
      ),
    ]

    for (actionID, title, schema) in expected {
      let descriptor = try #require(registry.descriptor(for: actionID))
      #expect(descriptor.id == actionID)
      #expect(descriptor.title == title)
      #expect(descriptor.category == .git)
      #expect(descriptor.context == .gitPanel)
      #expect(descriptor.payloadSchema == schema)
      #expect(descriptor.sideEffects == [.mutatesExternalState])
      #expect(descriptor.recordsActivity)
      #expect(descriptor.handlesUnavailableAsyncDispatch)
      #expect(descriptor.asyncHandler != nil)
      #expect(!descriptor.requiresConfirmation)
    }
  }

  @MainActor @Test
  func asyncDispatchRevalidatesAndRoutesExactActions() async throws {
    let resolutionProbe = RemoteSyncResolutionProbe()
    var dispatched: [GitRemoteSyncAction] = []
    let handlers = GitRemoteSyncActionHandlers(
      resolve: { request, _ in
        let remote = Self.remotePayload(request)
        resolutionProbe.record()
        switch request.id.rawValue {
        case "git.fetch":
          return .accepted(.fetch(try! GitRemoteName(remote ?? "upstream")))
        case "git.pull": return .accepted(.pull)
        case "git.push": return .accepted(.push)
        case "git.publish":
          return .accepted(.publish(try! GitRemoteName(remote ?? "backup")))
        default: return .rejected(GitRemoteSyncActionHandlers.unknownAction())
        }
      },
      dispatch: { action, _ in
        dispatched.append(action)
        return .succeeded
      })
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(remoteSyncActions: handlers))

    let requests = [
      ActionRequest(id: "git.fetch", payload: ["remote": .string("--all")]),
      ActionRequest(id: "git.pull"),
      ActionRequest(id: "git.push"),
      ActionRequest(id: "git.publish", payload: ["remote": .string("-evil")]),
    ]
    for request in requests {
      let result = try await dispatcher.dispatchAsync(request, context: Self.localContext)
      #expect(result == .succeeded(ActionDispatchReceipt(actionID: request.id)))
    }

    #expect(
      dispatched == [
        .fetch(try GitRemoteName("--all")), .pull, .push,
        .publish(try GitRemoteName("-evil")),
      ])
    #expect(resolutionProbe.count == 8)
  }

  @MainActor @Test
  func dispatchDoesNotGuessRemoteAndRejectsMissingOrUnknownSelection() async throws {
    var dispatched: [GitRemoteSyncAction] = []
    let handlers = GitRemoteSyncActionHandlers(
      resolve: { request, _ in
        guard let remote = Self.remotePayload(request) else {
          return .rejected(GitRemoteSyncActionHandlers.remoteSelectionRequired())
        }
        guard remote == "backup" else {
          return .rejected(GitRemoteSyncActionHandlers.remoteNotConfigured())
        }
        return .accepted(.fetch(try! GitRemoteName(remote)))
      },
      dispatch: { action, _ in
        dispatched.append(action)
        return .succeeded
      })
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(remoteSyncActions: handlers))

    let missing = try await dispatcher.dispatchAsync(
      ActionRequest(id: "git.fetch"), context: Self.localContext)
    let unknown = try await dispatcher.dispatchAsync(
      ActionRequest(id: "git.fetch", payload: ["remote": .string("origin")]),
      context: Self.localContext)

    #expect(
      missing == .unavailable(GitRemoteSyncActionHandlers.remoteSelectionRequired()))
    #expect(unknown == .unavailable(GitRemoteSyncActionHandlers.remoteNotConfigured()))
    #expect(dispatched.isEmpty)
  }

  @MainActor @Test
  func remoteAndMissingRepositoryContextsNeverReachResolverOrDispatch() async throws {
    let resolutionProbe = RemoteSyncResolutionProbe()
    var dispatchCount = 0
    let handlers = GitRemoteSyncActionHandlers(
      resolve: { request, _ in
        resolutionProbe.record()
        return .accepted(request.id == "git.pull" ? .pull : .push)
      },
      dispatch: { _, _ in
        dispatchCount += 1
        return .succeeded
      })
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(remoteSyncActions: handlers))

    for context in [Self.remoteContext, ActionContextSnapshot()] {
      for actionID in ["git.fetch", "git.pull", "git.push", "git.publish"] as [ActionID] {
        let result = try await dispatcher.dispatchAsync(
          ActionRequest(id: actionID), context: context)
        guard case .unavailable = result else {
          Issue.record("Expected unavailable result for \(actionID.rawValue)")
          continue
        }
      }
    }

    #expect(resolutionProbe.count == 0)
    #expect(dispatchCount == 0)
  }

  @Test
  func commandPaletteShowsOnlyPayloadFreeActionsWithResolvedTargets() throws {
    let handlers = GitRemoteSyncActionHandlers(
      resolve: { request, _ in
        switch request.id.rawValue {
        case "git.fetch": return .accepted(.fetch(try! GitRemoteName("upstream")))
        case "git.pull": return .accepted(.pull)
        case "git.push": return .accepted(.push)
        case "git.publish": return .rejected(GitRemoteSyncActionHandlers.upstreamConfigured())
        default: return .rejected(GitRemoteSyncActionHandlers.unknownAction())
        }
      })
    let registry = try ActionRegistry.builtIns(remoteSyncActions: handlers)
    let rows = ActionRootSearchSource(registry: registry, shortcutLabels: [:]).rows(
      context: RootSearchContext(
        capturedActionContext: Self.localContext,
        activeContexts: [.gitPanel],
        paletteOpen: false))
    let ids = Set(rows.compactMap(\.actionID))

    #expect(ids.contains("git.fetch"))
    #expect(ids.contains("git.pull"))
    #expect(ids.contains("git.push"))
    #expect(!ids.contains("git.publish"))
  }

  @Test
  func multiRemotePickerActionsStayPanelOwned() throws {
    let handlers = GitRemoteSyncActionHandlers(
      resolve: { request, _ in
        switch request.id.rawValue {
        case "git.fetch", "git.publish":
          return .rejected(GitRemoteSyncActionHandlers.remoteSelectionRequired())
        default: return .rejected(GitRemoteSyncActionHandlers.noUpstream())
        }
      })
    let registry = try ActionRegistry.builtIns(remoteSyncActions: handlers)
    let rows = ActionRootSearchSource(registry: registry, shortcutLabels: [:]).rows(
      context: RootSearchContext(
        capturedActionContext: Self.localContext,
        activeContexts: [.gitPanel],
        paletteOpen: false))

    #expect(Set(rows.compactMap(\.actionID)).isDisjoint(with: ["git.fetch", "git.publish"]))
  }

  @Test
  func everyPolicyRefusalHasAStableRemoteSyncDiagnostic() {
    let reasons: [GitRemoteSyncUnavailableReason] = [
      .noRepository, .remoteContext, .detachedHead, .noRemotes, .noUpstream,
      .upstreamAlreadyConfigured, .optionLikePullRemote, .missingUpstreamTrackingRef,
      .busy, .staleAuthority, .unresolvedOutcome, .unresolvedRemoteNotConfigured,
    ]

    for reason in reasons {
      let unavailable = GitRemoteSyncActionHandlers.unavailable(reason)
      #expect(unavailable.diagnosticCode.hasPrefix("git_remote_"))
      #expect(!unavailable.reason.isEmpty)
    }
    #expect(
      GitRemoteSyncActionHandlers.unavailable(.optionLikePullRemote).diagnosticCode
        == "git_remote_pull_option_like_remote")
  }

  @Test
  func schemasRejectRemoteOrRefPayloadForPullAndPush() throws {
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        remoteSyncActions: GitRemoteSyncActionHandlers(
          resolve: { request, _ in
            .accepted(request.id == "git.pull" ? .pull : .push)
          })))

    for request in [
      ActionRequest(id: "git.pull", payload: ["remote": .string("origin")]),
      ActionRequest(id: "git.push", payload: ["ref": .string("refs/heads/main")]),
    ] {
      guard
        case .unavailable(let unavailable) = dispatcher.availability(
          request, context: Self.localContext)
      else {
        Issue.record("Expected payload rejection")
        continue
      }
      #expect(unavailable.diagnosticCode == "invalid_payload")
    }
  }

  @MainActor @Test
  func remoteRepositoryReachesValidatedRuntimeForEveryNetworkAction() async throws {
    let profile = try SSHProfileEditableDraft(displayName: "remote", address: "remote.invalid")
      .makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
    let id = GitRepositoryID(root: "/repo", endpoint: .ssh(try SSHPaneLaunchIdentity(profile: profile)))
    let context = ActionContextSnapshot(selectedPane: Self.remoteContext.selectedPane,
      lastTerminalLikePane: Self.remoteContext.lastTerminalLikePane,
      repo: RepoActionContext(root: id.root, repositoryID: id, branch: "main", contextGeneration: 4))
    var dispatched: [GitRemoteSyncAction] = []
    let handlers = GitRemoteSyncActionHandlers(resolve: { request, _ in
      switch request.id.rawValue {
      case "git.fetch": .accepted(.fetch(try! GitRemoteName("origin")))
      case "git.pull": .accepted(.pull)
      case "git.push": .accepted(.push)
      default: .accepted(.publish(try! GitRemoteName("origin")))
      }
    }, dispatch: { action, captured in
      #expect(captured.repo?.repositoryID == id)
      dispatched.append(action)
      return .succeeded
    })
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns(remoteSyncActions: handlers))
    for actionID in ["git.fetch", "git.pull", "git.push", "git.publish"] as [ActionID] {
      let result = try await dispatcher.dispatchAsync(ActionRequest(id: actionID), context: context)
      guard case .succeeded = result else { Issue.record("Remote action did not reach runtime"); continue }
    }
    #expect(dispatched.count == 4)
    let staleLocal = ActionContextSnapshot(selectedPane: context.selectedPane, repo: Self.localContext.repo)
    #expect(dispatcher.availability(ActionRequest(id: "git.push"), context: staleLocal)
      == .unavailable(GitRemoteSyncActionHandlers.remoteContext()))
  }

  @Test
  func focusedLocalPaneIsNotMadeRemoteByTheLastSSHTerminal() throws {
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        remoteSyncActions: GitRemoteSyncActionHandlers(resolve: { _, _ in .accepted(.push) })))
    let context = ActionContextSnapshot(
      selectedPane: PaneActionContext(id: "diff", index: 2, kind: .diff, title: "Diff"),
      lastTerminalLikePane: Self.remoteContext.lastTerminalLikePane,
      repo: Self.localContext.repo)
    #expect(dispatcher.availability(ActionRequest(id: "git.push"), context: context) == .available)
  }

  private static func remotePayload(_ request: ActionRequest) -> String? {
    guard case .string(let value) = request.payload["remote"] else { return nil }
    return value
  }

  private static let localContext = ActionContextSnapshot(
    repo: RepoActionContext(root: "/repo", branch: "main", contextGeneration: 4))

  private static let remoteContext = ActionContextSnapshot(
    selectedPane: PaneActionContext(
      id: "ssh", index: 0, kind: .sshTerminal, title: "SSH", remoteCWD: "/repo"),
    lastTerminalLikePane: TerminalLikeActionContext(id: "ssh", remoteCWD: "/repo"))
}

private final class RemoteSyncResolutionProbe: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0

  var count: Int {
    lock.withLock { value }
  }

  func record() {
    lock.withLock { value += 1 }
  }
}
