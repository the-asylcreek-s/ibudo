import IbudoCommands
import IbudoCore
import SwiftUI

public enum FilePreviewPaneAction: Sendable {
  case copyPath
  case openExternally
  case revealInFinder
  case refresh

  var actionID: ActionID {
    switch self {
    case .copyPath:
      "file_preview.copy_path"
    case .openExternally:
      "file_preview.open_externally"
    case .revealInFinder:
      "file_preview.reveal_in_finder"
    case .refresh:
      "file_preview.refresh"
    }
  }
}

public enum FilePreviewPaneState {
  case idle
  case loading
  case ready(FilePreviewPaneContent)
  case failed(title: String, message: String)
}

public enum FilePreviewPaneContent {
  case text(FilePreviewTextContent)
  case image(FilePreviewImageContent)
  case native(FilePreviewNativeContent)
  case metadata(title: String, message: String)
}

public enum FilePreviewNativePresentation: Equatable {
  case host
  case metadata(title: String, message: String)
}

public enum FilePreviewPanePresentation: Equatable {
  case idle(title: String, message: String, path: String)
  case loading
  case text(title: String, text: String)
  case image(title: String, displayName: String)
  case native(FilePreviewNativePresentation)
  case metadata(title: String, message: String, path: String)
  case failed(title: String, message: String, path: String)
}

public struct FilePreviewPaneView: View {
  public let request: PaneContentRenderRequest
  public let state: FilePreviewPaneState
  private let nativeSessionProvider: (PaneContentID) -> FilePreviewNativeSession
  private let dispatchRequest: (ActionRequest) -> ActionDispatchResult
  @State private var wrapsTextLines = false

  public init(
    request: PaneContentRenderRequest,
    state: FilePreviewPaneState,
    nativeSessionProvider: @escaping (PaneContentID) -> FilePreviewNativeSession = { _ in
      FilePreviewNativeSession.quickLook()
    },
    dispatch: @escaping (ActionRequest) -> ActionDispatchResult
  ) {
    self.request = request
    self.state = state
    self.nativeSessionProvider = nativeSessionProvider
    self.dispatchRequest = dispatch
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      header
      Divider()
      content
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .background(Color.clear)
  }

  @discardableResult
  public func dispatch(_ action: FilePreviewPaneAction) -> ActionDispatchResult {
    dispatchRequest(
      ActionRequest(
        id: action.actionID,
        payload: ["pane_id": .string(request.paneContentID.rawValue)]
      )
    )
  }

  public func nativePresentation(for content: FilePreviewNativeContent)
    -> FilePreviewNativePresentation
  {
    let session = nativeSessionProvider(request.paneContentID)
    guard session.canLoad(content) else {
      return .metadata(title: "Native preview unavailable", message: content.fallbackTitle)
    }
    return .host
  }

  public var presentation: FilePreviewPanePresentation {
    switch state {
    case .idle:
      .idle(title: "Preview unavailable", message: path, path: path)
    case .loading:
      .loading
    case .ready(let content):
      readyPresentation(content)
    case .failed(let title, let message):
      .failed(title: title, message: message, path: path)
    }
  }

  private var header: some View {
    HStack(spacing: 8) {
      Text(request.title)
        .font(AppChromeStyle.labelFont(size: 12, weight: .medium))
        .foregroundStyle(AppChromeStyle.primaryText)
        .lineLimit(1)

      Spacer(minLength: 0)

      if showsTextWrapToggle {
        IconToggleButton(
          systemName: "text.alignleft",
          tooltip: "Wrap text",
          isOn: $wrapsTextLines
        )
      }
      IconActionButton(systemName: "doc.on.doc", tooltip: "Copy path") {
        dispatch(.copyPath)
      }
      IconActionButton(systemName: "folder", tooltip: "Reveal in Finder") {
        dispatch(.revealInFinder)
      }
      IconActionButton(systemName: "arrow.up.right.square", tooltip: "Open externally") {
        dispatch(.openExternally)
      }
      IconActionButton(systemName: "arrow.clockwise", tooltip: "Refresh preview") {
        dispatch(.refresh)
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
  }

  @ViewBuilder
  private var content: some View {
    switch state {
    case .idle:
      metadataView(title: "Preview unavailable", message: path)
    case .loading:
      ProgressView()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    case .ready(let content):
      readyContent(content)
    case .failed(let title, let message):
      metadataView(title: title, message: message)
    }
  }

  @ViewBuilder
  private func readyContent(_ content: FilePreviewPaneContent) -> some View {
    switch content {
    case .text(let content):
      FilePreviewTextView(content: content, wrapsLines: wrapsTextLines)
    case .image(let content):
      FilePreviewImageView(content: content)
    case .native(let content):
      nativeContent(content)
    case .metadata(let title, let message):
      metadataView(title: title, message: message)
    }
  }

  private func readyPresentation(_ content: FilePreviewPaneContent) -> FilePreviewPanePresentation {
    switch content {
    case .text(let content):
      .text(title: request.title, text: content.text)
    case .image(let content):
      .image(title: request.title, displayName: content.displayName)
    case .native(let content):
      .native(nativePresentation(for: content))
    case .metadata(let title, let message):
      .metadata(title: title, message: message, path: path)
    }
  }

  @ViewBuilder
  private func nativeContent(_ content: FilePreviewNativeContent) -> some View {
    let session = nativeSessionProvider(request.paneContentID)
    if session.canLoad(content) {
      FilePreviewNativeHost(state: content, session: session)
    } else {
      metadataView(title: "Native preview unavailable", message: content.fallbackTitle)
    }
  }

  private func metadataView(title: String, message: String) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title)
        .font(AppChromeStyle.labelFont(size: 13, weight: .semibold))
        .foregroundStyle(AppChromeStyle.primaryText)
      Text(message)
        .font(AppChromeStyle.bodyFont(size: 12))
        .foregroundStyle(AppChromeStyle.secondaryText)
      Text(path)
        .font(.system(size: 11, design: .monospaced))
        .foregroundStyle(AppChromeStyle.secondaryText)
    }
    .padding(12)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  private var path: String {
    request.paneContent.filePreviewContext?.location.path ?? request.title
  }

  private var showsTextWrapToggle: Bool {
    if case .ready(.text) = state {
      return true
    }
    return false
  }
}
