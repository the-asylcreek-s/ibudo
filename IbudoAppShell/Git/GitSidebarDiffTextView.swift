import AppKit
import IbudoCore
import SwiftUI

struct GitSidebarDiffText: NSViewRepresentable {
  let hunks: [DiffHunk]

  func makeNSView(context: Context) -> GitSidebarDiffTextView {
    GitSidebarDiffTextView()
  }

  func updateNSView(_ view: GitSidebarDiffTextView, context: Context) {
    view.update(hunks: hunks)
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: GitSidebarDiffTextView, context: Context) -> CGSize? {
    guard let width = proposal.width, width > 0, width.isFinite else { return nil }
    return nsView.size(for: width)
  }
}

final class GitSidebarDiffTextView: NSTextView, PaneOwnedTextInputResponder {
  private struct Row {
    let range: NSRange
    let number: Int?
    let kind: DiffLineKind?
  }

  private var hunks: [DiffHunk] = []
  private var rows: [Row] = []
  private var foreground: NSColor?
  private var measuredSize: NSSize?
  private let gutterWidth: CGFloat = 55

  init() {
    let storage = NSTextStorage()
    let layout = NSLayoutManager()
    storage.addLayoutManager(layout)
    let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    container.widthTracksTextView = false
    container.heightTracksTextView = false
    container.lineFragmentPadding = 0
    layout.addTextContainer(container)
    super.init(frame: .zero, textContainer: container)
    isEditable = false
    isSelectable = true
    isRichText = false
    importsGraphics = false
    allowsUndo = false
    // Avoid blending the entire wrapped text surface over the translucent sidebar while scrolling.
    drawsBackground = true
    backgroundColor = IbudoTheme.nsBackground
    isHorizontallyResizable = false
    isVerticallyResizable = false
    textContainerInset = .zero
    minSize = .zero
    maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
  }

  required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

  override var textContainerOrigin: NSPoint { NSPoint(x: gutterWidth, y: 2) }

  func update(hunks next: [DiffHunk]) {
    let color = NSColor(AppChromeStyle.primaryText)
    guard hunks != next || foreground != color else { return }
    hunks = next
    foreground = color
    measuredSize = nil
    rows.removeAll(keepingCapacity: true)
    let text = NSMutableAttributedString()
    let paragraph = NSMutableParagraphStyle()
    paragraph.paragraphSpacing = 4
    paragraph.lineBreakMode = .byWordWrapping
    let codeAttributes: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
      .foregroundColor: color, .paragraphStyle: paragraph
    ]
    func append(_ value: String, number: Int?, kind: DiffLineKind?, header: Bool = false) {
      var attributes = codeAttributes
      if header {
        attributes[.font] = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
        attributes[.foregroundColor] = NSColor(AppChromeStyle.tertiaryText)
      }
      let range = NSRange(location: text.length, length: (value as NSString).length + 1)
      rows.append(Row(range: range, number: number, kind: kind))
      text.append(NSAttributedString(string: value + "\n", attributes: attributes))
    }
    for hunk in next {
      append(hunk.header, number: nil, kind: nil, header: true)
      for line in hunk.lines {
        let number = line.kind == .deletion ? line.oldLineNumber : line.newLineNumber ?? line.oldLineNumber
        append(line.content, number: number, kind: line.kind)
      }
    }
    // A terminator keeps a final empty diff row in the glyph layout, including its gutter.
    textStorage?.setAttributedString(text)
    // Defer layout until size(for:) supplies the actual wrapping width.
    setNeedsDisplay(bounds, avoidAdditionalLayout: true)
    invalidateIntrinsicContentSize()
  }

  func size(for width: CGFloat) -> NSSize {
    if let measuredSize, measuredSize.width == width { return measuredSize }
    guard let textContainer, let layoutManager else { return NSSize(width: width, height: 0) }
    textContainer.containerSize = NSSize(width: max(1, width - gutterWidth - 5), height: CGFloat.greatestFiniteMagnitude)
    layoutManager.ensureLayout(for: textContainer)
    let size = NSSize(width: width, height: ceil(layoutManager.usedRect(for: textContainer).height + 4))
    measuredSize = size
    return size
  }

  override func drawBackground(in rect: NSRect) {
    super.drawBackground(in: rect)
    enumerateRows(in: rect) { row, fragment, _ in
      let color: NSColor
      switch row.kind {
      case .addition: color = NSColor(Color(hex: IbudoTheme.paletteHex(at: 14))).withAlphaComponent(0.12)
      case .deletion: color = NSColor(Color(hex: IbudoTheme.paletteHex(at: 9))).withAlphaComponent(0.12)
      default: return
      }
      color.setFill()
      NSRect(x: 0, y: fragment.minY, width: self.bounds.width, height: fragment.height).fill()
    }
    // NSTextView can tile text without calling draw(_:); draw the gutter in the same pass.
    let attributes: [NSAttributedString.Key: Any] = [
      .font: NSFont.monospacedSystemFont(ofSize: 11, weight: .regular),
      .foregroundColor: NSColor(AppChromeStyle.tertiaryText)
    ]
    enumerateRows(in: rect) { row, fragment, firstFragment in
      guard firstFragment else { return }
      if let number = row.number {
        let value = String(number) as NSString
        let width = value.size(withAttributes: attributes).width
        value.draw(at: NSPoint(x: 41 - width, y: fragment.minY), withAttributes: attributes)
      }
      let marker = row.kind == .addition ? "+" : row.kind == .deletion ? "−" : ""
      (marker as NSString).draw(at: NSPoint(x: 46, y: fragment.minY), withAttributes: attributes)
    }
  }

  private func enumerateRows(in rect: NSRect, body: @escaping (Row, NSRect, Bool) -> Void) {
    guard let layoutManager, let textContainer else { return }
    let glyphs = layoutManager.glyphRange(forBoundingRect: rect.offsetBy(dx: -textContainerOrigin.x, dy: -textContainerOrigin.y),
      in: textContainer)
    layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, glyphRange, _ in
      let character = layoutManager.characterIndexForGlyph(at: glyphRange.location)
      var low = 0
      var high = self.rows.count
      while low < high {
        let mid = (low + high) / 2
        if self.rows[mid].range.location <= character { low = mid + 1 } else { high = mid }
      }
      guard low > 0 else { return }
      let row = self.rows[low - 1]
      body(row, fragment.offsetBy(dx: self.textContainerOrigin.x, dy: self.textContainerOrigin.y),
        character == row.range.location)
    }
  }
}
