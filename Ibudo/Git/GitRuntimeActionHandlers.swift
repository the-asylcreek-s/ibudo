import Foundation
import IbudoCommands
import IbudoCore

@MainActor
extension GitActionHandlers {
  static func make(
    store: @escaping @MainActor @Sendable () -> GitFocusedRepoRuntimeStore?,
    openDiffPane: @escaping @MainActor @Sendable (ActionContextSnapshot, GitOpenDiffTarget) -> GitActionResult,
    openDiffPaneAsync:
      @escaping @MainActor @Sendable (ActionContextSnapshot, GitOpenDiffTarget) async -> GitActionResult,
    openNativeDiff: @escaping @MainActor @Sendable (ActionContextSnapshot, String, Bool) async -> GitActionResult
  ) -> GitActionHandlers {
    return GitActionHandlers(
      openDiffPane: { _, target, context in openDiffPane(context, target) },
      openDiffPaneAsync: { _, target, context in await openDiffPaneAsync(context, target) },
      refresh: { _, context in
        guard let runtime = store() else {
          return .unavailable(GitActionHandlers.unavailableRuntime())
        }
        return runtime.refreshFocusedRepo(context: context)
      },
      stageAll: { _, context in
        guard let runtime = store() else {
          return .unavailable(GitActionHandlers.unavailableRuntime())
        }
        return runtime.stageAll(context: context)
      },
      unstageAll: { _, context in
        guard let runtime = store() else {
          return .unavailable(GitActionHandlers.unavailableRuntime())
        }
        return runtime.unstageAll(context: context)
      },
      stageFile: { _, path, context in
        guard let runtime = store() else {
          return .unavailable(GitActionHandlers.unavailableRuntime())
        }
        return runtime.stageFile(path: path, context: context)
      },
      unstageFile: { _, path, context in
        guard let runtime = store() else {
          return .unavailable(GitActionHandlers.unavailableRuntime())
        }
        return runtime.unstageFile(path: path, context: context)
      },
      stageFolder: { _, path, sectionID, context in
        guard let runtime = store() else {
          return .unavailable(GitActionHandlers.unavailableRuntime())
        }
        return runtime.stageFolder(
          path: path,
          sectionID: sectionID,
          context: context
        )
      },
      unstageFolder: { _, path, sectionID, context in
        guard let runtime = store() else {
          return .unavailable(GitActionHandlers.unavailableRuntime())
        }
        return runtime.unstageFolder(
          path: path,
          sectionID: sectionID,
          context: context
        )
      },
      commit: { _, message, context in
        guard let runtime = store() else {
          return .unavailable(GitActionHandlers.unavailableRuntime())
        }
        return runtime.commit(message: message, context: context)
      },
      amend: { _, message, context in
        guard let runtime = store() else {
          return .unavailable(GitActionHandlers.unavailableRuntime())
        }
        return runtime.commit(
          message: message, context: context, amend: true)
      },
      openCommitDiff: { _, target, context in await openNativeDiff(context, target, false) },
      openStashDiff: { _, target, context in await openNativeDiff(context, target, true) },
      createStashAvailability: { request, context in
        guard case .available = GitActionHandlers.createStashAvailability(request, context)
        else {
          return GitActionHandlers.createStashAvailability(request, context)
        }
        guard Thread.isMainThread else {
          return .unavailable(GitActionHandlers.unavailableRuntime())
        }
        return MainActor.assumeIsolated {
          guard let runtime = store() else {
            return .unavailable(GitActionHandlers.unavailableRuntime())
          }
          return runtime.stashMutationAvailability(
            targetID: nil,
            context: context
          )
        }
      },
      createStash: { _, target, message, context in
        guard let runtime = store() else {
          return .unavailable(GitActionHandlers.unavailableRuntime())
        }
        return await runtime.createStash(
          target: target,
          message: message,
          context: context
        )
      },
      stashMutationAvailability: { request, context in
        guard case .available = GitActionHandlers.nativeTargetAvailability(request, context)
        else {
          return GitActionHandlers.nativeTargetAvailability(request, context)
        }
        guard Thread.isMainThread, case .string(let targetID) = request.payload["target_id"]
        else {
          return .unavailable(GitActionHandlers.unavailableRuntime())
        }
        return MainActor.assumeIsolated {
          guard let runtime = store() else {
            return .unavailable(GitActionHandlers.unavailableRuntime())
          }
          return runtime.stashMutationAvailability(
            targetID: targetID,
            context: context
          )
        }
      },
      stashAction: { action, _, targetID, context, confirmation in
        guard let runtime = store() else {
          return .unavailable(GitActionHandlers.unavailableRuntime())
        }
        return await runtime.performStashAction(
          action,
          targetID: targetID,
          context: context,
          confirmation: confirmation
        )
      },
      revertAll: { _, context, confirmation in
        guard let runtime = store() else {
          return .unavailable(GitActionHandlers.unavailableRuntime())
        }
        return runtime.revertAll(context: context, confirmation: confirmation)
      }
    )
  }
}

@MainActor
extension GitBranchActionHandlers {
  static func make(
    store: @escaping @MainActor @Sendable () -> GitFocusedRepoRuntimeStore?,
    coordinator: @escaping @MainActor @Sendable () -> GitRuntimeCoordinator?
  ) -> GitBranchActionHandlers {
    return GitBranchActionHandlers(
      availability: { request, context in
        guard Thread.isMainThread else {
          return .unavailable(GitBranchActionHandlers.unavailableRuntime())
        }
        return MainActor.assumeIsolated {
          guard let runtime = store() else {
            return .unavailable(GitBranchActionHandlers.unavailableRuntime())
          }
          return runtime.branchActionAvailability(
            request: request,
            context: context
          )
        }
      },
      mutationUnavailable: { request, context, unavailable in
        store()?
          .recoverUnavailableBranchMutation(
            request: request,
            context: context,
            unavailable: unavailable
          )
      },
      openRenameCurrentBranchModal: { target, context in
        guard let runtime = store() else {
          return .unavailable(GitBranchActionHandlers.unavailableRuntime())
        }
        return runtime.openRenameCurrentBranchModal(
          target: target,
          context: context
        )
      },
      openCheckoutRemoteBranchModal: { target, context in
        guard let runtime = store() else {
          return .unavailable(GitBranchActionHandlers.unavailableRuntime())
        }
        return runtime.openCheckoutRemoteBranchModal(
          target: target,
          context: context
        )
      },
      createBranch: { target, context in
        guard let runtime = store() else {
          return .unavailable(GitBranchActionHandlers.unavailableRuntime())
        }
        return await runtime.createBranch(
          target: target,
          context: context
        )
      },
      renameCurrentBranch: { target, context in
        guard let runtime = store() else {
          return .unavailable(GitBranchActionHandlers.unavailableRuntime())
        }
        return await runtime.renameCurrentBranch(
          target: target,
          context: context
        )
      },
      checkoutRemoteBranch: { target, context in
        guard let runtime = store() else {
          return .unavailable(GitBranchActionHandlers.unavailableRuntime())
        }
        return await runtime.checkoutRemoteBranch(
          target: target,
          context: context
        )
      },
      switchBranch: { target, context in
        guard let runtime = store() else {
          return .unavailable(GitBranchActionHandlers.unavailableRuntime())
        }
        return await runtime.switchBranch(
          target: target,
          context: context
        )
      },
      deleteBranch: { target, context, confirmation in
        guard let runtime = store() else {
          return .unavailable(GitBranchActionHandlers.unavailableRuntime())
        }
        return await runtime.deleteBranch(
          target: target,
          context: context,
          confirmation: confirmation
        )
      },
      fastForwardBranch: { target, context in
        guard let runtime = store() else {
          return .unavailable(GitBranchActionHandlers.unavailableRuntime())
        }
        return await runtime.fastForwardBranch(target: target, context: context)
      },
      setUpstream: { target, context in
        guard let runtime = store() else {
          return .unavailable(GitBranchActionHandlers.unavailableRuntime())
        }
        return await runtime.setBranchUpstream(target: target, context: context)
      },
      unsetUpstream: { target, context in
        guard let runtime = store() else {
          return .unavailable(GitBranchActionHandlers.unavailableRuntime())
        }
        return await runtime.unsetBranchUpstream(target: target, context: context)
      },
      deleteRemoteBranch: { target, context, confirmation in
        guard let runtime = coordinator() else {
          return .unavailable(GitBranchActionHandlers.unavailableRuntime())
        }
        return await runtime.deleteRemoteBranch(
          target: target, context: context, confirmation: confirmation)
      }
    )
  }
}

@MainActor
extension GitRemoteSyncActionHandlers {
  static func make(
    coordinator: @escaping @MainActor @Sendable () -> GitRuntimeCoordinator?
  ) -> GitRemoteSyncActionHandlers {
    return GitRemoteSyncActionHandlers(
      resolve: { request, context in
        guard Thread.isMainThread else {
          return .rejected(GitRemoteSyncActionHandlers.unavailableRuntime())
        }
        return MainActor.assumeIsolated {
          coordinator()?.resolveRemoteSyncAction(
            request, context: context)
            ?? .rejected(GitRemoteSyncActionHandlers.unavailableRuntime())
        }
      },
      dispatch: { action, context in
        guard let runtime = coordinator() else {
          return .unavailable(GitRemoteSyncActionHandlers.unavailableRuntime())
        }
        return await runtime.dispatchRemoteSyncAction(
          action, context: context)
      },
      variants: { context in
        guard Thread.isMainThread else { return .none }
        return MainActor.assumeIsolated {
          coordinator()?.remoteSyncVariants(for: context) ?? .none
        }
      },
      copyRemoteURL: { remote, context in
        guard let runtime = coordinator() else {
          return .unavailable(GitRemoteSyncActionHandlers.unavailableRuntime())
        }
        return await runtime.copyRemoteURL(remote, context: context)
      })
  }
}
