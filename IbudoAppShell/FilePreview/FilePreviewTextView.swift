import AppKit
import IbudoCore
import SwiftUI

extension String {
  /// O(1) for shared storage, otherwise a byte compare; `==` would Unicode-normalize both strings.
  func hasSameUTF8(as other: String) -> Bool {
    let count = utf8.count
    guard count == other.utf8.count else { return false }
    guard count > 0 else { return true }
    let contiguous = utf8.withContiguousStorageIfAvailable { lhs in
      other.utf8.withContiguousStorageIfAvailable { rhs in
        lhs.baseAddress == rhs.baseAddress || memcmp(lhs.baseAddress!, rhs.baseAddress!, count) == 0
      }
    }
    return (contiguous ?? nil) ?? utf8.elementsEqual(other.utf8)
  }
}

/// A one-off request to scroll a preview to a line, from an opened terminal link.
/// A new `nonce` is a new request, even for the same line.
public struct FilePreviewRevealRequest: Equatable, Sendable {
  public let line: Int
  public let nonce: UInt64

  public init(line: Int, nonce: UInt64) {
    self.line = line
    self.nonce = nonce
  }
}

public struct FilePreviewTextLine: Equatable {
  public let number: Int
  public let text: String
}

public struct FilePreviewTextContent {
  public let text: String
  public let availability: FilePreviewTextAvailability
  private let lineIndex: FilePreviewTextLineIndex

  public init(text: String, availability: FilePreviewTextAvailability = .complete) {
    self.text = text
    self.availability = availability
    self.lineIndex = FilePreviewTextLineIndex(text: text)
  }

  public var lines: [FilePreviewTextLine] {
    lineIndex.lines(in: text)
  }

  public var lineCount: Int {
    lineIndex.lineCount
  }

  public var longestLineUTF16Length: Int {
    lineIndex.longestLineUTF16Length
  }

  public var lineNumbers: String {
    (1...lineCount).map { String($0) }.joined(separator: "\n")
  }

  public var truncationMessage: String? {
    switch availability {
    case .complete:
      nil
    case .truncated(let availableBytes, let totalBytes):
      "Showing \(availableBytes) of \(totalBytes) bytes"
    }
  }

  /// Byte-exact: `==` equates canonically equivalent text whose UTF-16 layout differs.
  public func hasText(_ other: String) -> Bool {
    text.hasSameUTF8(as: other)
  }

  public func lineText(number: Int) -> String? {
    lineIndex.lineText(number: number, in: text)
  }

  public func selectedText(in lineRange: ComposerSourceLineRange) -> String? {
    lineIndex.selectedText(in: lineRange, text: text)
  }

  /// Where the lines at `lineRange` of `earlier` are now: the same place when nothing up to them
  /// changed, or the only lines with that text, before and now. Nil when they were edited or could
  /// be elsewhere.
  func lineRange(of lineRange: ComposerSourceLineRange, in earlier: FilePreviewTextContent)
    -> ComposerSourceLineRange?
  {
    guard let selectedText = earlier.selectedText(in: lineRange),
      let throughEnd = try? ComposerSourceLineRange(startLine: 1, endLine: lineRange.endLine)
    else { return nil }
    if self.selectedText(in: throughEnd) == earlier.selectedText(in: throughEnd) { return lineRange }
    let span = lineRange.endLine - lineRange.startLine
    guard earlier.onlyLineRange(of: selectedText, span: span) != nil else { return nil }
    return onlyLineRange(of: selectedText, span: span)
  }

  private func onlyLineRange(of selectedText: String, span: Int) -> ComposerSourceLineRange? {
    guard span < lineCount else { return nil }
    let matches = (1...(lineCount - span)).lazy.compactMap {
      try? ComposerSourceLineRange(startLine: $0, endLine: $0 + span)
    }.filter { self.selectedText(in: $0) == selectedText }.prefix(2)
    return matches.count == 1 ? matches.first : nil
  }

  var lineStartOffsets: [Int] {
    lineIndex.lineStartOffsets
  }

  /// The text of the 1-based `line`, without its line break. A line past the end lands on the
  /// last line with text, which is the last line shown for a truncated preview.
  public func revealRange(line: Int) -> NSRange {
    var index = min(max(line, 1), lineCount) - 1
    // After a final line break the index has one more, empty line that nothing can show.
    if index > 0, lineStartOffsets[index] == (text as NSString).length { index -= 1 }
    let start = lineStartOffsets[index]
    return NSRange(
      location: start, length: max(0, lineIndex.lineContentEndOffsets[index] - start))
  }

  fileprivate var longestLineText: String {
    lineIndex.longestLineText(in: text)
  }
}

private struct FilePreviewTextLineIndex: Equatable {
  let lineStartOffsets: [Int]
  let lineContentEndOffsets: [Int]
  private let longestLineNumber: Int
  let longestLineUTF16Length: Int

  init(text: String) {
    let nsText = text as NSString
    guard nsText.length > 0 else {
      self.lineStartOffsets = [0]
      self.lineContentEndOffsets = [0]
      self.longestLineNumber = 1
      self.longestLineUTF16Length = 0
      return
    }

    var starts: [Int] = []
    var ends: [Int] = []
    var longestNumber = 1
    var longestLength = 0
    var location = 0

    while location < nsText.length {
      var lineStart = 0
      var lineEnd = 0
      var contentsEnd = 0
      nsText.getLineStart(
        &lineStart,
        end: &lineEnd,
        contentsEnd: &contentsEnd,
        for: NSRange(location: location, length: 0)
      )

      starts.append(lineStart)
      ends.append(contentsEnd)

      let lineLength = max(0, contentsEnd - lineStart)
      if lineLength > longestLength {
        longestLength = lineLength
        longestNumber = starts.count
      }

      guard lineEnd > location else {
        break
      }
      location = lineEnd
    }

    if Self.endsWithNewline(nsText) {
      starts.append(nsText.length)
      ends.append(nsText.length)
    }

    self.lineStartOffsets = starts.isEmpty ? [0] : starts
    self.lineContentEndOffsets = ends.isEmpty ? [0] : ends
    self.longestLineNumber = longestNumber
    self.longestLineUTF16Length = longestLength
  }

  var lineCount: Int {
    lineStartOffsets.count
  }

  func lines(in text: String) -> [FilePreviewTextLine] {
    (1...lineCount).map { number in
      FilePreviewTextLine(number: number, text: lineText(number: number, in: text) ?? "")
    }
  }

  func lineText(number: Int, in text: String) -> String? {
    guard number >= 1, number <= lineCount else {
      return nil
    }

    let index = number - 1
    let start = lineStartOffsets[index]
    let end = lineContentEndOffsets[index]
    let length = max(0, end - start)
    return (text as NSString).substring(with: NSRange(location: start, length: length))
  }

  func longestLineText(in text: String) -> String {
    lineText(number: longestLineNumber, in: text) ?? ""
  }

  func selectedText(in lineRange: ComposerSourceLineRange, text: String) -> String? {
    guard lineRange.startLine >= 1, lineRange.endLine <= lineCount else {
      return nil
    }
    let start = lineStartOffsets[lineRange.startLine - 1]
    let end = lineContentEndOffsets[lineRange.endLine - 1]
    return (text as NSString).substring(
      with: NSRange(location: start, length: max(0, end - start)))
  }

  private static func endsWithNewline(_ text: NSString) -> Bool {
    let lastCharacterRange = NSRange(location: text.length - 1, length: 1)
    return text.rangeOfCharacter(from: .newlines, options: [], range: lastCharacterRange).location
      != NSNotFound
  }
}

public struct FilePreviewTextView: View {
  public let content: FilePreviewTextContent
  public let wrapsLines: Bool
  public let filePath: String?
  public let syntaxHighlight: FilePreviewSyntaxHighlighter?
  public let sourceCommentMarkers: [FilePreviewSourceCommentMarkerProjection]
  public let pendingSourceCommentRange: ComposerSourceLineRange?
  public let sourceCommentEntryEnabled: Bool
  public let onSourceCommentSelection: (FilePreviewSourceCommentSelection) -> Void
  public let onSourceCommentMarkerActivation: (Int) -> Void
  public let sourceFocusRequestNonce: UInt64
  public let revealRequest: FilePreviewRevealRequest?
  let sourceCommentOverlay: AnyView?
  let sourceCommentAnchorLine: Int?
  let onSourceCommentViewportInvalidation: (CGFloat?) -> Void
  let reuse: FilePreviewTextContainerReuse?

  public init(
    content: FilePreviewTextContent,
    wrapsLines: Bool = false,
    filePath: String? = nil,
    syntaxHighlight: FilePreviewSyntaxHighlighter? = nil,
    sourceCommentMarkers: [FilePreviewSourceCommentMarkerProjection] = [],
    pendingSourceCommentRange: ComposerSourceLineRange? = nil,
    sourceCommentEntryEnabled: Bool = true,
    onSourceCommentSelection: @escaping (FilePreviewSourceCommentSelection) -> Void = { _ in },
    onSourceCommentMarkerActivation: @escaping (Int) -> Void = { _ in },
    sourceFocusRequestNonce: UInt64 = 0,
    revealRequest: FilePreviewRevealRequest? = nil,
    sourceCommentOverlay: AnyView? = nil,
    sourceCommentAnchorLine: Int? = nil,
    onSourceCommentViewportInvalidation: @escaping (CGFloat?) -> Void = { _ in },
    reuse: FilePreviewTextContainerReuse? = nil
  ) {
    self.content = content
    self.wrapsLines = wrapsLines
    self.filePath = filePath
    self.syntaxHighlight = syntaxHighlight
    self.sourceCommentMarkers = sourceCommentMarkers
    self.pendingSourceCommentRange = pendingSourceCommentRange
    self.sourceCommentEntryEnabled = sourceCommentEntryEnabled
    self.onSourceCommentSelection = onSourceCommentSelection
    self.onSourceCommentMarkerActivation = onSourceCommentMarkerActivation
    self.sourceFocusRequestNonce = sourceFocusRequestNonce
    self.revealRequest = revealRequest
    self.sourceCommentOverlay = sourceCommentOverlay
    self.sourceCommentAnchorLine = sourceCommentAnchorLine
    self.onSourceCommentViewportInvalidation = onSourceCommentViewportInvalidation
    self.reuse = reuse
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let message = content.truncationMessage {
        Text(message)
          .font(AppChromeStyle.bodyFont(size: 12))
          .foregroundStyle(AppChromeStyle.secondaryText)
          .padding(.horizontal, 10)
          .padding(.vertical, 6)
      }

      FilePreviewTextHost(
        content: content,
        wrapsLines: wrapsLines,
        filePath: filePath,
        syntaxHighlight: syntaxHighlight,
        sourceCommentMarkers: sourceCommentMarkers,
        pendingSourceCommentRange: pendingSourceCommentRange,
        sourceCommentEntryEnabled: sourceCommentEntryEnabled,
        onSourceCommentSelection: onSourceCommentSelection,
        onSourceCommentMarkerActivation: onSourceCommentMarkerActivation,
        sourceFocusRequestNonce: sourceFocusRequestNonce,
        revealRequest: revealRequest,
        sourceCommentAnchorLine: sourceCommentAnchorLine,
        onSourceCommentViewportInvalidation: onSourceCommentViewportInvalidation,
        reuse: reuse
      )
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
      .overlay(alignment: .topLeading) {
        sourceCommentOverlay
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

}

public struct FilePreviewTextHost: NSViewRepresentable {
  public typealias NSViewType = FilePreviewTextContainerView

  public let content: FilePreviewTextContent
  public let wrapsLines: Bool
  public let filePath: String?
  public let syntaxHighlight: FilePreviewSyntaxHighlighter?
  public let sourceCommentMarkers: [FilePreviewSourceCommentMarkerProjection]
  public let pendingSourceCommentRange: ComposerSourceLineRange?
  public let sourceCommentEntryEnabled: Bool
  public let onSourceCommentSelection: (FilePreviewSourceCommentSelection) -> Void
  public let onSourceCommentMarkerActivation: (Int) -> Void
  public let sourceFocusRequestNonce: UInt64
  public let revealRequest: FilePreviewRevealRequest?
  public let sourceCommentAnchorLine: Int?
  public let onSourceCommentViewportInvalidation: (CGFloat?) -> Void
  let reuse: FilePreviewTextContainerReuse?
  private static let textPadding = NSSize(width: 10, height: 10)

  public init(
    content: FilePreviewTextContent,
    wrapsLines: Bool = false,
    filePath: String? = nil,
    syntaxHighlight: FilePreviewSyntaxHighlighter? = nil,
    sourceCommentMarkers: [FilePreviewSourceCommentMarkerProjection] = [],
    pendingSourceCommentRange: ComposerSourceLineRange? = nil,
    sourceCommentEntryEnabled: Bool = true,
    onSourceCommentSelection: @escaping (FilePreviewSourceCommentSelection) -> Void = { _ in },
    onSourceCommentMarkerActivation: @escaping (Int) -> Void = { _ in },
    sourceFocusRequestNonce: UInt64 = 0,
    revealRequest: FilePreviewRevealRequest? = nil,
    sourceCommentAnchorLine: Int? = nil,
    onSourceCommentViewportInvalidation: @escaping (CGFloat?) -> Void = { _ in },
    reuse: FilePreviewTextContainerReuse? = nil
  ) {
    self.content = content
    self.wrapsLines = wrapsLines
    self.filePath = filePath
    self.syntaxHighlight = syntaxHighlight
    self.sourceCommentMarkers = sourceCommentMarkers
    self.pendingSourceCommentRange = pendingSourceCommentRange
    self.sourceCommentEntryEnabled = sourceCommentEntryEnabled
    self.onSourceCommentSelection = onSourceCommentSelection
    self.onSourceCommentMarkerActivation = onSourceCommentMarkerActivation
    self.sourceFocusRequestNonce = sourceFocusRequestNonce
    self.revealRequest = revealRequest
    self.sourceCommentAnchorLine = sourceCommentAnchorLine
    self.onSourceCommentViewportInvalidation = onSourceCommentViewportInvalidation
    self.reuse = reuse
  }

  public func makeNSView(context: Context) -> FilePreviewTextContainerView {
    if let reuse, let container = reuse.cache.detachedContainer(for: reuse.paneID) {
      container.isMounted = true
      container.resetSourceFocusRequests(to: sourceFocusRequestNonce)
      // Detached views miss the window walk in refreshNativeAppearance.
      (container.scrollView.documentView as? FilePreviewTextContentView)?.refreshTheme()
      updateNSView(container, context: context)
      return container
    }
    let container = makeFreshContainer()
    container.isMounted = true
    if let reuse {
      reuse.cache.retain(container, for: reuse.paneID)
    }
    return container
  }

  private func makeFreshContainer() -> FilePreviewTextContainerView {
    Self.makeContainer(
      content: content,
      wrapsLines: wrapsLines,
      filePath: filePath,
      syntaxHighlight: syntaxHighlight,
      sourceCommentMarkers: sourceCommentMarkers,
      pendingSourceCommentRange: pendingSourceCommentRange,
      sourceCommentEntryEnabled: sourceCommentEntryEnabled,
      onSourceCommentSelection: onSourceCommentSelection,
      onSourceCommentMarkerActivation: onSourceCommentMarkerActivation,
      sourceFocusRequestNonce: sourceFocusRequestNonce,
      revealRequest: revealRequest,
      sourceCommentAnchorLine: sourceCommentAnchorLine,
      onSourceCommentViewportInvalidation: onSourceCommentViewportInvalidation
    )
  }

  public func updateNSView(_ container: FilePreviewTextContainerView, context: Context) {
    container.isHidden = !context.environment.paneContentIsVisible
    Self.update(
      container,
      content: content,
      wrapsLines: wrapsLines,
      filePath: filePath,
      syntaxHighlight: syntaxHighlight,
      sourceCommentMarkers: sourceCommentMarkers,
      pendingSourceCommentRange: pendingSourceCommentRange,
      sourceCommentEntryEnabled: sourceCommentEntryEnabled,
      onSourceCommentSelection: onSourceCommentSelection,
      onSourceCommentMarkerActivation: onSourceCommentMarkerActivation,
      sourceFocusRequestNonce: sourceFocusRequestNonce,
      revealRequest: revealRequest,
      sourceCommentAnchorLine: sourceCommentAnchorLine,
      onSourceCommentViewportInvalidation: onSourceCommentViewportInvalidation
    )
  }

  public static func dismantleNSView(_ container: FilePreviewTextContainerView, coordinator: ()) {
    container.isMounted = false
    if !container.isRetainedForReuse {
      container.syntax.stop()
    }
  }

  public static func makeContainer(
    content: FilePreviewTextContent,
    wrapsLines: Bool = false,
    filePath: String? = nil,
    syntaxHighlight: FilePreviewSyntaxHighlighter? = nil,
    sourceCommentMarkers: [FilePreviewSourceCommentMarkerProjection] = [],
    pendingSourceCommentRange: ComposerSourceLineRange? = nil,
    sourceCommentEntryEnabled: Bool = true,
    onSourceCommentSelection: @escaping (FilePreviewSourceCommentSelection) -> Void = { _ in },
    onSourceCommentMarkerActivation: @escaping (Int) -> Void = { _ in },
    sourceFocusRequestNonce: UInt64 = 0,
    revealRequest: FilePreviewRevealRequest? = nil,
    sourceCommentAnchorLine: Int? = nil,
    onSourceCommentViewportInvalidation: @escaping (CGFloat?) -> Void = { _ in }
  ) -> FilePreviewTextContainerView {
    let scrollView = FilePreviewTextScrollView()
    scrollView.borderType = .noBorder
    scrollView.drawsBackground = false
    scrollView.hasVerticalScroller = true
    scrollView.hasHorizontalScroller = true
    scrollView.autohidesScrollers = false
    scrollView.contentView.postsBoundsChangedNotifications = true

    let textView = FilePreviewTextContentView(frame: .zero)
    configure(textView)
    scrollView.documentView = textView

    let container = FilePreviewTextContainerView(
      gutterView: FilePreviewLineNumberGutterView(), scrollView: scrollView)
    container.gutterView.attach(scrollView: scrollView, textView: textView)
    update(
      container,
      content: content,
      wrapsLines: wrapsLines,
      filePath: filePath,
      syntaxHighlight: syntaxHighlight,
      sourceCommentMarkers: sourceCommentMarkers,
      pendingSourceCommentRange: pendingSourceCommentRange,
      sourceCommentEntryEnabled: sourceCommentEntryEnabled,
      onSourceCommentSelection: onSourceCommentSelection,
      onSourceCommentMarkerActivation: onSourceCommentMarkerActivation,
      sourceFocusRequestNonce: sourceFocusRequestNonce,
      revealRequest: revealRequest,
      sourceCommentAnchorLine: sourceCommentAnchorLine,
      onSourceCommentViewportInvalidation: onSourceCommentViewportInvalidation
    )

    return container
  }

  public static func update(
    _ container: FilePreviewTextContainerView,
    content: FilePreviewTextContent,
    wrapsLines: Bool = false,
    filePath: String? = nil,
    syntaxHighlight: FilePreviewSyntaxHighlighter? = nil,
    sourceCommentMarkers: [FilePreviewSourceCommentMarkerProjection] = [],
    pendingSourceCommentRange: ComposerSourceLineRange? = nil,
    sourceCommentEntryEnabled: Bool = true,
    onSourceCommentSelection: @escaping (FilePreviewSourceCommentSelection) -> Void = { _ in },
    onSourceCommentMarkerActivation: @escaping (Int) -> Void = { _ in },
    sourceFocusRequestNonce: UInt64 = 0,
    revealRequest: FilePreviewRevealRequest? = nil,
    sourceCommentAnchorLine: Int? = nil,
    onSourceCommentViewportInvalidation: @escaping (CGFloat?) -> Void = { _ in }
  ) {
    let scrollView = container.scrollView
    guard let textView = scrollView.documentView as? NSTextView else {
      return
    }

    let fileChanged = container.filePath != filePath
    let scrollOrigin = fileChanged ? NSPoint.zero : scrollView.contentView.bounds.origin
    // Compared against the last applied text, not the text view's bridged string: `!=` normalizes
    // Unicode across the whole file on every pane update.
    let textChanged = container.content?.hasText(content.text) != true
    container.filePath = filePath
    scrollView.content = content
    container.content = content
    let wrappingChanged = container.wrapsLines != wrapsLines
    container.wrapsLines = wrapsLines

    if textChanged {
      textView.string = content.text
      (textView as? FilePreviewTextContentView)?.appliedSizing = nil
    }

    configure(textView, in: scrollView, wrapsLines: wrapsLines)
    container.syntax.update(
      textView: textView, source: content.text, filePath: filePath, highlight: syntaxHighlight)
    container.gutterView.update(
      content: content,
      markers: sourceCommentMarkers,
      pendingCommentRange: pendingSourceCommentRange,
      allowsSelection: sourceCommentEntryEnabled,
      onSelection: onSourceCommentSelection,
      onMarkerActivation: onSourceCommentMarkerActivation,
      activeAnchorLine: sourceCommentAnchorLine,
      onViewportInvalidation: onSourceCommentViewportInvalidation
    )
    container.requestSourceFocus(sourceFocusRequestNonce)
    size(textView, in: scrollView, content: content)
    container.needsLayout = true
    if textChanged || fileChanged || wrappingChanged {
      container.layoutSubtreeIfNeeded()
      let origin = NSPoint(x: wrapsLines ? 0 : scrollOrigin.x, y: scrollOrigin.y)
      let clipView = scrollView.contentView
      let bounds = NSRect(origin: origin, size: clipView.bounds.size)
      clipView.scroll(to: clipView.constrainBoundsRect(bounds).origin)
      scrollView.reflectScrolledClipView(clipView)
    }
    container.requestReveal(revealRequest)
  }

  private static func configure(_ textView: FilePreviewTextContentView) {
    textView.refreshTheme()
    textView.drawsBackground = false
    textView.backgroundColor = .clear
    textView.isEditable = false
    textView.isSelectable = true
    textView.isRichText = false
    textView.importsGraphics = false
    textView.allowsUndo = false
    textView.usesFindPanel = true
    textView.textContainerInset = textPadding
    textView.textContainer?.lineFragmentPadding = 0
    textView.textContainer?.widthTracksTextView = false
    textView.textContainer?.heightTracksTextView = false
    textView.isHorizontallyResizable = true
    textView.isVerticallyResizable = false
    textView.minSize = .zero
    textView.maxSize = NSSize(
      width: CGFloat.greatestFiniteMagnitude,
      height: CGFloat.greatestFiniteMagnitude
    )
  }

  private static func configure(
    _ textView: NSTextView,
    in scrollView: NSScrollView,
    wrapsLines: Bool
  ) {
    scrollView.hasHorizontalScroller = !wrapsLines
    textView.isHorizontallyResizable = !wrapsLines
    textView.textContainer?.widthTracksTextView = wrapsLines
    textView.textContainer?.heightTracksTextView = false
  }

  /// Update, container layout and scroll-view layout all call this for one change. Wrapped sizing
  /// re-lays out the whole file, so repeat calls with the same inputs return early.
  fileprivate static func size(
    _ textView: NSTextView,
    in scrollView: NSScrollView,
    content: FilePreviewTextContent
  ) {
    guard let font = textView.font else {
      return
    }
    let key = FilePreviewSizingKey(
      viewport: scrollView.contentSize, wraps: textView.textContainer?.widthTracksTextView == true,
      font: font, inset: textView.textContainerInset, lineCount: content.lineCount,
      longestLineByteCount: content.longestLineText.utf8.count)
    let contentView = textView as? FilePreviewTextContentView
    if let applied = contentView?.appliedSizing, applied.key == key,
      applied.frameSize == textView.frame.size
    {
      return
    }
    applySize(textView, in: scrollView, content: content, font: font)
    contentView?.appliedSizing = (key, textView.frame.size)
  }

  private static func applySize(
    _ textView: NSTextView,
    in scrollView: NSScrollView,
    content: FilePreviewTextContent,
    font: NSFont
  ) {
    if textView.textContainer?.widthTracksTextView == true {
      sizeWrapped(textView, in: scrollView)
      return
    }

    let longestWidth = (content.longestLineText as NSString)
      .size(withAttributes: [.font: font])
      .width
    let lineHeight =
      textView.layoutManager?.defaultLineHeight(for: font) ?? font.boundingRectForFont.height
    let inset = textView.textContainerInset
    let viewport = scrollView.contentSize
    let width = max(viewport.width, ceil(longestWidth + inset.width * 2))
    let height = max(
      viewport.height, ceil(CGFloat(content.lineCount) * lineHeight + inset.height * 2))

    textView.textContainer?.containerSize = NSSize(
      width: max(0, width - inset.width * 2),
      height: CGFloat.greatestFiniteMagnitude
    )
    let size = NSSize(width: width, height: height)
    if textView.frame.size != size || textView.frame.origin != .zero {
      textView.frame = NSRect(origin: .zero, size: size)
    }
  }

  private static func sizeWrapped(
    _ textView: NSTextView,
    in scrollView: NSScrollView
  ) {
    guard let textContainer = textView.textContainer,
      let layoutManager = textView.layoutManager
    else {
      return
    }

    let inset = textView.textContainerInset
    let viewport = scrollView.contentSize
    let width = max(0, viewport.width)
    textContainer.containerSize = NSSize(
      width: max(0, width - inset.width * 2),
      height: CGFloat.greatestFiniteMagnitude
    )
    textView.frame = NSRect(
      origin: .zero,
      size: NSSize(width: width, height: max(textView.frame.height, viewport.height))
    )
    layoutManager.ensureLayout(for: textContainer)

    let usedRect = layoutManager.usedRect(for: textContainer)
    let height = max(viewport.height, ceil(usedRect.height + inset.height * 2))
    let size = NSSize(width: width, height: height)
    if textView.frame.size != size || textView.frame.origin != .zero {
      textView.frame = NSRect(origin: .zero, size: size)
    }
  }
}

private struct FilePreviewSizingKey: Equatable {
  var viewport: NSSize
  var wraps: Bool
  var font: NSFont
  var inset: NSSize
  var lineCount: Int
  var longestLineByteCount: Int
}

private final class FilePreviewTextContentView: NSTextView, PaneOwnedTextInputResponder,
  ThemeRefreshing
{
  /// Cleared whenever the text changes, since the key does not cover the text itself.
  var appliedSizing: (key: FilePreviewSizingKey, frameSize: NSSize)?

  func refreshTheme() {
    textColor = IbudoTheme.nsForeground.withAlphaComponent(0.90)
    insertionPointColor = IbudoTheme.nsForeground
    let font = IbudoTheme.codeFont(offset: -1)
    if self.font != font {
      self.font = font
      // The container sizes the text from the font's metrics.
      enclosingScrollView?.superview?.needsLayout = true
    }
  }
}

public final class FilePreviewTextContainerView: NSView, ThemeRefreshing {
  public let gutterView: FilePreviewLineNumberGutterView
  public let scrollView: FilePreviewTextScrollView
  let syntax = FilePreviewSyntaxController()
  fileprivate var content: FilePreviewTextContent?
  fileprivate var wrapsLines = false
  fileprivate var filePath: String?
  private var sourceFocusRequestNonce: UInt64 = 0
  private var fulfilledSourceFocusRequestNonce: UInt64 = 0
  private var receivedRevealNonce: UInt64 = 0
  private var pendingReveal: FilePreviewRevealRequest?
  fileprivate(set) var isRetainedForReuse = false
  fileprivate var isMounted = false

  public init(gutterView: FilePreviewLineNumberGutterView, scrollView: FilePreviewTextScrollView) {
    self.gutterView = gutterView
    self.scrollView = scrollView
    super.init(frame: .zero)
    addSubview(gutterView)
    addSubview(scrollView)
  }

  public required init?(coder: NSCoder) {
    nil
  }

  public override var isFlipped: Bool {
    true
  }

  public func refreshTheme() {
    syntax.refresh()
  }

  public override func layout() {
    super.layout()

    let gutterWidth = gutterView.gutterWidth
    gutterView.frame = NSRect(x: 0, y: 0, width: gutterWidth, height: bounds.height)
    scrollView.frame = NSRect(
      x: gutterWidth,
      y: 0,
      width: max(0, bounds.width - gutterWidth),
      height: bounds.height
    )

    guard let content, let textView = scrollView.documentView as? NSTextView else {
      return
    }

    FilePreviewTextHost.size(textView, in: scrollView, content: content)
    gutterView.layoutDidChange(viewportSize: bounds.size)
    acquireSourceFocusIfNeeded()
    applyPendingReveal()
  }

  public override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    acquireSourceFocusIfNeeded()
  }

  /// A remounted pane restarts its focus nonces; don't treat the restart as a focus request.
  fileprivate func resetSourceFocusRequests(to nonce: UInt64) {
    sourceFocusRequestNonce = nonce
    fulfilledSourceFocusRequestNonce = nonce
  }

  public func requestSourceFocus(_ nonce: UInt64) {
    sourceFocusRequestNonce = nonce
    acquireSourceFocusIfNeeded()
  }

  /// Each request applies once to this view, even across remounts that pass it again. A view that
  /// has no size yet waits for its first layout, so the line can sit a third from the top.
  fileprivate func requestReveal(_ request: FilePreviewRevealRequest?) {
    if let request, request.nonce != receivedRevealNonce {
      receivedRevealNonce = request.nonce
      pendingReveal = request
    }
    applyPendingReveal()
  }

  private func applyPendingReveal() {
    guard let request = pendingReveal, bounds.height > 0, let content,
      let textView = scrollView.documentView as? NSTextView,
      let layoutManager = textView.layoutManager
    else { return }
    pendingReveal = nil
    let range = content.revealRange(line: request.line)
    guard (textView.textStorage?.length ?? 0) > 0 else { return }
    let glyphIndex = layoutManager.glyphIndexForCharacter(at: range.location)
    let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyphIndex, effectiveRange: nil)
    let clipView = scrollView.contentView
    let lineTop = fragment.minY + textView.textContainerOrigin.y
    let target = NSRect(
      origin: NSPoint(x: 0, y: lineTop - clipView.bounds.height / 3), size: clipView.bounds.size)
    clipView.scroll(to: clipView.constrainBoundsRect(target).origin)
    scrollView.reflectScrolledClipView(clipView)
    if range.length > 0 { textView.showFindIndicator(for: range) }
  }

  private func acquireSourceFocusIfNeeded() {
    guard sourceFocusRequestNonce != fulfilledSourceFocusRequestNonce,
      let textView = scrollView.documentView as? NSTextView,
      let window
    else {
      return
    }
    if window.makeFirstResponder(textView) {
      fulfilledSourceFocusRequestNonce = sourceFocusRequestNonce
    }
  }
}

public final class FilePreviewTextScrollView: NSScrollView {
  fileprivate var content: FilePreviewTextContent?

  public override func layout() {
    super.layout()

    guard let content, let textView = documentView as? NSTextView else {
      return
    }

    FilePreviewTextHost.size(textView, in: self, content: content)
  }
}

/// Keeps each preview pane's text view, with its finished layout, across workspace-tab switches.
/// Rebuilding it re-lays out the whole file, which stalled every switch into a tab with a large preview.
@MainActor
public final class FilePreviewTextContainerCache {
  private var containers: [PaneContentID: FilePreviewTextContainerView] = [:]

  public init() {}

  /// Returns nil while another host still owns the cached view; the caller then builds an unretained one.
  /// A dismantled host SwiftUI hasn't released yet can still be its superview.
  fileprivate func detachedContainer(for paneID: PaneContentID) -> FilePreviewTextContainerView? {
    guard let container = containers[paneID], !container.isMounted else { return nil }
    container.removeFromSuperview()
    return container
  }

  fileprivate func retain(_ container: FilePreviewTextContainerView, for paneID: PaneContentID) {
    guard containers[paneID] == nil else { return }
    containers[paneID] = container
    container.isRetainedForReuse = true
  }

  public func discard(_ paneID: PaneContentID) {
    guard let container = containers.removeValue(forKey: paneID) else { return }
    container.isRetainedForReuse = false
    container.syntax.stop()
  }
}

public struct FilePreviewTextContainerReuse {
  let cache: FilePreviewTextContainerCache
  let paneID: PaneContentID

  public init(cache: FilePreviewTextContainerCache, paneID: PaneContentID) {
    self.cache = cache
    self.paneID = paneID
  }
}
