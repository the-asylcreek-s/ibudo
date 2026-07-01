import AppKit
import IbudoCore
import SwiftUI

public struct FilePreviewTextLine: Equatable {
  public let number: Int
  public let text: String
}

public struct FilePreviewTextContent {
  public let text: String
  public let lines: [FilePreviewTextLine]
  public let availability: FilePreviewTextAvailability

  public init(text: String, availability: FilePreviewTextAvailability = .complete) {
    self.text = text
    self.lines = Self.numberedLines(from: Self.splitLines(text))
    self.availability = availability
  }

  public var lineNumbers: String {
    lines.map { String($0.number) }.joined(separator: "\n")
  }

  public var truncationMessage: String? {
    switch availability {
    case .complete:
      nil
    case .truncated(let availableBytes, let totalBytes):
      "Showing \(availableBytes) of \(totalBytes) bytes"
    }
  }

  private static func splitLines(_ text: String) -> [String] {
    let lines = text.components(separatedBy: .newlines)
    return lines.isEmpty ? [""] : lines
  }

  private static func numberedLines(from lines: [String]) -> [FilePreviewTextLine] {
    let normalizedLines = lines.isEmpty ? [""] : lines
    return normalizedLines.enumerated().map { index, line in
      FilePreviewTextLine(number: index + 1, text: line)
    }
  }
}

public struct FilePreviewTextView: View {
  public let content: FilePreviewTextContent

  public init(content: FilePreviewTextContent) {
    self.content = content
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

      FilePreviewTextHost(content: content)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
  }

}

public struct FilePreviewTextHost: NSViewRepresentable {
  public typealias NSViewType = FilePreviewTextContainerView

  public let content: FilePreviewTextContent
  private static let textPadding = NSSize(width: 10, height: 10)

  public init(content: FilePreviewTextContent) {
    self.content = content
  }

  public func makeNSView(context: Context) -> FilePreviewTextContainerView {
    Self.makeContainer(content: content)
  }

  public func updateNSView(_ container: FilePreviewTextContainerView, context: Context) {
    Self.update(container, content: content)
  }

  public static func makeContainer(content: FilePreviewTextContent) -> FilePreviewTextContainerView
  {
    let scrollView = FilePreviewTextScrollView()
    scrollView.borderType = .noBorder
    scrollView.drawsBackground = false
    scrollView.hasVerticalScroller = true
    scrollView.hasHorizontalScroller = true
    scrollView.autohidesScrollers = false
    scrollView.contentView.postsBoundsChangedNotifications = true

    let textView = NSTextView(frame: .zero)
    configure(textView)
    scrollView.documentView = textView

    let container = FilePreviewTextContainerView(
      gutterView: FilePreviewLineNumberGutterView(), scrollView: scrollView)
    container.gutterView.attach(scrollView: scrollView, textView: textView)
    update(container, content: content)

    return container
  }

  public static func update(
    _ container: FilePreviewTextContainerView, content: FilePreviewTextContent
  ) {
    let scrollView = container.scrollView
    guard let textView = scrollView.documentView as? NSTextView else {
      return
    }

    scrollView.content = content
    container.content = content
    let textChanged = textView.string != content.text

    if textChanged {
      textView.string = content.text
    }

    container.gutterView.update(content: content)
    size(textView, in: scrollView, content: content)
    container.needsLayout = true
    if textChanged {
      scrollToTopLeading(scrollView)
    }
  }

  private static func configure(_ textView: NSTextView) {
    let font = IbudoTheme.codeFont(size: 12)
    textView.font = font
    textView.textColor = IbudoTheme.nsForeground.withAlphaComponent(0.90)
    textView.insertionPointColor = IbudoTheme.nsForeground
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
    textView.isVerticallyResizable = true
    textView.minSize = .zero
    textView.maxSize = NSSize(
      width: CGFloat.greatestFiniteMagnitude,
      height: CGFloat.greatestFiniteMagnitude
    )
  }

  fileprivate static func size(
    _ textView: NSTextView,
    in scrollView: NSScrollView,
    content: FilePreviewTextContent
  ) {
    guard let font = textView.font else {
      return
    }

    let longestLine =
      content.lines.max { lhs, rhs in
        lhs.text.count < rhs.text.count
      }?.text ?? ""
    let longestWidth = (longestLine as NSString).size(withAttributes: [.font: font]).width
    let lineHeight =
      textView.layoutManager?.defaultLineHeight(for: font) ?? font.boundingRectForFont.height
    let inset = textView.textContainerInset
    let viewport = scrollView.contentSize
    let width = max(viewport.width, ceil(longestWidth + inset.width * 2))
    let height = max(
      viewport.height, ceil(CGFloat(content.lines.count) * lineHeight + inset.height * 2))

    textView.textContainer?.containerSize = NSSize(
      width: width,
      height: CGFloat.greatestFiniteMagnitude
    )
    let size = NSSize(width: width, height: height)
    if textView.frame.size != size || textView.frame.origin != .zero {
      textView.frame = NSRect(origin: .zero, size: size)
    }
  }

  private static func scrollToTopLeading(_ scrollView: NSScrollView) {
    let y: CGFloat
    if let documentView = scrollView.documentView, !documentView.isFlipped {
      y = max(0, documentView.bounds.height - scrollView.contentSize.height)
    } else {
      y = 0
    }

    scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
    scrollView.reflectScrolledClipView(scrollView.contentView)
  }
}

public final class FilePreviewTextContainerView: NSView {
  public let gutterView: FilePreviewLineNumberGutterView
  public let scrollView: FilePreviewTextScrollView
  fileprivate var content: FilePreviewTextContent?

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
    gutterView.needsDisplay = true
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

public final class FilePreviewLineNumberGutterView: NSView {
  public private(set) var lineCount = 1
  public private(set) var gutterWidth: CGFloat = 34
  private weak var textView: NSTextView?
  private weak var scrollView: NSScrollView?

  public override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    autoresizesSubviews = false
    configureClipping()
  }

  public required init?(coder: NSCoder) {
    super.init(coder: coder)
    configureClipping()
  }

  public override var isFlipped: Bool {
    true
  }

  deinit {
    NotificationCenter.default.removeObserver(self)
  }

  public func attach(scrollView: NSScrollView, textView: NSTextView) {
    NotificationCenter.default.removeObserver(self)
    self.scrollView = scrollView
    self.textView = textView
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(scrollBoundsChanged),
      name: NSView.boundsDidChangeNotification,
      object: scrollView.contentView
    )
  }

  public func update(content: FilePreviewTextContent) {
    lineCount = max(1, content.lines.count)
    gutterWidth = width(for: lineCount)
    superview?.needsLayout = true
    needsDisplay = true
  }

  public override func draw(_ dirtyRect: NSRect) {
    guard let textView, let scrollView else {
      return
    }

    NSBezierPath(rect: bounds).addClip()
    IbudoTheme.nsBackgroundSurface.setFill()
    bounds.fill()

    let font = IbudoTheme.codeFont(size: 12)
    let lineHeight =
      textView.layoutManager?.defaultLineHeight(for: font) ?? font.boundingRectForFont.height
    let visibleRect = scrollView.contentView.bounds
    let inset = textView.textContainerInset
    let firstLine = max(1, Int(floor(max(0, visibleRect.minY - inset.height) / lineHeight)) + 1)
    let lastLine = min(lineCount, Int(ceil((visibleRect.maxY + inset.height) / lineHeight)) + 1)
    let attributes: [NSAttributedString.Key: Any] = [
      .font: font,
      .foregroundColor: IbudoTheme.nsForeground.withAlphaComponent(0.62),
    ]

    guard firstLine <= lastLine else {
      return
    }

    for lineNumber in firstLine...lastLine {
      let label = String(lineNumber) as NSString
      let labelSize = label.size(withAttributes: attributes)
      let y = inset.height + CGFloat(lineNumber - 1) * lineHeight - visibleRect.minY
      let x = bounds.maxX - labelSize.width - 8
      label.draw(at: NSPoint(x: x, y: y), withAttributes: attributes)
    }
  }

  private func width(for lineCount: Int) -> CGFloat {
    let label = String(max(1, lineCount)) as NSString
    let attributes: [NSAttributedString.Key: Any] = [.font: IbudoTheme.codeFont(size: 12)]
    return max(34, ceil(label.size(withAttributes: attributes).width + 16))
  }

  private func configureClipping() {
    wantsLayer = true
    layer?.masksToBounds = true
  }

  @objc private func scrollBoundsChanged() {
    needsDisplay = true
  }
}
