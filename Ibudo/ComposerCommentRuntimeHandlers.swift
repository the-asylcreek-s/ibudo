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
      deleteComment: { tabID, commentID in
        onMain(fallback: .unavailable(missingComment)) {
          guard let runtime = runtimeReference.runtime,
            let store = runtime.tabStore(containing: tabID),
            case .updated = store.removeComposerSourceComment(commentID, for: tabID)
          else { return .unavailable(missingComment) }
          runtime.refreshActionContextProjection(refreshingCommandPaletteContext: false)
          return .updated
        }
      })
  }

  private static func onMain<T: Sendable>(fallback: T, _ operation: @MainActor () -> T) -> T {
    guard Thread.isMainThread else { return fallback }
    return MainActor.assumeIsolated(operation)
  }
}
