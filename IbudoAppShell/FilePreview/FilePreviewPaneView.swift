import IbudoCommands
import IbudoCore
import IbudoPaneRuntime
import SwiftUI

public enum FilePreviewPaneAction: Sendable {
  case copyPath
  case openExternally
  case revealInFinder
  case download
  case refresh

  var actionID: ActionID {
    switch self {
    case .copyPath:
      "file_preview.copy_path"
    case .openExternally:
      "file_preview.open_externally"
    case .revealInFinder:
      "file_preview.reveal_in_finder"
    case .download:
      "file_preview.download"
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

  /// Which state, without its content: changing kind crossfades, new content of one kind swaps in place.
  var kind: Int {
    switch self {
    case .idle: 0
    case .loading: 1
    case .ready: 2
    case .failed: 3
    }
  }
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
  case renderedMarkdown(title: String, text: String)
  case image(title: String, displayName: String)
  case native(FilePreviewNativePresentation)
  case metadata(title: String, message: String, path: String)
  case failed(title: String, message: String, path: String)
}

public enum FilePreviewTextPresentationCapability: Equatable {
  case wrappedSource
  case renderedMarkdown
}

public enum FilePreviewTextPresentationMode: Equatable {
  case source
  case renderedMarkdown
}

public struct FilePreviewPaneTextPresentation: Equatable {
  public let title: String
  public let path: String
  let source: FilePreviewMarkdownSource?
  public let content: FilePreviewTextContent?

  public var capabilities: [FilePreviewTextPresentationCapability] {
    guard let content else {
      return []
    }

    if content.isCompleteMarkdown(at: path) {
      return [.wrappedSource, .renderedMarkdown]
    }

    return [.wrappedSource]
  }

  public func allows(_ mode: FilePreviewTextPresentationMode) -> Bool {
    switch mode {
    case .source:
      content != nil
    case .renderedMarkdown:
      capabilities.contains(.renderedMarkdown)
    }
  }

  public func presentation(mode: FilePreviewTextPresentationMode) -> FilePreviewPanePresentation {
    guard let content else {
      return .metadata(title: "Preview unavailable", message: path, path: path)
    }

    switch mode {
    case .source:
      return .text(title: title, text: content.text)
    case .renderedMarkdown:
      if allows(.renderedMarkdown) {
        return .renderedMarkdown(title: title, text: content.text)
      }
      return .text(title: title, text: content.text)
    }
  }
}

public struct FilePreviewPaneView: View {
  public let request: PaneContentRenderRequest
  public let state: FilePreviewPaneState
  private let refreshFailed: Bool
  private let allowsViewerPaths: Bool
  private let downloadAvailable: Bool
  private let nativeSessionProvider: (PaneContentID) -> FilePreviewNativeSession
  private let dispatchRequest: (ActionRequest) -> ActionDispatchResult
  private let composerProjection: WorkspaceTabComposerProjection?
  private let previewContentID: String?
  private let revealRequest: FilePreviewRevealRequest?
  private let remoteCommentTarget: TerminalContextTarget?
  private let sourceCommentActions: FilePreviewSourceCommentActions
  private let syntaxHighlight: FilePreviewSyntaxHighlighter?
  private let linkedImageLoader: FilePreviewLinkedImageLoader?
  private let textContainerCache: FilePreviewTextContainerCache?
  private let onTextPresentationChange: (FilePreviewTextPresentationMode, Bool) -> Void
  @State private var wrapsTextLines = false
  @State private var textPresentationMode = FilePreviewTextPresentationMode.source
  @State private var sourceCommentsPresentation: FilePreviewSourceCommentsPresentation?
  @State private var sourceCommentsContentID: String?
  /// The text a new comment's lines were selected in.
  @State private var sourceCommentsContent: FilePreviewTextContent?
  @State private var sourceCommentsTarget: TerminalContextTarget?
  @State private var sourceCommentsAnchorY: CGFloat?
  @State private var sourceFocusRequestNonce: UInt64 = 0

  public init(
    request: PaneContentRenderRequest,
    allowsViewerPaths: Bool = true,
    downloadAvailable: Bool = false,
    state: FilePreviewPaneState,
    refreshFailed: Bool = false,
    composerProjection: WorkspaceTabComposerProjection? = nil,
    sourceCommentActions: FilePreviewSourceCommentActions = .unavailable,
    remoteCommentTarget: TerminalContextTarget? = nil,
    previewContentID: String? = nil,
    revealRequest: FilePreviewRevealRequest? = nil,
    textPresentationMode: FilePreviewTextPresentationMode = .source,
    wrapsTextLines: Bool = false,
    syntaxHighlight: FilePreviewSyntaxHighlighter? = nil,
    linkedImageLoader: FilePreviewLinkedImageLoader? = nil,
    textContainerCache: FilePreviewTextContainerCache? = nil,
    onTextPresentationChange: @escaping (FilePreviewTextPresentationMode, Bool) -> Void = { _, _ in },
    nativeSessionProvider: @escaping (PaneContentID) -> FilePreviewNativeSession = { _ in
      FilePreviewNativeSession.quickLook()
    },
    dispatch: @escaping (ActionRequest) -> ActionDispatchResult
  ) {
    self.request = request
    self.allowsViewerPaths = allowsViewerPaths
    self.downloadAvailable = downloadAvailable
    self.state = state
    self.refreshFailed = refreshFailed
    self.composerProjection = composerProjection
    self.sourceCommentActions = sourceCommentActions
    self.syntaxHighlight = syntaxHighlight
    self.linkedImageLoader = linkedImageLoader
    self.textContainerCache = textContainerCache
    self.onTextPresentationChange = onTextPresentationChange
    self.remoteCommentTarget = remoteCommentTarget
    self.previewContentID = previewContentID
    self.revealRequest = revealRequest
    self._textPresentationMode = State(initialValue: textPresentationMode)
    self._wrapsTextLines = State(initialValue: wrapsTextLines)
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
    .onChange(of: previewContentID) { _, _ in
      followReloadedSource()
    }
    .onChange(of: revealRequest) { _, request in
      // A line lives in the source text; rendered markdown has no lines to scroll to.
      if request != nil { textPresentationMode = .source }
    }
    .onChange(of: textPresentationMode) { _, mode in
      onTextPresentationChange(mode, wrapsTextLines)
    }
    .onChange(of: wrapsTextLines) { _, wraps in
      onTextPresentationChange(textPresentationMode, wraps)
    }
    .onChange(of: remoteCommentTarget) { _, _ in
      closeSourceComments(restoreSourceFocus: false)
    }
    .onChange(of: sourceCommentIdentity) { _, _ in
      sourceCommentsPresentation = nil
      sourceCommentsAnchorY = nil
    }
    .onDisappear {
      sourceCommentsPresentation = nil
      sourceCommentsAnchorY = nil
    }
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

  public var textPresentation: FilePreviewPaneTextPresentation {
    FilePreviewPaneTextPresentation(
      title: request.title,
      path: path,
      source: markdownSource,
      content: readyTextContent)
  }

  public var localFileActionsAvailable: Bool {
    allowsViewerPaths && request.paneContent.filePreviewContext?.location.local != nil
  }

  private var header: some View {
    HStack(spacing: 8) {
      Text(request.title)
        .font(AppChromeStyle.labelFont(size: 12, weight: .medium))
        .foregroundStyle(AppChromeStyle.primaryText)
        .lineLimit(1)
        .help(path)

      Spacer(minLength: 0)

      if refreshFailed {
        Button {
          dispatch(.refresh)
        } label: {
          Image(systemName: "exclamationmark.triangle")
            .frame(width: IbudoTheme.scaled(20), height: IbudoTheme.scaled(20))
        }
        .buttonStyle(.plain)
        .foregroundStyle(IbudoTheme.warning)
        .accessibilityLabel("Preview refresh failed")
        .help("Preview refresh failed. Showing cached data. Retry")
        .pointingHandCursor()
      }

      HStack(spacing: 2) {
        if showsTextWrapToggle {
          IconToggleButton(
            systemName: "text.alignleft",
            tooltip: "Wrap text",
            isOn: $wrapsTextLines
          )
        }
        if textPresentation.allows(.renderedMarkdown) {
          IconToggleButton(
            systemName: "doc.richtext",
            tooltip: "Preview Markdown",
            isOn: markdownPreviewBinding
          )
        }
        IconActionButton(systemName: "doc.on.doc", tooltip: "Copy path") {
          dispatch(.copyPath)
        }
        if localFileActionsAvailable {
          IconActionButton(systemName: "folder", tooltip: "Reveal in Finder") {
            dispatch(.revealInFinder)
          }
          IconActionButton(systemName: "arrow.up.right.square", tooltip: "Open externally") {
            dispatch(.openExternally)
          }
        }
        if downloadAvailable {
          IconActionButton(systemName: "arrow.down", tooltip: "Download") {
            dispatch(.download)
          }
        }
        IconActionButton(systemName: "arrow.clockwise", tooltip: "Refresh preview") {
          dispatch(.refresh)
        }
      }
      .iconButtonGroup()
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
  }

  private var content: some View {
    ZStack {
      stateContent.id(state.kind).transition(.opacity)
    }
    .chromeAnimation(value: state.kind)
  }

  @ViewBuilder
  private var stateContent: some View {
    switch state {
    case .idle:
      metadataView(title: "Preview unavailable", message: path)
    case .loading:
      ProgressView()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    case .ready(let content):
      readyContent(content)
    case .failed(let title, let message):
      metadataView(title: title, message: message, offersRetry: request.paneContent.filePreviewContext?.location.remote != nil)
    }
  }

  @ViewBuilder
  private func readyContent(_ content: FilePreviewPaneContent) -> some View {
    switch content {
    case .text(let content):
      ZStack {
        if showsRenderedMarkdown {
          FilePreviewMarkdownRenderedView(
            markdown: content.text,
            source: textPresentation.source,
            paneID: request.paneContentID.rawValue,
            dispatch: dispatchRequest
          ) {
            FilePreviewTextView(
              content: content,
              wrapsLines: wrapsTextLines,
              filePath: path,
              syntaxHighlight: syntaxHighlight,
              sourceCommentEntryEnabled: false
            )
          }
          .environment(\.filePreviewLinkedImageLoader, linkedImageLoader)
          .transition(.opacity)
        } else {
          sourceTextView(content).transition(.opacity)
        }
      }
      .chromeAnimation(value: showsRenderedMarkdown)
    case .image(let content):
      FilePreviewImageView(content: content)
    case .native(let content):
      nativeContent(content)
    case .metadata(let title, let message):
      metadataView(title: title, message: message)
    }
  }

  private func sourceTextView(_ content: FilePreviewTextContent) -> some View {
    FilePreviewTextView(
      content: content,
      wrapsLines: wrapsTextLines,
      filePath: path,
      syntaxHighlight: syntaxHighlight,
      sourceCommentMarkers: sourceCommentMarkers,
      pendingSourceCommentRange: pendingSourceCommentRange,
      sourceCommentEntryEnabled: sourceCommentActions.canAdd && eligibleSourceLocation != nil,
      onSourceCommentSelection: { selection in
        guard sourceCommentActions.canAdd, let location = eligibleSourceLocation,
          let selectedText = content.selectedText(in: selection.lineRange)
        else { return }
        sourceCommentsTarget = remoteCommentTarget
        sourceCommentsContentID = previewContentID
        sourceCommentsContent = content
        sourceCommentsPresentation = .entry(
          location: location,
          entry: FilePreviewSourceCommentEntry(
            lineRange: selection.lineRange,
            anchorY: selection.anchorY,
            selectedText: selectedText
          )
        )
        sourceCommentsAnchorY = selection.anchorY
      },
      onSourceCommentMarkerActivation: { logicalLine in
        guard
          matchingSourceComments.contains(where: {
            $0.lineRange.startLine <= logicalLine && logicalLine <= $0.lineRange.endLine
          })
        else {
          return
        }
        guard let location = eligibleSourceLocation else { return }
        sourceCommentsTarget = remoteCommentTarget
        sourceCommentsContentID = previewContentID
        sourceCommentsPresentation = .management(
          location: location,
          logicalLine: logicalLine
        )
        sourceCommentsAnchorY = nil
      },
      sourceFocusRequestNonce: sourceFocusRequestNonce,
      revealRequest: revealRequest,
      sourceCommentOverlay: AnyView(sourceCommentsOverlay),
      sourceCommentAnchorLine: sourceCommentAnchorLine,
      onSourceCommentViewportInvalidation: { anchorY in
        guard sourceCommentsPresentation != nil, let anchorY else { return }
        sourceCommentsAnchorY = anchorY
      },
      reuse: textContainerCache.map {
        FilePreviewTextContainerReuse(cache: $0, paneID: request.paneContentID)
      }
    )
  }

  @ViewBuilder
  private var sourceCommentsOverlay: some View {
    GeometryReader { geometry in
      if let currentLocation = eligibleSourceLocation,
        let sourceCommentsPresentation, sourceCommentsTarget == remoteCommentTarget,
        sourceCommentsPresentation.location.matchesSameFile(currentLocation)
      {
        Color.clear
          .frame(width: 1, height: 1)
          .popover(
            isPresented: Binding(
              get: { self.sourceCommentsPresentation != nil },
              set: { if !$0 { closeSourceComments(restoreSourceFocus: false) } }
            ),
            arrowEdge: .trailing
          ) {
            FilePreviewSourceCommentsView(
              workspaceTabID: request.workspaceTabID,
              paneContentID: request.paneContentID,
              presentation: sourceCommentsPresentation,
              remoteTarget: sourceCommentsTarget,
              previewContentID: sourceCommentsContentID,
              comments: comments(for: sourceCommentsPresentation),
              actions: sourceCommentActions,
              close: closeSourceComments
            )
            .frame(width: 340)
            .fixedSize(horizontal: false, vertical: true)
          }
          .offset(
            x: min(48, max(0, geometry.size.width - 1)),
            y: min(max(0, overlayAnchorY(for: sourceCommentsPresentation)), geometry.size.height)
          )
      }
    }
  }

  /// A reload keeps the open comment editor. A new comment moves with its lines; if those were
  /// edited it keeps its old content ID, so the owner refuses it and the typed text stays.
  private func followReloadedSource() {
    guard case .ready(.text(let content)) = state, let location = eligibleSourceLocation,
      let presentation = sourceCommentsPresentation, presentation.location.matchesSameFile(location)
    else { return closeSourceComments(restoreSourceFocus: false) }
    if case .entry(let location, let entry) = presentation {
      guard let earlier = sourceCommentsContent,
        let lineRange = content.lineRange(of: entry.lineRange, in: earlier)
      else { return }
      sourceCommentsContent = content
      sourceCommentsPresentation = .entry(
        location: location,
        entry: FilePreviewSourceCommentEntry(
          lineRange: lineRange, anchorY: entry.anchorY, selectedText: entry.selectedText))
    }
    sourceCommentsContentID = previewContentID
  }

  private func closeSourceComments(restoreSourceFocus: Bool) {
    sourceCommentsPresentation = nil
    sourceCommentsContent = nil
    sourceCommentsAnchorY = nil
    if restoreSourceFocus, eligibleSourceLocation != nil {
      sourceFocusRequestNonce &+= 1
    }
  }

  private func comments(
    for presentation: FilePreviewSourceCommentsPresentation
  ) -> [ComposerSourceComment] {
    guard case .management(_, let logicalLine) = presentation else { return [] }
    return matchingSourceComments.filter {
      $0.lineRange.startLine <= logicalLine && logicalLine <= $0.lineRange.endLine
    }
  }

  private func overlayAnchorY(
    for presentation: FilePreviewSourceCommentsPresentation
  ) -> CGFloat {
    if let sourceCommentsAnchorY {
      return sourceCommentsAnchorY
    }
    return switch presentation {
    case .entry(_, let entry):
      entry.anchorY
    case .management:
      12
    }
  }

  private var pendingSourceCommentRange: ComposerSourceLineRange? {
    guard case .entry(_, let entry) = sourceCommentsPresentation else { return nil }
    return entry.lineRange
  }

  private var sourceCommentAnchorLine: Int? {
    switch sourceCommentsPresentation {
    case .entry(_, let entry):
      entry.lineRange.endLine
    case .management(_, let logicalLine):
      logicalLine
    case nil:
      nil
    }
  }

  /// The saved mode can outlive what the file allows, e.g. a Markdown file truncated after growing.
  private var showsRenderedMarkdown: Bool {
    textPresentationMode == .renderedMarkdown && textPresentation.allows(.renderedMarkdown)
  }

  private var eligibleSourceLocation: FilePreviewLocation? {
    guard !showsRenderedMarkdown,
      case .ready(.text) = state,
      request.kind == .filePreview,
      let location = request.paneContent.filePreviewContext?.location,
      location.remote == nil || remoteCommentTarget != nil
    else {
      return nil
    }
    return location
  }

  private var matchingSourceComments: [ComposerSourceComment] {
    guard composerProjection?.workspaceTabID == request.workspaceTabID,
      let location = eligibleSourceLocation
    else {
      return []
    }
    return composerProjection?.composerDraft.sourceComments.filter {
      $0.diffSide == nil && $0.location.matchesPreview(location)
        && $0.matchesLiveRemoteTarget(remoteCommentTarget)
    } ?? []
  }

  private var sourceCommentMarkers: [FilePreviewSourceCommentMarkerProjection] {
    matchingSourceComments.map { comment in
      FilePreviewSourceCommentMarkerProjection(
        id: comment.id.rawValue,
        lineRange: comment.lineRange,
        displayLabel: comment.displayLabel
      )
    }
  }

  private var sourceCommentIdentity: String {
    guard let location = eligibleSourceLocation else { return "ineligible" }
    return "\(request.workspaceTabID.rawValue):\(request.paneContentID.rawValue):\(location.path)"
  }

  var sourceCommentMarkersForTesting: [FilePreviewSourceCommentMarkerProjection] {
    sourceCommentMarkers
  }

  func sourceCommentsForTesting(logicalLine: Int) -> [ComposerSourceComment] {
    matchingSourceComments.filter {
      $0.lineRange.startLine <= logicalLine && logicalLine <= $0.lineRange.endLine
    }
  }

  func sourceCommentsAreEligibleForTesting(
    mode: FilePreviewTextPresentationMode
  ) -> Bool {
    mode == .source
      && request.kind == .filePreview
      && request.paneContent.filePreviewContext?.location.local != nil
      && {
        if case .ready(.text) = state { return true }
        return false
      }()
  }

  private func readyPresentation(_ content: FilePreviewPaneContent) -> FilePreviewPanePresentation {
    switch content {
    case .text(let content):
      FilePreviewPaneTextPresentation(
        title: request.title,
        path: path,
        source: markdownSource,
        content: content
      )
      .presentation(mode: textPresentationMode)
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

  private func metadataView(title: String, message: String, offersRetry: Bool = false) -> some View
  {
    VStack(alignment: .leading, spacing: 8) {
      Text(title)
        .font(AppChromeStyle.labelFont(size: 13, weight: .semibold))
        .foregroundStyle(AppChromeStyle.primaryText)
      if message != path {
        Text(message)
          .font(AppChromeStyle.bodyFont(size: 12))
          .foregroundStyle(AppChromeStyle.secondaryText)
      }
      Text(path)
        .font(AppChromeStyle.bodyFont(size: 11))
        .foregroundStyle(AppChromeStyle.secondaryText)
      if offersRetry {
        Button {
          dispatch(.refresh)
        } label: {
          Text("Retry").font(AppChromeStyle.bodyFont(size: 12))
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("file-preview-remote-retry")
      }
    }
    .padding(12)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

  private var path: String {
    request.paneContent.filePreviewContext?.location.path ?? request.title
  }

  /// Remote and owner-hosted files render too; only files on this Mac may read from this Mac.
  private var markdownSource: FilePreviewMarkdownSource? {
    request.paneContent.filePreviewContext.map {
      FilePreviewMarkdownSource(
        location: $0.location, isOnViewerDisk: allowsViewerPaths && $0.location.local != nil)
    }
  }

  private var showsTextWrapToggle: Bool {
    if case .ready(.text) = state {
      return true
    }
    return false
  }

  private var readyTextContent: FilePreviewTextContent? {
    if case .ready(.text(let content)) = state {
      return content
    }
    return nil
  }

  private var markdownPreviewBinding: Binding<Bool> {
    Binding(
      get: { textPresentationMode == .renderedMarkdown },
      set: { isOn in
        textPresentationMode = isOn ? .renderedMarkdown : .source
      }
    )
  }
}

extension FilePreviewTextContent: Equatable {
  public static func == (lhs: FilePreviewTextContent, rhs: FilePreviewTextContent) -> Bool {
    lhs.text == rhs.text && lhs.availability == rhs.availability
  }
}

extension FilePreviewTextContent {
  fileprivate func isCompleteMarkdown(at path: String) -> Bool {
    availability == .complete && path.markdownPathExtension != nil
  }
}

extension String {
  public var markdownPathExtension: String? {
    let pathExtension = (self as NSString).pathExtension.lowercased()
    return ["md", "markdown"].contains(pathExtension) ? pathExtension : nil
  }
}
