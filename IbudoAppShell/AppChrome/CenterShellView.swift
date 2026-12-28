import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import SwiftUI

struct CenterShellView: View {
  let composerModel: AppShellComposerModel?
  /// A value, not a closure: the copy SwiftUI is replacing on a Mac switch would read the next
  /// Mac's panes and take their terminals from the copy on screen.
  let surface: BonsplitWorkspaceTabSurface?
  let updateComposerDraft: (String) -> Void
  var removeComposerSourceComment: (WorkspaceTabID, ComposerSourceCommentID) -> Void = { _, _ in }
  var openComposerSourceComment: (WorkspaceTabID, ComposerSourceCommentID) -> Void = { _, _ in }
  let removeAllComposerSourceComments: (WorkspaceTabID) -> Void
  let dispatchComposerAction: (ActionRequest) -> ActionDispatchResult
  let recordComposerFocusTrace: ComposerFocusTraceRecorder
  let focusRequests: ComposerFocusRequestTracker

  private var visibleComposerModel: AppShellComposerModel? {
    guard let composerModel, composerModel.isVisible else {
      return nil
    }
    return composerModel
  }

  var body: some View {
    ZStack(alignment: .bottom) {
      PaneCanvasView(
        surface: surface,
        composerReservedHeight: visibleComposerModel?.drawerHeight ?? 0
      )
      .frame(maxWidth: .infinity, maxHeight: .infinity)

      ZStack(alignment: .bottom) {
        if let visibleComposerModel {
          ComposerDrawerView(
            model: visibleComposerModel,
            updateDraftBody: updateComposerDraft,
            removeSourceComment: removeComposerSourceComment,
            openSourceComment: openComposerSourceComment,
            removeAllSourceComments: removeAllComposerSourceComments,
            dispatchAction: dispatchComposerAction,
            recordFocusTrace: recordComposerFocusTrace,
            focusRequests: focusRequests
          )
          .frame(height: visibleComposerModel.drawerHeight)
          .transition(.move(edge: .bottom).combined(with: .opacity))
        }
      }
      // Slides the drawer itself in and out.
      .chromeAnimation(.easeOut(duration: 0.2), value: visibleComposerModel != nil)
    }
    // Showing, hiding, expanding and compacting ease the drawer and the panes' reserved height
    // together (accepted live); Bonsplit keeps the terminal surfaces themselves from animating.
    .chromeAnimation(.easeOut(duration: 0.2), value: visibleComposerModel?.drawerHeight)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .clipped()
    .background(AppChromeStyle.regionSunkenFill)
  }
}
