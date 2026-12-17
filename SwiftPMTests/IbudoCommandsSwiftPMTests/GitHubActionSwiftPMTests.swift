import Foundation
import IbudoCore
import Testing

@testable import IbudoCommands

struct GitHubActionSwiftPMTests {
  private static let actionIDs: [ActionID] = [
    "github.refresh_pull_requests",
    "github.select_pull_request_list",
    "github.open_create_pull_request_modal",
    "github.create_pull_request",
    "github.open_pull_request",
    "github.copy_pull_request_url",
    "github.checkout_pull_request",
    "github.cancel_checkout",
    "github.close_pull_request",
    "github.open_merge_pull_request_modal",
    "github.merge_pull_request",
  ]

  @Test
  func catalogRegistersExactlyTheStableGitHubActionFamily() throws {
    let registry = try ActionRegistry.builtIns()

    expectEqual(
      registry.allDescriptors().map(\.id).filter { $0.rawValue.hasPrefix("github.") },
      Self.actionIDs
    )
  }

  @Test
  func payloadSchemasExposeOnlyOpaqueRuntimeAndSessionIdentifiers() throws {
    let registry = try ActionRegistry.builtIns()
    let fields = Dictionary(
      uniqueKeysWithValues: try Self.actionIDs.map { actionID in
        let descriptor = try #require(registry.descriptor(for: actionID))
        return (actionID, Set(descriptor.payloadSchema.fields.keys))
      })

    expectEqual(fields["github.refresh_pull_requests"], ["target_id"])
    expectEqual(
      fields["github.select_pull_request_list"], ["target_id", "filter", "current_branch"])
    expectEqual(fields["github.open_create_pull_request_modal"], ["target_id"])
    expectEqual(fields["github.create_pull_request"], ["target_id", "form_id"])
    expectEqual(fields["github.open_pull_request"], ["target_id", "destination"])
    expectEqual(fields["github.copy_pull_request_url"], ["target_id"])
    expectEqual(fields["github.checkout_pull_request"], ["target_id"])
    expectEqual(fields["github.close_pull_request"], ["target_id"])
    expectEqual(fields["github.open_merge_pull_request_modal"], ["target_id"])
    expectEqual(fields["github.merge_pull_request"], ["target_id", "form_id"])

    let forbidden = [
      "repository_id", "repository", "repo", "repo_path", "owner", "name", "pr_number",
      "pull_request_number", "head_ref", "head_oid", "url", "title", "body",
    ]
    for descriptor in registry.allDescriptors().filter({ $0.id.rawValue.hasPrefix("github.") }) {
      expectTrue(Set(descriptor.payloadSchema.fields.keys).isDisjoint(with: forbidden))
    }
  }

  @Test
  func presentationActionsDoNotRecordMutationActivityOrMutateExternalState() throws {
    let registry = try ActionRegistry.builtIns()

    for actionID in [
      "github.open_create_pull_request_modal",
      "github.open_pull_request",
      "github.open_merge_pull_request_modal",
    ] as [ActionID] {
      let descriptor = try #require(registry.descriptor(for: actionID))
      expectFalse(descriptor.recordsActivity)
      expectFalse(descriptor.sideEffects.contains(.mutatesExternalState))
    }

    for actionID in [
      "github.refresh_pull_requests",
      "github.create_pull_request",
      "github.checkout_pull_request",
      "github.close_pull_request",
      "github.merge_pull_request",
    ] as [ActionID] {
      let descriptor = try #require(registry.descriptor(for: actionID))
      expectTrue(descriptor.recordsActivity)
      expectTrue(descriptor.asyncHandler != nil)
    }
    let selection = try #require(
      registry.descriptor(for: "github.select_pull_request_list"))
    expectFalse(selection.recordsActivity)
    expectFalse(selection.sideEffects.contains(.mutatesExternalState))
  }

  @Test
  @MainActor
  func handlerRecomputesAvailabilityBeforeDispatch() async throws {
    let state = AvailabilityState()
    let probe = GitHubActionProbe()
    let handlers = GitHubActionHandlers(
      availability: { _, _ in state.available ? .available : .unavailable(Self.stale()) },
      refreshPullRequests: { _, _ in
        probe.calls += 1
        return .succeeded
      }
    )
    let registry = try ActionRegistry.builtIns(gitHubActions: handlers)
    let descriptor = try #require(registry.descriptor(for: "github.refresh_pull_requests"))
    let request = ActionRequest(
      id: descriptor.id, payload: ["target_id": .string("opaque-target")])

    expectEqual(descriptor.availability(request, ActionContextSnapshot()), .available)
    state.available = false
    let result = try await descriptor.asyncHandler?(
      request, ActionContextSnapshot(), .none, { $0() })

    expectEqual(result, .unavailable(Self.stale()))
    expectEqual(probe.calls, 0)
  }

  @Test
  @MainActor
  func refreshRoutesSelectedListRequestThroughRegisteredAction() async throws {
    let probe = GitHubActionProbe()
    let handlers = GitHubActionHandlers(
      availability: { _, _ in .available },
      refreshPullRequests: { _, _ in
        probe.calls += 1
        return .succeeded
      })
    let registry = try ActionRegistry.builtIns(gitHubActions: handlers)
    let descriptor = try #require(registry.descriptor(for: "github.refresh_pull_requests"))
    let request = ActionRequest(
      id: descriptor.id, payload: ["target_id": .string("opaque-target")])

    _ = try await descriptor.asyncHandler?(
      request, ActionContextSnapshot(), .none, { $0() })

    expectEqual(probe.calls, 1)
  }

  @Test
  @MainActor
  func presentationDispatchDoesNotInvokeMutationHandler() throws {
    let probe = GitHubActionProbe()
    let handlers = GitHubActionHandlers(
      availability: { _, _ in .available },
      openCreatePullRequestModal: { targetID, _ in
        probe.presentationTarget = targetID
        return .succeeded
      },
      createPullRequest: { _, _, _ in
        probe.calls += 1
        return .succeeded
      }
    )
    let registry = try ActionRegistry.builtIns(gitHubActions: handlers)
    let descriptor = try #require(
      registry.descriptor(for: "github.open_create_pull_request_modal"))
    let result = descriptor.handler(
      ActionRequest(id: descriptor.id, payload: ["target_id": .string("opaque-target")]),
      ActionContextSnapshot(), .none)

    expectEqual(result, .succeeded(ActionDispatchReceipt(actionID: descriptor.id)))
    expectEqual(probe.presentationTarget, "opaque-target")
    expectEqual(probe.calls, 0)
  }

  @Test
  @MainActor
  func pullRequestURLActionsRouteOpaqueTargetAndTypedDestination() throws {
    let probe = GitHubActionProbe()
    let handlers = GitHubActionHandlers(
      availability: { _, _ in .available },
      openPullRequest: { targetID, destination, _ in
        probe.presentationTarget = targetID
        probe.destination = destination
        return .succeeded
      },
      copyPullRequestURL: { targetID, _ in
        probe.copyTarget = targetID
        return .succeeded
      })
    let registry = try ActionRegistry.builtIns(gitHubActions: handlers)
    let open = try #require(registry.descriptor(for: "github.open_pull_request"))
    let copy = try #require(registry.descriptor(for: "github.copy_pull_request_url"))

    let openResult = open.handler(
      ActionRequest(
        id: open.id,
        payload: [
          "target_id": .string("opaque-open"),
          "destination": .string("embedded_browser"),
        ]),
      ActionContextSnapshot(), .none)
    let copyResult = copy.handler(
      ActionRequest(id: copy.id, payload: ["target_id": .string("opaque-copy")]),
      ActionContextSnapshot(), .none)

    expectEqual(openResult, .succeeded(ActionDispatchReceipt(actionID: open.id)))
    expectEqual(copyResult, .succeeded(ActionDispatchReceipt(actionID: copy.id)))
    expectEqual(probe.presentationTarget, "opaque-open")
    expectEqual(probe.destination, .embeddedBrowser)
    expectEqual(probe.copyTarget, "opaque-copy")
  }

  @Test
  @MainActor
  func invalidPullRequestDestinationReturnsExplicitResultWithoutOpening() throws {
    let probe = GitHubActionProbe()
    let handlers = GitHubActionHandlers(
      availability: { _, _ in .available },
      openPullRequest: { _, _, _ in
        probe.mark()
        return .succeeded
      })
    let registry = try ActionRegistry.builtIns(gitHubActions: handlers)
    let open = try #require(registry.descriptor(for: "github.open_pull_request"))

    for destination in ["unsupported", ""] {
      let result = open.handler(
        ActionRequest(
          id: open.id,
          payload: [
            "target_id": .string("opaque-open"),
            "destination": .string(destination),
          ]),
        ActionContextSnapshot(), .none)
      expectEqual(result, .unavailable(GitHubActionHandlers.invalidDestination()))
    }
    expectEqual(probe.calls, 0)
  }

  @Test
  @MainActor
  func remoteContextWithoutRuntimeCapabilityStartsNoGitHubOperationForAnyAction() async throws {
    let probe = GitHubActionProbe()
    let handlers = GitHubActionHandlers(
      availability: { _, _ in .unavailable(GitHubActionHandlers.remoteUnavailable()) },
      refreshPullRequests: { _, _ in
        probe.mark()
        return .succeeded
      },
      openCreatePullRequestModal: { _, _ in
        probe.mark()
        return .succeeded
      },
      createPullRequest: { _, _, _ in
        probe.mark()
        return .succeeded
      },
      openPullRequest: { _, _, _ in
        probe.mark()
        return .succeeded
      },
      copyPullRequestURL: { _, _ in
        probe.mark()
        return .succeeded
      },
      checkoutPullRequest: { _, _, _ in
        probe.mark()
        return .succeeded(ActionDispatchReceipt(actionID: "github.checkout_pull_request"))
      },
      closePullRequest: { _, _, _ in
        probe.mark()
        return .succeeded(ActionDispatchReceipt(actionID: "github.close_pull_request"))
      },
      openMergePullRequestModal: { _, _ in
        probe.mark()
        return .succeeded
      },
      mergePullRequest: { _, _, _, _ in
        probe.mark()
        return .succeeded(
          ActionDispatchReceipt(actionID: "github.merge_pull_request"))
      })
    let registry = try ActionRegistry.builtIns(gitHubActions: handlers)
    let remotePane = PaneActionContext(
      id: "remote", index: 0, kind: .sshTerminal, title: "Remote", remoteCWD: "/repo")
    let context = ActionContextSnapshot(selectedPane: remotePane)

    for actionID in Self.actionIDs {
      let descriptor = try #require(registry.descriptor(for: actionID))
      let request = ActionRequest(
        id: actionID,
        payload: Dictionary(
          uniqueKeysWithValues: descriptor.payloadSchema.fields.keys.map {
            ($0, .string("opaque-\($0)"))
          }))
      if let handler = descriptor.asyncHandler {
        _ = try await handler(request, context, .none, { $0() })
      } else {
        _ = descriptor.handler(request, context, .none)
      }
    }

    expectEqual(probe.calls, 0)
  }

  @Test func remoteContextWithTargetDefersAdmissionToRepositoryRuntime() {
    let pane = PaneActionContext(id: "remote", index: 0, kind: .sshTerminal, title: "Remote", remoteCWD: "/repo")
    let request = ActionRequest(id: "github.refresh_pull_requests", payload: ["target_id": .string("bound-target")])
    expectEqual(GitHubActionHandlers.baseAvailability(request, ActionContextSnapshot(selectedPane: pane)), .available)
  }

  @Test
  func paletteExposesRepositoryAndCapturedCurrentPullRequestCommands() throws {
    let context = RootSearchContext(
      capturedActionContext: ActionContextSnapshot(), activeContexts: [.gitPanel],
      paletteOpen: true)
    let rows = GitHubActionRootSearchSource(
      repositoryTargetID: "repository-target",
      currentPullRequestTargetID: "pull-request-target"
    ).rows(context: context)

    expectEqual(
      rows.map(\.title),
      [
        "Sync Pull Requests",
        "Create Pull Request",
        "Cancel Pull Request Checkout",
        "Open Current Pull Request",
        "Copy Current Pull Request URL",
        "Checkout Current Pull Request",
        "Close Current Pull Request",
        "Merge Current Pull Request",
      ])
    expectEqual(rows.map(\.kind), Array(repeating: .action, count: 8))
    expectEqual(
      rows.map(\.primaryAction.payload),
      [
        ["target_id": .string("repository-target")],
        ["target_id": .string("repository-target")],
        ["target_id": .string("repository-target")],
        ["target_id": .string("pull-request-target")],
        ["target_id": .string("pull-request-target")],
        ["target_id": .string("pull-request-target")],
        ["target_id": .string("pull-request-target")],
        ["target_id": .string("pull-request-target")],
      ])

    let noCurrentRows = GitHubActionRootSearchSource(
      repositoryTargetID: "repository-target", currentPullRequestTargetID: nil
    ).rows(context: context)
    expectEqual(
      noCurrentRows.map(\.title),
      ["Sync Pull Requests", "Create Pull Request", "Cancel Pull Request Checkout"])

    let stateValidRows = GitHubActionRootSearchSource(
      repositoryTargetID: "repository-target",
      currentPullRequestTargetID: "pull-request-target",
      availability: { request, _ in
        request.id == "github.checkout_pull_request"
          || request.id == "github.open_merge_pull_request_modal"
          ? .unavailable(Self.stale()) : .available
      }
    ).rows(context: context)
    expectEqual(
      stateValidRows.map(\.title),
      [
        "Sync Pull Requests", "Create Pull Request", "Cancel Pull Request Checkout",
        "Open Current Pull Request", "Copy Current Pull Request URL", "Close Current Pull Request",
      ])
  }

  @Test
  func paletteGitHubRowsRequireTheGitContextAndListLoadedPullRequests() throws {
    let source = GitHubActionRootSearchSource(
      repositoryTargetID: "repository-target", currentPullRequestTargetID: "pull-request-target")
    let outsideRepo = RootSearchContext(
      capturedActionContext: ActionContextSnapshot(), activeContexts: [.workspace],
      paletteOpen: true)
    expectEqual(source.rows(context: outsideRepo).count, 0)

    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "acme/widgets")
    let id = try GitHubPullRequestID(repositoryID: repository, number: 7)
    let summary = try GitHubPullRequestSummary(
      id: id, title: "Fix palette", state: .open, isDraft: false, baseRefName: "main",
      headRefName: "fix", headObjectID: try GitObjectID(String(repeating: "a", count: 40)),
      headRepositoryID: repository, crossRepository: .no, mergeability: .mergeable,
      mergeState: .clean, url: URL(string: "https://github.com/acme/widgets/pull/7")!,
      updatedAt: Date())
    let inRepo = RootSearchContext(
      capturedActionContext: ActionContextSnapshot(), activeContexts: [.gitPanel],
      paletteOpen: true)
    let rows = source.pullRequestRows(
      [summary], targetIDs: [id: "pr-7-target"], idPrefix: "github:local", context: inRepo)
    expectEqual(rows.map(\.id), ["github:local:github.com:acme/widgets:7"])
    expectEqual(rows.map(\.title), ["#7 Fix palette"])
    expectEqual(rows.map(\.kind), [.pullRequest])
    expectEqual(
      rows.first?.secondaryActions.map(\.actionID),
      [
        "github.open_pull_request", "github.open_pull_request", "github.checkout_pull_request",
        "github.close_pull_request", "github.open_merge_pull_request_modal",
        "github.copy_pull_request_url",
      ])
    expectEqual(source.pullRequestRows(
      [summary], targetIDs: [:], idPrefix: "github:local", context: inRepo).count, 0)
    expectEqual(source.pullRequestRows(
      [summary], targetIDs: [id: "pr-7-target"], idPrefix: "github:local", context: outsideRepo)
      .count, 0)
  }

  @Test
  func pullRequestRowIDSurvivesANewProjectionTargetID() throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "acme/widgets")
    let id = try GitHubPullRequestID(repositoryID: repository, number: 7)
    let summary = try GitHubPullRequestSummary(
      id: id, title: "Fix palette", state: .open, isDraft: false, baseRefName: "main",
      headRefName: "fix", headObjectID: try GitObjectID(String(repeating: "a", count: 40)),
      headRepositoryID: repository, crossRepository: .no, mergeability: .mergeable,
      mergeState: .clean, url: URL(string: "https://github.com/acme/widgets/pull/7")!,
      updatedAt: Date())
    let source = GitHubActionRootSearchSource(
      repositoryTargetID: "repository-target", currentPullRequestTargetID: nil)
    let context = RootSearchContext(
      capturedActionContext: ActionContextSnapshot(), activeContexts: [.gitPanel],
      paletteOpen: true)

    let first = try #require(
      source.pullRequestRows(
        [summary], targetIDs: [id: "target-1"], idPrefix: "github:local", context: context
      ).first)
    let refreshed = try #require(
      source.pullRequestRows(
        [summary], targetIDs: [id: "target-2"], idPrefix: "github:local", context: context
      ).first)

    expectEqual(first.id, refreshed.id)
    #expect(first.primaryAction.payload?["target_id"] != refreshed.primaryAction.payload?["target_id"])
    expectEqual(first.usageID, refreshed.usageID)
  }

  @Test
  func eachPullRequestRowHasItsOwnUsageID() throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "acme/widgets")
    func summary(_ number: Int) throws -> GitHubPullRequestSummary {
      try GitHubPullRequestSummary(
        id: try GitHubPullRequestID(repositoryID: repository, number: number),
        title: "PR \(number)", state: .open, isDraft: false, baseRefName: "main",
        headRefName: "fix", headObjectID: try GitObjectID(String(repeating: "a", count: 40)),
        headRepositoryID: repository, crossRepository: .no, mergeability: .mergeable,
        mergeState: .clean, url: URL(string: "https://github.com/acme/widgets/pull/\(number)")!,
        updatedAt: Date())
    }
    let (one, two) = (try summary(1), try summary(2))
    let source = GitHubActionRootSearchSource(
      repositoryTargetID: "repository-target", currentPullRequestTargetID: nil)
    let context = RootSearchContext(
      capturedActionContext: ActionContextSnapshot(), activeContexts: [.gitPanel],
      paletteOpen: true)

    let rows = source.pullRequestRows(
      [one, two], targetIDs: [one.id: "t1", two.id: "t2"], idPrefix: "github:local",
      context: context)

    #expect(rows.count == 2)
    #expect(rows[0].usageID != rows[1].usageID)
    #expect(rows.allSatisfy { $0.usageID != $0.actionID })
  }

  @Test
  func closedPullRequestListsItsDisabledMutationsWithReasons() throws {
    let repository = try GitHubRepositoryID(host: "github.com", nameWithOwner: "acme/widgets")
    let id = try GitHubPullRequestID(repositoryID: repository, number: 7)
    let summary = try GitHubPullRequestSummary(
      id: id, title: "Old", state: .closed, isDraft: false, baseRefName: "main",
      headRefName: "old", headObjectID: try GitObjectID(String(repeating: "a", count: 40)),
      headRepositoryID: repository, crossRepository: .no, mergeability: .mergeable,
      mergeState: .clean, url: URL(string: "https://github.com/acme/widgets/pull/7")!,
      updatedAt: Date())
    let source = GitHubActionRootSearchSource(
      repositoryTargetID: "repository-target", currentPullRequestTargetID: nil,
      availability: { request, _ in
        switch request.id {
        case "github.checkout_pull_request", "github.close_pull_request",
          "github.open_merge_pull_request_modal":
          .unavailable(
            ActionUnavailable(reason: "Pull request is closed.", diagnosticCode: "closed"))
        default: .available
        }
      })
    let context = RootSearchContext(
      capturedActionContext: ActionContextSnapshot(), activeContexts: [.gitPanel],
      paletteOpen: true)

    let row = try #require(
      source.pullRequestRows(
        [summary], targetIDs: [id: "pr-7"], idPrefix: "github:local", context: context
      ).first)

    let byTitle = Dictionary(uniqueKeysWithValues: row.secondaryActions.map { ($0.title, $0) })
    for title in ["Checkout", "Close Pull Request", "Merge…"] {
      #expect(byTitle[title]?.enabled == false)
      #expect(byTitle[title]?.unavailableReason == "Pull request is closed.")
      #expect(byTitle[title]?.isListed == true)
    }
    #expect(byTitle["Copy URL"]?.enabled == true)
    #expect(byTitle["Open in Browser Pane"]?.enabled == true)
  }

  private static func stale() -> ActionUnavailable {
    ActionUnavailable(
      reason: "The captured GitHub target is stale.", diagnosticCode: "stale_github_target")
  }
}

private final class AvailabilityState: @unchecked Sendable {
  var available = true
}

@MainActor
private final class GitHubActionProbe {
  var calls = 0
  var presentationTarget: String?
  var copyTarget: String?
  var destination: GitHubPullRequestOpenDestination?

  func mark() {
    calls += 1
  }
}
