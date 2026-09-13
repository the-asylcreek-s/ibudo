import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import SwiftUI

@MainActor
struct FilePreviewRuntimePaneStateAdapter {
  let runtimeStore: FilePreviewRuntimeStore

  func state(
    for paneID: PaneContentID,
    expectedLocation: FilePreviewLocation? = nil
  ) -> FilePreviewPaneState {
    guard let model = runtimeStore.model(for: paneID) else {
      return expectedLocation == nil ? .idle : .loading
    }
    if let expectedLocation,
      !model.context.location.matchesSameFile(expectedLocation)
    {
      return .loading
    }
    switch model.state {
    case .idle:
      return .loading
    case .loading:
      if let resolution = model.readyResolutionForPendingRefresh {
        return readyState(
          resolution: resolution, content: model.content,
          displayName: model.context.metadata?.displayName ?? "Remote file")
      }
      return .loading
    case .ready(let resolution, _):
      return readyState(
        resolution: resolution, content: model.content,
        displayName: model.context.metadata?.displayName ?? "Remote file")
    case .failed(let resolution, _):
      return .failed(
        title: failureTitle(for: resolution),
        message: model.context.location.path
      )
    }
  }

  private func readyState(
    resolution: FilePreviewResolution,
    content: LocalFilePreviewContent, displayName: String
  ) -> FilePreviewPaneState {
    switch content {
    case .text(let content):
      return .ready(
        .text(
          IbudoAppShell.FilePreviewTextContent(
            text: content.text,
            availability: textAvailability(for: resolution)
          )))
    case .image(let content):
      return .ready(
        .image(
          IbudoAppShell.FilePreviewImageContent(
            image: content.image,
            displayName: displayName,
            resourceLease: content.resourceLease
          )))
    case .nativeDocument(let content):
      return .ready(
        .native(
          FilePreviewNativeContent(
            url: content.url,
            fallbackTitle: displayName,
            resourceLease: content.resourceLease
          )))
    case .empty:
      return .ready(
        .metadata(
          title: failureTitle(for: resolution),
          message: "Preview content is unavailable."
        ))
    }
  }

  private func textAvailability(
    for resolution: FilePreviewResolution
  ) -> FilePreviewTextAvailability {
    if case .text(let availability) = resolution {
      return availability
    }
    return .complete
  }

  private func failureTitle(for resolution: FilePreviewResolution) -> String {
    switch resolution {
    case .text(let availability):
      if case .truncated = availability {
        return "Preview truncated"
      }
      return "Text preview unavailable"
    case .image:
      return "Image preview unavailable"
    case .quickLookCandidate:
      return "Native preview unavailable"
    case .binary:
      return "Binary file unsupported"
    case .directory:
      return "Directory preview unsupported"
    case .missing:
      return "File missing"
    case .unreadable:
      return "File unreadable"
    case .unsupported:
      return "Preview unsupported"
    case .remoteUnavailable:
      return "Remote preview unavailable. Reconnect the source SSH pane and retry."
    case .remoteError:
      return "Remote preview failed. Retry the read."
    case .oversized:
      return "File too large"
    }
  }
}

@MainActor
struct FilePreviewRuntimePaneBridge: View {
  let request: PaneContentRenderRequest
  let runtimeStore: FilePreviewRuntimeStore
  let composerProjection: @MainActor (WorkspaceTabID) -> WorkspaceTabComposerProjection?
  let sourceCommentActions: FilePreviewSourceCommentActions
  let dispatch: (ActionRequest) -> ActionDispatchResult

  var body: some View {
    FilePreviewPaneView(
      request: request,
      state: FilePreviewRuntimePaneStateAdapter(runtimeStore: runtimeStore)
        .state(
          for: request.paneContentID,
          expectedLocation: request.paneContent.filePreviewContext?.location
        ),
      composerProjection: composerProjection(request.workspaceTabID),
      sourceCommentActions: sourceCommentActions,
      dispatch: dispatch
    )
  }
}
