import IbudoCore
import Testing

@testable import IbudoCommands

@MainActor
struct GitActionSwiftPMTests {
  @Test
  func amendUsesStagedAvailabilityAndDispatchesTrimmedMessage() throws {
    var messages: [String?] = []
    let actions = GitActionHandlers(openDiffPane: { _, _, _ in .succeeded },
      amend: { _, message, _ in messages.append(message); return .succeeded })
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns(gitActions: actions))
    let request = ActionRequest(id: "git.amend", payload: ["message": .string("  amended  ")])
    let unstaged = ActionContextSnapshot(repo: RepoActionContext(root: "/repo", branch: "main"))
    _ = dispatcher.dispatch(request, context: unstaged)
    #expect(messages.isEmpty)
    let staged = ActionContextSnapshot(repo: RepoActionContext(root: "/repo", branch: "main", hasStagedChanges: true))
    _ = dispatcher.dispatch(request, context: staged)
    #expect(messages == ["amended"])
  }

  @Test
  func nativeHistoryAndStashActionsDispatchValidatedTypedPayloadsAsync() async throws {
    var calls: [String] = []
    let actions = GitActionHandlers(
      openDiffPane: { _, _, _ in .succeeded },
      openCommitDiff: { _, targetID, _ in
        calls.append("commit:\(targetID)")
        return .succeeded
      },
      openStashDiff: { _, targetID, _ in
        calls.append("stash:\(targetID)")
        return .succeeded
      },
      createStash: { _, target, message, _ in
        calls.append("create:\(target.rawValue):\(message ?? "none")")
        return .succeeded
      },
      stashAction: { action, _, targetID, _, confirmation in
        calls.append("\(action.rawValue):\(targetID):\(confirmation)")
        return .succeeded(ActionDispatchReceipt(actionID: action.actionID))
      }
    )
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns(gitActions: actions))
    let context = ActionContextSnapshot(repo: RepoActionContext(root: "/tmp/repo", branch: "main"))

    let requests = [
      ActionRequest(id: "git.open_commit_diff", payload: ["target_id": .string("opaque-commit")]),
      ActionRequest(id: "git.open_stash_diff", payload: ["target_id": .string("opaque-stash")]),
      ActionRequest(
        id: "git.create_stash",
        payload: [
          "target": .string("include_untracked"),
          "message": .string("  local work  "),
        ]),
      ActionRequest(id: "git.apply_stash", payload: ["target_id": .string("opaque-stash")]),
      ActionRequest(id: "git.pop_stash", payload: ["target_id": .string("opaque-stash")]),
      ActionRequest(id: "git.drop_stash", payload: ["target_id": .string("opaque-stash")]),
    ]
    for request in requests {
      let result = try await dispatcher.dispatchAsync(request, context: context)
      expectEqual(result, .succeeded(ActionDispatchReceipt(actionID: request.id)))
    }

    expectEqual(
      calls,
      [
        "commit:opaque-commit",
        "stash:opaque-stash",
        "create:include_untracked:local work",
        "apply:opaque-stash:none",
        "pop:opaque-stash:none",
        "drop:opaque-stash:none",
      ])
  }

  @Test
  func nativeHistoryAndStashActionsRejectNonOpaqueAndUnknownPayloads() async throws {
    var callCount = 0
    let actions = GitActionHandlers(
      openDiffPane: { _, _, _ in .succeeded },
      openCommitDiff: { _, _, _ in callCount += 1; return .succeeded },
      openStashDiff: { _, _, _ in callCount += 1; return .succeeded },
      createStash: { _, _, _, _ in callCount += 1; return .succeeded },
      stashAction: { _, _, _, _, _ in
        callCount += 1
        return .succeeded(ActionDispatchReceipt(actionID: "git.apply_stash"))
      }
    )
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns(gitActions: actions))
    let context = ActionContextSnapshot(repo: RepoActionContext(root: "/tmp/repo"))
    let requests = [
      ActionRequest(id: "git.open_commit_diff", payload: ["object_id": .string("abc")]),
      ActionRequest(id: "git.open_stash_diff", payload: ["ref": .string("stash@{0}")]),
      ActionRequest(id: "git.apply_stash", payload: ["target_id": .string("")]),
      ActionRequest(id: "git.create_stash", payload: ["target": .string("all")]),
    ]

    for request in requests {
      let result = try await dispatcher.dispatchAsync(request, context: context)
      switch result {
      case .failed, .unavailable:
        break
      default:
        Issue.record("Expected \(request.id) to reject its payload")
      }
    }
    expectEqual(callCount, 0)
  }

  @Test
  func bulkGitActionsDispatchOnlyWhenTheirSnapshotStateIsAvailable() throws {
    var calls: [ActionID] = []
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        gitActions: GitActionHandlers(
          openDiffPane: { _, _, _ in .succeeded },
          stageAll: { _, _ in
            calls.append("git.stage_all")
            return .succeeded
          },
          unstageAll: { _, _ in
            calls.append("git.unstage_all")
            return .succeeded
          }
        )
      ))
    let availableContext = ActionContextSnapshot(
      repo: RepoActionContext(
        root: "/tmp/repo",
        branch: "main",
        hasStagedChanges: true,
        hasUnstagedChanges: true
      )
    )

    expectEqual(
      dispatcher.dispatch(ActionRequest(id: "git.stage_all"), context: availableContext),
      .succeeded(ActionDispatchReceipt(actionID: "git.stage_all"))
    )
    expectEqual(
      dispatcher.dispatch(ActionRequest(id: "git.unstage_all"), context: availableContext),
      .succeeded(ActionDispatchReceipt(actionID: "git.unstage_all"))
    )
    expectEqual(calls, ["git.stage_all", "git.unstage_all"] as [ActionID])

    let cleanContext = ActionContextSnapshot(
      repo: RepoActionContext(root: "/tmp/repo", branch: "main")
    )
    expectEqual(
      dispatcher.dispatch(ActionRequest(id: "git.stage_all"), context: cleanContext),
      .unavailable(
        ActionUnavailable(
          reason: "No unstaged changes are available to stage.",
          diagnosticCode: "missing_unstaged_changes"
        ))
    )
    expectEqual(
      dispatcher.dispatch(ActionRequest(id: "git.unstage_all"), context: cleanContext),
      .unavailable(
        ActionUnavailable(
          reason: "No staged changes are available to unstage.",
          diagnosticCode: "missing_staged_changes"
        ))
    )
  }

  @Test
  func gitActionsAreUnavailableWithoutResolvedRepoContext() throws {
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(gitActions: .unavailable))

    for request in [
      ActionRequest(id: "git.open_diff_pane"),
      ActionRequest(id: "git.refresh"),
      ActionRequest(id: "git.stage_file", payload: ["path": .string("README.md")]),
      ActionRequest(id: "git.unstage_file", payload: ["path": .string("README.md")]),
      ActionRequest(
        id: "git.stage_folder",
        payload: ["path": .string("Sources"), "section": .string("tracked")]
      ),
      ActionRequest(
        id: "git.unstage_folder",
        payload: ["path": .string("Sources"), "section": .string("tracked")]
      ),
      ActionRequest(id: "git.commit", payload: ["message": .string("Update README")]),
    ] {
      expectEqual(
        dispatcher.dispatch(request, context: ActionContextSnapshot()),
        .unavailable(
          ActionUnavailable(
            reason: "No resolved Git repository is available for the focused context.",
            diagnosticCode: "missing_resolved_git_context"
          ))
      )
    }
  }

  @Test
  func gitActionsDispatchWithResolvedRepoContextAndValidatedPayloads() throws {
    var calls: [(ActionID, RepoActionContext)] = []
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        gitActions: GitActionHandlers(
          openDiffPane: { repo, target, _ in
            expectEqual(target, GitOpenDiffTarget(path: "Sources/App.swift"))
            calls.append(("git.open_diff_pane", repo))
            return .succeeded
          },
          refresh: { repo, _ in
            calls.append(("git.refresh", repo))
            return .succeeded
          },
          stageFile: { repo, path, _ in
            expectEqual(path, "README.md")
            calls.append(("git.stage_file", repo))
            return .succeeded
          },
          unstageFile: { repo, path, _ in
            expectEqual(path, "README.md")
            calls.append(("git.unstage_file", repo))
            return .succeeded
          },
          stageFolder: { repo, path, section, _ in
            expectEqual(path, "Sources")
            expectEqual(section, "tracked")
            calls.append(("git.stage_folder", repo))
            return .succeeded
          },
          unstageFolder: { repo, path, section, _ in
            expectEqual(path, "Sources")
            expectEqual(section, "tracked")
            calls.append(("git.unstage_folder", repo))
            return .succeeded
          },
          commit: { repo, message, _ in
            expectEqual(message, "Update README")
            calls.append(("git.commit", repo))
            return .succeeded
          }
        )
      ))
    let repo = RepoActionContext(root: "/tmp/repo", branch: "main", hasStagedChanges: true)
    let context = ActionContextSnapshot(repo: repo)

    for request in [
      ActionRequest(
        id: "git.open_diff_pane", payload: ["path": .string("Sources/App.swift")]),
      ActionRequest(id: "git.refresh"),
      ActionRequest(id: "git.stage_file", payload: ["path": .string("README.md")]),
      ActionRequest(id: "git.unstage_file", payload: ["path": .string("README.md")]),
      ActionRequest(
        id: "git.stage_folder",
        payload: ["path": .string("Sources"), "section": .string("tracked")]
      ),
      ActionRequest(
        id: "git.unstage_folder",
        payload: ["path": .string("Sources"), "section": .string("tracked")]
      ),
      ActionRequest(id: "git.commit", payload: ["message": .string("  Update README  ")]),
    ] {
      expectEqual(
        dispatcher.dispatch(request, context: context),
        .succeeded(ActionDispatchReceipt(actionID: request.id))
      )
    }

    expectEqual(
      calls.map(\.0),
      [
        "git.open_diff_pane",
        "git.refresh",
        "git.stage_file",
        "git.unstage_file",
        "git.stage_folder",
        "git.unstage_folder",
        "git.commit",
      ] as [ActionID])
    expectEqual(calls.map(\.1), Array(repeating: repo, count: 7))
  }

  @Test
  func defaultRuntimeIsUnavailableAfterPayloadAndContextChecksPass() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())
    let context = ActionContextSnapshot(
      repo: RepoActionContext(root: "/tmp/repo", branch: "main", hasStagedChanges: true)
    )

    for request in [
      ActionRequest(id: "git.open_diff_pane"),
      ActionRequest(id: "git.refresh"),
      ActionRequest(id: "git.stage_file", payload: ["path": .string("README.md")]),
      ActionRequest(id: "git.unstage_file", payload: ["path": .string("README.md")]),
      ActionRequest(id: "git.commit", payload: ["message": .string("Update README")]),
    ] {
      expectEqual(
        dispatcher.dispatch(request, context: context),
        .unavailable(
          ActionUnavailable(
            reason: "Git runtime is not available yet.",
            diagnosticCode: "missing_git_runtime"
          ))
      )
    }
  }

  @Test
  func pathBackedGitActionsRejectEmptyPathPayload() throws {
    var calls: [ActionID] = []
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        gitActions: GitActionHandlers(
          openDiffPane: { _, _, _ in
            calls.append("git.open_diff_pane")
            return .succeeded
          },
          stageFile: { _, _, _ in
            calls.append("git.stage_file")
            return .succeeded
          },
          unstageFile: { _, _, _ in
            calls.append("git.unstage_file")
            return .succeeded
          },
          commit: { _, _, _ in .succeeded }
        )
      ))
    let context = ActionContextSnapshot(
      repo: RepoActionContext(root: "/tmp/repo", branch: "main")
    )

    for request in [
      ActionRequest(id: "git.open_diff_pane", payload: ["path": .string("")]),
      ActionRequest(id: "git.stage_file", payload: ["path": .string("")]),
      ActionRequest(id: "git.unstage_file", payload: ["path": .string("")]),
    ] {
      expectEqual(
        dispatcher.dispatch(request, context: context),
        .unavailable(
          ActionUnavailable(
            reason: "No Git snapshot row path was provided.",
            diagnosticCode: "missing_git_path"
          ))
      )
    }
    let removedMode = dispatcher.dispatch(
      ActionRequest(id: "git.open_diff_pane", payload: ["path": .string("a"), "mode": .string("staged")]),
      context: context)
    guard case .failed(let failure) = removedMode else {
      Issue.record("Expected removed mode payload to fail, got \(removedMode)")
      return
    }
    expectEqual(
      failure.message, "Invalid payload for action: git.open_diff_pane; unknown payload key: mode")
    expectTrue(calls.isEmpty)
  }

  @Test
  func pathBackedGitActionsPreserveLiteralPathPayloads() throws {
    var openDiffPanePath: String?
    var stagedPath = ""
    var unstagedPath = ""
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        gitActions: GitActionHandlers(
          openDiffPane: { _, target, _ in
            openDiffPanePath = target.path
            return .succeeded
          },
          stageFile: { _, path, _ in
            stagedPath = path
            return .succeeded
          },
          unstageFile: { _, path, _ in
            unstagedPath = path
            return .succeeded
          },
          commit: { _, _, _ in .succeeded }
        )
      ))
    let context = ActionContextSnapshot(
      repo: RepoActionContext(root: "/tmp/repo", branch: "main", hasStagedChanges: true)
    )

    expectEqual(
      dispatcher.dispatch(
        ActionRequest(id: "git.open_diff_pane", payload: ["path": .string(" README.md ")]),
        context: context
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.open_diff_pane"))
    )
    expectEqual(openDiffPanePath, " README.md ")

    expectEqual(
      dispatcher.dispatch(
        ActionRequest(id: "git.stage_file", payload: ["path": .string("  ")]),
        context: context
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.stage_file"))
    )
    expectEqual(stagedPath, "  ")

    expectEqual(
      dispatcher.dispatch(
        ActionRequest(id: "git.unstage_file", payload: ["path": .string("\nREADME.md\t")]),
        context: context
      ),
      .succeeded(ActionDispatchReceipt(actionID: "git.unstage_file"))
    )
    expectEqual(unstagedPath, "\nREADME.md\t")
  }

  @Test
  func commitRequiresStagedChangesAndNonEmptyMessage() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())

    expectEqual(
      dispatcher.dispatch(
        ActionRequest(id: "git.commit", payload: ["message": .string("Update README")]),
        context: ActionContextSnapshot(
          repo: RepoActionContext(root: "/tmp/repo", branch: "main", hasStagedChanges: false)
        )
      ),
      .unavailable(
        ActionUnavailable(
          reason: "No staged changes are available to commit.",
          diagnosticCode: "missing_staged_changes"
        ))
    )

    expectEqual(
      dispatcher.dispatch(
        ActionRequest(id: "git.commit", payload: ["message": .string("  ")]),
        context: ActionContextSnapshot(
          repo: RepoActionContext(root: "/tmp/repo", branch: "main", hasStagedChanges: true)
        )
      ),
      .unavailable(
        ActionUnavailable(
          reason: "A non-empty commit message is required.",
          diagnosticCode: "empty_commit_message"
        ))
    )
  }

  @Test
  func excludedGitWorkflowsDoNotGainRunnableHandlers() throws {
    let registry = try ActionRegistry.builtIns()
    let dispatcher = ActionDispatcher(registry: registry)
    let context = ActionContextSnapshot(
      repo: RepoActionContext(
        root: "/tmp/repo",
        branch: "main",
        hasStagedChanges: true,
        hasUnstagedChanges: true,
        selectedTarget: "README.md"
      )
    )

    for actionID in [
      "git.stage_line",
      "git.unstage_line",
      "git.restore_file",
      "git.clean",
      "git.checkout_file",
    ] as [ActionID] {
      expectTrue(registry.descriptor(for: actionID) == nil)
      guard
        case .failed(let failure) = dispatcher.dispatch(
          ActionRequest(id: actionID),
          context: context
        )
      else {
        Issue.record("Expected \(actionID.rawValue) to be rejected as an unknown action.")
        continue
      }
      expectEqual(failure.diagnostic.actionID, actionID)
      expectEqual(failure.diagnostic.diagnosticCode, "unknown_action")
    }

    expectTrue(try ActionRegistry.builtIns().descriptor(for: "git.discard_selected") == nil)
  }

  @Test
  func revertAllAsksTheHandlerForConfirmationThenReverts() async throws {
    var confirmations: [ActionDispatchConfirmation] = []
    let actions = GitActionHandlers(
      openDiffPane: { _, _, _ in .succeeded },
      revertAll: { _, _, confirmation in
        confirmations.append(confirmation)
        guard case .confirmed = confirmation else {
          return .requiresConfirmation(
            ActionConfirmationPrompt(id: "revert", title: "Revert", message: "Sure?", destructive: true))
        }
        return .succeeded(ActionDispatchReceipt(actionID: "git.revert_all"))
      })
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns(gitActions: actions))
    let request = ActionRequest(id: "git.revert_all")
    let clean = ActionContextSnapshot(repo: RepoActionContext(root: "/repo"))
    let dirty = ActionContextSnapshot(repo: RepoActionContext(root: "/repo", hasUnstagedChanges: true))

    #expect(dispatcher.requiresAsyncDispatch(request))
    guard case .unavailable = try await dispatcher.dispatchAsync(request, context: clean) else {
      Issue.record("Revert All needs unstaged changes")
      return
    }
    #expect(confirmations.isEmpty)
    let prompt = try await dispatcher.dispatchAsync(request, context: dirty)
    #expect(prompt == .requiresConfirmation(
      ActionConfirmationPrompt(id: "revert", title: "Revert", message: "Sure?", destructive: true)))
    let confirmed = try await dispatcher.dispatchAsync(
      request, context: dirty, confirmation: .confirmed("revert"))
    #expect(confirmed == .succeeded(ActionDispatchReceipt(actionID: "git.revert_all")))
  }
}
