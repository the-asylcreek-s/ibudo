import AppKit
import os
import IbudoCore
import SwiftUI

struct GitSidebarHunkAction {
  let id: String
  let title: String
  let accessibilityLabel: String
  let isEnabled: Bool
  let perform: @MainActor (DiffLine) -> Void
}

struct GitSidebarDiffText: NSViewRepresentable {
  let hunks: [DiffHunk]
  var conflictRegion: GitConflictRegion?
  var fileID = ""
  var comments: [DiffCommentProjection] = []
  var allowsComments = false
  var commentContext: DiffPaneContext?
  var pendingSelection: DiffSelectionAnchor?
  var focusRequest = 0
  var selectionGroup: GitSidebarGutterSelection?
  var selectionFile: DiffFile?
  var syntaxHighlights: [String: [NativeSyntaxToken]] = [:]
  var hunkAction: GitSidebarHunkAction?
  var onComment: (GitSidebarCommentSelection) -> Void = { _ in }
  var restoredSelection: DiffSelectionAnchor?
  var restoreRevision = 0
  var scrollRestoredSelection = true
  var restoredLineID: String?
  var onSelection: ((DiffSelectionAnchor?) -> Void)?

  func makeNSView(context: Context) -> GitSidebarDiffTextView {
    GitSidebarDiffTextView()
  }

  func updateNSView(_ view: GitSidebarDiffTextView, context: Context) {
    view.configureComments(fileID: fileID, comments: comments, allowsComments: allowsComments, context: commentContext, onComment: onComment)
    view.selectionGroup = selectionGroup
    if let selectionFile { selectionGroup?.register(view, file: selectionFile, context: commentContext) }
    view.conflictRegion = conflictRegion
    view.onNativeSelection = nil
    view.update(hunks: hunks)
    view.restoreNativeSelection(restoredSelection, revision: restoreRevision, scroll: scrollRestoredSelection, lineID: restoredLineID)
    view.onNativeSelection = onSelection
    view.configureHunkAction(hunkAction)
    view.updateSyntaxHighlights(syntaxHighlights)
    view.updateCommentPresentation(pendingSelection: pendingSelection, focusRequest: focusRequest)
    let isEnabled = context.environment.isEnabled
    if view.isSelectable != isEnabled { view.isSelectable = isEnabled }
    if !isEnabled, let responder = view.window?.firstResponder as? NSView,
      responder === view || responder.isDescendant(of: view) {
      view.window?.makeFirstResponder(nil)
    }
  }

  func sizeThatFits(_ proposal: ProposedViewSize, nsView: GitSidebarDiffTextView, context: Context) -> CGSize? {
    guard let width = proposal.width, width > 0, width.isFinite else { return nil }
    return nsView.size(for: width)
  }
}

final class GitSidebarDiffTextView: NSTextView, PaneOwnedTextInputResponder, ThemeRefreshing {
  private struct Row {
    let range: NSRange
    let number: Int?
    let kind: DiffLineKind?
    let line: DiffLine?
    let startsHunk: Bool
  }

  var conflictRegion: GitConflictRegion? {
    didSet { if oldValue != conflictRegion { needsDisplay = true } }
  }

  private static let signposter = OSSignposter(subsystem: "com.ibudo.app", category: "GitSidebarLayout")
  /// Above this row count, synchronous whole-hunk TextKit layout stalls open on custom monospace fonts.
  private static let nonContiguousRowThreshold = 400
  private var hunks: [DiffHunk] = []
  private var rows: [Row] = []
  private var foreground: NSColor?
  private var measuredSize: NSSize?
  private var syntaxHighlights: [String: [NativeSyntaxToken]] = [:]
  private let syntaxDrawing = NativeSyntaxDrawing()
  private var fileID = ""
  private var commentContext: DiffPaneContext?
  private var comments: [DiffCommentProjection] = []
  private var allowsComments = false
  private var onComment: (GitSidebarCommentSelection) -> Void = { _ in }
  private var tracking: NSTrackingArea?
  private var hoveredRow: Int?
  private var hunkAction: GitSidebarHunkAction?
  private var hunkButton: NSButton?
  private var actionLine: DiffLine?
  private var commentStart: Int?
  private var commentEnd: Int?
  private var activatesMarker = false
  private var menuSelection: GitSidebarCommentSelection?
  private var pendingSelection: DiffSelectionAnchor?
  private var focusRequest = 0
  weak var selectionGroup: GitSidebarGutterSelection?
  var groupSelection: Set<String>? {
    didSet { setNeedsDisplay(visibleRect, avoidAdditionalLayout: true) }
  }
  var onNativeSelection: ((DiffSelectionAnchor?) -> Void)?
  private var nativeRestoreRevision = 0
  private var isRestoringNativeSelection = false
  private var nativeScrollRange: NSRange?
  private let gutterWidth: CGFloat = 70
  private let markerRegion = 0..<12
  private let addRegion = 12..<30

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
    layout.delegate = syntaxDrawing
    syntaxDrawing.onLayoutComplete = { [weak self] layoutManager, textContainer, atEnd in
      self?.handleLayoutComplete(layoutManager, textContainer: textContainer, atEnd: atEnd)
    }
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

  private struct ChangeColors {
    let addition: NSColor
    let deletion: NSColor
    let additionWord: NSColor
    let deletionWord: NSColor
  }
  /// Resolved once per theme; parsing palette hex or rebuilding attributes per drawn line made scrolling expensive.
  private var resolvedChangeColors: ChangeColors?
  private var resolvedNumberAttributes: [NSAttributedString.Key: Any]?
  private var numberAttributes: [NSAttributedString.Key: Any] {
    if let resolvedNumberAttributes { return resolvedNumberAttributes }
    let attributes: [NSAttributedString.Key: Any] = [
      .font: IbudoTheme.codeFont(offset: -2),
      .foregroundColor: NSColor(AppChromeStyle.tertiaryText),
    ]
    resolvedNumberAttributes = attributes
    return attributes
  }
  private var changeColors: ChangeColors {
    if let resolvedChangeColors { return resolvedChangeColors }
    let additionHex = IbudoTheme.paletteHex(at: 14)
    let deletionHex = IbudoTheme.paletteHex(at: 9)
    let colors = ChangeColors(
      addition: NSColor(Color(hex: additionHex)).withAlphaComponent(0.12),
      deletion: NSColor(Color(hex: deletionHex)).withAlphaComponent(0.12),
      additionWord: NSColor(hex: additionHex).withAlphaComponent(0.30),
      deletionWord: NSColor(hex: deletionHex).withAlphaComponent(0.30))
    resolvedChangeColors = colors
    return colors
  }

  func refreshTheme() {
    backgroundColor = IbudoTheme.nsBackground
    if let hunkButton {
      hunkButton.font = IbudoTheme.uiFont(size: 10, weight: .medium)
      hunkButton.contentTintColor = NSColor(hex: IbudoTheme.accentHex)
      hunkButton.layer?.backgroundColor = IbudoTheme.nsBackground.cgColor
    }
    // The text and word highlights bake theme colours in, so force a rebuild.
    foreground = nil
    resolvedChangeColors = nil
    resolvedNumberAttributes = nil
    update(hunks: hunks)
  }

  func update(hunks next: [DiffHunk]) {
    let color = NSColor(AppChromeStyle.primaryText)
    guard hunks != next || foreground != color else { return }
    let interval = Self.signposter.beginInterval("PrepareText", id: Self.signposter.makeSignpostID())
    defer { Self.signposter.endInterval("PrepareText", interval, "rows=\(self.rows.count)") }
    isRestoringNativeSelection = true
    defer { isRestoringNativeSelection = false }
    hunks = next
    foreground = color
    measuredSize = nil
    hunkButton?.isHidden = true
    syntaxHighlights = [:]
    syntaxDrawing.update([], textLength: 0)
    rows.removeAll(keepingCapacity: true)
    hoveredRow = nil
    menuSelection = nil
    commentStart = nil
    commentEnd = nil
    var totalLines = 0
    var totalUTF8 = 0
    for hunk in next {
      totalLines += hunk.lines.count
      for line in hunk.lines { totalUTF8 += line.content.utf8.count + 1 }
    }
    rows.reserveCapacity(totalLines)
    var joined = ""
    joined.reserveCapacity(totalUTF8)
    var length = 0
    let colors = changeColors
    var wordHighlights: [(NSRange, NSColor)] = []
    let paragraph = NSMutableParagraphStyle()
    paragraph.paragraphSpacing = 4
    paragraph.lineBreakMode = .byWordWrapping
    let codeAttributes: [NSAttributedString.Key: Any] = [
      .font: IbudoTheme.codeFont(offset: -2),
      .foregroundColor: color, .paragraphStyle: paragraph
    ]
    func append(_ value: String, number: Int?, kind: DiffLineKind?, line: DiffLine? = nil, startsHunk: Bool) {
      let rowLength = value.utf16.count + 1
      rows.append(Row(range: NSRange(location: length, length: rowLength), number: number, kind: kind, line: line,
        startsHunk: startsHunk))
      joined += value
      joined += "\n"
      length += rowLength
    }
    for hunk in next {
      let highlights = DiffWordHighlights.ranges(in: hunk)
      var startsHunk = true
      for line in hunk.lines {
        let start = length
        let number = line.kind == .deletion ? line.oldLineNumber : line.newLineNumber ?? line.oldLineNumber
        let isChange = line.kind == .addition || line.kind == .deletion
        append(line.content, number: number, kind: line.kind, line: line, startsHunk: startsHunk && isChange)
        if line.kind == .context { startsHunk = true } else if isChange { startsHunk = false }
        if let ranges = highlights[line.lineID] {
          let color = line.kind == .deletion ? colors.deletionWord : colors.additionWord
          for range in ranges {
            wordHighlights.append((NSRange(location: start + range.location, length: range.length), color))
          }
        }
      }
    }
    // A terminator keeps a final empty diff row in the glyph layout, including its gutter.
    let useNonContiguous = rows.count > Self.nonContiguousRowThreshold
    layoutManager?.allowsNonContiguousLayout = useNonContiguous
    layoutManager?.backgroundLayoutEnabled = useNonContiguous
    layoutManager?.removeTemporaryAttribute(.backgroundColor, forCharacterRange: NSRange(location: 0, length: textStorage?.length ?? 0))
    textStorage?.setAttributedString(NSAttributedString(string: joined, attributes: codeAttributes))
    // Temporary attributes decorate glyphs without splitting the font/layout runs.
    for (range, color) in wordHighlights {
      layoutManager?.addTemporaryAttribute(.backgroundColor, value: color, forCharacterRange: range)
    }
    // Defer layout until size(for:) supplies the actual wrapping width.
    setNeedsDisplay(visibleRect.isEmpty ? bounds : visibleRect, avoidAdditionalLayout: true)
    invalidateIntrinsicContentSize()
  }

  func size(for width: CGFloat) -> NSSize {
    if let measuredSize, measuredSize.width == width { return measuredSize }
    guard let textContainer, let layoutManager else { return NSSize(width: width, height: 0) }
    let interval = Self.signposter.beginInterval("WrapLayout", id: Self.signposter.makeSignpostID(), "width=\(width) rows=\(self.rows.count)")
    defer { Self.signposter.endInterval("WrapLayout", interval) }
    textContainer.containerSize = NSSize(width: max(1, width - gutterWidth - 5), height: CGFloat.greatestFiniteMagnitude)
    let height: CGFloat
    if rows.count > Self.nonContiguousRowThreshold {
      // Non-contiguous layout estimates total height in ~1 ms and refines it incrementally in idle slices.
      height = rows.isEmpty ? 0 : layoutManager.usedRect(for: textContainer).height + 4
    } else {
      layoutManager.ensureLayout(for: textContainer)
      // The trailing terminator creates an extra paragraph with no source row. Exclude it from sizing.
      height = layoutManager.numberOfGlyphs == 0 ? 0 :
        layoutManager.lineFragmentRect(forGlyphAt: layoutManager.numberOfGlyphs - 1, effectiveRange: nil).maxY + 4
    }
    let size = NSSize(width: width, height: ceil(height))
    measuredSize = size
    return size
  }

  private func handleLayoutComplete(
    _ layoutManager: NSLayoutManager, textContainer: NSTextContainer?, atEnd: Bool
  ) {
    guard window != nil, rows.count > Self.nonContiguousRowThreshold,
      let textContainer, let current = measuredSize
    else { return }
    let rawHeight: CGFloat
    if atEnd {
      rawHeight = layoutManager.numberOfGlyphs == 0 ? 0 :
        layoutManager.lineFragmentRect(forGlyphAt: layoutManager.numberOfGlyphs - 1, effectiveRange: nil).maxY + 4
    } else {
      rawHeight = layoutManager.usedRect(for: textContainer).height + 4
    }
    let updated = ceil(rawHeight)
    if (atEnd && abs(updated - current.height) > 1) || abs(updated - current.height) > 128 {
      measuredSize = NSSize(width: current.width, height: updated)
      invalidateIntrinsicContentSize()
    }
  }

  override func setSelectedRange(_ charRange: NSRange, affinity: NSSelectionAffinity, stillSelecting: Bool) {
    super.setSelectedRange(charRange, affinity: affinity, stillSelecting: stillSelecting)
    guard !isRestoringNativeSelection, let onNativeSelection else { return }
    let endPosition = charRange.length == 0 ? charRange.location : NSMaxRange(charRange) - 1
    guard charRange.location != NSNotFound,
      let firstIndex = rowIndex(at: charRange.location),
      let lastIndex = rowIndex(at: endPosition),
      NSLocationInRange(charRange.location, rows[firstIndex].range),
      NSLocationInRange(endPosition, rows[lastIndex].range),
      let firstLine = rows[firstIndex].line, let lastLine = rows[lastIndex].line else {
      onNativeSelection(nil)
      return
    }
    let first = rows[firstIndex]
    let last = rows[lastIndex]
    func anchor(_ line: DiffLine, offset: Int) -> DiffLineAnchor {
      DiffLineAnchor(fileID: fileID, lineID: line.lineID,
        side: line.kind == .deletion ? .old : .new,
        offset: min(max(0, offset), line.content.utf16.count))
    }
    onNativeSelection(DiffSelectionAnchor(
      start: anchor(firstLine, offset: charRange.location - first.range.location),
      end: anchor(lastLine, offset: NSMaxRange(charRange) - last.range.location)))
  }

  func restoreNativeSelection(_ selection: DiffSelectionAnchor?, revision: Int, scroll: Bool = true, lineID: String? = nil) {
    guard revision != nativeRestoreRevision else { return }
    if selection == nil, let lineID, let row = rows.first(where: { $0.line?.lineID == lineID }) {
      nativeRestoreRevision = revision
      nativeScrollRange = scroll ? NSRange(location: row.range.location, length: 0) : nil
      needsLayout = true
      return
    }
    guard let selection, selection.start.fileID == fileID, selection.end.fileID == fileID,
      let first = rows.first(where: { $0.line?.lineID == selection.start.lineID }),
      let last = rows.first(where: { $0.line?.lineID == selection.end.lineID }),
      selection.start.offset >= 0, selection.start.offset < first.range.length,
      selection.end.offset >= 0, selection.end.offset < last.range.length else { return }
    let start = first.range.location + selection.start.offset
    let end = last.range.location + selection.end.offset
    guard end >= start else { return }
    nativeRestoreRevision = revision
    nativeScrollRange = scroll ? NSRange(location: start, length: end - start) : nil
    needsLayout = true
    isRestoringNativeSelection = true
    setSelectedRange(NSRange(location: start, length: end - start))
    isRestoringNativeSelection = false
  }

  func updateSyntaxHighlights(_ highlights: [String: [NativeSyntaxToken]]) {
    guard highlights != syntaxHighlights else { return }
    syntaxHighlights = highlights
    var ranges: [(NSRange, String)] = []
    for row in rows {
      guard let line = row.line, let tokens = highlights[line.lineID] else { continue }
      for token in tokens where token.offset >= 0 && token.length > 0
        && token.offset < row.range.length && token.length <= row.range.length - 1 - token.offset {
        guard token.color != IbudoTheme.foregroundHex else { continue }
        ranges.append((NSRange(location: row.range.location + token.offset, length: token.length), token.color))
      }
    }
    syntaxDrawing.update(ranges, textLength: textStorage?.length ?? 0)
    setNeedsDisplay(visibleRect, avoidAdditionalLayout: true)
  }

  func configureComments(fileID: String, comments: [DiffCommentProjection], allowsComments: Bool,
    context: DiffPaneContext? = nil, onComment: @escaping (GitSidebarCommentSelection) -> Void) {
    if self.fileID != fileID || commentContext != context || !allowsComments {
      menuSelection = nil
      commentStart = nil
      commentEnd = nil
    }
    commentContext = context
    self.fileID = fileID
    self.onComment = onComment
    if self.comments != comments || self.allowsComments != allowsComments {
      self.comments = comments
      self.allowsComments = allowsComments
      setNeedsDisplay(visibleRect.isEmpty ? bounds : visibleRect, avoidAdditionalLayout: true)
    }
  }

  func updateCommentPresentation(pendingSelection: DiffSelectionAnchor?, focusRequest: Int) {
    if self.pendingSelection != pendingSelection {
      self.pendingSelection = pendingSelection
      setNeedsDisplay(visibleRect, avoidAdditionalLayout: true)
    }
    if self.focusRequest != focusRequest {
      self.focusRequest = focusRequest
      window?.makeFirstResponder(self)
    }
  }

  func configureHunkAction(_ action: GitSidebarHunkAction?) {
    hunkAction = action
    actionLine = rows.first { $0.kind == .addition || $0.kind == .deletion }?.line
    guard action != nil else {
      hunkButton?.removeFromSuperview()
      hunkButton = nil
      return
    }
    // The button is built on first hover: one per diff file made opening a large diff stall.
    guard let hunkButton else { return }
    configure(hunkButton)
    needsLayout = true
  }

  private func makeHunkButton() -> NSButton? {
    guard hunkAction != nil else { return nil }
    let button = GitPanelActionButton(title: "", target: self, action: #selector(applyHunk))
    button.isBordered = false
    button.font = IbudoTheme.uiFont(size: 10, weight: .medium)
    button.contentTintColor = NSColor(hex: IbudoTheme.accentHex)
    button.wantsLayer = true
    button.layer?.cornerRadius = 3
    button.isHidden = true
    configure(button)
    addSubview(button)
    hunkButton = button
    return button
  }

  private func configure(_ button: NSButton) {
    guard let action = hunkAction else { return }
    button.title = action.title
    button.isEnabled = action.isEnabled
    button.setAccessibilityIdentifier("git.hunk.\(action.id)")
    button.setAccessibilityLabel(action.accessibilityLabel)
    button.toolTip = "Change this block of consecutive added or deleted lines in the staging area, keeping the working file intact"
    button.layer?.backgroundColor = IbudoTheme.nsBackground.cgColor
  }

  override func layout() {
    super.layout()
    layoutHunkButton()
    if let range = nativeScrollRange, window != nil, measuredSize != nil {
      nativeScrollRange = nil
      scrollRangeToVisible(range)
    }
  }

  private func layoutHunkButton() {
    guard let button = hunkButton, let layoutManager,
      let row = rows.first(where: { $0.kind == .addition || $0.kind == .deletion }),
      measuredSize != nil else { return }
    let glyph = layoutManager.glyphIndexForCharacter(at: row.range.location)
    let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
    positionHunkButton(button, beside: fragment)
    updateHunkHover()
  }

  private func positionHunkButton(_ button: NSButton, beside fragment: NSRect) {
    let width = button.intrinsicContentSize.width + 12
    button.frame = NSRect(x: max(gutterWidth, bounds.maxX - width - 8),
      y: fragment.minY + textContainerOrigin.y, width: width, height: fragment.height)
  }

  private func updateHunkHover(at point: NSPoint? = nil, allowReveal: Bool = false) {
    guard hunkAction != nil, allowReveal || hunkButton?.isHidden == false else { return }
    guard let window, window.isKeyWindow, measuredSize != nil else { hunkButton?.isHidden = true; return }
    let point = point ?? convert(window.mouseLocationOutsideOfEventStream, from: nil)
    guard let layoutManager, let textContainer,
      bounds.contains(point), visibleRect.contains(point), let index = commentRow(at: point),
      rows[index].startsHunk, let button = hunkButton ?? makeHunkButton() else {
      hunkButton?.isHidden = true
      return
    }
    let glyph = layoutManager.glyphIndex(for: NSPoint(x: 0, y: point.y - textContainerOrigin.y),
      in: textContainer)
    let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
    actionLine = rows[index].line
    if let line = actionLine {
      button.setAccessibilityLabel("\(button.title) \(line.oldLineNumber ?? line.newLineNumber ?? 0)")
    }
    positionHunkButton(button, beside: fragment)
    button.isHidden = false
  }

  override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    if menuItem.action == #selector(applyHunk) || menuItem.action == #selector(applyMenuHunk(_:)) { return hunkAction?.isEnabled == true }
    return super.validateMenuItem(menuItem)
  }

  @objc private func applyMenuHunk(_ sender: NSMenuItem) {
    guard let hunkAction, hunkAction.isEnabled, let line = sender.representedObject as? DiffLine else { return }
    hunkAction.perform(line)
  }

  @objc private func applyHunk() {
    guard let hunkAction, hunkAction.isEnabled, let actionLine else { return }
    hunkAction.perform(actionLine)
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let tracking { removeTrackingArea(tracking) }
    let area = NSTrackingArea(rect: .zero,
      options: [.activeInKeyWindow, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited], owner: self)
    addTrackingArea(area)
    tracking = area
    updateHunkHover()
  }

  override func mouseEntered(with event: NSEvent) {
    updateHunkHover()
    super.mouseEntered(with: event)
  }

  override func mouseMoved(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    // Mounting and relayout can produce tracking events with temporary geometry.
    // Only actual pointer movement may reveal the action.
    updateHunkHover(at: point, allowReveal: true)
    let next = allowsComments && addRegion.contains(Int(point.x)) ? commentRow(at: point) : nil
    if next != hoveredRow {
      hoveredRow = next
      setNeedsDisplay(visibleRect, avoidAdditionalLayout: true)
    }
    // Over another view, super would still set the I-beam.
    guard let cursor = cursor(at: point) else { return }
    super.mouseMoved(with: event)
    cursor.set()
  }

  override func cursorUpdate(with event: NSEvent) {
    cursor(at: convert(event.locationInWindow, from: nil))?.set()
  }

  /// NSTextView's I-beam rect ignores views lying on the text; `cursor(at:)` decides instead.
  override func resetCursorRects() {}

  /// Nil leaves the cursor to a view lying over the text, such as a pinned file header.
  private func cursor(at point: NSPoint) -> NSCursor? {
    guard let content = window?.contentView else { return nil }
    let location = convert(point, to: nil)
    guard let hit = content.hitTest(content.superview?.convert(location, from: nil) ?? location),
      hit.isDescendant(of: self) else { return nil }
    if let hunkButton, hit.isDescendant(of: hunkButton) {
      return hunkButton.isEnabled ? .pointingHand : .operationNotAllowed
    }
    if point.x < gutterWidth { return gutterTarget(at: point) == nil ? .arrow : .pointingHand }
    return isSelectable ? .iBeam : .arrow
  }

  override func mouseExited(with event: NSEvent) {
    hunkButton?.isHidden = true
    hoveredRow = nil
    setNeedsDisplay(visibleRect, avoidAdditionalLayout: true)
    super.mouseExited(with: event)
  }

  override func mouseDown(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    if allowsComments && point.x < gutterWidth {
      beginComment(at: point)
    } else {
      super.mouseDown(with: event)
    }
  }

  override func mouseDragged(with event: NSEvent) {
    guard commentStart != nil else { super.mouseDragged(with: event); return }
    if selectionGroup?.isDragging == true {
      enclosingScrollView?.autoscroll(with: event)
      selectionGroup?.drag(to: event.locationInWindow)
      return
    }
    let point = convert(event.locationInWindow, from: nil)
    commentEnd = addRegion.contains(Int(point.x)) ? commentRow(at: point) : nil
    setNeedsDisplay(visibleRect, avoidAdditionalLayout: true)
  }

  override func mouseUp(with event: NSEvent) {
    guard commentStart != nil else { super.mouseUp(with: event); return }
    finishComment(at: convert(event.locationInWindow, from: nil))
  }

  func beginComment(at point: NSPoint) {
    commentStart = nil
    commentEnd = nil
    activatesMarker = false
    guard let target = gutterTarget(at: point) else { return }
    commentStart = target.row
    activatesMarker = target.isMarker
    if !target.isMarker {
      commentEnd = target.row
      selectionGroup?.begin(in: self, at: point)
    }
    setNeedsDisplay(visibleRect, avoidAdditionalLayout: true)
  }

  /// What a gutter click at `point` acts on.
  private func gutterTarget(at point: NSPoint) -> (row: Int, isMarker: Bool)? {
    guard allowsComments, let row = commentRow(at: point) else { return nil }
    if addRegion.contains(Int(point.x)) { return (row, false) }
    guard markerRegion.contains(Int(point.x)), !rowComments(rows[row]).isEmpty else { return nil }
    return (row, true)
  }

  func finishComment(at point: NSPoint) {
    defer {
      commentStart = nil
      commentEnd = nil
      setNeedsDisplay(visibleRect, avoidAdditionalLayout: true)
    }
    if selectionGroup?.isDragging == true {
      selectionGroup?.finish(at: convert(point, to: nil))
      return
    }
    guard let start = commentStart, let end = commentRow(at: point),
      activatesMarker ? (markerRegion.contains(Int(point.x)) && start == end) : addRegion.contains(Int(point.x)),
      let selection = commentSelection(start: min(start, end), end: max(start, end),
        opensExisting: activatesMarker && start == end)
    else { return }
    onComment(selection)
  }

  func gutterLine(at point: NSPoint) -> DiffLine? {
    guard allowsComments, addRegion.contains(Int(point.x)), let row = commentRow(at: point) else { return nil }
    return rows[row].line
  }

  func emitGroupSelection(_ anchor: DiffSelectionAnchor, at point: NSPoint) {
    onComment(GitSidebarCommentSelection(anchor: anchor,
      rect: CGRect(x: 48, y: max(visibleRect.minY, min(point.y, visibleRect.maxY)), width: 1, height: 1)))
  }

  private func commentRow(at point: NSPoint) -> Int? {
    guard let layoutManager, let textContainer, !rows.isEmpty else { return nil }
    let position = NSPoint(x: 0, y: point.y - textContainerOrigin.y)
    let glyph = layoutManager.glyphIndex(for: position, in: textContainer)
    guard glyph < layoutManager.numberOfGlyphs else { return nil }
    let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
    guard position.y >= fragment.minY, position.y < fragment.maxY else { return nil }
    let character = layoutManager.characterIndexForGlyph(at: glyph)
    guard let index = rowIndex(at: character),
      rows[index].line != nil, rows[index].kind != .noNewline else { return nil }
    return index
  }

  private func rowIndex(at character: Int) -> Int? {
    var low = 0
    var high = rows.count
    while low < high {
      let mid = (low + high) / 2
      if rows[mid].range.location <= character { low = mid + 1 } else { high = mid }
    }
    return low > 0 ? low - 1 : nil
  }

  override func menu(for event: NSEvent) -> NSMenu? {
    let menu = super.menu(for: event) ?? NSMenu()
    menu.font = IbudoTheme.uiFont(size: 13)
    if let hunkAction,
      let index = commentRow(at: convert(event.locationInWindow, from: nil)),
      let line = rows[index].line, line.kind == .addition || line.kind == .deletion {
      menu.addItem(.separator())
      let item = NSMenuItem(title: hunkAction.title, action: #selector(applyMenuHunk(_:)), keyEquivalent: "")
      item.target = self
      item.representedObject = line
      menu.addItem(item)
    }
    guard allowsComments else { return menu }
    let range = selectedRange()
    let start = range.length > 0 ? rowIndex(at: range.location)
      : commentRow(at: convert(event.locationInWindow, from: nil))
    let end = range.length > 0 ? rowIndex(at: NSMaxRange(range) - 1) : start
    menuSelection = start.flatMap { start in end.flatMap { commentSelection(start: start, end: $0, opensExisting: false) } }
    if menuSelection != nil {
      menu.addItem(.separator())
      let item = NSMenuItem(title: "Add comment", action: #selector(addMenuComment), keyEquivalent: "")
      item.target = self
      menu.addItem(item)
    }
    return menu
  }

  @objc private func addMenuComment() {
    guard let menuSelection else { return }
    onComment(menuSelection)
    self.menuSelection = nil
  }

  private func commentSelection(start: Int, end: Int, opensExisting: Bool) -> GitSidebarCommentSelection? {
    guard let layoutManager, let textContainer,
      let anchor = GitSidebarGutterSelection.commentAnchor(fileID: fileID,
        lines: rows[start...end].compactMap(\.line),
        side: opensExisting ? rowComments(rows[start]).first?.side : nil) else { return nil }
    let glyphs = layoutManager.glyphRange(forCharacterRange: rows[end].range, actualCharacterRange: nil)
    let rect = layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer)
      .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
    return GitSidebarCommentSelection(anchor: anchor,
      rect: CGRect(x: 48, y: max(visibleRect.minY, min(rect.maxY, visibleRect.maxY)),
        width: 1, height: 1), opensExisting: opensExisting)
  }

  private func rowComments(_ row: Row) -> [DiffCommentProjection] {
    guard let line = row.line else { return [] }
    return comments.filter { comment in
      guard let number = comment.side == .old ? line.oldLineNumber : line.newLineNumber else { return false }
      return number >= comment.startLine && number <= comment.endLine
    }
  }

  private var needsCommentGutter: Bool {
    !(comments.isEmpty && hoveredRow == nil && groupSelection == nil && pendingSelection == nil
      && commentStart == nil)
  }

  private func drawCommentGutter(geometries: [Int: (row: NSRect, firstLine: NSRect)]) {
    guard let layoutManager else { return }
    NSColor(hex: IbudoTheme.accentHex).setFill()
    func drawMarker(_ covered: [(row: NSRect, firstLine: NSRect)], singleLine: Bool) {
      guard let first = covered.first else { return }
      let rect = covered.dropFirst().reduce(first.row) { $0.union($1.row) }
      if singleLine {
        NSBezierPath(ovalIn: NSRect(x: 3, y: first.firstLine.midY - 3, width: 6, height: 6)).fill()
      } else {
        NSBezierPath(roundedRect: NSRect(x: 4.5, y: rect.minY, width: 3, height: rect.height),
          xRadius: 1.5, yRadius: 1.5).fill()
      }
    }
    for comment in comments {
      let covered = geometries.compactMap { index, geometry -> (row: NSRect, firstLine: NSRect)? in
        guard let line = rows[index].line,
          let number = comment.side == .old ? line.oldLineNumber : line.newLineNumber,
          comment.startLine <= number, number <= comment.endLine else { return nil }
        return geometry
      }
      drawMarker(covered, singleLine: comment.startLine == comment.endLine)
    }
    guard allowsComments else { return }
    let pendingRows: ClosedRange<Int>?
    if let start = commentStart, let end = commentEnd, !activatesMarker {
      pendingRows = min(start, end)...max(start, end)
    } else if let pendingSelection,
      let start = rows.firstIndex(where: { $0.line?.lineID == pendingSelection.start.lineID }),
      let end = rows.firstIndex(where: { $0.line?.lineID == pendingSelection.end.lineID }) {
      pendingRows = min(start, end)...max(start, end)
    } else { pendingRows = nil }
    if let groupSelection {
      drawMarker(geometries.compactMap { index, geometry in
        guard let line = rows[index].line, groupSelection.contains(line.lineID) else { return nil }
        return geometry
      }, singleLine: groupSelection.count == 1)
    } else if let pendingRows {
      drawMarker(geometries.compactMap { pendingRows.contains($0.key) ? $0.value : nil },
        singleLine: pendingRows.lowerBound == pendingRows.upperBound)
    }
    if let hoveredRow, geometries[hoveredRow] != nil {
      let glyph = layoutManager.glyphIndexForCharacter(at: rows[hoveredRow].range.location)
      let firstLine = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        .offsetBy(dx: textContainerOrigin.x, dy: textContainerOrigin.y)
      let attributes: [NSAttributedString.Key: Any] = [
        .font: IbudoTheme.uiFont(size: 13, weight: .medium),
        .foregroundColor: IbudoTheme.nsForeground.withAlphaComponent(0.76)]
      let label = "+" as NSString
      let size = label.size(withAttributes: attributes)
      label.draw(at: NSPoint(x: 21 - size.width / 2, y: firstLine.midY - size.height / 2), withAttributes: attributes)
    }
  }

  /// NSTextView passes its full bounds to `drawBackground(in:)` even when AppKit only paints one viewport tile.
  /// Clipping to the current CGContext clip box keeps large-diff scrolling O(visible lines) while staying tile-safe.
  private func clippedDrawRect(_ rect: NSRect) -> NSRect {
    guard let clip = NSGraphicsContext.current?.cgContext.boundingBoxOfClipPath,
      !clip.isNull, !clip.isInfinite
    else { return rect }
    return rect.intersection(clip)
  }

  /// Reports the rect `drawBackground` actually paints after clipping.
  var drawBackgroundRectForTesting: ((NSRect) -> Void)?

  override func drawBackground(in rect: NSRect) {
    let effectiveRect = clippedDrawRect(rect)
    drawBackgroundRectForTesting?(effectiveRect)
    guard !effectiveRect.isEmpty else { return }
    super.drawBackground(in: effectiveRect)
    let colors = changeColors
    let numberAttributes = self.numberAttributes
    let collectsGutter = needsCommentGutter
    var geometries: [Int: (row: NSRect, firstLine: NSRect)] = [:]
    // One pass fills change backgrounds, gathers marker geometry and draws the line numbers.
    // NSTextView can tile text without calling draw(_:), so the gutter is drawn here too.
    enumerateRows(in: effectiveRect) { index, row, fragment, firstFragment in
      let background: NSColor?
      if let region = self.conflictRegion, let line = row.line?.newLineNumber {
        background = GitSidebarConflictPresentation.backgroundColor(line: line, region: region)
      } else {
        switch row.kind {
        case .addition: background = colors.addition
        case .deletion: background = colors.deletion
        default: background = nil
        }
      }
      if let background {
        background.setFill()
        NSRect(x: 0, y: fragment.minY, width: self.bounds.width, height: fragment.height).fill()
      }
      if collectsGutter, row.line != nil, row.kind != .noNewline,
        geometries[index] == nil,
        let layoutManager = self.layoutManager, let textContainer = self.textContainer {
        // Use the whole wrapped row so the marker does not move between drawing tiles.
        let glyphs = layoutManager.glyphRange(forCharacterRange: row.range, actualCharacterRange: nil)
        let origin = self.textContainerOrigin
        geometries[index] = (
          layoutManager.boundingRect(forGlyphRange: glyphs, in: textContainer).offsetBy(dx: origin.x, dy: origin.y),
          layoutManager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            .offsetBy(dx: origin.x, dy: origin.y))
      }
      guard firstFragment else { return }
      if let number = row.number {
        let value = String(number) as NSString
        let width = value.size(withAttributes: numberAttributes).width
        value.draw(at: NSPoint(x: 56 - width, y: fragment.minY), withAttributes: numberAttributes)
      }
      let marker = row.kind == .addition ? "+" : row.kind == .deletion ? "−" : ""
      if !marker.isEmpty { (marker as NSString).draw(at: NSPoint(x: 61, y: fragment.minY), withAttributes: numberAttributes) }
    }
    if collectsGutter { drawCommentGutter(geometries: geometries) }
  }

  private func enumerateRows(in rect: NSRect, body: @escaping (Int, Row, NSRect, Bool) -> Void) {
    guard let layoutManager, let textContainer, !rows.isEmpty else { return }
    let glyphs = layoutManager.glyphRange(forBoundingRect: rect.offsetBy(dx: -textContainerOrigin.x, dy: -textContainerOrigin.y),
      in: textContainer)
    var cursor: Int?
    layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, glyphRange, _ in
      let character = layoutManager.characterIndexForGlyph(at: glyphRange.location)
      let index: Int
      if var current = cursor, character >= self.rows[current].range.location {
        while current + 1 < self.rows.count, self.rows[current + 1].range.location <= character {
          current += 1
        }
        index = current
      } else if let found = self.rowIndex(at: character) {
        index = found
      } else {
        return
      }
      cursor = index
      let row = self.rows[index]
      body(index, row, fragment.offsetBy(dx: self.textContainerOrigin.x, dy: self.textContainerOrigin.y),
        character == row.range.location)
    }
  }
}
