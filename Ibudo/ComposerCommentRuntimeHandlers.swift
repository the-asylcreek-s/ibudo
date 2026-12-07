import Foundation
import IbudoCommands
import IbudoCore

extension ComposerCommentActionHandlers {
  @MainActor
  static func runtimeBacked(runtimeReference: RuntimeReference) -> Self {
    Self(
      comment: { tabID, commentID in
        onMain(fallback: nil) {
          runtimeReference.runtime?.tabStore(containing: tabID)?.tabs.first(where: { $0.id == tabID })?
            .composerState.composerDraft.sourceComments.first(where: { $0.id == commentID })
        }
      },
      sourceAvailable: { tabID, comment in
        onMain(fallback: false) {
          runtimeReference.runtime?.composerCommentSourceIsAvailable(comment, tabID: tabID) == true
        }
      },
      openSource: { tabID, commentID in
        onMain(fallback: .unavailable(missingSource)) {
          openWorkspaceTabComposerSourceComment(
            tabID: tabID, commentID: commentID, runtime: runtimeReference.runtime, projection: nil)
        }
      },
      openSourceAsync: { tabID, commentID in
        await openWorkspaceTabComposerSourceCommentAsync(
          tabID: tabID, commentID: commentID, runtime: runtimeReference.runtime, projection: nil)
      },
      deleteComment: { tabID, commentID in
        onMain(fallback: .unavailable(missingComment)) {
          runtimeReference.runtime?.removeComposerComments(tabID: tabID, commentID: commentID)
            ?? .unavailable(missingComment)
        }
      })
  }

  @MainActor
  static func forwarded(graph: ForwardedWorkspaceGraph) -> Self {
    Self(
      comment: { [weak graph] tabID, commentID in
        onMain(fallback: nil) {
          graph?.composerProjection(for: tabID)?.composerDraft.sourceComments
            .first { $0.id == commentID }
        }
      },
      sourceAvailable: { [weak graph] tabID, comment in
        onMain(fallback: false) {
          graph?.composerCommentSourceIsAvailable(comment, tabID: tabID) == true
        }
      },
      openSource: { [weak graph] tabID, commentID in
        onMain(fallback: .unavailable(missingSource)) {
          graph?.openComposerSourceComment(commentID, tabID: tabID) ?? .unavailable(missingSource)
        }
      },
      openSourceAsync: { [weak graph] tabID, commentID in
        await graph?.openComposerSourceCommentAsync(commentID, tabID: tabID)
          ?? .unavailable(missingSource)
      },
      deleteComment: { [weak graph] tabID, commentID in
        onMain(fallback: .unavailable(missingComment)) {
          guard graph?.observesComposerTab(tabID) == true,
            graph?.composerCommentObserver?.remove([commentID], tabID: tabID) == true
          else { return .unavailable(missingComment) }
          return .updated
        }
      })
  }

  private static func onMain<T: Sendable>(fallback: T, _ operation: @MainActor () -> T) -> T {
    guard Thread.isMainThread else { return fallback }
    return MainActor.assumeIsolated(operation)
  }
}
