import AppKit
import IbudoCore

public struct FilePreviewSourceCommentMarkerProjection: Equatable {
  public let id: String
  public let lineRange: ComposerSourceLineRange
  public let displayLabel: String

  public init(id: String, lineRange: ComposerSourceLineRange, displayLabel: String) {
    self.id = id
    self.lineRange = lineRange
    self.displayLabel = displayLabel
  }
}

public struct FilePreviewSourceCommentSelection: Equatable {
  public let lineRange: ComposerSourceLineRange
  public let anchorY: CGFloat

  public init(lineRange: ComposerSourceLineRange, anchorY: CGFloat) {
    self.lineRange = lineRange
    self.anchorY = anchorY
  }
}

struct FilePreviewSourceCommentGutterRegions: Equatable {
  let marker: NSRect
  let add: NSRect
  let lineNumbers: NSRect
  let markerShapeWidth: CGFloat
}

enum FilePreviewSourceCommentMarkerShape: Equatable {
  case dot(NSRect)
  case rail(NSRect)
}

struct FilePreviewSourceCommentMarkerGeometry: Equatable {
  let id: String
  let lineRange: ComposerSourceLineRange
  let shape: FilePreviewSourceCommentMarkerShape
}

enum FilePreviewSourceCommentPointerPhase {
  case down
  case dragged
  case up
}

public final class FilePreviewLineNumberGutterView: NSView {
  public private(set) var lineCount = 1
  public private(set) var gutterWidth: CGFloat = 54
  private weak var textView: NSTextView?
  private weak var scrollView: NSScrollView?
  private var scrollBoundsObserver: NSObjectProtocol?
  private var lineStartOffsets = [0]
  private var markers: [FilePreviewSourceCommentMarkerProjection] = []
  private var allowsSelection = true
  private var onSelection: (FilePreviewSourceCommentSelection) -> Void = { _ in }
  private var onMarkerActivation: (Int) -> Void = { _ in }
  private var activeAnchorLine: Int?
  private var onViewportInvalidation: (CGFloat?) -> Void = { _ in }
  private var hoveredLine: Int?
  private var pointerLocationForTesting: NSPoint?
  private var selectionStartLine: Int?
  private var selectionEndLine: Int?
  private var pendingCommentRange: ComposerSourceLineRange?
  private var markerActivationLine: Int?
  private var trackingArea: NSTrackingArea?
  private var markerButtons: [FilePreviewSourceCommentMarkerButton] = []
  private var lastScrollOrigin = NSPoint.zero
  private(set) var projectionInvalidationCountForTesting = 0

  public override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    configureView()
  }

  public required init?(coder: NSCoder) {
    super.init(coder: coder)
    configureView()
  }

  public override var isFlipped: Bool {
    true
  }

  public override var acceptsFirstResponder: Bool {
    false
  }

  isolated deinit {
    if let scrollBoundsObserver {
      NotificationCenter.default.removeObserver(scrollBoundsObserver)
    }
  }

  public func attach(scrollView: NSScrollView, textView: NSTextView) {
    removeScrollBoundsObserver()
    self.scrollView = scrollView
    self.textView = textView
    lastScrollOrigin = scrollView.contentView.bounds.origin
    scrollBoundsObserver = NotificationCenter.default.addObserver(
      forName: NSView.boundsDidChangeNotification,
      object: scrollView.contentView,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { [weak self] in
        guard let self, let scrollView = self.scrollView else { return }
        let origin = scrollView.contentView.bounds.origin
        guard origin != self.lastScrollOrigin else { return }
        self.lastScrollOrigin = origin
        self.invalidateProjection()
        self.publishActiveAnchor()
      }
    }
  }

  public func update(
    content: FilePreviewTextContent,
    markers: [FilePreviewSourceCommentMarkerProjection] = [],
    pendingCommentRange: ComposerSourceLineRange? = nil,
    allowsSelection: Bool = true,
    onSelection: @escaping (FilePreviewSourceCommentSelection) -> Void = { _ in },
    onMarkerActivation: @escaping (Int) -> Void = { _ in },
    activeAnchorLine: Int? = nil,
    onViewportInvalidation: @escaping (CGFloat?) -> Void = { _ in }
  ) {
    lineCount = max(1, content.lineCount)
    lineStartOffsets = content.lineStartOffsets
    self.markers = markers
    self.pendingCommentRange = pendingCommentRange
    if !allowsSelection {
      selectionStartLine = nil
      selectionEndLine = nil
    }
    self.allowsSelection = allowsSelection
    self.onSelection = onSelection
    self.onMarkerActivation = onMarkerActivation
    self.activeAnchorLine = activeAnchorLine
    self.onViewportInvalidation = onViewportInvalidation
    gutterWidth = width(for: lineCount)
    updateMarkerButtonProjection()
    superview?.needsLayout = true
    invalidateProjection()
  }

  /// A retained preview can leave the window mid-gesture and miss the mouse-up.
  public override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    guard window == nil else { return }
    selectionStartLine = nil
    selectionEndLine = nil
    markerActivationLine = nil
    hoveredLine = nil
  }

  func layoutDidChange(viewportSize: NSSize) {
    invalidateProjection()
    publishActiveAnchor()
  }

  public override func updateTrackingAreas() {
    if let trackingArea {
      removeTrackingArea(trackingArea)
    }
    let area = NSTrackingArea(
      rect: bounds,
      options: [.activeInKeyWindow, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited],
      owner: self,
      userInfo: nil
    )
    addTrackingArea(area)
    trackingArea = area
    super.updateTrackingAreas()
  }

  public override func mouseMoved(with event: NSEvent) {
    updateHover(at: convert(event.locationInWindow, from: nil))
  }

  public override func mouseExited(with event: NSEvent) {
    hoveredLine = nil
    needsDisplay = true
  }

  public override func mouseDown(with event: NSEvent) {
    handlePointer(.down, at: convert(event.locationInWindow, from: nil))
  }

  public override func mouseDragged(with event: NSEvent) {
    handlePointer(.dragged, at: convert(event.locationInWindow, from: nil))
  }

  public override func mouseUp(with event: NSEvent) {
    handlePointer(.up, at: convert(event.locationInWindow, from: nil))
  }

  public override func draw(_ dirtyRect: NSRect) {
    guard let textView, let scrollView else {
      return
    }

    NSBezierPath(rect: bounds).addClip()
    IbudoTheme.nsBackgroundSurface.setFill()
    bounds.fill()

    let visibleRect = scrollView.contentView.bounds
    let textInset = textView.textContainerInset
    let fragments = visibleLineFragments(in: visibleRect, textInset: textInset)
    let lineGeometries = visibleLogicalLineGeometries(
      in: visibleRect, textInset: textInset, fragments: fragments)
    var geometries = markerGeometries(from: lineGeometries)
    if let pendingMarker = pendingMarkerGeometry(from: lineGeometries) {
      geometries.append(pendingMarker)
    }
    drawMarkers(geometries)
    drawAddAffordance(in: lineGeometries)
    drawLineNumbers(
      lineNumberRows(in: visibleRect, textInset: textInset, fragments: fragments))
  }

  func handlePointerForTesting(_ phase: FilePreviewSourceCommentPointerPhase, at point: NSPoint) {
    handlePointer(phase, at: point)
  }

  func updateHoverForTesting(at point: NSPoint) {
    pointerLocationForTesting = point
    updateHover(at: point)
  }

  var hoveredLineForTesting: Int? {
    hoveredLine
  }

  func regionsForTesting() -> FilePreviewSourceCommentGutterRegions {
    let markerWidth: CGFloat = 12
    let addWidth: CGFloat = 18
    return FilePreviewSourceCommentGutterRegions(
      marker: NSRect(x: 0, y: 0, width: markerWidth, height: bounds.height),
      add: NSRect(x: markerWidth, y: 0, width: addWidth, height: bounds.height),
      lineNumbers: NSRect(
        x: markerWidth + addWidth,
        y: 0,
        width: max(0, gutterWidth - markerWidth - addWidth),
        height: bounds.height
      ),
      markerShapeWidth: 6
    )
  }

  func visibleLogicalLineNumbersForTesting() -> [Int] {
    guard let scrollView else {
      return []
    }
    return visibleLogicalLineNumbersForTesting(in: scrollView.contentView.bounds)
  }

  func visibleLogicalLineNumbersForTesting(in visibleRect: NSRect) -> [Int] {
    visibleLineNumberRowsForTesting(in: visibleRect).compactMap(\.self)
  }

  func visibleLineNumberRowsForTesting(in visibleRect: NSRect) -> [Int?] {
    guard let textView else {
      return []
    }
    let textInset = textView.textContainerInset
    return lineNumberRows(
      in: visibleRect, textInset: textInset,
      fragments: visibleLineFragments(in: visibleRect, textInset: textInset)
    ).map(\.lineNumber)
  }

  func lineGeometriesForTesting() -> [Int: NSRect] {
    guard let textView, let scrollView else {
      return [:]
    }
    let visibleRect = scrollView.contentView.bounds
    let textInset = textView.textContainerInset
    return visibleLogicalLineGeometries(
      in: visibleRect, textInset: textInset,
      fragments: visibleLineFragments(in: visibleRect, textInset: textInset))
  }

  func markerGeometriesForTesting() -> [FilePreviewSourceCommentMarkerGeometry] {
    markerGeometries(from: lineGeometriesForTesting())
  }

  var pendingMarkerGeometryForTesting: FilePreviewSourceCommentMarkerGeometry? {
    pendingMarkerGeometry(from: lineGeometriesForTesting())
  }

  var markerButtonsForTesting: [NSButton] {
    markerButtons
  }

  func anchorYForTesting(below lineNumber: Int) -> CGFloat? {
    anchorY(below: lineNumber)
  }

  private func handlePointer(_ phase: FilePreviewSourceCommentPointerPhase, at point: NSPoint) {
    let regions = regionsForTesting()
    switch phase {
    case .down:
      selectionStartLine = nil
      selectionEndLine = nil
      markerActivationLine = nil
      if allowsSelection, regions.add.contains(point), let line = logicalLine(at: point.y) {
        selectionStartLine = line
        selectionEndLine = line
      } else if regions.marker.contains(point), let line = logicalLine(at: point.y),
        hasMarker(covering: line)
      {
        markerActivationLine = line
      }
    case .dragged:
      if selectionStartLine != nil {
        selectionEndLine = regions.add.contains(point) ? logicalLine(at: point.y) : nil
      }
    case .up:
      defer {
        selectionStartLine = nil
        selectionEndLine = nil
        markerActivationLine = nil
      }
      if let startLine = selectionStartLine, regions.add.contains(point),
        let endLine = logicalLine(at: point.y)
      {
        emitSelection(startLine: startLine, endLine: endLine)
      } else if let line = markerActivationLine, regions.marker.contains(point),
        logicalLine(at: point.y) == line
      {
        onMarkerActivation(line)
      }
    }
    needsDisplay = true
  }

  private func updateHover(at point: NSPoint) {
    let line =
      allowsSelection && regionsForTesting().add.contains(point) ? logicalLine(at: point.y) : nil
    if hoveredLine != line {
      hoveredLine = line
      needsDisplay = true
    }
  }

  private func refreshHover() {
    let point: NSPoint?
    if let pointerLocationForTesting {
      point = pointerLocationForTesting
    } else if let window {
      point = convert(window.mouseLocationOutsideOfEventStream, from: nil)
    } else {
      point = nil
    }
    guard let point, bounds.contains(point) else {
      hoveredLine = nil
      return
    }
    hoveredLine =
      allowsSelection && regionsForTesting().add.contains(point) ? logicalLine(at: point.y) : nil
  }

  private func emitSelection(startLine: Int, endLine: Int) {
    let lowerLine = min(startLine, endLine)
    let upperLine = max(startLine, endLine)
    guard let range = try? ComposerSourceLineRange(startLine: lowerLine, endLine: upperLine),
      let anchor = anchorY(below: upperLine)
    else {
      return
    }
    onSelection(FilePreviewSourceCommentSelection(lineRange: range, anchorY: anchor))
  }

  private func anchorY(below lineNumber: Int) -> CGFloat? {
    guard lineNumber >= 1, lineNumber <= lineCount,
      let textView,
      let textContainer = textView.textContainer,
      let layoutManager = textView.layoutManager,
      let scrollView
    else {
      return nil
    }
    layoutManager.ensureLayout(for: textContainer)
    let start = lineStart(for: lineNumber)
    let end =
      lineNumber < lineStartOffsets.count
      ? lineStartOffsets[lineNumber]
      : (textView.textStorage?.length ?? 0)
    let visibleMinY = scrollView.contentView.bounds.minY
    let insetY = textView.textContainerInset.height

    if end > start {
      let glyphRange = layoutManager.glyphRange(
        forCharacterRange: NSRange(location: start, length: end - start),
        actualCharacterRange: nil
      )
      guard glyphRange.length > 0 else {
        return nil
      }
      return layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer).maxY
        + insetY - visibleMinY
    }

    if start == (textView.textStorage?.length ?? 0) {
      return layoutManager.extraLineFragmentRect.maxY + insetY - visibleMinY
    }
    return lineGeometriesForTesting()[lineNumber]?.maxY
  }

  private func publishActiveAnchor() {
    guard let activeAnchorLine else { return }
    onViewportInvalidation(anchorY(below: activeAnchorLine))
  }

  private func logicalLine(at y: CGFloat) -> Int? {
    lineGeometriesForTesting()
      .filter { $0.value.minY <= y && y <= $0.value.maxY }
      .min { $0.value.minY < $1.value.minY }?
      .key
  }

  private func hasMarker(covering line: Int) -> Bool {
    markers.contains {
      $0.lineRange.startLine >= 1 && $0.lineRange.endLine <= lineCount
        && $0.lineRange.startLine <= line && line <= $0.lineRange.endLine
    }
  }

  private func markerGeometries(
    from lines: [Int: NSRect],
    markers: [FilePreviewSourceCommentMarkerProjection]? = nil
  ) -> [FilePreviewSourceCommentMarkerGeometry] {
    let regions = regionsForTesting()
    let markerCenterX = regions.marker.midX
    return (markers ?? self.markers).compactMap { marker in
      let range = marker.lineRange
      guard range.startLine >= 1, range.endLine <= lineCount else {
        return nil
      }
      if range.startLine == range.endLine {
        guard let lineRect = lines[range.startLine] else {
          return nil
        }
        let diameter = regions.markerShapeWidth
        return FilePreviewSourceCommentMarkerGeometry(
          id: marker.id,
          lineRange: range,
          shape: .dot(
            NSRect(
              x: markerCenterX - diameter / 2,
              y: lineRect.midY - diameter / 2,
              width: diameter,
              height: diameter
            ))
        )
      }

      let coveredRects =
        lines
        .filter { range.startLine <= $0.key && $0.key <= range.endLine }
        .map(\.value)
      guard let minY = coveredRects.map(\.minY).min(),
        let maxY = coveredRects.map(\.maxY).max()
      else {
        return nil
      }
      let railWidth: CGFloat = 3
      return FilePreviewSourceCommentMarkerGeometry(
        id: marker.id,
        lineRange: range,
        shape: .rail(
          NSRect(
            x: markerCenterX - railWidth / 2,
            y: minY,
            width: railWidth,
            height: maxY - minY
          ))
      )
    }
  }

  private func pendingMarkerGeometry(
    from lines: [Int: NSRect]
  ) -> FilePreviewSourceCommentMarkerGeometry? {
    let range: ComposerSourceLineRange?
    if let start = selectionStartLine {
      range = selectionEndLine.flatMap {
        try? ComposerSourceLineRange(startLine: min(start, $0), endLine: max(start, $0))
      }
    } else {
      range = pendingCommentRange
    }
    guard let range else { return nil }
    return markerGeometries(
      from: lines,
      markers: [
        FilePreviewSourceCommentMarkerProjection(
          id: "pending-source-comment", lineRange: range, displayLabel: "")
      ]
    ).first
  }

  private func drawMarkers(_ geometries: [FilePreviewSourceCommentMarkerGeometry]) {
    NSColor(hex: IbudoTheme.accentHex).setFill()
    for geometry in geometries {
      switch geometry.shape {
      case .dot(let rect):
        NSBezierPath(ovalIn: rect).fill()
      case .rail(let rect):
        NSBezierPath(roundedRect: rect, xRadius: rect.width / 2, yRadius: rect.width / 2).fill()
      }
    }
  }

  private func drawAddAffordance(in lines: [Int: NSRect]) {
    guard let hoveredLine, let lineRect = lines[hoveredLine] else {
      return
    }
    let attributes: [NSAttributedString.Key: Any] = [
      .font: IbudoTheme.uiFont(size: 13, weight: .medium),
      .foregroundColor: IbudoTheme.nsForeground.withAlphaComponent(0.76),
    ]
    let label = "+" as NSString
    let size = label.size(withAttributes: attributes)
    let region = regionsForTesting().add
    label.draw(
      at: NSPoint(x: region.midX - size.width / 2, y: lineRect.midY - size.height / 2),
      withAttributes: attributes
    )
  }

  private func drawLineNumbers(_ rows: [FilePreviewLineNumberRow]) {
    let attributes: [NSAttributedString.Key: Any] = [
      .font: IbudoTheme.codeFont(offset: -1),
      .foregroundColor: IbudoTheme.nsForeground.withAlphaComponent(0.62),
    ]
    for row in rows {
      guard let lineNumber = row.lineNumber else {
        continue
      }
      let label = String(lineNumber) as NSString
      let labelSize = label.size(withAttributes: attributes)
      let x = bounds.maxX - labelSize.width - 4
      label.draw(at: NSPoint(x: x, y: row.y), withAttributes: attributes)
    }
  }

  private func lineNumberRows(
    in visibleRect: NSRect,
    textInset: NSSize,
    fragments: [FilePreviewLineFragment]
  ) -> [FilePreviewLineNumberRow] {
    let fragmentRows = fragments.map {
      FilePreviewLineNumberRow(
        lineNumber: $0.isFirstFragment ? $0.lineNumber : nil,
        y: textInset.height + $0.lineFragmentRect.minY - visibleRect.minY
      )
    }
    return fragmentRows.isEmpty
      ? emptyTextRows(in: visibleRect, textInset: textInset)
      : fragmentRows
  }

  private func visibleLogicalLineGeometries(
    in visibleRect: NSRect,
    textInset: NSSize,
    fragments: [FilePreviewLineFragment]
  ) -> [Int: NSRect] {
    var geometries: [Int: NSRect] = [:]
    for fragment in fragments {
      let rect = fragment.lineFragmentRect.offsetBy(
        dx: 0,
        dy: textInset.height - visibleRect.minY
      )
      geometries[fragment.lineNumber] = geometries[fragment.lineNumber]?.union(rect) ?? rect
    }
    if fragments.isEmpty, let row = emptyTextRows(in: visibleRect, textInset: textInset).first,
      let textView, let font = textView.font
    {
      let height =
        textView.layoutManager?.defaultLineHeight(for: font) ?? font.boundingRectForFont.height
      geometries[1] = NSRect(x: 0, y: row.y, width: gutterWidth, height: height)
    }
    return geometries
  }

  private func visibleLineFragments(
    in visibleRect: NSRect,
    textInset: NSSize
  ) -> [FilePreviewLineFragment] {
    guard let textView,
      let textContainer = textView.textContainer,
      let layoutManager = textView.layoutManager
    else {
      return []
    }

    let textRect = NSRect(
      x: 0,
      y: visibleRect.minY - textInset.height,
      width: textContainer.containerSize.width,
      height: visibleRect.height
    )
    layoutManager.ensureLayout(forBoundingRect: textRect, in: textContainer)
    let glyphRange = layoutManager.glyphRange(forBoundingRect: textRect, in: textContainer)

    var fragments: [FilePreviewLineFragment] = []
    var visibleCharacterEnd = 0
    if glyphRange.length > 0 {
      visibleCharacterEnd = NSMaxRange(
        layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil))
      layoutManager.enumerateLineFragments(forGlyphRange: glyphRange) {
        lineFragmentRect, _, _, glyphRange, _ in
        let characterRange = layoutManager.characterRange(
          forGlyphRange: glyphRange,
          actualGlyphRange: nil
        )
        let lineNumber = self.lineNumber(containing: characterRange.location)
        fragments.append(
          FilePreviewLineFragment(
            lineNumber: lineNumber,
            lineFragmentRect: lineFragmentRect,
            isFirstFragment: characterRange.location <= self.lineStart(for: lineNumber)
          ))
      }
    }
    let textLength = textView.textStorage?.length ?? 0
    if glyphRange.length == 0 || visibleCharacterEnd >= textLength,
      let trailingFragment = trailingEmptyLineFragment(
        in: textRect,
        layoutManager: layoutManager
      )
    {
      fragments.append(trailingFragment)
    }
    return fragments
  }

  private func trailingEmptyLineFragment(
    in textRect: NSRect,
    layoutManager: NSLayoutManager
  ) -> FilePreviewLineFragment? {
    let length = textView?.textStorage?.length ?? 0
    guard length > 0, lineStartOffsets.last == length else {
      return nil
    }
    let rect = layoutManager.extraLineFragmentRect
    guard !rect.isEmpty, rect.maxY >= textRect.minY, rect.minY <= textRect.maxY else {
      return nil
    }
    return FilePreviewLineFragment(
      lineNumber: lineCount,
      lineFragmentRect: rect,
      isFirstFragment: true
    )
  }

  private func emptyTextRows(
    in visibleRect: NSRect,
    textInset: NSSize
  ) -> [FilePreviewLineNumberRow] {
    guard let textView, textView.string.isEmpty, let font = textView.font else {
      return []
    }
    let lineHeight =
      textView.layoutManager?.defaultLineHeight(for: font) ?? font.boundingRectForFont.height
    guard visibleRect.minY <= textInset.height + lineHeight, visibleRect.maxY >= 0 else {
      return []
    }
    return [FilePreviewLineNumberRow(lineNumber: 1, y: textInset.height - visibleRect.minY)]
  }

  private func lineNumber(containing characterIndex: Int) -> Int {
    var lowerBound = 0
    var upperBound = lineStartOffsets.count
    while lowerBound < upperBound {
      let midpoint = (lowerBound + upperBound) / 2
      if lineStartOffsets[midpoint] <= characterIndex {
        lowerBound = midpoint + 1
      } else {
        upperBound = midpoint
      }
    }
    return min(max(1, lowerBound), lineCount)
  }

  private func lineStart(for lineNumber: Int) -> Int {
    lineStartOffsets[min(max(0, lineNumber - 1), lineStartOffsets.count - 1)]
  }

  private func width(for lineCount: Int) -> CGFloat {
    let label = String(max(1, lineCount)) as NSString
    let attributes: [NSAttributedString.Key: Any] = [.font: IbudoTheme.codeFont(offset: -1)]
    return 30 + max(24, ceil(label.size(withAttributes: attributes).width + 8))
  }

  private func configureView() {
    autoresizesSubviews = false
    wantsLayer = true
    layer?.masksToBounds = true
    setAccessibilityElement(false)
  }

  private func updateMarkerButtonProjection() {
    var availableButtons = markerButtons
    markerButtons = markers.enumerated().map { index, marker in
      let button: FilePreviewSourceCommentMarkerButton
      if let existingIndex = availableButtons.firstIndex(where: { $0.markerID == marker.id }) {
        button = availableButtons.remove(at: existingIndex)
      } else {
        button = FilePreviewSourceCommentMarkerButton()
        button.isBordered = false
        button.title = ""
        button.setAccessibilityRole(.button)
        addSubview(button)
      }
      button.markerID = marker.id
      button.setAccessibilityIdentifier("file-preview-source-comment-marker-\(marker.id)")
      button.setAccessibilityLabel("Source comment \(index + 1), \(marker.displayLabel)")
      button.onActivate = { [weak self] in
        self?.onMarkerActivation(marker.lineRange.startLine)
      }
      return button
    }
    availableButtons.forEach { $0.removeFromSuperview() }
    for (button, nextButton) in zip(markerButtons, markerButtons.dropFirst()) {
      button.nextKeyView = nextButton
    }
    markerButtons.last?.nextKeyView = textView
  }

  private func updateMarkerButtons() {
    let geometries = Dictionary(
      uniqueKeysWithValues: markerGeometriesForTesting().map { ($0.id, $0) })
    let markerRegion = regionsForTesting().marker
    for button in markerButtons {
      guard let geometry = geometries[button.markerID] else {
        button.isHidden = true
        continue
      }
      let shapeRect: NSRect
      switch geometry.shape {
      case .dot(let rect), .rail(let rect):
        shapeRect = rect
      }
      button.frame = NSRect(
        x: markerRegion.minX,
        y: shapeRect.minY,
        width: markerRegion.width,
        height: max(18, shapeRect.height)
      )
      button.isHidden = false
    }
  }

  private func removeScrollBoundsObserver() {
    if let scrollBoundsObserver {
      NotificationCenter.default.removeObserver(scrollBoundsObserver)
      self.scrollBoundsObserver = nil
    }
  }

  private func invalidateProjection() {
    refreshHover()
    updateMarkerButtons()
    projectionInvalidationCountForTesting += 1
    needsDisplay = true
  }
}

private final class FilePreviewSourceCommentMarkerButton: NSButton {
  var markerID = ""
  var onActivate: () -> Void = {}

  override var acceptsFirstResponder: Bool {
    true
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    nil
  }

  override func performClick(_ sender: Any?) {
    onActivate()
  }

  override func accessibilityPerformPress() -> Bool {
    onActivate()
    return true
  }

  override func keyDown(with event: NSEvent) {
    if event.keyCode == 36 || event.keyCode == 49 {
      onActivate()
      return
    }
    super.keyDown(with: event)
  }
}

private struct FilePreviewLineFragment {
  let lineNumber: Int
  let lineFragmentRect: NSRect
  let isFirstFragment: Bool
}

private struct FilePreviewLineNumberRow {
  let lineNumber: Int?
  let y: CGFloat
}
