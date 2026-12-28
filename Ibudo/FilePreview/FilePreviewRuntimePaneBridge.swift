import IbudoAppShell
import IbudoCommands
import IbudoCore
import IbudoDiffRuntime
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
        return readyState(resolution: resolution, model: model)
      }
      return .loading
    case .ready(let resolution, _):
      return readyState(resolution: resolution, model: model)
    case .failed(let resolution, _):
      return .failed(
        title: failureTitle(for: resolution),
        message: failureMessage(for: resolution, location: model.context.location)
      )
    }
  }

  private func readyState(
    resolution: FilePreviewResolution, model: FilePreviewRuntimeModel
  ) -> FilePreviewPaneState {
    let displayName = model.context.metadata?.displayName ?? "Remote file"
    switch model.content {
    case .text(let content):
      return .ready(
        .text(model.presentedTextContent(content.text, availability: textAvailability(for: resolution))))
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
            resourceLease: content.resourceLease,
            version: model.contentID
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
      return "Remote preview unavailable"
    case .remoteError:
      return "Remote preview failed"
    case .oversized:
      return "File too large"
    }
  }

  func failureMessage(for resolution: FilePreviewResolution, location: FilePreviewLocation) -> String {
    guard let remote = location.remote else { return location.path }
    let source = remote.sourceLabel
    switch resolution {
    case .remoteUnavailable:
      return "This file was opened from \(source). Reconnect its SSH pane, then retry the preview."
    case .missing:
      return "This file could not be found on \(source). Check whether it was moved or deleted."
    case .unreadable:
      return "This file could not be read on \(source). Check its access permissions."
    case .remoteError:
      return "The file could not be loaded from \(source). Retry the preview."
    default:
      return "Source: \(source)"
    }
  }
}

@MainActor
struct FilePreviewRuntimePaneBridge: View {
  let request: PaneContentRenderRequest
  let runtimeStore: FilePreviewRuntimeStore
  let composerProjection: @MainActor (WorkspaceTabID) -> WorkspaceTabComposerProjection?
  let sourceCommentActions: FilePreviewSourceCommentActions
  var allowsViewerPaths = true
  /// Forwarded workspaces can also download the owner's own files.
  var downloadsForwardedFiles = false
  let dispatch: (ActionRequest) -> ActionDispatchResult

  var body: some View {
    let model = runtimeStore.model(for: request.paneContentID)
    let location = request.paneContent.filePreviewContext?.location
    LinkTiming.paneBody(path: location?.local?.path ?? location?.remote?.path)
    let presentation = runtimeStore.textPresentation(
      for: request.paneContentID, path: location?.path ?? "")
    return FilePreviewPaneView(
      request: request,
      allowsViewerPaths: allowsViewerPaths,
      downloadAvailable: FilePreviewDownloadService.availability(
        of: request.paneContent.filePreviewContext?.location, forwarded: downloadsForwardedFiles,
        state: model?.state ?? .idle
      ) == .available,
      state: FilePreviewRuntimePaneStateAdapter(runtimeStore: runtimeStore)
        .state(
          for: request.paneContentID,
          expectedLocation: request.paneContent.filePreviewContext?.location
        ),
      refreshFailed: model?.refreshFailed ?? false,
      composerProjection: composerProjection(request.workspaceTabID),
      sourceCommentActions: sourceCommentActions,
      remoteCommentTarget: request.paneContent.filePreviewContext?.location.remote.flatMap {
        runtimeStore.remoteRuntime?.commentTarget(for: $0)
      },
      previewContentID: model?.contentID,
      revealRequest: runtimeStore.reveals[request.paneContentID],
      textPresentationMode: presentation.mode,
      wrapsTextLines: presentation.wrapsLines,
      syntaxHighlight: { source, language in
        try await NativeSyntaxHighlighter.shared.highlight(source, language: language)
      },
      linkedImageLoader: { [runtimeStore, paneID = request.paneContentID, allowsViewerPaths] path in
        await runtimeStore.loadLinkedImage(
          path: path, paneID: paneID, allowsViewerPaths: allowsViewerPaths)
      },
      textContainerCache: runtimeStore.textContainers,
      onTextPresentationChange: { [runtimeStore, paneID = request.paneContentID] mode, wraps in
        guard let model = runtimeStore.model(for: paneID) else { return }
        model.textPresentationMode = mode
        model.wrapsTextLines = wraps
      },
      nativeSessionProvider: { _ in .quickLook(pdfPosition: model?.pdfPosition) },
      dispatch: dispatch
    )
    .onAppear {
      LinkTiming.paneAppeared(path: location?.local?.path ?? location?.remote?.path)
    }
  }
}
