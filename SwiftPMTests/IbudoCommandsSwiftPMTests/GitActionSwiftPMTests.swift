import IbudoCore
import Testing

@testable import IbudoCommands

@MainActor
struct GitActionSwiftPMTests {
  @Test
  func openChangesIsUnavailableWithoutResolvedRepoContext() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns(gitActions: .unavailable))

    let result = dispatcher.dispatch(
      ActionRequest(id: "git.open_changes"),
      context: ActionContextSnapshot()
    )

    expectEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "No resolved Git repository is available for the focused context.",
          diagnosticCode: "missing_resolved_git_context"
        ))
    )
  }

  @Test
  func openChangesDispatchesWithResolvedRepoContext() throws {
    var openedContext: RepoActionContext?
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        gitActions: GitActionHandlers(openChanges: { context, _ in
          openedContext = context
          return .succeeded
        })
      ))
    let repo = RepoActionContext(root: "/tmp/repo", branch: nil)

    let result = dispatcher.dispatch(
      ActionRequest(id: "git.open_changes"),
      context: ActionContextSnapshot(repo: repo)
    )

    expectEqual(
      result,
      .succeeded(ActionDispatchReceipt(actionID: "git.open_changes"))
    )
    expectEqual(openedContext, repo)
  }

  @Test
  func openChangesDefaultRuntimeIsUnavailableWithResolvedRepoContext() throws {
    let dispatcher = ActionDispatcher(registry: try ActionRegistry.builtIns())

    let result = dispatcher.dispatch(
      ActionRequest(id: "git.open_changes"),
      context: ActionContextSnapshot(repo: RepoActionContext(root: "/tmp/repo"))
    )

    expectEqual(
      result,
      .unavailable(
        ActionUnavailable(
          reason: "Git runtime is not available yet.",
          diagnosticCode: "missing_git_runtime"
        ))
    )
  }

  @Test
  func existingGitMutationsRemainUnavailableWithResolvedRepoContext() throws {
    let dispatcher = ActionDispatcher(
      registry: try ActionRegistry.builtIns(
        gitActions: GitActionHandlers(openChanges: { _, _ in .succeeded })
      ))
    let context = ActionContextSnapshot(
      repo: RepoActionContext(
        root: "/tmp/repo",
        branch: "main",
        hasStagedChanges: true,
        hasUnstagedChanges: true,
        selectedTarget: "README.md"
      )
    )

    expectEqual(
      dispatcher.dispatch(ActionRequest(id: "git.commit"), context: context),
      .unavailable(
        ActionUnavailable(
          reason: "Git runtime is not available yet.",
          diagnosticCode: "missing_git_runtime"
        ))
    )
    expectEqual(
      dispatcher.dispatch(
        ActionRequest(id: "git.discard_selected", payload: ["target": .string("README.md")]),
        context: context
      ),
      .unavailable(
        ActionUnavailable(
          reason: "Git runtime is not available yet.",
          diagnosticCode: "missing_git_runtime"
        ))
    )
  }
}
