import Foundation
import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoTerminalRuntime

@MainActor
final class TerminalToolRuntimeReference {
  private weak var runtime: IbudoRuntime?

  func bind(to runtime: IbudoRuntime) {
    self.runtime = runtime
  }

  func focusPane(
    _ paneID: PaneContentID,
    tabID: WorkspaceTabID?,
    context: ActionContextSnapshot,
    reason: FocusTransitionReason
  ) -> ActionDispatchResult {
    runtime?.focusPaneKeyboardOwner(
      paneID,
      tabID: tabID,
      context: context,
      reason: reason
    ) ?? .unavailable(runtimeUnavailable())
  }

  func scheduleFileTreeReconcile() {
    runtime?.scheduleFileTreeRuntimeReconcile()
  }

  func scheduleGitFocusedRepoReconcile() {
    runtime?.scheduleGitFocusedRepoRuntimeReconcile()
  }

  func refreshActionContext(refreshingCommandPaletteContext: Bool) {
    runtime?.refreshActionContextProjection(
      refreshingCommandPaletteContext: refreshingCommandPaletteContext
    )
  }

  func dispatchObservedAction(
    _ request: ActionRequest,
    context: ActionContextSnapshot
  ) -> ActionDispatchResult {
    guard let runtime else {
      return .unavailable(runtimeUnavailable())
    }
    let result = runtime.actionDispatcher.dispatch(request, context: context)
    runtime.postDispatchObserver?(request, result)
    return result
  }

  private func runtimeUnavailable() -> ActionUnavailable {
    ActionUnavailable(
      reason: "Runtime is unavailable.",
      diagnosticCode: "runtime_unavailable"
    )
  }
}
