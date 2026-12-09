import Foundation
import IbudoCore
import Testing

@testable import IbudoCommands

@MainActor
struct GitBranchActionSwiftPMTests {
  @Test
  func descriptorsDeclareExactSchemasEffectsAndActivityPolicy() throws {
    let registry = try ActionRegistry.builtIns(
      gitActions: .unavailable,
      gitBranchActions: .unavailable
    )

    let expected: [ActionID: ([String], ActionSideEffects, Bool)] = [
      "git.create_branch": (
        ["name", "repository_id"], [.mutatesExternalState], true
      ),
      "git.open_rename_current_branch_modal": (
        ["current_full_ref_name", "repository_id"], [.mutatesSession], false
      ),
      "git.rename_current_branch": (
        ["current_full_ref_name", "new_name", "repository_id"], [.mutatesExternalState], true
      ),
      "git.open_checkout_remote_branch_modal": (
        ["proposed_local_name", "remote_full_ref_name", "repository_id"], [.mutatesSession], false
      ),
      "git.checkout_remote_branch": (
        ["local_name", "remote_full_ref_name", "repository_id"], [.mutatesExternalState], true
      ),
      "git.switch_branch": (
        ["full_ref_name", "repository_id"], [.mutatesExternalState], true
      ),
      "git.delete_branch": (
        ["full_ref_name", "object_id", "repository_id"], [.mutatesExternalState], true
      ),
      "git.fast_forward_branch": (
        ["full_ref_name", "repository_id"], [.mutatesExternalState], true
      ),
      "git.set_upstream": (
        ["full_ref_name", "repository_id", "upstream_full_ref_name"], [.mutatesExternalState], true
      ),
      "git.unset_upstream": (
        ["full_ref_name", "repository_id"], [.mutatesExternalState], true
      ),
    ]

    for (actionID, contract) in expected {
      let descriptor = try #require(registry.descriptor(for: actionID))
      #expect(descriptor.payloadSchema.fields.keys.sorted() == contract.0)
      #expect(descriptor.payloadSchema.fields.values.allSatisfy { $0.isRequired })
      #expect(descriptor.sideEffects == contract.1)
      #expect(descriptor.recordsActivity == contract.2)
      #expect(descriptor.context == ActionContext.gitPanel)
      #expect((descriptor.asyncHandler != nil) == contract.2)
      #expect(!descriptor.requiresConfirmation)
    }
  }

  @Test(arguments: ["local", "one.invalid", "two.invalid"])
  func handlersDispatchTypedTargetsWithCapturedContext(host: String) async throws {
    let endpoint: GitRepositoryEndpoint
    if host == "local" { endpoint = .local }
    else {
      let profile = try SSHProfileEditableDraft(displayName: "fixture", address: host)
        .makeProfile(createdAt: .distantPast, updatedAt: .distantPast)
      endpoint = .ssh(try SSHPaneLaunchIdentity(profile: profile))
    }
    let repositoryID = GitRepositoryID(root: "/repo", endpoint: endpoint)
    var calls: [String] = []
    let actions = GitBranchActionHandlers(
      openRenameCurrentBranchModal: { target, context in
        #expect(target.repositoryID == repositoryID)
        calls.append(
          "open-rename:\(target.repositoryID.root):\(target.fullRefName):\(context.repo?.contextGeneration ?? -1)"
        )
        return .succeeded
      },
      openCheckoutRemoteBranchModal: { target, context in
        #expect(target.repositoryID == repositoryID)
        calls.append(
          "open-checkout:\(target.repositoryID.root):\(target.fullRefName):\(target.proposedLocalName):\(context.repo?.contextGeneration ?? -1)"
        )
        return .succeeded
      },
      createBranch: { target, context in
        #expect(target.repositoryID == repositoryID)
        calls.append(
          "create:\(target.repositoryID.root):\(target.name):\(context.repo?.contextGeneration ?? -1)"
        )
        return .succeeded
      },
      renameCurrentBranch: { target, context in
        #expect(target.repositoryID == repositoryID)
        calls.append(
          "rename:\(target.currentFullRefName):\(target.newName):\(context.repo?.contextGeneration ?? -1)"
        )
        return .succeeded
      },
      checkoutRemoteBranch: { target, context in
        #expect(target.repositoryID == repositoryID)
        calls.append(
          "checkout:\(target.remoteFullRefName):\(target.localName):\(context.repo?.contextGeneration ?? -1)"
        )
        return .succeeded
      },
      switchBranch: { target, context in
        #expect(target.repositoryID == repositoryID)
        calls.append("switch:\(target.fullRefName):\(context.repo?.contextGeneration ?? -1)")
        return .succeeded
      },
      deleteBranch: { target, context, confirmation in
        #expect(target.repositoryID == repositoryID)
        calls.append(
          "delete:\(target.fullRefName):\(target.objectID.rawValue):\(context.repo?.contextGeneration ?? -1):\(confirmation)"
        )
        return .succeeded(ActionDispatchReceipt(actionID: "git.delete_branch"))
      },
      fastForwardBranch: { target, context in
        #expect(target.repositoryID == repositoryID)
        calls.append("ff:\(target.fullRefName):\(context.repo?.contextGeneration ?? -1)")
        return .succeeded
      },
      setUpstream: { target, context in
        #expect(target.repositoryID == repositoryID)
        calls.append(
          "set-upstream:\(target.fullRefName):\(target.upstreamFullRefName):\(context.repo?.contextGeneration ?? -1)"
        )
        return .succeeded
      },
      unsetUpstream: { target, context in
        #expect(target.repositoryID == repositoryID)
        calls.append("unset-upstream:\(target.fullRefName):\(context.repo?.contextGeneration ?? -1)")
        return .succeeded
      }
    )
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        gitActions: .unavailable,
        gitBranchActions: actions
      ))
    let context = ActionContextSnapshot(
      repo: RepoActionContext(root: "/repo", repositoryID: repositoryID, branch: "main", contextGeneration: 41)
    )
    let requests = [
      ActionRequest(
        id: "git.open_rename_current_branch_modal",
        payload: [
          "repository_id": .string("/repo"),
          "current_full_ref_name": .string("refs/heads/main"),
        ]),
      ActionRequest(
        id: "git.open_checkout_remote_branch_modal",
        payload: [
          "repository_id": .string("/repo"),
          "remote_full_ref_name": .string("refs/remotes/origin/topic"),
          "proposed_local_name": .string("topic"),
        ]),
      ActionRequest(
        id: "git.create_branch",
        payload: ["repository_id": .string("/repo"), "name": .string("topic")]),
      ActionRequest(
        id: "git.rename_current_branch",
        payload: [
          "repository_id": .string("/repo"),
          "current_full_ref_name": .string("refs/heads/main"),
          "new_name": .string("trunk"),
        ]),
      ActionRequest(
        id: "git.checkout_remote_branch",
        payload: [
          "repository_id": .string("/repo"),
          "remote_full_ref_name": .string("refs/remotes/origin/topic"),
          "local_name": .string("topic"),
        ]),
      ActionRequest(
        id: "git.switch_branch",
        payload: [
          "repository_id": .string("/repo"),
          "full_ref_name": .string("refs/heads/topic"),
        ]),
      ActionRequest(
        id: "git.delete_branch",
        payload: [
          "repository_id": .string("/repo"),
          "full_ref_name": .string("refs/heads/old"),
          "object_id": .string("deadbeefdeadbeefdeadbeefdeadbeefdeadbeef"),
        ]),
      ActionRequest(
        id: "git.fast_forward_branch",
        payload: ["repository_id": .string("/repo"), "full_ref_name": .string("refs/heads/topic")]),
      ActionRequest(
        id: "git.set_upstream",
        payload: [
          "repository_id": .string("/repo"),
          "full_ref_name": .string("refs/heads/topic"),
          "upstream_full_ref_name": .string("refs/remotes/origin/topic"),
        ]),
      ActionRequest(
        id: "git.unset_upstream",
        payload: ["repository_id": .string("/repo"), "full_ref_name": .string("refs/heads/topic")]),
    ]

    for request in requests {
      let result = try await dispatcher.dispatchAsync(request, context: context)
      #expect(result == .succeeded(ActionDispatchReceipt(actionID: request.id)))
    }

    #expect(
      calls == [
        "open-rename:/repo:refs/heads/main:41",
        "open-checkout:/repo:refs/remotes/origin/topic:topic:41",
        "create:/repo:topic:41",
        "rename:refs/heads/main:trunk:41",
        "checkout:refs/remotes/origin/topic:topic:41",
        "switch:refs/heads/topic:41",
        "delete:refs/heads/old:deadbeefdeadbeefdeadbeefdeadbeefdeadbeef:41:none",
        "ff:refs/heads/topic:41",
        "set-upstream:refs/heads/topic:refs/remotes/origin/topic:41",
        "unset-upstream:refs/heads/topic:41",
      ])
  }

  @Test
  func availabilityRejectsMissingRepositoryStaleIdentityAndMissingTarget() throws {
    let registry = try ActionRegistry.builtIns(
      gitActions: .unavailable,
      gitBranchActions: .unavailable
    )
    let descriptor = try #require(registry.descriptor(for: "git.switch_branch"))
    let validPayload: [String: ActionPayload] = [
      "repository_id": .string("/repo"),
      "full_ref_name": .string("refs/heads/topic"),
    ]

    #expect(
      descriptor.availability(
        ActionRequest(id: descriptor.id, payload: validPayload),
        ActionContextSnapshot()
      ) == .unavailable(GitBranchActionHandlers.missingResolvedRepo())
    )
    #expect(
      descriptor.availability(
        ActionRequest(id: descriptor.id, payload: validPayload),
        ActionContextSnapshot(repo: RepoActionContext(root: "/repo", branch: "main"))
      ) == .unavailable(GitBranchActionHandlers.staleContext())
    )
    #expect(
      descriptor.availability(
        ActionRequest(id: descriptor.id, payload: validPayload),
        ActionContextSnapshot(
          repo: RepoActionContext(root: "/other", branch: "main", contextGeneration: 2)
        )
      ) == .unavailable(GitBranchActionHandlers.repositoryMismatch())
    )
    #expect(
      descriptor.availability(
        ActionRequest(
          id: descriptor.id,
          payload: ["repository_id": .string("/repo")]
        ),
        ActionContextSnapshot(
          repo: RepoActionContext(root: "/repo", branch: "main", contextGeneration: 2)
        )
      ) == .unavailable(GitBranchActionHandlers.missingTarget())
    )

    let remoteContext = ActionContextSnapshot(
      selectedPane: PaneActionContext(
        id: "ssh-pane", index: 1, kind: .sshTerminal, title: "SSH", remoteCWD: "/srv/repo"),
      lastTerminalLikePane: TerminalLikeActionContext(
        id: "ssh-pane",
        remoteCWD: "/srv/repo"
      )
    )
    #expect(
      descriptor.availability(
        ActionRequest(id: descriptor.id, payload: validPayload),
        remoteContext
      ) == .unavailable(GitBranchActionHandlers.remoteGitUnavailable())
    )
    #expect(
      descriptor.availability(
        ActionRequest(
          id: descriptor.id,
          payload: [
            "repository_id": .string("/repo"),
            "full_ref_name": .string("refs/remotes/origin/topic"),
          ]
        ),
        ActionContextSnapshot(
          repo: RepoActionContext(root: "/repo", branch: "main", contextGeneration: 2)
        )
      ) == .unavailable(GitBranchActionHandlers.wrongRefKind())
    )

    let setUpstream = try #require(registry.descriptor(for: "git.set_upstream"))
    for (branch, upstream) in [
      ("refs/remotes/origin/topic", "refs/remotes/origin/topic"),
      ("refs/heads/topic", "refs/heads/other"),
    ] {
      #expect(
        setUpstream.availability(
          ActionRequest(
            id: setUpstream.id,
            payload: [
              "repository_id": .string("/repo"),
              "full_ref_name": .string(branch),
              "upstream_full_ref_name": .string(upstream),
            ]),
          ActionContextSnapshot(
            repo: RepoActionContext(root: "/repo", branch: "main", contextGeneration: 2))
        ) == .unavailable(GitBranchActionHandlers.wrongRefKind())
      )
    }

    let create = try #require(registry.descriptor(for: "git.create_branch"))
    let localContext = ActionContextSnapshot(
      repo: RepoActionContext(root: "/repo", branch: "main", contextGeneration: 2)
    )
    for invalidName in [" topic", "topic..next", "topic name", "topic.lock", "-topic"] {
      #expect(
        create.availability(
          ActionRequest(
            id: create.id,
            payload: [
              "repository_id": .string("/repo"),
              "name": .string(invalidName),
            ]
          ),
          localContext
        ) == .unavailable(GitBranchActionHandlers.invalidExplicitName())
      )
    }
    for validName in ["topic+next", "release-1.0", "feature/@home", "føø", "topic\u{00a0}next"] {
      #expect(
        create.availability(
          ActionRequest(
            id: create.id,
            payload: [
              "repository_id": .string("/repo"),
              "name": .string(validName),
            ]
          ),
          localContext
        ) == .unavailable(GitBranchActionHandlers.unavailableRuntime())
      )
    }
  }

  /// Git reports `/private/tmp/...` for a repo under `/tmp`; Foundation's symlink resolution
  /// strips `/private`, so the payload root must not be resolved again before comparing.
  @Test
  func availabilityAcceptsTheRowRootOfARepositoryUnderPrivate() throws {
    let registry = try ActionRegistry.builtIns(
      gitActions: .unavailable, gitBranchActions: .unavailable)
    let descriptor = try #require(registry.descriptor(for: "git.switch_branch"))
    let repositoryID = GitRepositoryID(serverCanonicalRoot: "/private/tmp")
    let context = ActionContextSnapshot(
      repo: RepoActionContext(
        root: "/private/tmp", repositoryID: repositoryID, branch: "main", contextGeneration: 2))
    let request = ActionRequest(
      id: descriptor.id,
      payload: [
        "repository_id": .string(repositoryID.root),
        "full_ref_name": .string("refs/heads/topic"),
      ])

    #expect(
      descriptor.availability(request, context)
        == .unavailable(GitBranchActionHandlers.unavailableRuntime()))
  }
}
